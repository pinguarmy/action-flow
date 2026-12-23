import Foundation
import Darwin

public enum ConfigurationStoreError: LocalizableError, Equatable, Sendable {
    case unsupportedSchema(Int)
    case fileTooLarge(maximumBytes: Int)
    case invalidConfiguration([ConfigurationIssue])
    case invalidFileURL
    case notRegularFile
    case snapshotLimitReached
    case tooManySnapshotFiles
    case invalidSnapshotIdentifier
    case unsafeSnapshotDirectory
    case snapshotHistoryBusy
    case exportOverLiveFile
    case exportOverBackup
    case exportIntoSnapshotHistory

    public var message: LocalizableMessage {
        switch self {
        case .unsupportedSchema(let version):
            return LocalizableMessage("Configuration schema %lld is not supported. This app supports schema %lld.",
                                      .number(version), .number(Configuration.currentSchemaVersion))
        case .fileTooLarge(let bytes):
            return LocalizableMessage("The configuration exceeds the %lld-byte file limit.", .number(bytes))
        case .invalidConfiguration(let issues):
            return .joined(issues.map(\.message), separator: "\n")
        case .invalidFileURL: return "Choose a local configuration file."
        case .notRegularFile: return "The configuration must be a regular file."
        case .snapshotLimitReached:
            return "Snapshot history is full. The limit is 10 snapshots; no snapshots were deleted."
        case .tooManySnapshotFiles: return "Snapshot history exceeds the 10-snapshot limit. No files were changed."
        case .invalidSnapshotIdentifier: return "Choose a snapshot with a canonical UUID identifier."
        case .unsafeSnapshotDirectory:
            return "Snapshot history must be an owner-only directory, not a symbolic link or shared folder."
        case .snapshotHistoryBusy: return "Snapshot history is busy. Try again after the other operation finishes."
        case .exportOverLiveFile: return "Export to a different file so the live configuration remains unchanged."
        case .exportOverBackup: return "The backup file cannot be used as an export destination."
        case .exportIntoSnapshotHistory: return "Snapshot history cannot be used as an export destination."
        }
    }
}

public struct ConfigurationSnapshot: Identifiable, Equatable, Sendable {
    public let id: String
    public let createdAt: Date
    public let byteCount: Int
}

/// Local JSON persistence. Reading and importing never execute rules or change login settings.
public final class ConfigurationStore {
    public static let maximumFileBytes = 8 * 1_024 * 1_024
    public static let maximumSnapshots = 10
    private var historyURL: URL { url.appendingPathExtension("history") }
    public let url: URL
    public var backupURL: URL { url.appendingPathExtension("backup") }
    private let lock = NSLock()

    public init(url: URL) { self.url = url }

    /// A missing file yields safe defaults. Corrupt files throw and are never replaced on load.
    public func load() throws -> Configuration {
        lock.lock()
        defer { lock.unlock() }
        try checkFileURL(url)
        guard FileManager.default.fileExists(atPath: url.path) else { return Configuration() }
        return try decode(readBounded(url))
    }

    /// Like `load`, and also reports the schema version the file declared (the in-memory
    /// `schemaVersion` is always normalized). A missing file yields the defaults and their minimum version.
    public func loadWithDeclaredSchemaVersion() throws -> (configuration: Configuration, declaredSchemaVersion: Int) {
        lock.lock()
        defer { lock.unlock() }
        try checkFileURL(url)
        guard FileManager.default.fileExists(atPath: url.path) else {
            let defaults = Configuration()
            return (configuration: defaults, declaredSchemaVersion: defaults.minimumSchemaVersion)
        }
        return try decodeWithDeclaredVersion(readBounded(url))
    }

