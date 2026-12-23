import Foundation

public enum ActionKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case window, keyboardShortcut, insertText, openURL, launchApp, delay, notification, shellScript, menuCommand
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .window: return "Move or resize window"
        case .keyboardShortcut: return "Send keyboard shortcut"
        case .insertText: return "Insert text"
        case .openURL: return "Open URL"
        case .launchApp: return "Launch app"
        case .delay: return "Wait"
        case .notification: return "Show notification"
        case .shellScript: return "Run shell script"
        case .menuCommand: return "Run menu command"
        }
    }
}

/// What an action does, with exactly the data that kind needs.
public enum ActionContent: Equatable, Sendable {
    case window(WindowOperation)
    case keyboardShortcut(keyCode: UInt16, modifiers: ModifierKeys)
    case insertText(String)
    case openURL(String)
    case launchApp(bundleIdentifier: String)
    case delay(seconds: Double)
    case notification(String)
    case shellScript(String)
    /// A JSON array of exact menu titles, see `MenuCommandPath`. Kept as text so that a draft that is not
    /// a valid path yet is stored exactly as it was entered or imported.
    case menuCommand(pathJSON: String)

    /// The content a new action of `kind` starts with.
    public init(defaultFor kind: ActionKind) {
        switch kind {
        case .window: self = .window(.leftHalf)
        case .keyboardShortcut: self = .keyboardShortcut(keyCode: 0, modifiers: [.command])
        case .insertText: self = .insertText("")
        case .openURL: self = .openURL("")
        case .launchApp: self = .launchApp(bundleIdentifier: "")
        case .delay: self = .delay(seconds: 1)
        case .notification: self = .notification("")
        case .shellScript: self = .shellScript("")
        case .menuCommand: self = .menuCommand(pathJSON: "")
        }
    }

    public var kind: ActionKind {
        switch self {
        case .window: return .window
        case .keyboardShortcut: return .keyboardShortcut
        case .insertText: return .insertText
        case .openURL: return .openURL
        case .launchApp: return .launchApp
        case .delay: return .delay
        case .notification: return .notification
        case .shellScript: return .shellScript
        case .menuCommand: return .menuCommand
        }
    }

    /// The text payload of the kinds that have one.
    var storedText: String? {
        switch self {
        case .insertText(let text), .openURL(let text), .launchApp(let text), .notification(let text),
             .shellScript(let text), .menuCommand(let text): return text
        case .window, .keyboardShortcut, .delay: return nil
        }
    }
}

public struct AutomationAction: Equatable, Identifiable, Sendable {
    public var id: UUID
    public var content: ActionContent
    public var kind: ActionKind { content.kind }

    public init(_ content: ActionContent, id: UUID = UUID()) {
        self.id = id
        self.content = content
    }

    public var summary: LocalizableMessage {
        switch content {
        case .window(let operation): return LocalizableMessage(stringLiteral: operation.title)
        case .keyboardShortcut(let keyCode, let modifiers):
            return LocalizableMessage("Send %@", .message(KeyCodeLabel.chord(keyCode: keyCode, modifiers: modifiers)))
        case .insertText(let text): return LocalizableMessage("Insert %lld characters", .number(text.count))
        case .openURL(let url): return LocalizableMessage("Open %@", .text(String(url.prefix(100))))
        case .launchApp(let identifier): return LocalizableMessage("Launch %@", .text(String(identifier.prefix(100))))
        case .delay(let seconds): return LocalizableMessage("Wait %@ seconds", .text(seconds.formatted()))
        case .notification(let text): return .verbatim(String(text.prefix(100)))
        case .shellScript: return "Run shell script (requires opt-in)"
        case .menuCommand: return "Run a menu command by exact titles (titles hidden)"
        }
    }
}

/// The file format is flat: every action writes every field, because released versions require them all.
/// Fields the kind does not use hold fixed defaults and are ignored when read.
extension AutomationAction: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, kind, text, keyCode, modifiers, windowOperation, delaySeconds
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        func text() throws -> String { try values.decode(String.self, forKey: .text) }
        switch try values.decode(ActionKind.self, forKey: .kind) {
        case .window: content = .window(try values.decode(WindowOperation.self, forKey: .windowOperation))
        case .keyboardShortcut:
            content = .keyboardShortcut(keyCode: try values.decode(UInt16.self, forKey: .keyCode),
                                        modifiers: try values.decode(ModifierKeys.self, forKey: .modifiers))
        case .insertText: content = .insertText(try text())
        case .openURL: content = .openURL(try text())
        case .launchApp: content = .launchApp(bundleIdentifier: try text())
        case .delay: content = .delay(seconds: try values.decode(Double.self, forKey: .delaySeconds))
        case .notification: content = .notification(try text())
        case .shellScript: content = .shellScript(try text())
        case .menuCommand: content = .menuCommand(pathJSON: try text())
        }
    }

    public func encode(to encoder: Encoder) throws {
        var keyCode: UInt16 = 0
        var modifiers: ModifierKeys = [.command]
        var windowOperation = WindowOperation.leftHalf
        var delaySeconds: Double = 1
        switch content {
        case .window(let operation): windowOperation = operation
        case .keyboardShortcut(let code, let keys): (keyCode, modifiers) = (code, keys)
        case .delay(let seconds): delaySeconds = seconds
        case .insertText, .openURL, .launchApp, .notification, .shellScript, .menuCommand: break
        }
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(kind, forKey: .kind)
        try values.encode(content.storedText ?? "", forKey: .text)
        try values.encode(keyCode, forKey: .keyCode)
        try values.encode(modifiers, forKey: .modifiers)
        try values.encode(windowOperation, forKey: .windowOperation)
        try values.encode(delaySeconds, forKey: .delaySeconds)
    }
}
