import ApplicationServices
import XCTest
@testable import ActionFlowRuntime

final class FocusTests: XCTestCase {
    func testTheForegroundAppMustStayTheSame() throws {
        var context = FocusContext(initialProcessIdentifier: 101)
        XCTAssertEqual(try context.validate(currentProcessIdentifier: 101), 101)
        XCTAssertThrowsError(try context.validate(currentProcessIdentifier: 202)) { XCTAssertEqual($0 as? FocusContextError, .changed) }
        XCTAssertThrowsError(try context.validate(currentProcessIdentifier: nil)) { XCTAssertEqual($0 as? FocusContextError, .unavailable) }
        for (initial, current) in [(nil, 101), (0, 0)] as [(pid_t?, pid_t)] {
            XCTAssertThrowsError(try FocusContext(initialProcessIdentifier: initial).validate(currentProcessIdentifier: current)) {
                XCTAssertEqual($0 as? FocusContextError, .unavailable)
            }
        }
        XCTAssertThrowsError(try context.acceptSuccessfulLaunch(processIdentifier: 202, currentProcessIdentifier: 303)) {
            XCTAssertEqual($0 as? FocusContextError, .launchNotFrontmost)
        }
        XCTAssertEqual(context.expectedProcessIdentifier, 101)
        try context.acceptSuccessfulLaunch(processIdentifier: 202, currentProcessIdentifier: 202)
        XCTAssertEqual(try context.validate(currentProcessIdentifier: 202), 202)
    }

    /// The elements are only identity tokens. No app is queried.
    @AccessibilityActor
    func testTheFocusedElementMustStayTheSame() async throws {
        let first = AXUIElementCreateApplication(123_451)
        let other = AXUIElementCreateApplication(123_452)
        var current: AXUIElement? = first
        func read() throws -> AXUIElement {
            guard let current else { throw FocusedElementError.changed }
            return current
        }
        let element = try FocusedElementGuard(current: read)
        try element.validate()
        current = AXUIElementCreateApplication(123_451)
        try element.validate()
        current = other
        XCTAssertThrowsError(try element.validate()) {
            XCTAssertEqual($0 as? FocusedElementError, .changed)
            XCTAssertFalse($0.localizedDescription.contains("12345"))
        }
        // The next action captures the element focused then.
        try FocusedElementGuard(current: read).validate()
        XCTAssertThrowsError(try FocusedElementGuard(captured: first, current: read).validate())
        current = nil
        XCTAssertThrowsError(try element.validate()) { XCTAssertEqual($0 as? FocusedElementError, .unavailable) }
        XCTAssertThrowsError(try FocusedElementGuard(current: read)) { XCTAssertEqual($0 as? FocusedElementError, .unavailable) }
    }
}
