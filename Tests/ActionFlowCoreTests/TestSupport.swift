@testable import ActionFlowCore

// English renderings, so expectations read like the text the CLI prints.

func ruleErrors(_ rule: AutomationRule) -> [String] {
    RuleValidator.issues(in: rule).map(\.message.english)
}

func chainErrors(_ actions: [AutomationAction]) -> [String] {
    ActionPreflight.issues(in: actions).map(\.message.english)
}

func conflictMessages(in rules: [AutomationRule]) -> [String] {
    RuleValidator.conflicts(in: rules).map(\.message.english)
}

/// The content errors `save` would report.
func configurationErrors(_ configuration: Configuration) -> [String] {
    switch ConfigurationStore.contentError(in: configuration) {
    case nil: return []
    case .invalidConfiguration(let issues): return issues.map(\.message.english)
    case let error?: return [error.message.english]
    }
}

extension ShortcutInterception {
    /// Straightforward reference for `ShortcutInterceptionIndex`.
    static func consumes(keyCode: UInt16, modifiers: ModifierKeys, rules: [AutomationRule], bundleIdentifier: String) -> Bool {
        rules.contains { rule in
            rule.enabled && canConsume(rule.trigger) &&
                rule.trigger.keyCode == keyCode && rule.trigger.modifiers == modifiers &&
                rule.conditions.matches(bundleIdentifier: bundleIdentifier)
        }
    }
}
