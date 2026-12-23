import Foundation

/// Deterministic action checks shared by validation, previews and the runtime.
public enum ActionPreflight {
    static let nulMessage: LocalizableMessage = "Action text cannot contain NUL characters."

    /// Everything that prevents this action chain from running.
    public static func issues(in actions: [AutomationAction]) -> [ValidationIssue] {
        var issues = listIssues(in: actions)
        if actions.isEmpty { issues.append(ValidationIssue(.actions, "Add at least one action.")) }
        for (index, action) in actions.enumerated() {
            issues += problems(in: action.content).map { ValidationIssue(.action(index), $0) }
        }
        let totalDelay = actions.reduce(0) { $0 + ($1.content.plannedDelay ?? 0) }
        if totalDelay > RuleLimits.totalDelaySeconds {
            issues.append(ValidationIssue(.actions, "Total wait time cannot exceed 120 seconds."))
        }
        let insertedCharacters = actions.reduce(0) { count, action in
            guard case .insertText(let text) = action.content else { return count }
            return count + text.count
        }
        if totalDelay + Double(insertedCharacters) * (2 * RuleLimits.textCharacterPauseSeconds) > RuleLimits.plannedSeconds {
            issues.append(ValidationIssue(.actions, "Planned waits and text insertion exceed the 119-second execution budget."))
        }
        return issues.uniqued()
    }

    /// Problems of the list itself, whatever its actions contain.
    static func listIssues(in actions: [AutomationAction]) -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        if actions.count > RuleLimits.actionsPerRule {
            issues.append(ValidationIssue(.actions, "A rule cannot have more than 64 actions."))
        }
        if Set(actions.map(\.id)).count != actions.count {
            issues.append(ValidationIssue(.actions, "Action identifiers must be unique within a rule."))
        }
        return issues
    }

    private static func problems(in content: ActionContent) -> [LocalizableMessage] {
        var problems: [LocalizableMessage] = []
        if content.storedText?.contains("\0") == true { problems.append(nulMessage) }
        switch content {
        case .window: break
        case .keyboardShortcut(let keyCode, let modifiers):
            problems += ShortcutRules.problems(keyCode: keyCode, modifiers: modifiers)
        case .insertText(let text):
            problems += emptyTextProblems(text)
            if text.utf16.count > RuleLimits.insertedTextUTF16Units {
                problems.append("Inserted text is limited to 16,384 UTF-16 units.")
            }
            if text.contains(where: { $0.utf16.count > RuleLimits.characterUTF16Units }) {
                problems.append("A text character cannot exceed 256 UTF-16 units.")
            }
        case .notification(let text):
            problems += emptyTextProblems(text)
            if text.utf8.count > RuleLimits.notificationBytes { problems.append("Notification text cannot exceed 4096 UTF-8 bytes.") }
        case .shellScript(let script):
            problems += emptyTextProblems(script)
            if script.utf8.count > RuleLimits.scriptBytes { problems.append("Shell scripts cannot exceed 16384 UTF-8 bytes.") }
        case .openURL(let url):
            if url.utf8.count > RuleLimits.urlBytes { problems.append("URLs cannot exceed 8192 UTF-8 bytes.") }
            problems += urlProblems(url)
        case .launchApp(let identifier):
            if !BundleIdentifier.isValid(identifier) {
                problems.append("Enter an app bundle identifier, such as com.apple.Safari.")
            }
        case .menuCommand(let pathJSON):
            do { _ = try MenuCommandPath(parsing: pathJSON) }
            catch { problems.append((error as? MenuCommandPathError ?? .invalidJSON).message) }
        case .delay:
            if content.plannedDelay == nil { problems.append("Wait time must be between 0 and 60 seconds.") }
        }
        return problems
    }

    private static func emptyTextProblems(_ text: String) -> [LocalizableMessage] {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? ["Enter text to use for this action."] : []
    }

    private static func urlProblems(_ value: String) -> [LocalizableMessage] {
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              ["https", "http", "mailto"].contains(scheme) else {
            return ["Use an http, https, or mailto URL."]
        }
        var problems: [LocalizableMessage] = []
        if scheme == "mailto" {
            if !validMailtoRecipients(value) { problems.append("Enter an email address in the mailto URL.") }
        } else if url.host?.isEmpty != false { problems.append("The URL needs a host name.") }
        if value.contains(where: { $0.isNewline || $0 == "\0" }) {
            problems.append("URLs cannot contain line breaks or NUL characters.")
        }
        return problems
    }

    private static func validMailtoRecipients(_ value: String) -> Bool {
        // Opaque mailto path handling differs across Foundation versions. Parse the original URI.
        guard let colon = value.firstIndex(of: ":") else { return false }
        let schemeSpecific = value[value.index(after: colon)...]
        let encodedRecipients = schemeSpecific.prefix { $0 != "?" && $0 != "#" }
        guard !encodedRecipients.isEmpty else { return false }
        return encodedRecipients.split(separator: ",", omittingEmptySubsequences: false).allSatisfy { encoded in
            guard let recipient = String(encoded).removingPercentEncoding,
                  !recipient.isEmpty,
                  recipient.unicodeScalars.allSatisfy({
                      !CharacterSet.whitespacesAndNewlines.contains($0) &&
                      !CharacterSet.controlCharacters.contains($0)
                  }),
                  !recipient.contains(where: { "/?#".contains($0) }) else { return false }
            let parts = recipient.split(separator: "@", omittingEmptySubsequences: false)
            return parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty
        }
    }
}

/// What a global or synthetic key chord must look like.
enum ShortcutRules {
    static func problems(keyCode: UInt16, modifiers: ModifierKeys) -> [LocalizableMessage] {
        var problems: [LocalizableMessage] = []
        if !RuleLimits.keyCodes.contains(keyCode) { problems.append("Key code must be between 0 and 127.") }
        if modifiers.isDisjoint(with: [.command, .option, .control]) {
            problems.append("Use Command, Option, or Control to avoid triggering while typing.")
        }
        if !modifiers.isSubset(of: .supported) { problems.append("Unsupported modifier keys.") }
        return problems
    }
}

enum BundleIdentifier {
    private static let componentCharacters =
        CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")

    static func isValid(_ value: String) -> Bool {
        guard value.utf8.count <= RuleLimits.appIdentifierBytes else { return false }
        let components = value.split(separator: ".", omittingEmptySubsequences: false)
        return components.count > 1 && components.allSatisfy { component in
            !component.isEmpty && component.unicodeScalars.allSatisfy(componentCharacters.contains)
        }
    }
}

extension ActionContent {
    /// The wait this action adds, or nil for other kinds and for waits outside the limits.
    var plannedDelay: Double? {
        guard case .delay(let seconds) = self, RuleLimits.delaySeconds.contains(seconds) else { return nil }
        return seconds
    }
}

extension Array where Element: Hashable {
    /// Removes repeated elements, keeping the first of each.
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
