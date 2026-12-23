import XCTest
@testable import ActionFlowCore

final class LocalizableMessageTests: XCTestCase {
    func testEnglishFillsPlaceholdersInOrder() {
        XCTAssertEqual(LocalizableMessage("Rule %lld (%@): 100%% %@", .number(1_234), .text("50%@"), .message("Done")).english,
                       "Rule 1234 (50%@): 100% Done")
        XCTAssertEqual(("100% literal" as LocalizableMessage).english, "100% literal")
        XCTAssertEqual(LocalizableMessage.verbatim("%@ %lld").english, "%@ %lld")
    }

    func testTranslationsMayReorderArgumentsAndNestedMessagesAreTranslated() {
        let table = ["%@ after %lld": "%2$lld 后 %1$@", "Stop": "停止"]
        let message = LocalizableMessage("%@ after %lld", .message("Stop"), .number(3))
        XCTAssertEqual(message.rendered { table[$0] ?? $0 }, "3 后 停止")
        XCTAssertEqual(message.english, "Stop after 3")
    }

    func testMissingArgumentsAndUnknownPlaceholdersStayVisible() {
        XCTAssertEqual(LocalizableMessage("%@ %@ %d %", .text("a")).english, "a %@ %d %")
    }

    func testJoined() {
        XCTAssertEqual(LocalizableMessage.joined([], separator: ", ").english, "")
        XCTAssertEqual(LocalizableMessage.joined(["a", "b", "c"], separator: "\n").english, "a\nb\nc")
    }

    func testIssueMessagesKeepTheFieldAndTheUnprefixedDetail() {
        let rule = AutomationRule(name: "Broken", enabled: true, trigger: Trigger(modifiers: [.shift]),
                                  actions: [AutomationAction(.window(.center)), AutomationAction(.openURL("file:///x"))])
        let issues = RuleValidator.issues(in: rule)
        XCTAssertEqual(issues.map(\.field), [.trigger, .action(1)])
        XCTAssertEqual(issues[1].detail.english, "Use an http, https, or mailto URL.")
        XCTAssertEqual(issues[1].message.english, "Action 2: Use an http, https, or mailto URL.")
        XCTAssertEqual(configurationErrors(Configuration(rules: [rule])).last, "Rule 1 (Broken): Action 2: Use an http, https, or mailto URL.")
    }
}
