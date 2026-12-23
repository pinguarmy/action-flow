import AppKit
import CoreGraphics
import ActionFlowCore

/// Whether the user's desktop session can be acted on. Usable from any thread. Reads no screen contents;
/// missing console or login identity counts as unavailable.
package final class DesktopSession: @unchecked Sendable {
    /// WindowServer is asked at most this often. The answer is needed for every key press and before
    /// every step of an action.
    private static let probeLifetime: TimeInterval = 0.25

    private let lock = NSLock()
    private var transitions = SessionTransitionState()
    private var lastProbe: (time: TimeInterval, isAvailable: Bool)?

    private let probe: @Sendable () -> Bool

    package convenience init() { self.init(probe: Self.sessionIsActive) }
    /// `probe` answers for the desktop session apart from observed sleep and session changes.
    init(probe: @escaping @Sendable () -> Bool) { self.probe = probe }

    func note(_ transition: SessionTransition) {
        lock.withLock {
            transitions.apply(transition)
            lastProbe = nil
        }
    }

    /// Awake, on the console, logged in and not known to be locked.
    package var isAvailable: Bool {
        lock.withLock {
            guard !transitions.isSuspended else { return false }
            let now = ProcessInfo.processInfo.systemUptime
            if let lastProbe, (0..<Self.probeLifetime).contains(now - lastProbe.time) { return lastProbe.isAvailable }
            let isAvailable = probe()
            lastProbe = (now, isAvailable)
            return isAvailable
        }
    }

    private static func sessionIsActive() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              (session[kCGSessionOnConsoleKey as String] as? NSNumber)?.boolValue == true,
              (session[kCGSessionLoginDoneKey as String] as? NSNumber)?.boolValue == true,
              // Advisory: only ever used to stop, never as proof that the session is unlocked.
              (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue != true else { return false }
        return NSWorkspace.shared.frontmostApplication?.bundleIdentifier != AppIdentity.loginWindow
    }
}
