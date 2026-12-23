import Foundation

/// Which kinds of input the currently enabled rules can react to. Pure data; never observes input.
public struct TriggerInterest: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Any enabled `.shortcut` or `.doubleShortcut` rule.
    public static let keyboard = TriggerInterest(rawValue: 1 << 0)
    /// Any enabled `.mouseButton` rule.
    public static let mouseButtons = TriggerInterest(rawValue: 1 << 1)
    /// Any enabled `.scroll` rule.
    public static let scroll = TriggerInterest(rawValue: 1 << 2)
    /// Any enabled `.appActivated` rule.
    public static let appActivation = TriggerInterest(rawValue: 1 << 3)
    /// Any enabled `.appLaunched` or `.appTerminated` rule.
    public static let appLifecycle = TriggerInterest(rawValue: 1 << 4)
    /// Any enabled `.interval` rule.
    public static let interval = TriggerInterest(rawValue: 1 << 5)
    /// Any enabled `.shortcut` rule with `passThrough == false` and a valid shortcut: its key press may be
    /// kept from the active app. Always accompanied by `.keyboard`; not an input kind of its own.
    public static let shortcutInterception = TriggerInterest(rawValue: 1 << 6)

    /// Interest of the enabled rules only. Disabled rules contribute nothing.
    public init(rules: [AutomationRule]) {
        var value = 0
        for rule in rules where rule.enabled {
            value |= TriggerInterest.interest(for: rule.trigger.kind).rawValue
            if ShortcutInterception.canConsume(rule.trigger) {
                value |= TriggerInterest.shortcutInterception.rawValue
            }
        }
        self.init(rawValue: value)
    }

    /// True when an observed signal of this kind could match some enabled rule.
    /// A `.shortcut` signal is wanted when `.keyboard` is present (double-press rules are fed by ordinary
    /// shortcut signals). `.doubleShortcut` belongs to the same keyboard family.
    public func wants(_ signalKind: TriggerKind) -> Bool {
        contains(TriggerInterest.interest(for: signalKind))
    }

    /// True when any global input observation (keyboard, mouse buttons or scroll) is needed.
    public var needsInputMonitoring: Bool {
        !isDisjoint(with: TriggerInterest.inputMonitoring)
    }

    private static let inputMonitoring: TriggerInterest = [.keyboard, .mouseButtons, .scroll]

    private static func interest(for kind: TriggerKind) -> TriggerInterest {
        switch kind {
        case .shortcut, .doubleShortcut: return .keyboard
        case .mouseButton: return .mouseButtons
        case .scroll: return .scroll
        case .appActivated: return .appActivation
        case .appLaunched, .appTerminated: return .appLifecycle
        case .interval: return .interval
        }
    }
}

/// Whether a rule may keep its key press from the active app. Double-press rules never do: their first
/// press cannot be known to be half of a pair. A trigger that fails shortcut validation never does either,
/// so ordinary typing cannot be swallowed.
enum ShortcutInterception {
    /// The trigger itself allows consuming its key press, independent of the enabled state and app conditions.
    static func canConsume(_ trigger: Trigger) -> Bool {
        trigger.kind == .shortcut && !trigger.passThrough &&
            ShortcutRules.problems(keyCode: trigger.keyCode, modifiers: trigger.modifiers).isEmpty
    }
}

/// Enabled single-press shortcut rules that keep their key press, indexed by chord. Deliberately
/// independent of cooldown and scheduler state: an owned chord is kept on every press and on key
/// auto-repeat, even while its rule is cooling down or busy. Pure data: built once when the rules change,
/// then queried per key press, possibly from another thread.
public struct ShortcutInterceptionIndex: Sendable, Equatable {
    private struct Chord: Hashable, Sendable {
        var keyCode: UInt16
        var modifiers: UInt64
    }

    /// App conditions of every consuming rule, per exact chord.
    private var conditionsByChord: [Chord: [RuleConditions]]

    /// Keeps only enabled rules that pass `ShortcutInterception.canConsume`.
    public init(rules: [AutomationRule]) {
        var index: [Chord: [RuleConditions]] = [:]
        for rule in rules where rule.enabled && ShortcutInterception.canConsume(rule.trigger) {
            index[Chord(keyCode: rule.trigger.keyCode, modifiers: rule.trigger.modifiers.rawValue), default: []].append(rule.conditions)
        }
        conditionsByChord = index
    }

    public static let empty = ShortcutInterceptionIndex(rules: [])

    public var isEmpty: Bool { conditionsByChord.isEmpty }

    /// True when some indexed rule has exactly this chord and its app conditions match `bundleIdentifier`.
    public func consumes(keyCode: UInt16, modifiers: ModifierKeys, bundleIdentifier: String) -> Bool {
        guard let candidates = conditionsByChord[Chord(keyCode: keyCode, modifiers: modifiers.rawValue)] else { return false }
        return candidates.contains { $0.matches(bundleIdentifier: bundleIdentifier) }
    }
}
