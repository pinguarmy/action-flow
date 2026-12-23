import Foundation

public struct ModifierKeys: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }

    // Match CGEventFlags so the runtime can convert without a translation table.
    public static let shift = ModifierKeys(rawValue: 1 << 17)
    public static let control = ModifierKeys(rawValue: 1 << 18)
    public static let option = ModifierKeys(rawValue: 1 << 19)
    public static let command = ModifierKeys(rawValue: 1 << 20)
    public static let supported: ModifierKeys = [.command, .option, .control, .shift]

    public var displayString: String {
        [(Self.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
            .filter { contains($0.0) }.map { $0.1 }.joined()
    }

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(UInt64.self)
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public enum TriggerKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case shortcut, doubleShortcut, mouseButton, scroll, appActivated, appLaunched, appTerminated, interval
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .shortcut: return "Keyboard shortcut"
        case .doubleShortcut: return "Double-press shortcut"
        case .mouseButton: return "Mouse button"
        case .scroll: return "Scroll gesture"
        case .appActivated: return "App activated"
        case .appLaunched: return "Application launched"
        case .appTerminated: return "Application terminated"
        case .interval: return "Time interval"
        }
    }
}

public enum ScrollDirection: String, Codable, CaseIterable, Identifiable, Sendable {
    case up, down, left, right
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

public struct Trigger: Codable, Equatable, Sendable {
    public var kind: TriggerKind
    public var keyCode: UInt16
    public var modifiers: ModifierKeys
    public var mouseButton: Int
    public var scrollDirection: ScrollDirection
    public var intervalSeconds: Double
    public var appBundleIdentifier: String
    /// `.shortcut` only: `false` keeps the key press for the rule (the active app does not receive it);
    /// `true` lets the key press also reach the active app. No effect for any other trigger kind.
    public var passThrough: Bool

    public init(kind: TriggerKind = .shortcut, keyCode: UInt16 = 0,
                modifiers: ModifierKeys = [.control, .option], mouseButton: Int = 2,
                scrollDirection: ScrollDirection = .up, intervalSeconds: Double = 60,
                appBundleIdentifier: String = "", passThrough: Bool = false) {
        self.kind = kind
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.mouseButton = mouseButton
        self.scrollDirection = scrollDirection
        self.intervalSeconds = intervalSeconds
        self.appBundleIdentifier = appBundleIdentifier
        self.passThrough = passThrough
    }

    private enum CodingKeys: String, CodingKey {
        case kind, keyCode, modifiers, mouseButton, scrollDirection, intervalSeconds, appBundleIdentifier, passThrough
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        kind = try values.decode(TriggerKind.self, forKey: .kind)
        keyCode = try values.decode(UInt16.self, forKey: .keyCode)
        modifiers = try values.decode(ModifierKeys.self, forKey: .modifiers)
        mouseButton = try values.decode(Int.self, forKey: .mouseButton)
        scrollDirection = try values.decode(ScrollDirection.self, forKey: .scrollDirection)
        intervalSeconds = try values.decode(Double.self, forKey: .intervalSeconds)
        appBundleIdentifier = try values.decode(String.self, forKey: .appBundleIdentifier)
        // Files written before this setting existed keep the key press for the rule.
        passThrough = try values.decodeIfPresent(Bool.self, forKey: .passThrough) ?? false
    }

    public var summary: LocalizableMessage {
        let keys = modifiers.displayString
        switch kind {
        case .shortcut: return KeyCodeLabel.chord(keyCode: keyCode, modifiers: modifiers)
        case .doubleShortcut: return LocalizableMessage("%@ × 2", .message(KeyCodeLabel.chord(keyCode: keyCode, modifiers: modifiers)))
        case .mouseButton:
            let buttonLabel = mouseButton == Int.max ? String(mouseButton) : String(mouseButton + 1)
            return LocalizableMessage("%@Mouse button %@", .text(keys), .text(buttonLabel))
        case .scroll:
            switch scrollDirection {
            case .up: return LocalizableMessage("%@Scroll up", .text(keys))
            case .down: return LocalizableMessage("%@Scroll down", .text(keys))
            case .left: return LocalizableMessage("%@Scroll left", .text(keys))
            case .right: return LocalizableMessage("%@Scroll right", .text(keys))
            }
        case .appActivated: return LocalizableMessage("App activates: %@", appArgument)
        case .appLaunched: return LocalizableMessage("App launched: %@", appArgument)
        case .appTerminated: return LocalizableMessage("App terminated: %@", appArgument)
        case .interval: return LocalizableMessage("Every %@ seconds", .text(intervalSeconds.formatted()))
        }
    }

