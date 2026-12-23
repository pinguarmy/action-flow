import Foundation

/// One observed scroll event. Positive `deltaY` scrolls up, positive `deltaX` scrolls left.
public struct ScrollSample: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// The device reports no phases, such as a mouse wheel.
        case none
        case began, changed, ended
        /// Movement the system adds after the fingers left the device.
        case momentum
    }
    public var deltaX: Double
    public var deltaY: Double
    public var phase: Phase
    /// Pixel-precise movement (trackpads, Magic Mouse) instead of wheel notches.
    public var isContinuous: Bool
    /// Monotonic seconds.
    public var time: TimeInterval

    public init(deltaX: Double, deltaY: Double, phase: Phase, isContinuous: Bool, time: TimeInterval) {
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.phase = phase
        self.isContinuous = isContinuous
        self.time = time
    }
}

/// Turns raw scroll events into deliberate gestures: every notch of a mouse wheel, and at most one per
/// continuous movement once it covered `minimumDistance`. Momentum never counts.
public struct ScrollGestureDetector: Sendable {
    /// Points a continuous movement has to cover along its dominant axis.
    public static let minimumDistance: Double = 30
    /// A pause that separates two movements of a continuous device that reports no phases.
    public static let movementGap: TimeInterval = 0.25

    private var distanceX: Double = 0
    private var distanceY: Double = 0
    private var lastTime: TimeInterval?
    private var recognized = false

    public init() {}

    public mutating func direction(for sample: ScrollSample) -> ScrollDirection? {
        guard sample.deltaX.isFinite, sample.deltaY.isFinite, sample.time.isFinite else { reset(); return nil }
        guard sample.phase != .momentum else { reset(); return nil }
        guard sample.isContinuous else {
            reset()
            return Self.dominantDirection(sample.deltaX, sample.deltaY)
        }
        let paused = lastTime.map { !(0...Self.movementGap).contains(sample.time - $0) } ?? true
        if sample.phase == .began || (sample.phase == .none && paused) { reset() }
        lastTime = sample.time
        distanceX += sample.deltaX
        distanceY += sample.deltaY
        defer { if sample.phase == .ended { reset() } }
        guard !recognized, max(abs(distanceX), abs(distanceY)) >= Self.minimumDistance else { return nil }
        recognized = true
        return Self.dominantDirection(distanceX, distanceY)
    }

    private mutating func reset() { self = ScrollGestureDetector() }

    private static func dominantDirection(_ x: Double, _ y: Double) -> ScrollDirection? {
        guard x != 0 || y != 0 else { return nil }
        if abs(y) >= abs(x) { return y > 0 ? .up : .down }
        return x > 0 ? .left : .right
    }
}
