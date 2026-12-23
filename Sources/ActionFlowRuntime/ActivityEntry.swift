import Foundation
import ActionFlowCore

/// What happened to one rule. Never contains action content.
package struct ActivityEntry: Identifiable, Sendable {
    package let id = UUID()
    package let date = Date()
    package let ruleName: String
    package let message: LocalizableMessage
    package let success: Bool
    /// How far the chain came, if it started.
    package let progress: ExecutionProgress?

    package init(ruleName: String, message: LocalizableMessage, success: Bool, progress: ExecutionProgress? = nil) {
        self.ruleName = ruleName
        self.message = message
        self.success = success
        self.progress = progress
    }
}
