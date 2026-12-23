import XCTest
import ActionFlowCore
@testable import ActionFlowUI

/// CI runs the interface tests once per language with ACTIONFLOW_LANGUAGE.
final class LocalizationTests: XCTestCase {
    private var isChinese: Bool { AppLocalization.language == "zh-Hans" }

    func testTheTablesAreFound() {
        XCTAssertEqual(AppLocalization.text("Rules"), isChinese ? "规则" : "Rules")
        XCTAssertEqual(AppLocalization.text("Text by the user 12345"), "Text by the user 12345")
    }

    func testMessagesAreTranslatedWithTheirParts() {
        let validation = ValidationIssue(.action(0), "The execution plan has no actions.").message
        XCTAssertEqual(AppLocalization.text(validation) == validation.english, !isChinese)
        XCTAssertEqual(AppLocalization.text(Trigger(kind: .doubleShortcut, keyCode: 105, modifiers: .command).summary), "⌘F13 × 2")
        let keypad = AppLocalization.text(Trigger(keyCode: 71, modifiers: .command).summary)
        XCTAssertTrue(keypad.contains(AppLocalization.text("Clear")), keypad)
        let rule = ConfigurationIssue.rule(number: 2, id: UUID(), name: "规则 100%@", issue: ValidationIssue(.name, "Rules")).message
        XCTAssertTrue(AppLocalization.text(rule).contains("规则 100%@"))
    }

    func testBuiltInRulesAreTranslated() {
        for rule in AutomationRule.exampleRules + RuleTemplates.all.flatMap(\.rules) {
            XCTAssertEqual(rule.localized.name == rule.name, !isChinese, rule.name)
            XCTAssertEqual(rule.localized.actions.map(\.kind), rule.actions.map(\.kind))
            XCTAssertTrue(RuleValidator.isValid(rule.localized))
        }
    }
}
