import Foundation
import XCTest
@testable import ActionFlowCore

final class ActionPreflightTests: XCTestCase {
    private func errors(_ content: ActionContent) -> [String] { chainErrors([AutomationAction(content)]) }

    func testChainCountsAndUniqueIdentifiers() {
        XCTAssertEqual(chainErrors([]), ["Add at least one action."])
        let action = AutomationAction(.delay(seconds: 0))
        XCTAssertTrue(chainErrors([action, action]).contains("Action identifiers must be unique within a rule."))
        XCTAssertTrue(chainErrors((0..<64).map { _ in AutomationAction(.delay(seconds: 0)) }).isEmpty)
        XCTAssertTrue(chainErrors((0..<65).map { _ in AutomationAction(.delay(seconds: 0)) })
            .contains("A rule cannot have more than 64 actions."))
    }

    func testInsertedTextUsesUTF16UnitsAndChecksSingleCharacterSize() {
        let utf16LimitMessage = "Inserted text is limited to 16,384 UTF-16 units."
        // Byte/unit limits remain independent of the stricter execution budget.
        XCTAssertFalse(errors(.insertText(String(repeating: "a", count: 16_384))).contains(where: { $0.contains(utf16LimitMessage) }))
        XCTAssertTrue(errors(.insertText(String(repeating: "a", count: 16_385))).contains(where: { $0.contains(utf16LimitMessage) }))
        XCTAssertFalse(errors(.insertText(String(repeating: "😀", count: 8_192))).contains(where: { $0.contains(utf16LimitMessage) }))
        XCTAssertFalse(errors(.insertText(String(repeating: "😀", count: 8_193))).isEmpty)
        let oversizedGrapheme = "a" + String(repeating: "\u{0301}", count: 256)
        XCTAssertEqual(oversizedGrapheme.count, 1)
        XCTAssertTrue(errors(.insertText(oversizedGrapheme)).contains(where: { $0.contains("256 UTF-16") }))
    }

    func testScriptAndNotificationByteLimitsIncludeMultibyteText() {
        XCTAssertTrue(errors(.shellScript(String(repeating: "x", count: 16_384))).isEmpty)
        XCTAssertFalse(errors(.shellScript(String(repeating: "x", count: 16_385))).isEmpty)
        XCTAssertTrue(errors(.notification(String(repeating: "x", count: 4_096))).isEmpty)
        XCTAssertFalse(errors(.notification(String(repeating: "x", count: 4_097))).isEmpty)
        XCTAssertFalse(errors(.notification(String(repeating: "中", count: 1_366))).isEmpty)
        XCTAssertFalse(errors(.shellScript(String(repeating: "中", count: 5_462))).isEmpty)
        for content in [ActionContent.insertText, ActionContent.notification, ActionContent.shellScript] {
            XCTAssertFalse(errors(content(" \n")).isEmpty)
            XCTAssertTrue(errors(content("secret\0payload")).contains("Action 1: Action text cannot contain NUL characters."))
        }
    }

    func testURLLimitsAndExistingMailtoSemantics() {
        let prefix = "https://example.com/"
        XCTAssertTrue(errors(.openURL(prefix + String(repeating: "x", count: 8_192 - prefix.utf8.count))).isEmpty)
        XCTAssertFalse(errors(.openURL(prefix + String(repeating: "x", count: 8_193 - prefix.utf8.count))).isEmpty)
        for value in ["MAILTO:person@example.com", "MailTo:person%40example.com?subject=hello", "http://localhost:8080"] {
            XCTAssertTrue(errors(.openURL(value)).isEmpty)
        }
        for value in ["mailto:?subject=hello", "mailto:person%0A@example.com", "file:///private/secret", "javascript:secret", "https://"] {
            XCTAssertFalse(errors(.openURL(value)).isEmpty)
        }
    }

