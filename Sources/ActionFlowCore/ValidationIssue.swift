import Foundation

/// One problem in a rule and the field it belongs to. Messages never contain user text, scripts, URLs,
/// app identifiers or rule names.
public struct ValidationIssue: Hashable, Sendable {
    public enum Field: Hashable, Sendable {
        case name, group, cooldown, trigger, conditions
        /// The action list as a whole.
        case actions
        /// One action, by its zero-based position.
        case action(Int)
    }

    public let field: Field
    /// The problem without its position, for display next to the field itself.
    public let detail: LocalizableMessage

    public init(_ field: Field, _ detail: LocalizableMessage) {
        self.field = field
        self.detail = detail
    }

    /// The problem with its position, for lists of issues.
    public var message: LocalizableMessage {
        guard case .action(let index) = field else { return detail }
        return LocalizableMessage("Action %lld: %@", .number(index + 1), .message(detail))
    }
}

/// One reason a configuration, or one of its rules, cannot be stored as it is.
public enum ConfigurationIssue: Hashable, Sendable {
    case tooManyRules
    case duplicateRuleIdentifiers
    /// The file declares an older schema than the window layouts it contains.
    case layoutNeedsNewerSchema
    case rule(number: Int, id: UUID, name: String, issue: ValidationIssue)

    public var message: LocalizableMessage {
        switch self {
        case .tooManyRules: return "A configuration cannot have more than 1000 rules."
        case .duplicateRuleIdentifiers: return "Rule identifiers must be unique."
        // The only combination possible while schema 2 is the newest.
        case .layoutNeedsNewerSchema:
            return "This configuration uses window layouts that need schema 2, but the file declares schema 1."
        case .rule(let number, _, let name, let issue):
            return LocalizableMessage("Rule %lld (%@): %@", .number(number), .text(String(name.prefix(80))), .message(issue.message))
        }
    }
}
