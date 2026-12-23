import Foundation
import Observation

public enum ConfigurationSessionError: LocalizableError, Equatable, Sendable {
    /// Another instance owns the configuration, or this one gave it up while quitting.
    case readOnly
    /// The existing file could not be read and must not be overwritten.
    case unreadable

    public var message: LocalizableMessage {
        switch self {
        case .readOnly:
            return "Saving is disabled in this instance. Close the other instance using this configuration and restart ActionFlow."
        case .unreadable:
            return "Saving is disabled because the existing configuration could not be read. Export new work to a different file, then recover the original configuration before restarting."
        }
    }
}

/// The open configuration file, and the only way the app changes it.
///
/// `rules` is the draft being edited. `applied` is what the runtime uses and what the file contains, so a
/// half-finished edit never runs. Edits are stored shortly after the last one; a rule that is not valid
/// yet keeps its last stored version while every other rule is stored.
@MainActor
@Observable
public final class ConfigurationSession {
    public enum Access: Equatable, Sendable {
        case writable
        case unavailable(ConfigurationSessionError)
    }

    /// The draft. Changing it schedules a `commit`.
    public var rules: [AutomationRule] {
        didSet { if rules != applied.rules { scheduleCommit() } else { issues = [] } }
    }
    public private(set) var applied: Configuration {
        didSet { if applied != oldValue { onAppliedChange?(applied) } }
    }
    public private(set) var access: Access
    /// Problems found by the last commit that keep parts of the draft from being stored.
    public private(set) var issues: [ConfigurationIssue] = []
    public private(set) var snapshots: [ConfigurationSnapshot] = []
    /// Why the file could not be opened for writing, for display.
    @ObservationIgnored public let openingError: (any Error)?

    /// Called after `applied` changed.
    @ObservationIgnored public var onAppliedChange: ((Configuration) -> Void)?
    /// Called when a scheduled commit failed. Direct calls throw instead.
    @ObservationIgnored public var onCommitFailure: ((any Error) -> Void)?

    @ObservationIgnored private let store: ConfigurationStore
    @ObservationIgnored private var lease: ConfigurationLease?
    /// The content of the file, if known. Differs from `applied` only after automation was turned off without being able to store that.
    @ObservationIgnored private var stored: Configuration?
    @ObservationIgnored private var backupRotation = BackupRotationPolicy()
    @ObservationIgnored private var pendingCommit: Task<Void, Never>?
    @ObservationIgnored private let commitDelay: Duration

    /// `initialRules` are the rules to start with when there is no file yet.
    public init(url: URL, initialRules: [AutomationRule] = AutomationRule.exampleRules, commitDelay: Duration = .milliseconds(800)) {
        self.commitDelay = commitDelay
        store = ConfigurationStore(url: url)
        var configuration = Configuration()
        var error: (any Error)?
        var access = Access.writable
        do { lease = try ConfigurationLease(configurationURL: url) } catch let leaseError {
            error = leaseError
            access = .unavailable(.readOnly)
        }
        do {
            configuration = try store.load()
            if FileManager.default.fileExists(atPath: url.path) { stored = configuration } else { configuration.rules = initialRules }
        } catch let loadError {
            error = loadError
            if access == .writable { access = .unavailable(.unreadable) }
        }
        if access == .unavailable(.readOnly) {
            configuration.automationEnabled = false
            configuration.allowScripts = false
            for index in configuration.rules.indices { configuration.rules[index].enabled = false }
        }
        self.access = access
        openingError = error
        applied = configuration
        rules = configuration.rules
    }

    public var url: URL { store.url }
    public var isReadOnly: Bool { access == .unavailable(.readOnly) }
    public var hasUnsavedChanges: Bool { rules != applied.rules }
    public var canRestoreBackup: Bool { FileManager.default.fileExists(atPath: store.backupURL.path) }

    // MARK: Storing

    /// Stores the draft now and makes it the applied configuration. Rules with `issues` keep their last
    /// stored version. A failed write turns automation off, because the file no longer matches what runs.
    public func commit() throws {
        pendingCommit?.cancel()
        pendingCommit = nil
        try requireWritable()
        let candidate = draftConfiguration()
        issues = rules.enumerated().flatMap { index, rule in
            RuleValidator.storageIssues(in: rule).map {
                ConfigurationIssue.rule(number: index + 1, id: rule.id, name: rule.name, issue: $0)
            }
        }
        if let error = ConfigurationStore.contentError(in: candidate) {
            if case .invalidConfiguration(let blocking) = error { issues += blocking }
            return
        }
        try publish(candidate)
    }