    private var appArgument: LocalizableMessage.Argument {
        appBundleIdentifier.isEmpty ? .message("Choose an app") : .text(appBundleIdentifier)
    }
}

public struct RuleConditions: Codable, Equatable, Sendable {
    public var appBundleIdentifiers: [String]
    public var excludedAppBundleIdentifiers: [String]
    public init(appBundleIdentifiers: [String] = [], excludedAppBundleIdentifiers: [String] = []) {
        self.appBundleIdentifiers = appBundleIdentifiers
        self.excludedAppBundleIdentifiers = excludedAppBundleIdentifiers
    }

    public func matches(bundleIdentifier: String) -> Bool {
        let identifier = Self.normalized(bundleIdentifier)
        let included = appBundleIdentifiers.map(Self.normalized)
        let excluded = excludedAppBundleIdentifiers.map(Self.normalized)
        return !excluded.contains(identifier) && (included.isEmpty || included.contains(identifier))
    }

    static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

public enum WindowOperation: String, Codable, CaseIterable, Identifiable, Sendable {
    case leftHalf, rightHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case maximize, center, centerTwoThirds, larger, smaller, nextDisplay, restore
    // Introduced in schema 2. Append new cases here and give them an `introducedInSchema`.
    case leftThird, centerThird, rightThird, leftTwoThirds, rightTwoThirds, previousDisplay
    public var id: String { rawValue }

    /// The first configuration schema whose readers can decode this operation.
    /// A configuration that uses any operation introduced in schema 2 is written as schema 2,
    /// so older app versions never meet a raw value they cannot decode.
    public var introducedInSchema: Int {
        switch self {
        case .leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds, .previousDisplay:
            return 2
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf, .topLeft, .topRight, .bottomLeft, .bottomRight,
             .maximize, .center, .centerTwoThirds, .larger, .smaller, .nextDisplay, .restore:
            return 1
        }
    }
    public var title: String {
        switch self {
        case .leftHalf: return "Left half"
        case .rightHalf: return "Right half"
        case .topHalf: return "Top half"
        case .bottomHalf: return "Bottom half"
        case .topLeft: return "Top-left quarter"
        case .topRight: return "Top-right quarter"
        case .bottomLeft: return "Bottom-left quarter"
        case .bottomRight: return "Bottom-right quarter"
        case .maximize: return "Maximize"
        case .center: return "Center"
        case .centerTwoThirds: return "Center two thirds"
        case .larger: return "Make 10% larger"
        case .smaller: return "Make 10% smaller"
        case .nextDisplay: return "Move to next display"
        case .restore: return "Restore previous size"
        case .leftThird: return "Left third"
        case .centerThird: return "Center third"
        case .rightThird: return "Right third"
        case .leftTwoThirds: return "Left two thirds"
        case .rightTwoThirds: return "Right two thirds"
        case .previousDisplay: return "Move to previous display"
        }
    }
}

public struct AutomationRule: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var enabled: Bool
    public var group: String
    public var trigger: Trigger
    public var conditions: RuleConditions
    public var actions: [AutomationAction]
    public var cooldown: Double

    public init(id: UUID = UUID(), name: String = "New rule", enabled: Bool = false,
                group: String = "My rules", trigger: Trigger = Trigger(),
                conditions: RuleConditions = RuleConditions(),
                actions: [AutomationAction] = [AutomationAction(.window(.leftHalf))], cooldown: Double = 0.5) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.group = group
        self.trigger = trigger
        self.conditions = conditions
        self.actions = actions
        self.cooldown = cooldown
    }

    public static var exampleRules: [AutomationRule] {
        [
            AutomationRule(name: "Window to left half", group: "Window management",
                           trigger: Trigger(keyCode: 123),
                           actions: [AutomationAction(.window(.leftHalf))]),
            AutomationRule(name: "Window to right half", group: "Window management",
                           trigger: Trigger(keyCode: 124),
                           actions: [AutomationAction(.window(.rightHalf))]),
            AutomationRule(name: "Focus workspace", group: "Getting started",
                           trigger: Trigger(keyCode: 3),
                           actions: [AutomationAction(.window(.maximize)),
                                     AutomationAction(.notification("Your workspace is ready."))])
        ]
    }
}

