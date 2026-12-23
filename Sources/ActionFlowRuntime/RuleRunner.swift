import AppKit
import Observation
import ActionFlowCore

/// What the runner needs to know at the moment a chain starts.
@MainActor
protocol RuleRunnerHost: AnyObject {
    var configuration: Configuration { get }
    var currentContext: ExecutionContext { get }
    func canRunAutomatically(in context: ExecutionContext) -> Bool
    func missingCapabilities(for rule: AutomationRule, automatic: Bool) -> [AutomationCapability]
    func record(_ entry: ActivityEntry)
    /// `isPreparingManualRun` changed.
    func manualPreparationChanged()
}

/// Runs one rule at a time. Rules triggered meanwhile wait briefly in a queue; every rule that does not
/// run after all is recorded with the reason.
@MainActor
@Observable
final class RuleRunner {
    private(set) var progress: ExecutionProgress?
    /// A chain runs, or a manual run is waiting for its target app.
    var isExecuting: Bool { runningRuleID != nil || isPreparingManualRun }
    var isPreparingManualRun: Bool { preparation != nil }
    /// `isExecuting`, or rules are queued.
    var hasActiveWork: Bool { isExecuting || queue.count > 0 }

    @ObservationIgnored weak var host: (any RuleRunnerHost)?
    @ObservationIgnored private let executor: ActionExecutor
    private var runningRuleID: UUID?
    private var preparation: Task<Void, Never>? {
        didSet { if (preparation == nil) != (oldValue == nil) { host?.manualPreparationChanged() } }
    }
    @ObservationIgnored private var chain: Task<Void, Never>?
    @ObservationIgnored private var queue = RuleExecutionQueue()
    /// Rules whose skipped triggers were recorded during the current chain, so a rule that keeps
    /// triggering does not flood the activity list.
    @ObservationIgnored private var reportedDrops: Set<UUID> = []

    init(executor: ActionExecutor) { self.executor = executor }

    /// Runs the rule once `target`, which was asked to activate, is in front.
    func runManually(_ rule: AutomationRule, target: NSRunningApplication) {
        let pid = target.processIdentifier
        preparation = Task { [weak self] in
            for _ in 0..<40 {
                guard let self, !Task.isCancelled else { return }
                if self.host?.currentContext.processIdentifier == pid {
                    self.preparation = nil
                    self.start(rule)
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let self, !Task.isCancelled else { return }
            self.preparation = nil
            self.record(rule, "The target did not become active within two seconds. No actions were run.")
        }
    }

    /// Runs a triggered rule now, or after the current chain.
    func trigger(_ rule: AutomationRule, context: ExecutionContext) {
        guard host?.canRunAutomatically(in: context) == true else { return }
        guard runningRuleID != nil else { start(rule); return }
        if let reason = queue.append(rule, context: context, runningRuleID: runningRuleID, now: ChainGuard.now) {
            recordDrop(of: rule, reason)
        }
    }

    /// Stops the current chain, a waiting manual run and everything queued.
    func stop() {
        preparation?.cancel()
        preparation = nil
        queue.clear()
        executor.cancel()
        chain?.cancel()
    }

    private func start(_ rule: AutomationRule) {
        guard let host, runningRuleID == nil else { return }
        let issues = RuleValidator.issues(in: rule)
        guard issues.isEmpty else {
            record(rule, .joined(issues.map(\.message), separator: " "))
            return
        }
        let missing = host.missingCapabilities(for: rule, automatic: false)
        guard missing.isEmpty else {
            record(rule, LocalizableMessage("Skipped: missing %@. No actions were run.", .message(missing.titles)))
            return
        }
        let allowsScripts = host.configuration.allowScripts
        runningRuleID = rule.id
        progress = nil
        reportedDrops.removeAll()
        chain = Task { [self] in
            var message: LocalizableMessage
            var success = false
            do {
                try await executor.execute(rule.actions, allowsScripts: allowsScripts) { progress = $0 }
                message = rule.actions.count == 1 ? "Completed 1 action."
                    : LocalizableMessage("Completed %lld actions.", .number(rule.actions.count))
                success = true
            } catch {
                message = .describing(error)
            }
            record(rule, message, success: success, progress: progress)
            progress = nil
            chain = nil
            runningRuleID = nil
            startNext()
        }
    }

    private func startNext() {
        guard queue.count > 0, let host else { return }
        let context = host.currentContext
        guard host.canRunAutomatically(in: context) else { queue.clear(); return }
        let next = queue.next(rules: host.configuration.rules, context: context, now: ChainGuard.now)
        for drop in next.dropped { recordDrop(of: drop.rule, drop.reason) }
        if let rule = next.rule { start(rule) }
    }

    private func recordDrop(of rule: AutomationRule, _ reason: RuleDropReason) {
        guard reportedDrops.insert(rule.id).inserted else { return }
        record(rule, reason.message)
    }

    private func record(_ rule: AutomationRule, _ message: LocalizableMessage, success: Bool = false, progress: ExecutionProgress? = nil) {
        host?.record(ActivityEntry(ruleName: rule.name, message: message, success: success, progress: progress))
    }
}

extension [AutomationCapability] {
    /// The titles, separated by commas.
    package var titles: LocalizableMessage { .joined(map { LocalizableMessage($0.title) }, separator: ", ") }
}