    /// Changes one switch. Independent of the draft, so an unfinished rule never delays pausing.
    /// Turning a switch off takes effect even when it cannot be stored.
    public func set(_ setting: WritableKeyPath<Configuration, Bool>, to value: Bool) throws {
        var candidate = applied
        candidate[keyPath: setting] = value
        do {
            try requireWritable()
            try publish(candidate)
        } catch {
            if !value { applied[keyPath: setting] = false }
            throw error
        }
    }

    /// Adds complete rules at the end, after rotating the backup.
    public func append(_ added: [AutomationRule]) throws {
        try requireWritable()
        var candidate = draftConfiguration()
        candidate.rules += added
        try publish(candidate, rotatingBackup: true)
        rules += added
    }

    /// Reads rules from another file, disabled and with unique identities. Adds nothing yet.
    public func readRules(from source: URL) throws -> [AutomationRule] {
        var identifiers = Set(rules.map(\.id))
        return try store.importConfiguration(from: source).rules.map { imported in
            var rule = imported
            rule.enabled = false
            if !identifiers.insert(rule.id).inserted { rule.id = UUID() }
            identifiers.insert(rule.id)
            return rule
        }
    }

    /// Exports the draft. Rules that are not valid yet are exported in their last stored version.
    public func export(to destination: URL) throws {
        try store.exportConfiguration(draftConfiguration(), to: destination)
    }

    // MARK: Recovery

    public func createSnapshot() throws {
        try commit()
        _ = try store.createSnapshot(configuration: applied)
        try refreshSnapshots()
    }

    public func deleteSnapshot(id: String) throws {
        guard lease != nil else { throw ConfigurationSessionError.readOnly }
        try store.deleteSnapshot(id: id)
        try refreshSnapshots()
    }

    public func refreshSnapshots() throws { snapshots = try store.listSnapshots() }

    /// Replaces everything with the snapshot, with every rule and execution switch off. Returns where the
    /// replaced file was kept. Automation is off afterwards even when this fails.
    public func restoreSnapshot(id: String) throws -> URL? {
        let preserved = try restore { try $0.restoreSnapshot(id: id) }
        try refreshSnapshots()
        return preserved
    }

    /// Like `restoreSnapshot`, from the automatic backup. Also recovers from an unreadable file.
    public func restoreBackup() throws -> URL? { try restore { try $0.restoreBackup() } }

    /// Stores pending edits and gives up the configuration. Safe to repeat.
    public func close() {
        guard lease != nil else { return }
        if hasUnsavedChanges { try? commit() }
        pendingCommit?.cancel()
        pendingCommit = nil
        lease?.release()
        lease = nil
        access = .unavailable(.readOnly)
    }

    // MARK: Internals

    private func requireWritable() throws {
        if case .unavailable(let error) = access { throw error }
    }

    /// The applied switches with the draft rules, except that rules not ready to be stored keep their
    /// applied version.
    private func draftConfiguration() -> Configuration {
        let appliedRules = Dictionary(applied.rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var configuration = applied
        configuration.rules = rules.compactMap {
            RuleValidator.storageIssues(in: $0).isEmpty ? $0 : appliedRules[$0.id]
        }
        return configuration
    }

    private func publish(_ configuration: Configuration, rotatingBackup forced: Bool = false) throws {
        if configuration != stored {
            let now = ProcessInfo.processInfo.systemUptime
            let rotates = backupRotation.shouldRotate(now: now, forced: forced)
            do { try store.save(configuration, rotatingBackup: rotates) } catch {
                applied.automationEnabled = false
                throw error
            }
            if rotates { backupRotation.recordRotation(at: now) }
            stored = configuration
        }
        applied = configuration
    }

    private func restore(_ body: (ConfigurationStore) throws -> (configuration: Configuration, preservedCurrentFileURL: URL?)) throws -> URL? {
        guard lease != nil else { throw ConfigurationSessionError.readOnly }
        // A failed restore must not leave the previous automation running.
        applied.automationEnabled = false
        applied.allowScripts = false
        let restored = try body(store)
        pendingCommit?.cancel()
        pendingCommit = nil
        stored = restored.configuration
        applied = restored.configuration
        rules = restored.configuration.rules
        issues = []
        access = .writable
        return restored.preservedCurrentFileURL
    }

    private func scheduleCommit() {
        pendingCommit?.cancel()
        guard access == .writable else { return }
        pendingCommit = Task { [weak self, commitDelay] in
            try? await Task.sleep(for: commitDelay)
            guard !Task.isCancelled, let self else { return }
            do { try self.commit() } catch { self.onCommitFailure?(error) }
        }
    }
}