public struct Configuration: Codable, Equatable, Sendable {
    /// The newest schema this app reads and writes.
    public static let currentSchemaVersion = 2
    /// Every schema version this app can read. Older files stay readable.
    public static let supportedSchemaVersions: ClosedRange<Int> = 1...2
    /// In memory this is this app's format (`currentSchemaVersion`), whatever version the file declared.
    /// `ConfigurationStore` writes `minimumSchemaVersion` instead, so files stay readable by older apps.
    public var schemaVersion: Int
    public var rules: [AutomationRule]
    public var automationEnabled: Bool
    public var allowScripts: Bool
    public var launchAtLogin: Bool
    /// `false` turns automation off when the Mac sleeps or the user session changes, until it is resumed
    /// by hand. `true` only suspends it: rules can run again once the session is active and unlocked.
    public var resumeAfterInterruption: Bool

    public init(schemaVersion: Int = Configuration.currentSchemaVersion,
                rules: [AutomationRule] = AutomationRule.exampleRules,
                automationEnabled: Bool = false, allowScripts: Bool = false, launchAtLogin: Bool = false,
                resumeAfterInterruption: Bool = false) {
        self.schemaVersion = schemaVersion
        self.rules = rules
        self.automationEnabled = automationEnabled
        self.allowScripts = allowScripts
        self.launchAtLogin = launchAtLogin
        self.resumeAfterInterruption = resumeAfterInterruption
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, rules, automationEnabled, allowScripts, launchAtLogin, resumeAfterInterruption
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // Files must identify their schema. Optional settings may be absent in v1 exports.
        // Any supported file normalizes to this app's format so in-memory equality never depends on the
        // declared version. Unsupported versions keep their value; ConfigurationStore rejects them.
        let declared = try values.decode(Int.self, forKey: .schemaVersion)
        schemaVersion = Configuration.supportedSchemaVersions.contains(declared) ? Configuration.currentSchemaVersion : declared
        rules = try values.decode([AutomationRule].self, forKey: .rules)
        automationEnabled = try values.decodeIfPresent(Bool.self, forKey: .automationEnabled) ?? false
        allowScripts = try values.decodeIfPresent(Bool.self, forKey: .allowScripts) ?? false
        launchAtLogin = try values.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        resumeAfterInterruption = try values.decodeIfPresent(Bool.self, forKey: .resumeAfterInterruption) ?? false
    }

    /// The oldest schema that can represent this configuration.
    public var minimumSchemaVersion: Int {
        rules.lazy.flatMap(\.actions).reduce(1) { minimum, action in
            guard case .window(let operation) = action.content else { return minimum }
            return max(minimum, operation.introducedInSchema)
        }
    }

    /// Turns off everything that lets rules, scripts or the app itself start without a new decision.
    public mutating func revokeExecutionOptIns() {
        automationEnabled = false
        allowScripts = false
        launchAtLogin = false
        resumeAfterInterruption = false
    }

    /// A copy whose `schemaVersion` is `minimumSchemaVersion`: the form written to disk.
    public func withMinimumSchemaVersion() -> Configuration {
        var copy = self
        copy.schemaVersion = minimumSchemaVersion
        return copy
    }
}

/// Physical ANSI key labels, not a keyboard-layout-dependent shortcut recorder.
public enum KeyCodeLabel {
    public static func label(for code: UInt16) -> LocalizableMessage {
        if let label = labels[code] { return LocalizableMessage(stringLiteral: label) }
        if let label = keypadLabels[code] { return LocalizableMessage("Keypad %@", .message(LocalizableMessage(stringLiteral: label))) }
        return LocalizableMessage("Key %lld", .number(Int(code)))
    }

    /// Modifier symbols followed by the key, such as `⌃⌥←`.
    public static func chord(keyCode: UInt16, modifiers: ModifierKeys) -> LocalizableMessage {
        LocalizableMessage("%@%@", .text(modifiers.displayString), .message(label(for: keyCode)))
    }

    private static let labels: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2",
        20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "−", 28: "8",
        29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "Return",
        37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N",
        46: "M", 47: ".", 48: "Tab", 49: "Space", 50: "`", 51: "Delete", 53: "Escape",
        96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9", 103: "F11",
        109: "F10", 111: "F12", 115: "Home", 116: "Page Up", 117: "Forward Delete",
        118: "F4", 119: "End", 120: "F2", 121: "Page Down", 122: "F1",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        // Carbon HIToolbox kVK_* codes for extended function keys, Help and ISO §.
        10: "§", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
        105: "F13", 106: "F16", 107: "F14", 113: "F15", 114: "Help"
    ]
    private static let keypadLabels: [UInt16: String] = [
        65: ".", 67: "*", 69: "+", 71: "Clear", 75: "/", 76: "Enter", 78: "−", 81: "=",
        82: "0", 83: "1", 84: "2", 85: "3", 86: "4", 87: "5", 88: "6", 89: "7", 91: "8", 92: "9"
    ]
}
