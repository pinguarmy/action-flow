import XCTest
@testable import ActionFlowUI

@MainActor
final class GestureLabTests: XCTestCase {
    private let lab = GestureLabModel()
    private lazy var pad = GesturePadCoordinator(model: lab)

    private func pinch(by delta: Double, thenEnd phase: NSEvent.Phase = []) {
        pad.beginGesture()
        pad.magnify(delta: delta, phase: [])
        pad.endGesture(phase: phase)
    }

    func testEventsWithoutPhasesAreRecognizedWithinAGesture() {
        pinch(by: 0.3)
        XCTAssertEqual(lab.results.map(\.kind), [.pinchOut])
        pinch(by: 0.3, thenEnd: .cancelled)
        XCTAssertEqual(lab.results.count, 1)
        lab.clear()
        pad.magnify(delta: 0.5, phase: [])
        XCTAssertTrue(lab.results.isEmpty)
        pad.beginGesture()
        pad.rotate(degrees: 20, phase: [])
        pad.endGesture(phase: [])
        XCTAssertEqual(lab.results.map(\.kind), [.rotateCounterclockwise])
    }

    func testASystemSwipeHasOnlyADirection() {
        pad.swipe(deltaX: 1, deltaY: 0, phase: [])
        XCTAssertEqual(lab.results.first?.kind, .swipeLeft)
        XCTAssertEqual(lab.results.first?.magnitude, 0)
    }

    func testClearingOrChangingThresholdsInterruptsTheGesture() {
        pad.beginGesture()
        pad.magnify(delta: 0.3, phase: [])
        lab.clear()
        pad.endGesture(phase: [])
        XCTAssertTrue(lab.results.isEmpty)
        pad.beginGesture()
        pad.magnify(delta: 0.1, phase: [])
        lab.pinchPercent = 30
        lab.applyThresholds()
        pad.magnify(delta: 0.4, phase: [])
        pad.endGesture(phase: [])
        XCTAssertTrue(lab.results.isEmpty)
        XCTAssertFalse(lab.isTracking)
    }
}
