import AppKit
import Observation
import ActionFlowCore

/// Turns input and system events into rule runs, following the configuration it was last given.
@MainActor
@Observable
package final class AutomationEngine: RuleRunnerHost {
    package static let activityCapacity = 200

    package private(set) var configuration = Configuration(rules: [])
    package private(set) var activity: [ActivityEntry] = []
    package var permissions = PermissionState() {
        didSet { if permissions != oldValue { updateMonitoring() } }
    }
    package private(set) var isRecordingShortcut = false
    /// The app a manual run would act on when ActionFlow itself is in front.
    private var lastExternalApplication: NSRunningApplication?

    package var isExecuting: Bool { runner.isExecuting }
    package var progress: ExecutionProgress? { runner.progress }

    @ObservationIgnored package var onStatus: ((LocalizableMessage) -> Void)?
    /// Sleep or a session change happened and the configuration does not allow resuming by itself:
    /// the owner must turn automation off.
    @ObservationIgnored package var onInterruption: (() -> Void)?
    /// Called on the main thread while the app quits.
    @ObservationIgnored package var onTermination: (() -> Void)?

    @ObservationIgnored private let desktop: DesktopSession
    @ObservationIgnored private let runner: RuleRunner
    @ObservationIgnored private let monitor = InputMonitor()
    @ObservationIgnored private let events = SystemEventObserver()
    @ObservationIgnored private let recorder = ShortcutRecorder()
    @ObservationIgnored private var scheduler = RuleScheduler()
    @ObservationIgnored private var interceptionIndex = ShortcutInterceptionIndex.empty
    @ObservationIgnored private let frontmostApplication: @MainActor () -> ExecutionContext
    @ObservationIgnored private var isShutDown = false

    /// The input kinds the enabled rules need.
    @ObservationIgnored private(set) var interest: TriggerInterest = []
    /// What the keyboard interceptor currently decides with.
    @ObservationIgnored private(set) var interception = InterceptionSnapshot.blocked

    package convenience init() {
        self.init(desktop: DesktopSession(), frontmostApplication: {
            let app = NSWorkspace.shared.frontmostApplication
            return ExecutionContext(processIdentifier: app?.processIdentifier, bundleIdentifier: app?.bundleIdentifier ?? "")
        })
    }

    init(desktop: DesktopSession, frontmostApplication: @escaping @MainActor () -> ExecutionContext) {
        self.desktop = desktop
        self.frontmostApplication = frontmostApplication
        runner = RuleRunner(executor: ActionExecutor(isSessionAvailable: { desktop.isAvailable }))
        runner.host = self
        if let app = NSWorkspace.shared.frontmostApplication, AppIdentity.isExternalTarget(app) { lastExternalApplication = app }
        monitor.onEvent = { [weak self] in self?.handle($0) }
        monitor.onStatus = { [weak self] in self?.onStatus?($0) }
        events.onApplicationActivated = { [weak self] in self?.applicationActivated($0) }
        events.onApplicationLifecycle = { [weak self] kind, identifier in
            self?.handle(InputEvent(kind: kind, appBundleIdentifier: identifier))
        }
        events.onSessionTransition = { [weak self] in self?.handle($0) }
        events.onTick = { [weak self] in self?.tick() }
        events.onDidBecomeActive = { [weak self] in self?.refreshPermissions() }
        events.onWillTerminate = { [weak self] in self?.onTermination?() }
        events.start()
    }

    // MARK: Commands

    package func apply(_ new: Configuration) {
        let old = configuration
        configuration = new
        // Withdrawn consent also stops what is already running.
        if (old.automationEnabled && !new.automationEnabled) || (old.allowScripts && !new.allowScripts) { runner.stop() }
        if old.automationEnabled != new.automationEnabled { scheduler.reset() }
        if old.rules != new.rules {
            scheduler.removeStaleRules(new.rules)
            interest = TriggerInterest(rules: new.rules)
            interceptionIndex = ShortcutInterceptionIndex(rules: new.rules)
        }
        updateMonitoring()
    }

    package func refreshPermissions() {
        Task { permissions = await .current() }
    }

    /// Stops everything that runs or waits to run. Automation stays on.
    package func stopExecution() { runner.stop() }

    package func clearActivity() { activity.removeAll() }

    package func record(_ entry: ActivityEntry) {
        activity.insert(entry, at: 0)
        if activity.count > Self.activityCapacity { activity.removeLast(activity.count - Self.activityCapacity) }
    }

    /// The name of the app a manual run would act on, if there is one.
    package var manualTargetName: String? {
        guard let app = lastExternalApplication, AppIdentity.isExternalTarget(app) else { return nil }
        return app.localizedName ?? app.bundleIdentifier
    }

    /// Runs the rule once in the previous app, whether or not it or automation is enabled. Anything that
    /// prevents this is recorded in the activity list.
    package func runManually(_ rule: AutomationRule) {
        func refuse(_ message: LocalizableMessage) {
            record(ActivityEntry(ruleName: rule.name, message: message, success: false))
        }
        guard desktop.isAvailable else { return refuse("Not run: the desktop session is locked or unavailable.") }
        guard !runner.isExecuting else { return refuse("Not run: another action chain is running or preparing.") }
        guard RuleValidator.isValid(rule) else { return refuse("Not run: fix rule validation errors first.") }
        let missing = missingCapabilities(for: rule, automatic: false)
        guard missing.isEmpty else {
            return refuse(LocalizableMessage("Not run: missing %@. Review Permissions and Settings.", .message(missing.titles)))
        }
        let current = NSWorkspace.shared.frontmostApplication
        guard let target = current?.bundleIdentifier == AppIdentity.bundleIdentifier ? lastExternalApplication : current,
              AppIdentity.isExternalTarget(target) else {
            return refuse("Not run: switch to the intended target application, then return to ActionFlow.")
        }
        guard rule.conditions.matches(bundleIdentifier: target.bundleIdentifier ?? "") else {
            return refuse("Not run: application conditions do not match the target.")
        }
        stopRecordingShortcut()
        // The confirmation for manual runs names the target. Triggered rules never activate an app.
        if current?.processIdentifier != target.processIdentifier {
            guard target.activate(options: []) else { return refuse("The target application could not be activated.") }
        }
        runner.runManually(rule, target: target)
    }

    /// Passes the next key press in ActionFlow to `onRecorded`. Ends by itself on Escape or after a while.
    package func startRecordingShortcut(onRecorded: @escaping (UInt16, ModifierKeys) -> Void) {
        guard !isRecordingShortcut else { return }
        runner.stop()
        isRecordingShortcut = true
        updateInterception()
        recorder.start { [weak self] recorded in
            self?.stopRecordingShortcut()
            if let recorded { onRecorded(recorded.keyCode, recorded.modifiers) }
        }
    }

    package func stopRecordingShortcut() {
        recorder.stop()
        isRecordingShortcut = false
        updateInterception()
    }

    /// Ends all observation for good.
    package func shutdown() {
        isShutDown = true
        events.stop()
        stopRecordingShortcut()
        runner.stop()
        updateMonitoring()
    }

    // MARK: Requirements

    package var availableCapabilities: Set<AutomationCapability> {
        var available: Set<AutomationCapability> = []
        if permissions.accessibility { available.insert(.accessibility) }
        if permissions.inputMonitoring { available.insert(.inputMonitoring) }
        if permissions.notifications { available.insert(.notifications) }
        if configuration.allowScripts { available.insert(.scripts) }
        return available
    }
    package func missingCapabilities(for rule: AutomationRule, automatic: Bool) -> [AutomationCapability] {
        RuleRequirements.missing(for: rule, automatic: automatic, available: availableCapabilities)
    }

    // MARK: RuleRunnerHost

    var currentContext: ExecutionContext { frontmostApplication() }
    /// The same function the keyboard interceptor decides with, so both always agree.
    func canRunAutomatically(in context: ExecutionContext) -> Bool {
        InterceptionSnapshot.isEligible(context: context, editorBundleIdentifier: AppIdentity.bundleIdentifier,
                                        automaticExecutionAllowed: automaticExecutionAllowed)
    }
    func manualPreparationChanged() { updateInterception() }

    // MARK: Events

    private var automaticExecutionAllowed: Bool {
        !isShutDown && configuration.automationEnabled && !isRecordingShortcut && !runner.isPreparingManualRun && desktop.isAvailable
    }

    /// Hands the interceptor everything it needs to decide about key presses on its own thread. An outdated
    /// snapshot can only delay keeping a key press from other apps, never invent one.
    private func updateInterception(context: ExecutionContext? = nil) {
        let context = context ?? currentContext
        interception = isShutDown ? .blocked : InterceptionSnapshot(
            index: interceptionIndex, automaticExecutionAllowed: automaticExecutionAllowed,
            editorBundleIdentifier: AppIdentity.bundleIdentifier,
            frontmostProcessIdentifier: context.processIdentifier, frontmostBundleIdentifier: context.bundleIdentifier)
        monitor.updateInterception(interception)
    }

    /// Starts, adapts or stops input observation. Does nothing when it already matches.
    private func updateMonitoring() {
        // Current before an active keyboard tap can start deciding with it.
        updateInterception()
        if !isShutDown, configuration.automationEnabled, permissions.inputMonitoring, interest.needsInputMonitoring, desktop.isAvailable {
            monitor.start(interest: interest)
        } else {
            monitor.stop()
        }
    }

    private func applicationActivated(_ app: NSRunningApplication) {
        scheduler.invalidatePendingShortcuts()
        if AppIdentity.isExternalTarget(app) { lastExternalApplication = app }
        let identifier = app.bundleIdentifier ?? ""
        updateInterception(context: ExecutionContext(processIdentifier: app.processIdentifier, bundleIdentifier: identifier))
        handle(InputEvent(kind: .appActivated, appBundleIdentifier: identifier))
    }

    func handle(_ event: InputEvent) {
        // Auto-repeat never triggers a rule or affects a pending double press.
        guard !event.isRepeat, interest.wants(event.kind) else { return }
        let context = currentContext
        guard canRunAutomatically(in: context) else { return }
        let isLifecycle = event.kind == .appLaunched || event.kind == .appTerminated
        // The app in front changed since the event.
        if !isLifecycle && !event.appBundleIdentifier.isEmpty && event.appBundleIdentifier.lowercased() != context.bundleIdentifier { return }
        let signal = TriggerSignal(kind: event.kind, keyCode: event.keyCode, modifiers: event.modifiers, mouseButton: event.mouseButton,
                                   scrollDirection: event.scrollDirection, appBundleIdentifier: event.appBundleIdentifier)
        for rule in scheduler.candidates(for: signal, rules: configuration.rules, context: context, now: ChainGuard.now) {
            runner.trigger(rule, context: context)
        }
    }

    func handle(_ transition: SessionTransition) {
        desktop.note(transition)
        stopRecordingShortcut()
        runner.stop()
        scheduler.reset()
        updateMonitoring()
        guard configuration.automationEnabled else { return }
        if configuration.resumeAfterInterruption {
            if transition == .willSleep || transition == .sessionResigned {
                onStatus?("Automation is suspended for a sleep or session change. It continues when the desktop is available again.")
            }
        } else {
            onStatus?("Automation was paused for a sleep or session change. Review your target and resume explicitly when ready.")
            onInterruption?()
        }
    }

    func tick() {
        // Also follows changes nothing reports: a locked screen, or a granted or revoked permission.
        updateMonitoring()
        guard desktop.isAvailable else {
            scheduler.reset()
            if runner.hasActiveWork { runner.stop() }
            return
        }
        let context = currentContext
        guard canRunAutomatically(in: context) else { return }
        for rule in scheduler.intervalCandidates(rules: configuration.rules, context: context, now: ChainGuard.now) {
            runner.trigger(rule, context: context)
        }
    }
}