    /// Validate and encode before touching either file. Preserve the exact previous bytes first.
    ///
    /// With `rotatingBackup` (the default) the previous live file always replaces the backup.
    /// With `rotatingBackup: false` an existing backup is kept as is, but only when the previous
    /// live file is a valid configuration of a supported schema. A missing, unreadable or corrupt previous file
    /// still rotates, so its exact bytes are never lost. A newer schema is refused in both modes.
    /// The file is written with the oldest schema that can represent the configuration, so
    /// configurations without newer features stay readable by older app versions.
    public func save(_ configuration: Configuration, rotatingBackup: Bool = true) throws {
        lock.lock()
        defer { lock.unlock() }
        try checkFileURL(url)
        let data = try encode(configuration)
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: url.path) {
            let previous = try readBounded(url)
            let header = try? JSONDecoder().decode(SchemaHeader.self, from: previous)
            // A newer app may own this file. Even a valid replacement must not downgrade it.
            // A corrupt file can be replaced explicitly, but its exact bytes remain in the backup.
            if let header, header.schemaVersion > Configuration.currentSchemaVersion {
                throw ConfigurationStoreError.unsupportedSchema(header.schemaVersion)
            }
            // Keep the older backup only when the file being replaced is a fully valid supported
            // configuration. Anything else (including a valid header over a damaged body) rotates.
            let keepsExistingBackup = !rotatingBackup && header != nil
                && FileManager.default.fileExists(atPath: backupURL.path)
                && (try? decode(previous)) != nil
            if !keepsExistingBackup { try write(previous, to: backupURL) }
        }
        try write(data, to: url)
    }

    /// Imports remain in memory until the caller explicitly saves them. All execution opt-ins reset.
    public func importConfiguration(from source: URL) throws -> Configuration {
        lock.lock()
        defer { lock.unlock() }
        var configuration = try decode(readBounded(source))
        configuration.revokeExecutionOptIns()
        return configuration
    }

    /// Explicit recovery only. The backup remains untouched and every execution opt-in is reset.
    /// The exact replaced file, if present, is kept under a unique private recovery filename.
    public func restoreBackup() throws -> (configuration: Configuration, preservedCurrentFileURL: URL?) {
        lock.lock()
        defer { lock.unlock() }
        return try restoreConfiguration(from: readBounded(backupURL))
    }

    private func restoreConfiguration(from data: Data) throws -> (configuration: Configuration, preservedCurrentFileURL: URL?) {
        try checkFileURL(url)
        var configuration = try decode(data)
        configuration.revokeExecutionOptIns()
        for index in configuration.rules.indices { configuration.rules[index].enabled = false }
        let restoredData = try encode(configuration)

        var preservedURL: URL?
        if FileManager.default.fileExists(atPath: url.path) {
            let previous = try readBounded(url)
            if let header = try? JSONDecoder().decode(SchemaHeader.self, from: previous),
               header.schemaVersion > Configuration.currentSchemaVersion {
                throw ConfigurationStoreError.unsupportedSchema(header.schemaVersion)
            }
            let archive = url.appendingPathExtension("before-restore-\(UUID().uuidString)")
            // Unlike the rotating backup, an existing recovery archive must never be overwritten.
            try write(previous, to: archive, publication: .creating)
            preservedURL = archive
        }
        // Do not call save(): it would replace our recovery source with the corrupt current file.
        try write(restoredData, to: url)
        return (configuration: configuration, preservedCurrentFileURL: preservedURL)
    }

    /// Explicit snapshots retain the configuration as supplied, including its opt-ins, but run nothing.
    /// At capacity creation fails; snapshots are only ever deleted by an explicit `deleteSnapshot`.
    public func createSnapshot(configuration: Configuration) throws -> ConfigurationSnapshot {
        lock.lock()
        defer { lock.unlock() }
        let data = try encode(configuration)
        return try withHistoryDirectory(create: true) { descriptor in
            guard let descriptor else { throw ConfigurationStoreError.notRegularFile }
            let existing = try snapshotMetadata(in: descriptor)
            guard existing.count < Self.maximumSnapshots else {
                throw ConfigurationStoreError.snapshotLimitReached
            }
            let id = UUID().uuidString
            let name = id + ".json"
            try PrivateFile.write(data, filename: name, directoryFD: descriptor,
                                  destination: historyURL.appendingPathComponent(name), publication: .creating)
            return try readSnapshotMetadata(name: name, directoryFD: descriptor)
        }
    }

    public func listSnapshots() throws -> [ConfigurationSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        return try withHistoryDirectory(create: false) { descriptor in
            guard let descriptor else { return [] }
            return try snapshotMetadata(in: descriptor)
        }
    }

    public func restoreSnapshot(id: String) throws -> (configuration: Configuration, preservedCurrentFileURL: URL?) {
        lock.lock()
        defer { lock.unlock() }
        guard canonicalSnapshotID(id) else {
            throw ConfigurationStoreError.invalidSnapshotIdentifier
        }
        return try withHistoryDirectory(create: false) { descriptor in
            guard let descriptor else { throw PrivateFile.posixError(ENOENT, at: historyURL) }
            // Listing also refuses over-capacity directories and unsafe canonical entries.
            guard try snapshotMetadata(in: descriptor).contains(where: { $0.id == id }) else {
                throw PrivateFile.posixError(ENOENT, at: historyURL.appendingPathComponent(id + ".json"))
            }
            let data = try readSnapshot(name: id + ".json", directoryFD: descriptor)
            return try restoreConfiguration(from: data)
        }
    }

    /// Deletes one snapshot. The live configuration, the backup and every other snapshot are untouched.
    public func deleteSnapshot(id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard canonicalSnapshotID(id) else { throw ConfigurationStoreError.invalidSnapshotIdentifier }
        let name = id + ".json"
        let source = historyURL.appendingPathComponent(name)
        try withHistoryDirectory(create: false) { descriptor in
            guard let descriptor else { throw PrivateFile.posixError(ENOENT, at: source) }
            // Refuse links, directories and files of other users before removing the entry.
            let file = try openSnapshot(name: name, directoryFD: descriptor)
            defer { Darwin.close(file.descriptor) }
            guard name.withCString({ Darwin.unlinkat(descriptor, $0, 0) }) == 0 else {
                throw PrivateFile.posixError(errno, at: source)
            }
        }
    }

    public func exportConfiguration(_ configuration: Configuration, to destination: URL) throws {
        lock.lock()
        defer { lock.unlock() }
        try checkFileURL(destination)
        let data = try encode(configuration)
        // Resolve parent-directory aliases too: export must not bypass save/recovery safeguards.
        let resolvedDestination = destination.resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedLive = url.resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedBackup = backupURL.resolvingSymlinksInPath().standardizedFileURL.path
        if resolvedDestination == resolvedLive {
            throw ConfigurationStoreError.exportOverLiveFile
        }
        if resolvedDestination == resolvedBackup {
            throw ConfigurationStoreError.exportOverBackup
        }
        let resolvedHistory = historyURL.resolvingSymlinksInPath().standardizedFileURL.path
        if resolvedDestination == resolvedHistory || resolvedDestination.hasPrefix(resolvedHistory + "/") {
            throw ConfigurationStoreError.exportIntoSnapshotHistory
        }
        try write(data, to: destination)
    }

    private func canonicalSnapshotID(_ id: String) -> Bool {
        UUID(uuidString: id)?.uuidString == id
    }

    /// Pin a real private directory and serialize all cooperating processes using a private lock file.
    private func withHistoryDirectory<T>(create: Bool, _ body: (Int32?) throws -> T) throws -> T {
        try checkFileURL(url)
        let parent = historyURL.deletingLastPathComponent()
        if create { try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true) }
        let parentFD = parent.withUnsafeFileSystemRepresentation { pointer in
            pointer.map { Darwin.open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC) } ?? -1
        }
        guard parentFD >= 0 else {
            if !create && errno == ENOENT { return try body(nil) }
            throw PrivateFile.posixError(errno, at: parent)
        }
        defer { Darwin.close(parentFD) }
        let name = historyURL.lastPathComponent
        if create {
            let result = name.withCString { Darwin.mkdirat(parentFD, $0, mode_t(0o700)) }
            if result != 0 && errno != EEXIST { throw PrivateFile.posixError(errno, at: historyURL) }
        }
        let descriptor = name.withCString {
            Darwin.openat(parentFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else {
            if !create && errno == ENOENT { return try body(nil) }
            throw PrivateFile.posixError(errno, at: historyURL)
        }
        defer { Darwin.close(descriptor) }
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0 else { throw PrivateFile.posixError(errno, at: historyURL) }
        guard info.st_uid == getuid(), info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              info.st_mode & 0o077 == 0 else {
            throw ConfigurationStoreError.unsafeSnapshotDirectory
        }
        guard Darwin.fchmod(descriptor, mode_t(0o700)) == 0 else { throw PrivateFile.posixError(errno, at: historyURL) }
        let lockFD = Darwin.openat(descriptor, ".lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, mode_t(0o600))
        guard lockFD >= 0 else { throw PrivateFile.posixError(errno, at: historyURL) }
        defer { Darwin.close(lockFD) }
        var lockInfo = stat()
        guard Darwin.fstat(lockFD, &lockInfo) == 0 else { throw PrivateFile.posixError(errno, at: historyURL) }
        guard lockInfo.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), lockInfo.st_uid == getuid(), lockInfo.st_nlink == 1 else {
            throw ConfigurationStoreError.notRegularFile
        }
        guard Darwin.fchmod(lockFD, mode_t(0o600)) == 0 else { throw PrivateFile.posixError(errno, at: historyURL) }
        // These synchronous APIs are used by the main actor. Never wait for another process.
        while flock(lockFD, LOCK_EX | LOCK_NB) != 0 {
            if errno == EINTR { continue }
            if errno == EWOULDBLOCK || errno == EAGAIN {
                throw ConfigurationStoreError.snapshotHistoryBusy
            }
            throw PrivateFile.posixError(errno, at: historyURL)
        }
        defer { _ = flock(lockFD, LOCK_UN) }
        return try body(descriptor)
    }

    private func snapshotMetadata(in directoryFD: Int32) throws -> [ConfigurationSnapshot] {
        let duplicate = Darwin.dup(directoryFD)
        guard duplicate >= 0 else { throw PrivateFile.posixError(errno, at: historyURL) }
        guard let directory = Darwin.fdopendir(duplicate) else {
            let code = errno
            Darwin.close(duplicate)
            throw PrivateFile.posixError(code, at: historyURL)
        }
        defer { Darwin.closedir(directory) }
        Darwin.rewinddir(directory)
        var snapshots: [ConfigurationSnapshot] = []
        while true {
            errno = 0
            guard let entry = Darwin.readdir(directory) else {
                if errno != 0 { throw PrivateFile.posixError(errno, at: historyURL) }
                break
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            guard name.hasSuffix(".json"), canonicalSnapshotID(String(name.dropLast(5))) else { continue }
            guard snapshots.count < Self.maximumSnapshots else {
                throw ConfigurationStoreError.tooManySnapshotFiles
            }
            snapshots.append(try readSnapshotMetadata(name: name, directoryFD: directoryFD))
        }
        return snapshots.sorted {
            $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt > $1.createdAt
        }
    }

    private func openSnapshot(name: String, directoryFD: Int32) throws -> (descriptor: Int32, info: stat) {
        let source = historyURL.appendingPathComponent(name)
        let descriptor = name.withCString { Darwin.openat(directoryFD, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) }
        guard descriptor >= 0 else { throw PrivateFile.posixError(errno, at: source) }
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0 else {
            let code = errno
            Darwin.close(descriptor)
            throw PrivateFile.posixError(code, at: source)
        }
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_uid == getuid(),
              info.st_nlink == 1, info.st_mode & 0o077 == 0 else {
            Darwin.close(descriptor)
            throw ConfigurationStoreError.notRegularFile
        }
        guard info.st_size >= 0, info.st_size <= Self.maximumFileBytes else {
            Darwin.close(descriptor)
            throw ConfigurationStoreError.fileTooLarge(maximumBytes: Self.maximumFileBytes)
        }
        return (descriptor, info)
    }

    private func readSnapshotMetadata(name: String, directoryFD: Int32) throws -> ConfigurationSnapshot {
        let file = try openSnapshot(name: name, directoryFD: directoryFD)
        defer { Darwin.close(file.descriptor) }
        let timestamp = file.info.st_mtimespec
        return ConfigurationSnapshot(id: String(name.dropLast(5)),
                                     createdAt: Date(timeIntervalSince1970: Double(timestamp.tv_sec) + Double(timestamp.tv_nsec) / 1_000_000_000),
                                     byteCount: Int(file.info.st_size))
    }

    private func readSnapshot(name: String, directoryFD: Int32) throws -> Data {
        let file = try openSnapshot(name: name, directoryFD: directoryFD)
        let handle = FileHandle(fileDescriptor: file.descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        return try readBounded(handle)
    }

    private func encode(_ configuration: Configuration) throws -> Data {
        try validate(configuration)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // Declare the oldest schema that can represent the content so older apps keep reading it.
        let data = try encoder.encode(configuration.withMinimumSchemaVersion())
        guard data.count <= Self.maximumFileBytes else {
            throw ConfigurationStoreError.fileTooLarge(maximumBytes: Self.maximumFileBytes)
        }
        return data
    }

    private struct SchemaHeader: Decodable { var schemaVersion: Int }

    private func decode(_ data: Data) throws -> Configuration {
        try decodeWithDeclaredVersion(data).configuration
    }

    /// Any supported schema is read and normalized to this app's format. A file that declares an
    /// older schema than its content needs (for example schema 1 with a schema 2 window layout) is rejected.
    private func decodeWithDeclaredVersion(_ data: Data) throws -> (configuration: Configuration, declaredSchemaVersion: Int) {
        let decoder = JSONDecoder()
        let header = try decoder.decode(SchemaHeader.self, from: data)
        guard Configuration.supportedSchemaVersions.contains(header.schemaVersion) else {
            throw ConfigurationStoreError.unsupportedSchema(header.schemaVersion)
        }
        var configuration = try decoder.decode(Configuration.self, from: data)
        guard header.schemaVersion >= configuration.minimumSchemaVersion else {
            throw ConfigurationStoreError.invalidConfiguration([.layoutNeedsNewerSchema])
        }
        configuration.schemaVersion = Configuration.currentSchemaVersion
        try validate(configuration)
        return (configuration: configuration, declaredSchemaVersion: header.schemaVersion)
    }

    /// The content check `save` applies before writing, without touching any file. Nil means `save` will
    /// not reject the configuration for its content. (Size limits and file errors are separate.)
    public static func contentError(in configuration: Configuration) -> ConfigurationStoreError? {
        guard Configuration.supportedSchemaVersions.contains(configuration.schemaVersion) else {
            return .unsupportedSchema(configuration.schemaVersion)
        }
        guard configuration.rules.count <= RuleLimits.rules else { return .invalidConfiguration([.tooManyRules]) }
        var issues: [ConfigurationIssue] = []
        if Set(configuration.rules.map(\.id)).count != configuration.rules.count {
            issues.append(.duplicateRuleIdentifiers)
        }
        for (index, rule) in configuration.rules.enumerated() {
            issues += RuleValidator.storageIssues(in: rule).map {
                .rule(number: index + 1, id: rule.id, name: rule.name, issue: $0)
            }
        }
        return issues.isEmpty ? nil : .invalidConfiguration(issues)
    }

    private func validate(_ configuration: Configuration) throws {
        if let error = Self.contentError(in: configuration) { throw error }
    }

    private func readBounded(_ source: URL) throws -> Data {
        try checkFileURL(source)
        let resourceValues = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard resourceValues.isRegularFile == true else { throw ConfigurationStoreError.notRegularFile }
        if let size = resourceValues.fileSize, size > Self.maximumFileBytes {
            throw ConfigurationStoreError.fileTooLarge(maximumBytes: Self.maximumFileBytes)
        }
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        return try readBounded(handle)
    }

    private func readBounded(_ handle: FileHandle) throws -> Data {
        var data = Data()
        while data.count <= Self.maximumFileBytes {
            let remaining = Self.maximumFileBytes + 1 - data.count
            guard let chunk = try handle.read(upToCount: min(65_536, remaining)), !chunk.isEmpty else { break }
            data.append(chunk)
        }
        guard data.count <= Self.maximumFileBytes else {
            throw ConfigurationStoreError.fileTooLarge(maximumBytes: Self.maximumFileBytes)
        }
        return data
    }

    private func checkFileURL(_ candidate: URL) throws {
        guard candidate.isFileURL else { throw ConfigurationStoreError.invalidFileURL }
    }

    /// Backup and live-file commits are separate: a failed backup commit prevents the live write.
    private func write(_ data: Data, to destination: URL, publication: PrivateFile.Publication = .replacing) throws {
        try checkFileURL(destination)
        try PrivateFile.write(data, to: destination, publication: publication)
    }
}
