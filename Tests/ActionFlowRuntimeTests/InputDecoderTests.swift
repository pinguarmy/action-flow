import ApplicationServices
import XCTest
import ActionFlowCore
@testable import ActionFlowRuntime

/// Events exist only in memory. Nothing is posted and no tap is created.
final class InputDecoderTests: XCTestCase {
    private var gestures = ScrollGestureDetector()

    private func makeEvent(_ type: CGEventType, flags: CGEventFlags = [], _ fields: [CGEventField: Int64] = [:]) throws -> CGEvent {
        let event = try XCTUnwrap(CGEvent(source: nil))
        event.type = type
        event.flags = flags
        for (field, value) in fields { event.setIntegerValueField(field, value: value) }
        return event
    }
    private func decode(_ event: CGEvent, as type: CGEventType? = nil) -> InputEvent? {
        InputDecoder.decode(type: type ?? event.type, event: event, appBundleIdentifier: "test.fixture", scrollGestures: &gestures)
    }

    func testKeyPresses() throws {
        let key = try makeEvent(.keyDown, flags: [.maskCommand, .maskAlternate, .maskControl, .maskShift, .maskAlphaShift, .maskSecondaryFn],
                                [.keyboardEventKeycode: 42])
        let decoded = try XCTUnwrap(decode(key))
        XCTAssertEqual(decoded.kind, .shortcut)
        XCTAssertEqual(decoded.keyCode, 42)
        XCTAssertEqual(decoded.modifiers, [.command, .option, .control, .shift])
        XCTAssertEqual(decoded.appBundleIdentifier, "test.fixture")
        XCTAssertFalse(decoded.isRepeat)

        key.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        XCTAssertEqual(decode(key)?.isRepeat, true)
        XCTAssertEqual(InputDecoder.decodeKey(event: key)?.keyCode, 42)
        key.setIntegerValueField(.eventSourceUserData, value: actionFlowEventMarker)
        XCTAssertNil(decode(key))
        XCTAssertNil(InputDecoder.decodeKey(event: key))
    }

    func testMouseButtons() throws {
        for (type, button) in [(CGEventType.leftMouseDown, Int64(0)), (.rightMouseDown, 1), (.otherMouseDown, 4)] {
            let event = try makeEvent(type, flags: .maskControl, [.mouseEventButtonNumber: button])
            let decoded = try XCTUnwrap(decode(event, as: type))
            XCTAssertEqual(decoded.kind, .mouseButton)
            XCTAssertEqual(decoded.mouseButton, Int(button))
            XCTAssertEqual(decoded.modifiers, .control)
            event.setIntegerValueField(.eventSourceUserData, value: actionFlowEventMarker)
            XCTAssertNil(decode(event, as: type))
        }
    }

    func testOtherEventsAreIgnored() throws {
        for type: CGEventType in [.keyUp, .flagsChanged, .mouseMoved, .leftMouseUp, .tapDisabledByTimeout] {
            XCTAssertNil(decode(try makeEvent(.null), as: type))
        }
    }

    private func scroll(_ values: [CGEventField: Double], _ fields: [CGEventField: Int64] = [:]) throws -> CGEvent {
        let event = try makeEvent(.scrollWheel, fields)
        let deltas: [CGEventField] = [.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis1,
                                      .scrollWheelEventFixedPtDeltaAxis2, .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2]
        for field in deltas { event.setDoubleValueField(field, value: 0) }
        // Setting wheel deltas also changes the point deltas, so those come last.
        for field in deltas { if let value = values[field] { event.setDoubleValueField(field, value: value) } }
        return event
    }

    func testEveryWheelNotchIsASeparateScroll() throws {
        for (vertical, horizontal, direction) in [(0.25, 0.0, ScrollDirection.up), (-0.25, 0, .down), (0, 0.25, .left), (0, -0.25, .right)] {
            let event = try scroll([.scrollWheelEventFixedPtDeltaAxis1: vertical, .scrollWheelEventFixedPtDeltaAxis2: horizontal])
            XCTAssertEqual(decode(event)?.scrollDirection, direction)
            XCTAssertEqual(decode(event)?.scrollDirection, direction)
        }
        XCTAssertEqual(decode(try scroll([.scrollWheelEventDeltaAxis2: -2]))?.scrollDirection, .right)
        XCTAssertNil(decode(try scroll([:])))
        XCTAssertNil(decode(try scroll([.scrollWheelEventFixedPtDeltaAxis1: 1], [.eventSourceUserData: actionFlowEventMarker])))
    }

    func testPointDeltasAreNotMixedWithWheelUnits() throws {
        let event = try scroll([.scrollWheelEventDeltaAxis2: -10, .scrollWheelEventPointDeltaAxis1: 1, .scrollWheelEventPointDeltaAxis2: 0])
        XCTAssertEqual(decode(event)?.scrollDirection, .up)
    }

    func testATrackpadGestureCountsOnce() throws {
        func sample(_ points: Double, phase: Int64, momentum: Int64 = 0) throws -> InputEvent? {
            decode(try scroll([.scrollWheelEventPointDeltaAxis1: points],
                              [.scrollWheelEventIsContinuous: 1, .scrollWheelEventScrollPhase: phase, .scrollWheelEventMomentumPhase: momentum]))
        }
        XCTAssertNil(try sample(0, phase: 128))
        XCTAssertNil(try sample(-10, phase: 1))
        XCTAssertNil(try sample(-15, phase: 2))
        XCTAssertEqual(try sample(-15, phase: 2)?.scrollDirection, .down)
        XCTAssertNil(try sample(-50, phase: 2))
        XCTAssertNil(try sample(0, phase: 4))
        XCTAssertNil(try sample(-80, phase: 0, momentum: 2))
        XCTAssertNil(try sample(20, phase: 1))
        XCTAssertEqual(try sample(20, phase: 2)?.scrollDirection, .up)
    }

    // MARK: Interception

    private let chord: (keyCode: UInt16, modifiers: ModifierKeys) = (123, [.control, .option])
    private func snapshot(allowed: Bool = true, pid: Int32? = 4242, bundle: String = " Com.Example.Target ",
                          rules: [AutomationRule]? = nil) -> InterceptionSnapshot {
        let rules = rules ?? [AutomationRule(enabled: true, trigger: Trigger(keyCode: chord.keyCode, modifiers: chord.modifiers), actions: [.delay()])]
        return InterceptionSnapshot(index: ShortcutInterceptionIndex(rules: rules), automaticExecutionAllowed: allowed,
                                    editorBundleIdentifier: "Io.ActionFlow.Test", frontmostProcessIdentifier: pid, frontmostBundleIdentifier: bundle)
    }

    func testInterceptionKeepsOnlyOwnedChords() {
        XCTAssertTrue(snapshot().consumes(keyCode: chord.keyCode, modifiers: chord.modifiers))
        XCTAssertFalse(snapshot().consumes(keyCode: 124, modifiers: chord.modifiers))
        XCTAssertFalse(snapshot().consumes(keyCode: chord.keyCode, modifiers: .control))
    }

    func testInterceptionLetsKeysThroughWheneverInDoubt() {
        for snapshot in [.blocked, snapshot(allowed: false), snapshot(bundle: "io.actionflow.TEST"), snapshot(pid: nil), snapshot(pid: 0),
                         snapshot(bundle: "  "), snapshot(rules: [])] {
            XCTAssertFalse(snapshot.consumes(keyCode: chord.keyCode, modifiers: chord.modifiers))
        }
    }
}
