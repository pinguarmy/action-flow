import Foundation

/// Every limit on rules and their actions. Validation, previews, the editor and the runtime all read
/// these values, so none of them can accept what another one rejects.
public enum RuleLimits {
    // Configuration and rules.
    public static let rules = 1_000
    public static let nameBytes = 256
    public static let conditionApps = 256
    public static let appIdentifierBytes = 255
    public static let cooldownSeconds: ClosedRange<Double> = 0...86_400
    public static let intervalSeconds: ClosedRange<Double> = 1...86_400
    public static let mouseButtons: ClosedRange<Int> = 0...31
    public static let keyCodes: ClosedRange<UInt16> = 0...127

    // Actions.
    public static let actionsPerRule = 64
    /// Applies to every stored text, including disabled drafts. Each action kind has a lower limit to run.
    public static let storedTextBytes = 65_536
    public static let insertedTextUTF16Units = 16_384
    public static let characterUTF16Units = 256
    public static let scriptBytes = 16_384
    public static let notificationBytes = 4_096
    public static let urlBytes = 8_192
    public static let delaySeconds: ClosedRange<Double> = 0...60
    public static let totalDelaySeconds: Double = 120

    // Execution.
    public static let chainSeconds: Double = 120
    public static let textCharacterPauseSeconds: Double = 0.012
    /// Leaves one second of the chain limit for ordinary scheduling overhead. This is a minimum
    /// planned-time check, not a promise about app launch, scripts or OS latency.
    public static let plannedSeconds: Double = 119
}
