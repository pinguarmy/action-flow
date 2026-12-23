import XCTest
@testable import ActionFlowCore

final class ScrollGestureDetectorTests: XCTestCase {
    private func directions(_ samples: [ScrollSample]) -> [ScrollDirection] {
        var detector = ScrollGestureDetector()
        return samples.compactMap { detector.direction(for: $0) }
    }
    private func trackpad(_ x: Double, _ y: Double, _ phase: ScrollSample.Phase, at time: Double = 0) -> ScrollSample {
        ScrollSample(deltaX: x, deltaY: y, phase: phase, isContinuous: true, time: time)
    }

    func testEveryWheelNotchCounts() {
        let notch = { (x: Double, y: Double) in ScrollSample(deltaX: x, deltaY: y, phase: .none, isContinuous: false, time: 0) }
        XCTAssertEqual(directions([notch(0, 1), notch(0, 0.125), notch(0, -1), notch(1, 0), notch(-1, 0), notch(1, 1), notch(0, 0)]),
                       [.up, .up, .down, .left, .right, .up])
    }

    func testSmallMovementsNeverTriggerAndLargeOnesTriggerOnce() {
        XCTAssertEqual(directions([trackpad(0, 10, .began), trackpad(0, 19, .changed), trackpad(0, 0, .ended)]), [])
        XCTAssertEqual(directions([trackpad(0, 10, .began), trackpad(0, 20, .changed), trackpad(0, 400, .changed), trackpad(0, 0, .ended)]), [.up])
        // The distance does not carry over into the next movement.
        XCTAssertEqual(directions([trackpad(0, 20, .began), trackpad(0, 0, .ended), trackpad(0, 20, .began)]), [])
        XCTAssertEqual(directions([trackpad(0, -40, .began), trackpad(0, 0, .ended), trackpad(-40, 5, .began)]), [.down, .right])
    }

    func testMomentumIsIgnored() {
        XCTAssertEqual(directions([trackpad(0, 10, .began), trackpad(0, 0, .ended), trackpad(0, 500, .momentum), trackpad(0, 500, .momentum)]), [])
    }

    func testDevicesWithoutPhasesStartANewMovementAfterAPause() {
        XCTAssertEqual(directions([trackpad(0, 20, .none, at: 0), trackpad(0, 20, .none, at: 0.1), trackpad(0, 40, .none, at: 0.2),
                                   trackpad(0, 40, .none, at: 1), trackpad(0, 20, .none, at: 2), trackpad(0, 20, .none, at: 3)]), [.up, .up])
    }

    func testInvalidValuesResetTheMovement() {
        XCTAssertEqual(directions([trackpad(0, 20, .began), trackpad(0, .nan, .changed), trackpad(0, 20, .changed)]), [])
    }
}
