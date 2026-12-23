import Foundation

public struct ExecutionPlanStep: Equatable, Sendable {
    /// One-based order within the action chain.
    public let index: Int
    public let kind: ActionKind
    /// Describes the step without revealing its text, URL, script, menu titles or app.
    public let summary: LocalizableMessage

    fileprivate init(index: Int, action: AutomationAction) {
        self.index = index
        kind = action.kind
        switch action.content {
        case .window(let operation): summary = LocalizableMessage(stringLiteral: operation.title)
        case .keyboardShortcut: summary = "Send a keyboard shortcut. Shortcut contents are hidden."
        case .insertText(let text):
            summary = LocalizableMessage("Insert %lld UTF-16 units. Text is hidden.", .number(text.utf16.count))
        case .openURL: summary = "Open a URL in the default app. The URL is hidden."
        case .launchApp: summary = "Launch an application. The bundle identifier is hidden."
        case .delay:
            summary = action.content.plannedDelay.map { LocalizableMessage("Wait %@ seconds.", .text($0.formatted())) }
                ?? "Invalid wait duration. No action will run during preview."
        case .notification(let text):
            summary = LocalizableMessage("Show a notification with %lld UTF-8 bytes. The message is hidden.", .number(text.utf8.count))
        case .shellScript(let script):
            summary = LocalizableMessage("Run a shell script with %lld UTF-8 bytes. Script contents are hidden.", .number(script.utf8.count))
        case .menuCommand(let pathJSON):
            summary = (try? MenuCommandPath(parsing: pathJSON)).map {
                LocalizableMessage("Press a menu command through %lld exact menu levels. Menu titles are hidden.", .number($0.segments.count))
            } ?? "Invalid menu command path. No action will run during preview."
        }
    }
}

/// A redacted description only. Constructing or encoding it never executes an action.
public struct ExecutionPlan: Equatable, Sendable {
    public let steps: [ExecutionPlanStep]
    public let requiredCapabilities: [AutomationCapability]
    public let issues: [ValidationIssue]
    /// Sum of the valid waits. Invalid waits are reported in `issues`.
    public let totalDelaySeconds: Double

    public init(rule: AutomationRule) {
        steps = rule.actions.enumerated().map { ExecutionPlanStep(index: $0.offset + 1, action: $0.element) }
        requiredCapabilities = RuleRequirements.capabilities(for: rule, automatic: true)
        issues = RuleValidator.issues(in: rule)
        totalDelaySeconds = rule.actions.reduce(0) { $0 + ($1.content.plannedDelay ?? 0) }
    }
}

// The CLI's JSON output. Messages are written in English.
extension ExecutionPlanStep: Encodable {
    private enum CodingKeys: String, CodingKey { case index, kind, title, summary }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(index, forKey: .index)
        try values.encode(kind, forKey: .kind)
        try values.encode(kind.title, forKey: .title)
        try values.encode(summary.english, forKey: .summary)
    }
}

extension ExecutionPlan: Encodable {
    private enum CodingKeys: String, CodingKey { case steps, requiredCapabilities, validationErrors, totalDelaySeconds }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(steps, forKey: .steps)
        try values.encode(requiredCapabilities, forKey: .requiredCapabilities)
        try values.encode(issues.map(\.message.english), forKey: .validationErrors)
        try values.encode(totalDelaySeconds, forKey: .totalDelaySeconds)
    }
}
