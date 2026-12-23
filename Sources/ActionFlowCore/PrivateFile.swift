import Foundation
import Darwin

/// Owner-only files published atomically. The only code in the project that writes user files.
public enum PrivateFile {
    public enum Publication: Sendable {
        /// Atomically replaces an existing entry with the destination name.
        case replacing
        /// Fails with `EEXIST` when any entry, including a dangling symbolic link, has the destination name.
        case creating
    }

    /// Stages complete, synced bytes beside `destination`, then publishes them in one step. Throws a POSIX
    /// `NSError`; on failure the destination is untouched. The parent directory must already exist.
    public static func write(_ data: Data, to destination: URL, publication: Publication = .replacing,
                             followsDirectoryLink: Bool = true) throws {
        let directory = destination.deletingLastPathComponent()
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | (followsDirectoryLink ? 0 : O_NOFOLLOW)
        let directoryFD = directory.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.open($0, flags) } ?? -1
        }
        guard directoryFD >= 0 else { throw posixError(errno, at: directory) }
        defer { Darwin.close(directoryFD) }
        try write(data, filename: destination.lastPathComponent, directoryFD: directoryFD,
                  destination: destination, publication: publication)
    }

    /// Like `write(_:to:)`, inside a directory the caller already opened and checked.
    static func write(_ data: Data, filename: String, directoryFD: Int32, destination: URL,
                      publication: Publication) throws {
        let temporaryName = ".actionflow-write-\(UUID().uuidString)"
        var descriptor = temporaryName.withCString {
            Darwin.openat(directoryFD, $0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        }
        guard descriptor >= 0 else { throw posixError(errno, at: destination) }
        var identity = stat()
        let identified = Darwin.fstat(descriptor, &identity) == 0
        defer {
            if descriptor >= 0 { Darwin.close(descriptor) }
            // Never delete a substituted entry. The pinned directory and inode identify our file.
            if identified {
                var current = stat()
                let matches = temporaryName.withCString {
                    Darwin.fstatat(directoryFD, $0, &current, AT_SYMLINK_NOFOLLOW) == 0 &&
                        current.st_dev == identity.st_dev && current.st_ino == identity.st_ino
                }
                if matches {
                    _ = temporaryName.withCString { Darwin.unlinkat(directoryFD, $0, 0) }
                }
            }
        }
        guard identified else { throw posixError(errno, at: destination) }
        // Creation is at most 0600 even under umask 000; fix restrictive umasks before any data.
        guard Darwin.fchmod(descriptor, mode_t(0o600)) == 0 else { throw posixError(errno, at: destination) }
        try data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(descriptor, base.advanced(by: offset), bytes.count - offset)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw posixError(errno, at: destination)
                }
                guard count > 0 else { throw posixError(EIO, at: destination) }
                offset += count
            }
        }
        while Darwin.fsync(descriptor) != 0 {
            if errno == EINTR { continue }
            throw posixError(errno, at: destination)
        }
        let closeResult = Darwin.close(descriptor)
        let closeError = errno
        descriptor = -1 // close must not be retried; the descriptor may already have been reused.
        guard closeResult == 0 else { throw posixError(closeError, at: destination) }

        let published = temporaryName.withCString { temporaryPath in
            filename.withCString { finalPath in
                switch publication {
                case .replacing: return Darwin.renameat(directoryFD, temporaryPath, directoryFD, finalPath)
                // Publishing by hard link is atomic and fails if the name exists.
                case .creating: return Darwin.linkat(directoryFD, temporaryPath, directoryFD, finalPath, 0)
                }
            }
        }
        guard published == 0 else { throw posixError(errno, at: destination) }
        // No fallible operation follows publication. The defer only removes our staging link.
    }

    static func posixError(_ code: Int32, at url: URL) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: url.path])
    }
}
