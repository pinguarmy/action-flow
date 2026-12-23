import ActionFlowCore

/// A failure with fixed, redacted text.
struct RuntimeError: LocalizableError, Equatable {
    let message: LocalizableMessage
    init(_ message: LocalizableMessage) { self.message = message }
}
