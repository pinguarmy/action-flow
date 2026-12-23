import Foundation

/// User-facing text as data: an English printf-style key plus typed arguments. Core and the runtime
/// produce messages; `english` renders them for the CLI and diagnostics, and the interface renders the
/// same value through its string table. Nothing ever has to parse a finished sentence.
public struct LocalizableMessage: Hashable, Sendable, ExpressibleByStringLiteral {
    public enum Argument: Hashable, Sendable {
        case number(Int)
        /// User or system text, inserted unchanged.
        case text(String)
        /// Rendered with the same translation as the outer message.
        indirect case message(LocalizableMessage)
    }

    public let key: String
    public let arguments: [Argument]

    public init(_ key: String, _ arguments: Argument...) {
        self.key = key
        self.arguments = arguments
    }

    public init(stringLiteral value: String) {
        key = value
        arguments = []
    }

    /// Text that has no translation, such as an error description already localized by macOS.
    public static func verbatim(_ text: String) -> LocalizableMessage { LocalizableMessage("%@", .text(text)) }

    /// Messages rendered one after another.
    public static func joined(_ messages: [LocalizableMessage], separator: String) -> LocalizableMessage {
        guard let first = messages.first else { return "" }
        return messages.dropFirst().reduce(first) { LocalizableMessage("%@%@%@", .message($0), .text(separator), .message($1)) }
    }

    /// What to show for any error. Errors of this app are translatable; macOS localizes its own.
    public static func describing(_ error: any Error) -> LocalizableMessage {
        if let error = error as? any LocalizableError { return error.message }
        if error is CancellationError { return "Stopped before the remaining actions ran." }
        return .verbatim(error.localizedDescription)
    }

    public var english: String { rendered { $0 } }

    /// Fills `translate(key)`. Supports `%@`, `%lld`, `%%` and positional forms such as `%2$@`.
    /// A placeholder without an argument is kept as written.
    public func rendered(_ translate: (String) -> String) -> String {
        let template = translate(key)
        guard !arguments.isEmpty else { return template }
        var output = ""
        var next = 0
        var rest = Substring(template)
        while let percent = rest.firstIndex(of: "%") {
            output += rest[..<percent]
            rest = rest[rest.index(after: percent)...]
            if rest.hasPrefix("%") { output += "%"; rest = rest.dropFirst(); continue }
            var body = rest
            var position: Int?
            let digits = body.prefix { $0.isASCII && $0.isNumber }
            if !digits.isEmpty, body.dropFirst(digits.count).hasPrefix("$") {
                position = Int(digits)
                body = body.dropFirst(digits.count + 1)
            }
            guard let specifier = ["@", "lld"].first(where: { body.hasPrefix($0) }) else { output += "%"; continue }
            let index = position.map { $0 - 1 } ?? next
            if position == nil { next += 1 }
            guard arguments.indices.contains(index) else { output += "%"; continue }
            switch arguments[index] {
            case .number(let value): output += String(value)
            case .text(let value): output += value
            case .message(let value): output += value.rendered(translate)
            }
            rest = body.dropFirst(specifier.count)
        }
        return output + rest
    }
}

/// An error whose description is a `LocalizableMessage`. `localizedDescription` stays English;
/// the interface renders `message` instead.
public protocol LocalizableError: LocalizedError {
    var message: LocalizableMessage { get }
}

extension LocalizableError {
    public var errorDescription: String? { message.english }
}
