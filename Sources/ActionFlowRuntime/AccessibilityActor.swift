import Dispatch

/// Runs everything that talks to other apps through Accessibility, one operation at a time on its own
/// thread. Those calls block until the other app answers, so they must neither run on the main thread,
/// where they would freeze the interface and the Stop command, nor on Swift's shared threads.
@globalActor
actor AccessibilityActor {
    static let shared = AccessibilityActor()
    /// How long a single call waits for the other app, in seconds.
    static let messagingTimeout: Float = 0.25

    private let queue = DispatchSerialQueue(label: "ActionFlow.Accessibility", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
}
