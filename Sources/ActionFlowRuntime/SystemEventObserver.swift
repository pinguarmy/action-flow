import AppKit
import ActionFlowCore

/// Forwards system notifications and a tick every second. Set the handlers, then call `start`.
@MainActor
final class SystemEventObserver {
    var onApplicationActivated: ((NSRunningApplication) -> Void)?
    /// Another app launched or quit, by bundle identifier. Not called for ActionFlow and the login window.
    var onApplicationLifecycle: ((TriggerKind, String) -> Void)?
    var onSessionTransition: ((SessionTransition) -> Void)?
    var onTick: (() -> Void)?
    /// ActionFlow itself became active, for example after a visit to System Settings.
    var onDidBecomeActive: (() -> Void)?
    var onWillTerminate: (() -> Void)?

    private var timer: Timer?
    private var tokens: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

    func start() {
        let workspace = NSWorkspace.shared.notificationCenter
        observe(NSWorkspace.didActivateApplicationNotification, in: workspace) { observer, app in
            if let app { observer.onApplicationActivated?(app) }
        }
        for (name, kind) in [(NSWorkspace.didLaunchApplicationNotification, TriggerKind.appLaunched),
                             (NSWorkspace.didTerminateApplicationNotification, .appTerminated)] {
            observe(name, in: workspace) { observer, app in
                guard let identifier = app?.bundleIdentifier, !identifier.isEmpty,
                      identifier != AppIdentity.bundleIdentifier, identifier != AppIdentity.loginWindow else { return }
                observer.onApplicationLifecycle?(kind, identifier)
            }
        }
        for (name, transition) in [(NSWorkspace.willSleepNotification, SessionTransition.willSleep),
                                   (NSWorkspace.didWakeNotification, .didWake),
                                   (NSWorkspace.sessionDidResignActiveNotification, .sessionResigned),
                                   (NSWorkspace.sessionDidBecomeActiveNotification, .sessionBecameActive)] {
            observe(name, in: workspace) { observer, _ in observer.onSessionTransition?(transition) }
        }
        observe(NSApplication.didBecomeActiveNotification, in: .default) { observer, _ in observer.onDidBecomeActive?() }
        observe(NSApplication.willTerminateNotification, in: .default) { observer, _ in observer.onWillTerminate?() }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.onTick?() }
        }
        timer.tolerance = 0.2
        // Also while a menu is open or a window is being resized.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Safe to repeat.
    func stop() {
        timer?.invalidate()
        timer = nil
        for (center, token) in tokens { center.removeObserver(token) }
        tokens.removeAll()
    }

    /// Handlers run synchronously on the main thread. A task would never run while the app terminates.
    private func observe(_ name: Notification.Name, in center: NotificationCenter,
                         _ handler: @escaping @MainActor @Sendable (SystemEventObserver, NSRunningApplication?) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                if let self { handler(self, app) }
            }
        }
        tokens.append((center, token))
    }
}
