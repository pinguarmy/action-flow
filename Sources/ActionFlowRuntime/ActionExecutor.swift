import AppKit
import ApplicationServices
import ActionFlowCore
import UserNotifications

/// Runs one action chain at a time.
@MainActor
final class ActionExecutor {
    private var chain: ChainGuard?
    private let windowController = WindowController()
    private let menuCommandController: MenuCommandController
    private let isSessionAvailable: @Sendable () -> Bool
    private let foregroundProcessIdentifier: @Sendable () -> pid_t?

    init(isSessionAvailable: @escaping @Sendable () -> Bool,
         foregroundProcessIdentifier: @escaping @Sendable () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
         menuCommandController: MenuCommandController = MenuCommandController()) {
        self.isSessionAvailable = isSessionAvailable
        self.foregroundProcessIdentifier = foregroundProcessIdentifier
        self.menuCommandController = menuCommandController
    }

    /// Stops the current chain at its next cancellation point. Posted events and actions already accepted
    /// by another application cannot be undone.
    func cancel() { chain?.cancel() }

    /// Checks the whole chain before its first step, so nothing runs when any step cannot.
    func execute(_ actions: [AutomationAction], allowsScripts: Bool, onProgress: (ExecutionProgress) -> Void = { _ in }) async throws {
        guard chain == nil else { throw RuntimeError("Another action chain is still running.") }
        let issues = ActionPreflight.issues(in: actions)
        guard issues.isEmpty else { throw RuntimeError(.joined(issues.map(\.message), separator: " ")) }
        guard allowsScripts || !actions.contains(where: { $0.kind == .shellScript }) else {
            throw RuntimeError("Shell scripts are disabled. No steps were run. Enable scripts explicitly in Settings before running this chain.")
        }
        let chain = ChainGuard(deadline: ChainGuard.now + RuleLimits.chainSeconds, isSessionAvailable: isSessionAvailable,
                               foregroundProcessIdentifier: foregroundProcessIdentifier)
        self.chain = chain
        defer { self.chain = nil }
        var focus = FocusContext(initialProcessIdentifier: chain.foreground)
        for (index, action) in actions.enumerated() {
            func report(_ phase: ExecutionPhase, completed: Int) {
                onProgress(ExecutionProgress(actionIndex: index + 1, actionCount: actions.count, kind: action.kind,
                                             phase: phase, completedActions: completed))
            }
            report(.running, completed: index)
            do {
                // The observer may have cancelled the chain. Check before this step's effects.
                try chain.check()
                try await run(action.content, focus: &focus, chain: chain)
                try chain.check()
            } catch {
                report(error is CancellationError || chain.isCancelled ? .cancelled : .failed, completed: index)
                throw error
            }
            report(.completed, completed: index + 1)
        }
    }

    private func run(_ content: ActionContent, focus: inout FocusContext, chain: ChainGuard) async throws {
        switch content {
        case .window(let operation):
            let target = focus
            let pid = try chain.check(target)
            try requireAccessibility()
            try await windowController.perform(operation, processIdentifier: pid, screens: Self.visibleScreenFrames()) {
                try chain.check(target)
            }
        case .menuCommand(let pathJSON):
            let target = focus
            let path = try MenuCommandPath(parsing: pathJSON)
            let pid = try chain.check(target)
            try requireAccessibility()
            try await menuCommandController.perform(path: path, expectedProcessIdentifier: pid) { try chain.check(target) }
        case .keyboardShortcut(let keyCode, let modifiers):
            try chain.check(focus)
            try requireInputPosting()
            try await SyntheticInput.press(keyCode: keyCode, modifiers: modifiers, focus: focus, chain: chain)
        case .insertText(let text):
            try chain.check(focus)
            try requireInputPosting()
            try await SyntheticInput.insert(text, focus: focus, chain: chain)
        case .openURL(let text):
            guard let url = URL(string: text), NSWorkspace.shared.open(url) else {
                throw RuntimeError("macOS could not open the URL.")
            }
        case .launchApp(let bundleIdentifier):
            let pid = try await launch(bundleIdentifier, chain: chain)
            try focus.acceptSuccessfulLaunch(processIdentifier: pid, currentProcessIdentifier: chain.foreground)
        case .delay(let seconds): try await chain.pause(seconds)
        case .notification(let text): try await notify(text, chain: chain)
        case .shellScript(let script): try await runScript(script, chain: chain)
        }
    }

    // MARK: Steps

    private func launch(_ bundleIdentifier: String, chain: ChainGuard) async throws -> pid_t {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            throw RuntimeError("The application bundle identifier is not installed.")
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        let limit = ChainGuard.now + 10
        let timeout = RuntimeError("The application did not launch and become frontmost within 10 seconds. Following actions were not run.")
        // Launch Services offers no cancellation: stopping prevents all following actions but cannot undo
        // a launch it already accepted.
        let pid: pid_t = try await chain.result(until: limit, orThrow: timeout) { finish in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { application, error in
                if let error { finish(.failure(error)); return }
                guard let application, application.bundleIdentifier == bundleIdentifier else {
                    finish(.failure(RuntimeError("macOS did not return the launched application.")))
                    return
                }
                finish(.success(application.processIdentifier))
            }
        }
        return try await chain.poll(until: limit, orThrow: timeout) { chain.foreground == pid ? pid : nil }
    }

    private func notify(_ text: String, chain: ChainGuard) async throws {
        let center = UNUserNotificationCenter.current()
        let limit = ChainGuard.now + 5
        let timeout = RuntimeError("The notification service did not respond within 5 seconds.")
        let isAuthorized: Bool = try await chain.result(until: limit, orThrow: timeout) { finish in
            center.getNotificationSettings { settings in
                finish(.success([.authorized, .provisional].contains(settings.authorizationStatus)))
            }
        }
        // An action never asks for permission itself.
        guard isAuthorized else {
            throw RuntimeError("Notifications are not authorized. This action does not request permission automatically.")
        }
        let content = UNMutableNotificationContent()
        content.title = "ActionFlow"
        content.body = text
        let identifier = "ActionFlow.action.\(UUID().uuidString)"
        do {
            let _: Bool = try await chain.result(until: limit, orThrow: timeout) { finish in
                center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) { error in
                    if let error { finish(.failure(error)) } else { finish(.success(true)) }
                }
            }
        } catch {
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            throw error
        }
    }

    private func runScript(_ script: String, chain: ChainGuard) async throws {
        let process = try ScriptProcess(script: script)
        defer { process.terminateGroup() }
        let timeout = RuntimeError("The shell script reached its 10-second time limit. Its process group was terminated.")
        let status = try await chain.poll(until: ChainGuard.now + 10, orThrow: timeout) { try process.poll() }
        guard status == 0 else {
            throw RuntimeError(LocalizableMessage("The shell script exited unsuccessfully, wait status %lld. Output is discarded.", .number(Int(status))))
        }
    }

    // MARK: Requirements

    private func requireAccessibility() throws {
        guard AXIsProcessTrusted() else {
            throw RuntimeError("Accessibility permission is required for window and keyboard actions. Grant it in System Settings yourself.")
        }
    }

    private func requireInputPosting() throws {
        try requireAccessibility()
        guard CGPreflightPostEventAccess() else { throw RuntimeError("macOS has not authorized this app to post input events.") }
    }

    /// Accessibility measures from the top left of the primary display, NSScreen from its bottom left.
    private static func visibleScreenFrames() -> [CGRect] {
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        return NSScreen.screens.map(\.visibleFrame).map {
            CGRect(x: $0.minX, y: primaryTop - $0.maxY, width: $0.width, height: $0.height)
        }
    }
}
