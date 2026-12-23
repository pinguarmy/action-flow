import Foundation

public enum RuleValidator {
    /// Reports content problems even for disabled rules so editors can explain what is missing.
    public static func issues(in rule: AutomationRule) -> [ValidationIssue] {
        var issues = structuralIssues(in: rule)
        if rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append(ValidationIssue(.name, "Give this rule a name."))
        }
        // NaN and infinities are outside the range too.
        if !RuleLimits.cooldownSeconds.contains(rule.cooldown) {
            issues.append(ValidationIssue(.cooldown, "Cooldown must be between 0 and 86400 seconds."))
        }
        issues += triggerIssues(rule.trigger)
        issues += ActionPreflight.issues(in: rule.actions)
        let conditions = rule.conditions
        if !(conditions.appBundleIdentifiers + conditions.excludedAppBundleIdentifiers).allSatisfy(BundleIdentifier.isValid) {
            issues.append(ValidationIssue(.conditions, "App conditions must use bundle identifiers, such as com.apple.Safari."))
        }
        let included = Set(conditions.appBundleIdentifiers.map(RuleConditions.normalized))
        let excluded = Set(conditions.excludedAppBundleIdentifiers.map(RuleConditions.normalized))
        if !included.isEmpty && included.isSubset(of: excluded) {
            issues.append(ValidationIssue(.conditions, "App exclusions prevent this rule from running in every included app."))
        }
        if rule.trigger.kind == .appActivated,
           !conditions.matches(bundleIdentifier: rule.trigger.appBundleIdentifier) {
            issues.append(ValidationIssue(.conditions, "App conditions exclude the app activation trigger."))
        }
        return issues.uniqued()
    }

    public static func isValid(_ rule: AutomationRule) -> Bool { issues(in: rule).isEmpty }

    /// The problems that prevent a rule from being stored: all of them while it is enabled, only
    /// structural ones for a disabled draft.
    public static func storageIssues(in rule: AutomationRule) -> [ValidationIssue] {
        rule.enabled ? issues(in: rule) : structuralIssues(in: rule)
    }

    /// Conflicting pairs of enabled rules. App allow/deny conditions are considered. Pairs are
    /// ordered by the position of the first rule among the enabled rules, then by that of the second.
    /// `first` always precedes `second` in the input.
    /// Rules are bucketed by trigger so only rules sharing a trigger are compared pairwise.
    public static func conflicts(in rules: [AutomationRule]) -> [RuleConflict] {
        let enabled = rules.filter(\.enabled)
        var buckets: [ConflictTriggerKey: [Int]] = [:]
        for index in enabled.indices {
            guard let key = conflictKey(for: enabled[index].trigger) else { continue }
            buckets[key, default: []].append(index)
        }
        var pairs: [ConflictIndexPair] = []
        for members in buckets.values where members.count > 1 {
            // Members are in ascending input order because they were appended in order.
            for firstPosition in 0..<(members.count - 1) {
                for secondPosition in (firstPosition + 1)..<members.count {
                    let firstIndex = members[firstPosition]
                    let secondIndex = members[secondPosition]
                    if conditionsOverlap(enabled[firstIndex], enabled[secondIndex]) {
                        pairs.append(ConflictIndexPair(first: firstIndex, second: secondIndex))
                    }
                }
            }
        }
        pairs.sort { lhs, rhs in
            lhs.first != rhs.first ? lhs.first < rhs.first : lhs.second < rhs.second
        }
        return pairs.map { RuleConflict(first: enabled[$0.first], second: enabled[$0.second]) }
    }

    /// These limits apply to disabled drafts as well as active rules.
    static func structuralIssues(in rule: AutomationRule) -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        if rule.name.utf8.count > RuleLimits.nameBytes { issues.append(ValidationIssue(.name, "Rule names cannot exceed 256 bytes.")) }
        if rule.group.utf8.count > RuleLimits.nameBytes { issues.append(ValidationIssue(.group, "Group names cannot exceed 256 bytes.")) }
        let conditions = rule.conditions
        if conditions.appBundleIdentifiers.count > RuleLimits.conditionApps ||
            conditions.excludedAppBundleIdentifiers.count > RuleLimits.conditionApps {
            issues.append(ValidationIssue(.conditions, "An app condition list cannot have more than 256 entries."))
        }
        let tooLong: (String) -> Bool = { $0.utf8.count > RuleLimits.appIdentifierBytes }
        if (conditions.appBundleIdentifiers + conditions.excludedAppBundleIdentifiers).contains(where: tooLong) {
            issues.append(ValidationIssue(.conditions, "App bundle identifiers cannot exceed 255 bytes."))
        }
        if tooLong(rule.trigger.appBundleIdentifier) {
            issues.append(ValidationIssue(.trigger, "App bundle identifiers cannot exceed 255 bytes."))
        }
        // JSON cannot represent these values, so they could never be written.
        let notFinite: LocalizableMessage = "Timing values must be finite numbers."
        if !rule.cooldown.isFinite { issues.append(ValidationIssue(.cooldown, notFinite)) }
        if !rule.trigger.intervalSeconds.isFinite { issues.append(ValidationIssue(.trigger, notFinite)) }
        issues += ActionPreflight.listIssues(in: rule.actions)
        for (index, action) in rule.actions.enumerated() {
            if case .delay(let seconds) = action.content, !seconds.isFinite {
                issues.append(ValidationIssue(.action(index), notFinite))
            }
            guard let text = action.content.storedText else { continue }
            if text.utf8.count > RuleLimits.storedTextBytes {
                issues.append(ValidationIssue(.action(index), "Action text cannot exceed 65536 bytes."))
            }
            if text.contains("\0") { issues.append(ValidationIssue(.action(index), ActionPreflight.nulMessage)) }
        }
        return issues
    }

    private static func triggerIssues(_ trigger: Trigger) -> [ValidationIssue] {
        var messages: [LocalizableMessage] = []
        switch trigger.kind {
        case .shortcut, .doubleShortcut:
            messages = ShortcutRules.problems(keyCode: trigger.keyCode, modifiers: trigger.modifiers)
                .map { LocalizableMessage("Trigger: %@", .message($0)) }
        case .mouseButton, .scroll:
            if !trigger.modifiers.isSubset(of: .supported) { messages.append("The trigger uses unsupported modifier keys.") }
            if trigger.kind == .mouseButton, !RuleLimits.mouseButtons.contains(trigger.mouseButton) {
                messages.append("Mouse button must be between 0 and 31.")
            }
        case .appActivated:
            if !BundleIdentifier.isValid(trigger.appBundleIdentifier) {
                messages.append("Choose an app bundle identifier for the activation trigger.")
            }
        case .appLaunched, .appTerminated:
            if !BundleIdentifier.isValid(trigger.appBundleIdentifier) {
                messages.append("Choose an app bundle identifier for the application lifecycle trigger.")
            }
        case .interval:
            if !RuleLimits.intervalSeconds.contains(trigger.intervalSeconds) {
                messages.append("Interval must be between 1 and 86400 seconds.")
            }
        }
        return messages.map { ValidationIssue(.trigger, $0) }
    }

    private struct ConflictIndexPair {
        let first: Int
        let second: Int
    }

    /// Two triggers collide exactly when their keys are equal.
    private enum ConflictTriggerKey: Hashable {
        // Single presses still fire while a double press is being recognized, so both kinds share a key.
        case shortcut(keyCode: UInt16, modifiers: UInt64)
        case mouseButton(button: Int, modifiers: UInt64)
        case scroll(direction: ScrollDirection, modifiers: UInt64)
        case application(kind: TriggerKind, bundleIdentifier: String)
        case interval(bitPattern: UInt64)
    }

    /// Nil when the trigger can never equal another trigger (a NaN interval is unequal to every value).
    private static func conflictKey(for trigger: Trigger) -> ConflictTriggerKey? {
        switch trigger.kind {
        case .shortcut, .doubleShortcut:
            return .shortcut(keyCode: trigger.keyCode, modifiers: trigger.modifiers.rawValue)
        case .mouseButton:
            return .mouseButton(button: trigger.mouseButton, modifiers: trigger.modifiers.rawValue)
        case .scroll:
            return .scroll(direction: trigger.scrollDirection, modifiers: trigger.modifiers.rawValue)
        case .appActivated, .appLaunched, .appTerminated:
            return .application(kind: trigger.kind, bundleIdentifier: RuleConditions.normalized(trigger.appBundleIdentifier))
        case .interval:
            let seconds = trigger.intervalSeconds
            if seconds.isNaN { return nil }
            // -0.0 == 0.0, so both zeros share one key. Other non-NaN values are equal only with equal bits.
            let canonical: Double = seconds == 0 ? 0 : seconds
            return .interval(bitPattern: canonical.bitPattern)
        }
    }

    private static func conditionsOverlap(_ first: AutomationRule, _ second: AutomationRule) -> Bool {
        if first.trigger.kind == .appActivated {
            return first.conditions.matches(bundleIdentifier: first.trigger.appBundleIdentifier) &&
                second.conditions.matches(bundleIdentifier: first.trigger.appBundleIdentifier)
        }
        let firstIncluded = Set(first.conditions.appBundleIdentifiers.map(RuleConditions.normalized))
        let secondIncluded = Set(second.conditions.appBundleIdentifiers.map(RuleConditions.normalized))
        let excluded = Set((first.conditions.excludedAppBundleIdentifiers + second.conditions.excludedAppBundleIdentifiers).map(RuleConditions.normalized))
        if firstIncluded.isEmpty && secondIncluded.isEmpty { return true }
        let candidates: Set<String>
        if firstIncluded.isEmpty { candidates = secondIncluded }
        else if secondIncluded.isEmpty { candidates = firstIncluded }
        else { candidates = firstIncluded.intersection(secondIncluded) }
        return !candidates.subtracting(excluded).isEmpty
    }
}

/// Two enabled rules that share a trigger in overlapping apps. `first` precedes `second` in the input.
public struct RuleConflict: Equatable, Sendable {
    public let first: AutomationRule
    public let second: AutomationRule

    public init(first: AutomationRule, second: AutomationRule) {
        self.first = first
        self.second = second
    }

    public var message: LocalizableMessage {
        LocalizableMessage("\"%@\" and \"%@\" share %@ in overlapping apps.",
                           .text(first.name), .text(second.name), .message(first.trigger.summary))
    }
}
