import XCTest
@testable import ActionFlowCore

/// The file format of actions must stay readable by every released version, which require all fields.
final class ActionFormatTests: XCTestCase {
    private let id = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!

    private func object(_ content: ActionContent) throws -> [String: Any] {
        let data = try JSONEncoder().encode(AutomationAction(content, id: id))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testEveryKindWritesEveryFieldAndRoundTrips() throws {
        let contents: [ActionContent] = [
            .window(.rightThird), .keyboardShortcut(keyCode: 7, modifiers: [.shift, .command]), .insertText("text"),
            .openURL("https://example.com"), .launchApp(bundleIdentifier: "com.example.App"), .delay(seconds: 2.5),
            .notification("note"), .shellScript("true"), .menuCommand(pathJSON: "not a path yet")
        ]
        XCTAssertEqual(contents.map(\.kind), ActionKind.allCases)
        for content in contents {
            XCTAssertEqual(Set(try object(content).keys),
                           ["id", "kind", "text", "keyCode", "modifiers", "windowOperation", "delaySeconds"])
            let action = AutomationAction(content, id: id)
            XCTAssertEqual(try JSONDecoder().decode(AutomationAction.self, from: JSONEncoder().encode(action)), action)
        }
    }

    func testUnusedFieldsKeepTheirReleasedDefaults() throws {
        let value = try object(.notification("note"))
        XCTAssertEqual(value["text"] as? String, "note")
        XCTAssertEqual(value["keyCode"] as? Int, 0)
        XCTAssertEqual(value["modifiers"] as? Int, 1 << 20)
        XCTAssertEqual(value["windowOperation"] as? String, "leftHalf")
        XCTAssertEqual(value["delaySeconds"] as? Double, 1)
    }

    func testStaleUnusedFieldsAreIgnored() throws {
        let json = """
        {"id":"\(id)","kind":"delay","text":"old text","keyCode":300,"modifiers":1,"windowOperation":"leftThird","delaySeconds":3}
        """
        XCTAssertEqual(try JSONDecoder().decode(AutomationAction.self, from: Data(json.utf8)), AutomationAction(.delay(seconds: 3), id: id))
    }

    func testDefaultContentMatchesItsKind() {
        for kind in ActionKind.allCases { XCTAssertEqual(ActionContent(defaultFor: kind).kind, kind) }
    }
}
