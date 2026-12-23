import Foundation

/// Why a rule that was triggered did not run.
public enum RuleDropReason: Hashable, Sendable {
    case alreadyRunning, alreadyQueued, queueFull
    /// It waited longer than `RuleExecutionQueue.maximumWait`.
    case expired
    /// Another app is in front than when the rule was triggered.
    case targetChanged

    public var message: LocalizableMessage {
        switch self {
        case .alreadyRunning: return "Skipped: this rule was still running."
        case .alreadyQueued: return "Skipped: this rule was already waiting to run."
        case .queueFull: return "Skipped: too many rules were waiting to run."
        case .expired: return "Skipped: another action chain took too long. No actions were run."
        case .targetChanged: return "Skipped: the active app changed while the rule was waiting. No actions were run."
        }
    }
}

/// Rules triggered while another chain runs: a bounded FIFO without duplicates. An entry only runs
/// soon after its trigger and in the same app, so a key press never takes effect unexpectedly later.
public struct RuleExecutionQueue: Sendable {
    /// The longest a triggered rule waits for the chain before it, in seconds.
    public static let maximumWait: TimeInterval = 5

    public struct Drop: Equatable, Sendable {
        public let rule: AutomationRule
        public let reason: RuleDropReason
    }
    private struct Entry: Sendable {
        let ruleID: UUID
        let context: ExecutionContext
        let time: TimeInterval
    }
    private var entries: [Entry] = []
    public let capacity: Int
    public var count: Int { entries.count }

    public init(capacity: Int = 32) { self.capacity = max(1, min(256, capacity)) }
    public mutating func clear() { entries.removeAll() }

    /// Adds the rule, or returns why it was not added. `now` is monotonic time.
    public mutating func append(_ rule: AutomationRule, context: ExecutionContext, runningRuleID: UUID?,
                                now: TimeInterval) -> RuleDropReason? {
        if runningRuleID == rule.id { return .alreadyRunning }
        if entries.contains(where: { $0.ruleID == rule.id }) { return .alreadyQueued }
        if entries.count >= capacity { return .queueFull }
        entries.append(Entry(ruleID: rule.id, context: context, time: now))
        return nil
    }

    /// Removes entries up to and including the first one that may still run, and returns its current rule.
    /// Rules that were deleted, disabled or excluded from the app in the meantime disappear silently.
    public mutating func next(rules: [AutomationRule], context: ExecutionContext,
                              now: TimeInterval) -> (rule: AutomationRule?, dropped: [Drop]) {
        var dropped: [Drop] = []
        while !entries.isEmpty {
            let entry = entries.removeFirst()
            guard let rule = rules.first(where: { $0.id == entry.ruleID }), rule.enabled else { continue }
            guard (0...Self.maximumWait).contains(now - entry.time) else {
                dropped.append(Drop(rule: rule, reason: .expired))
                continue
            }
            guard entry.context.isSameTarget(as: context) else {
                dropped.append(Drop(rule: rule, reason: .targetChanged))
                continue
            }
            guard rule.conditions.matches(bundleIdentifier: context.bundleIdentifier) else { continue }
            return (rule, dropped)
        }
        return (nil, dropped)
    }
}