    func testBundleIdentifierLimitAndShortcutValidation() {
        let prefix = "com."
        XCTAssertTrue(errors(.launchApp(bundleIdentifier: prefix + String(repeating: "x", count: 255 - prefix.count))).isEmpty)
        XCTAssertFalse(errors(.launchApp(bundleIdentifier: prefix + String(repeating: "x", count: 256 - prefix.count))).isEmpty)
        for value in ["", "com..app", "com.app/secret", " com.app"] { XCTAssertFalse(errors(.launchApp(bundleIdentifier: value)).isEmpty) }
        let unsafe = AutomationAction(.keyboardShortcut(keyCode: 128, modifiers: [.shift]))
        let unsafeErrors = chainErrors([unsafe])
        XCTAssertTrue(unsafeErrors.contains("Action 1: Key code must be between 0 and 127."))
        XCTAssertTrue(unsafeErrors.contains(where: { $0.contains("Command, Option, or Control") }))
        XCTAssertFalse(chainErrors([AutomationAction(.keyboardShortcut(keyCode: 0, modifiers: [.command, ModifierKeys(rawValue: 1)]))]).isEmpty)
    }

    func testDelayLimitsTotalAndNonFiniteValues() {
        for value in [0.0, 60] {
            XCTAssertTrue(chainErrors([AutomationAction(.delay(seconds: value))]).isEmpty)
        }
        for value in [-1.0, 61, Double.nan, .infinity] {
            XCTAssertTrue(chainErrors([AutomationAction(.delay(seconds: value))])
                .contains("Action 1: Wait time must be between 0 and 60 seconds."))
        }
        let two = (0..<2).map { _ in AutomationAction(.delay(seconds: 60)) }
        XCTAssertEqual(chainErrors(two), ["Planned waits and text insertion exceed the 119-second execution budget."])
        XCTAssertTrue(chainErrors(two + [AutomationAction(.delay(seconds: 0.1))])
            .contains("Total wait time cannot exceed 120 seconds."))
    }

    func testSharedTimingConstantsAndDelayBudgetBoundary() {
        XCTAssertEqual(RuleLimits.chainSeconds, 120)
        XCTAssertEqual(RuleLimits.plannedSeconds, 119)
        XCTAssertEqual(RuleLimits.textCharacterPauseSeconds, 0.012)
        let boundary = [AutomationAction(.delay(seconds: 60)),
                        AutomationAction(.delay(seconds: 59))]
        XCTAssertTrue(chainErrors(boundary).isEmpty)
        let exceeded = [AutomationAction(.delay(seconds: 60)),
                        AutomationAction(.delay(seconds: 59.001))]
        XCTAssertEqual(chainErrors(exceeded), ["Planned waits and text insertion exceed the 119-second execution budget."])
    }

    func testTextBudgetCountsCharactersRatherThanUTF16OrUTF8() {
        let budgetMessage = "Planned waits and text insertion exceed the 119-second execution budget."
        XCTAssertTrue(errors(.insertText(String(repeating: "a", count: 4_958))).isEmpty)
        XCTAssertEqual(errors(.insertText(String(repeating: "a", count: 4_959))), [budgetMessage])
        // Four extended graphemes with different UTF-16 and UTF-8 lengths.
        let mixed = "a😀👩‍💻e\u{0301}"
        XCTAssertEqual(mixed.count, 4)
        let accepted = String(repeating: mixed, count: 1_000)
        XCTAssertLessThan(accepted.utf16.count, RuleLimits.insertedTextUTF16Units)
        XCTAssertTrue(errors(.insertText(accepted)).isEmpty)
        let rejected = String(repeating: mixed, count: 1_240)
        XCTAssertLessThan(rejected.utf16.count, RuleLimits.insertedTextUTF16Units)
        XCTAssertEqual(errors(.insertText(rejected)), [budgetMessage])
    }

    func testMixedWaitsAndTextShareOneBudgetAndErrorsRemainRedacted() throws {
        let payload = "SENTINEL_PRIVATE_INSERTION"
        let text = String(repeating: payload, count: 20)
        let textDuration = Double(text.count) * 2 * RuleLimits.textCharacterPauseSeconds
        let allowed = [AutomationAction(.delay(seconds: 60)),
                       AutomationAction(.insertText(text)),
                       AutomationAction(.delay(seconds: 58 - textDuration))]
        XCTAssertTrue(chainErrors(allowed).isEmpty)
        let rejected = allowed + [AutomationAction(.delay(seconds: 1.1))]
        let errors = chainErrors(rejected)
        XCTAssertEqual(errors, ["Planned waits and text insertion exceed the 119-second execution budget."])
        let plan = ExecutionPlan(rule: AutomationRule(actions: rejected))
        XCTAssertTrue(plan.issues.map(\.message.english).contains(errors[0]))
        let encoded = try XCTUnwrap(String(data: JSONEncoder().encode(plan), encoding: .utf8))
        XCTAssertFalse(encoded.contains(payload))
    }

