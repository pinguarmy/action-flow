import Foundation
import XCTest
@testable import ActionFlowCore

final class ConfigurationValidationTests: XCTestCase {
    /// The parent directory is never created: content validation fails before `save` touches the disk.
    private func unwrittenStore() -> ConfigurationStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConfigurationValidationTests-\(UUID().uuidString)", isDirectory: true)
        return ConfigurationStore(url: directory.appendingPathComponent("configuration.json"))
    }

    private func assertSaveRejects(_ configuration: Configuration, with expected: ConfigurationStoreError,
                                   file: StaticString = #filePath, line: UInt = #line) {
        let store = unwrittenStore()
        XCTAssertThrowsError(try store.save(configuration), file: file, line: line) { error in
            XCTAssertEqual(error as? ConfigurationStoreError, expected, file: file, line: line)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path), file: file, line: line)
    }

    private func assertSaveRejects(_ configuration: Configuration, reporting errors: [String],
                                   file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try unwrittenStore().save(configuration), file: file, line: line) { error in
            XCTAssertEqual((error as? ConfigurationStoreError)?.message.english, errors.joined(separator: "\n"), file: file, line: line)
        }
    }

    func testValidConfigurationsHaveNoErrors() {
        XCTAssertEqual(configurationErrors(Configuration()), [])
        let enabled = Configuration(rules: [AutomationRule(name: "Valid", enabled: true)])
        XCTAssertEqual(configurationErrors(enabled), [])
        XCTAssertEqual(configurationErrors(Configuration(rules: [])), [])
    }

    func testEnabledRuleContentErrorsMatchSave() {
        let configuration = Configuration(rules: [AutomationRule(name: "", enabled: true)])
        let errors = configurationErrors(configuration)
        XCTAssertEqual(errors, ["Rule 1 (): Give this rule a name."])
        assertSaveRejects(configuration, reporting: errors)
    }

    func testDisabledRulesOnlyGetStructuralChecks() {
        let draft = Configuration(rules: [AutomationRule(name: "", enabled: false)])
        XCTAssertEqual(configurationErrors(draft), [])
        let oversized = Configuration(rules: [AutomationRule(name: String(repeating: "x", count: 257), enabled: false)])
        let errors = configurationErrors(oversized)
        XCTAssertEqual(errors.count, 1)
        XCTAssertTrue(errors[0].hasPrefix("Rule 1 ("))
        XCTAssertTrue(errors[0].hasSuffix("): Rule names cannot exceed 256 bytes."))
        assertSaveRejects(oversized, reporting: errors)
    }

    func testDuplicateRuleIdentifiers() {
        let id = UUID()
        let configuration = Configuration(rules: [AutomationRule(id: id, name: "One"), AutomationRule(id: id, name: "Two")])
        let errors = configurationErrors(configuration)
        XCTAssertEqual(errors, ["Rule identifiers must be unique."])
        assertSaveRejects(configuration, reporting: errors)
    }

    func testUnsupportedSchemaAndRuleLimitMessages() {
        let future = Configuration(schemaVersion: 3, rules: [])
        XCTAssertEqual(configurationErrors(future),
                       [ConfigurationStoreError.unsupportedSchema(3).errorDescription ?? ""])
        assertSaveRejects(future, with: .unsupportedSchema(3))
        // Every supported version validates; schema 0 is not a version.
        for version in Configuration.supportedSchemaVersions {
            XCTAssertEqual(configurationErrors(Configuration(schemaVersion: version, rules: [])), [])
        }
        assertSaveRejects(Configuration(schemaVersion: 0, rules: []), with: .unsupportedSchema(0))

        let tooMany = Configuration(rules: (0...RuleLimits.rules).map { AutomationRule(name: "Rule \($0)") })
        XCTAssertEqual(configurationErrors(tooMany),
                       ["A configuration cannot have more than 1000 rules."])
        assertSaveRejects(tooMany, with: .invalidConfiguration([.tooManyRules]))
    }
}