    func testLaterInvalidActionsAreReportedBeforeExecutionAndValidatorUsesSameChecks() {
        let actions = [AutomationAction(.window(.leftHalf)), AutomationAction(.insertText(String(repeating: "x", count: 16_385))),
                       AutomationAction(.delay(seconds: 61))]
        let result = chainErrors(actions)
        XCTAssertTrue(result.contains(where: { $0.hasPrefix("Action 2:") }))
        XCTAssertTrue(result.contains(where: { $0.hasPrefix("Action 3:") }))
        let rule = AutomationRule(actions: actions)
        XCTAssertTrue(Set(result).isSubset(of: Set(ruleErrors(rule))))
    }

    func testDisabledDraftStorageRemainsStructuralOnly() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("GFPreflight-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigurationStore(url: directory.appendingPathComponent("configuration.json"))
        var rule = AutomationRule(actions: [AutomationAction(.insertText(String(repeating: "x", count: 20_000))),
                                           AutomationAction(.delay(seconds: 61))])
        XCTAssertFalse(ruleErrors(rule).isEmpty)
        try store.save(Configuration(rules: [rule]))
        XCTAssertEqual(try store.load().rules, [rule])
        rule.enabled = true
        XCTAssertThrowsError(try store.save(Configuration(rules: [rule])))
    }

    func testExecutionPlanHasOneBasedOrderAndNeverIncludesSensitivePayloads() throws {
        let secret = "SENTINEL_PRIVATE_PAYLOAD"
        let actions = [AutomationAction(.shellScript("echo \(secret)")),
                       AutomationAction(.insertText(secret)),
                       AutomationAction(.openURL("https://example.com/\(secret)")),
                       AutomationAction(.launchApp(bundleIdentifier: "com.example.\(secret)")),
                       AutomationAction(.notification(secret)),
                       AutomationAction(.delay(seconds: 0.25))]
        let rule = AutomationRule(name: secret, group: secret, actions: actions)
        let plan = ExecutionPlan(rule: rule)
        XCTAssertEqual(plan.steps.map(\.index), Array(1...actions.count))
        XCTAssertEqual(plan.steps.map(\.kind), actions.map(\.kind))
        XCTAssertEqual(plan.requiredCapabilities, AutomationCapability.allCases)
        XCTAssertEqual(plan.totalDelaySeconds, 0.25)
        XCTAssertTrue(plan.issues.isEmpty)
        let data = try JSONEncoder().encode(plan)
        let encoded = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(encoded.contains(secret))
        XCTAssertFalse(encoded.contains("https://example.com"))
        XCTAssertFalse(encoded.contains("com.example"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["steps", "requiredCapabilities", "validationErrors", "totalDelaySeconds"])
        let step = try XCTUnwrap((object["steps"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(step.keys), ["index", "kind", "title", "summary"])
        XCTAssertEqual(step["title"] as? String, "Run shell script")
        XCTAssertEqual(step["summary"] as? String, "Run a shell script with 29 UTF-8 bytes. Script contents are hidden.")
    }

    func testInvalidExecutionPlanIsRedactedAndJSONEncodable() throws {
        let secret = "SENTINEL_PRIVATE_PAYLOAD"
        let rule = AutomationRule(name: "", actions: [AutomationAction(.openURL("file:///\(secret)")),
                                                     AutomationAction(.delay(seconds: .nan)),
                                                     AutomationAction(.delay(seconds: 61)),
                                                     AutomationAction(.delay(seconds: 0.5))])
        let plan = ExecutionPlan(rule: rule)
        XCTAssertFalse(plan.issues.isEmpty)
        XCTAssertEqual(plan.totalDelaySeconds, 0.5)
        XCTAssertTrue(plan.totalDelaySeconds.isFinite)
        let encoded = try XCTUnwrap(String(data: JSONEncoder().encode(plan), encoding: .utf8))
        XCTAssertFalse(encoded.contains(secret))
        XCTAssertFalse(encoded.contains("file:///"))
    }
}
