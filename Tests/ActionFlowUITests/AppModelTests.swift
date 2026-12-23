import XCTest
import ActionFlowCore
@testable import ActionFlowRuntime
@testable import ActionFlowUI

@MainActor
final class AppModelTests: XCTestCase {
    private var url: URL!
    private var model: AppModel!

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AppModelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        url = directory.appendingPathComponent("configuration.json")
        model = AppModel(configurationURL: url)
    }
    override func tearDown() async throws { model.shutdown() }

    private func saved() throws -> Configuration { try ConfigurationStore(url: url).load() }

    func testStartsPausedWithTranslatedExamples() {
        XCTAssertFalse(model.automationEnabled)
        XCTAssertFalse(model.allowsScripts)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.session.rules.map(\.name), AutomationRule.exampleRules.map { AppLocalization.text($0.name) })
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testAddingDuplicatingMovingAndDeletingRules() throws {
        let count = model.session.rules.count
        model.query.status = .enabled
        model.addRule()
        let added = try XCTUnwrap(model.selectedRule)
        XCTAssertFalse(added.enabled)
        XCTAssertFalse(model.isFiltering)
        model.duplicateRule(added)
        let copy = try XCTUnwrap(model.selectedRule)
        XCTAssertNotEqual(copy.id, added.id)
        XCTAssertEqual(try saved().rules.count, count + 2)
        model.moveRules(fromOffsets: [count + 1], toOffset: 0)
        XCTAssertEqual(try saved().rules.first?.id, copy.id)
        model.deleteRule(copy.id)
        XCTAssertEqual(model.selection, model.session.rules.first?.id)
        model.deleteRule(added.id)
        XCTAssertEqual(try saved().rules.count, count)
    }

    func testAnUnfinishedEditDoesNotReachTheEngine() throws {
        let id = model.session.rules[0].id
        model.setRule(id, enabled: true)
        XCTAssertEqual(model.engine.configuration.rules[0].enabled, true)
        let running = model.engine.configuration.rules[0]
        model.updateRule(id) { $0.trigger.modifiers = [] }
        XCTAssertEqual(model.engine.configuration.rules[0], running)
        model.save()
        XCTAssertEqual(model.engine.configuration.rules[0], running)
        XCTAssertEqual(try saved().rules[0], running)
        let message = AppLocalization.text(try XCTUnwrap(model.errorMessage))
        XCTAssertTrue(message.hasPrefix(AppLocalization.text("Not saved yet. Fix these issues, then save again:")), message)
    }

    func testTemplatesAreAddedDisabledWithNewIdentities() throws {
        let template = RuleTemplates.all[0]
        let count = model.session.rules.count
        model.addTemplate(template)
        model.addTemplate(template)
        let rules = try saved().rules
        XCTAssertEqual(rules.count, count + template.rules.count * 2)
        XCTAssertEqual(Set(rules.map(\.id)).count, rules.count)
        XCTAssertTrue(rules.allSatisfy { !$0.enabled })
        XCTAssertFalse(model.automationEnabled)
    }

    func testFilteringNeverChangesTheConfiguration() throws {
        let rules = model.session.rules
        model.query.status = .enabled
        XCTAssertTrue(model.filteredRules.isEmpty)
        XCTAssertNil(model.selection)
        model.clearFilters()
        model.query.group = "group not present"
        XCTAssertTrue(model.filteredRules.isEmpty)
        // The search finds what the list shows, in the interface language.
        for text in [AppLocalization.text(rules[0].trigger.summary), AppLocalization.text(rules[0].actions[0].kind.title)] {
            model.query = RuleQuery(text: text)
            XCTAssertTrue(model.filteredRules.contains { $0.id == rules[0].id }, text)
        }
        model.clearFilters()
        XCTAssertEqual(model.filteredRules, rules)
        XCTAssertFalse(model.session.hasUnsavedChanges)
    }

    func testConflicts() {
        func rule(_ name: String, key: UInt16) -> AutomationRule {
            AutomationRule(name: name, enabled: true, trigger: Trigger(keyCode: key, modifiers: [.control, .option]),
                           actions: [AutomationAction(.delay(seconds: 0))])
        }
        let rules = [rule("A", key: 123), rule("B", key: 123), rule("C", key: 124)]
        model.session.rules = rules
        XCTAssertEqual(model.conflictingRuleIDs, [rules[0].id, rules[1].id])
        XCTAssertEqual(model.rulesConflicting(with: rules[0].id).map(\.id), [rules[1].id])
        XCTAssertEqual(model.rulesConflicting(with: rules[2].id).map(\.id), [])
        model.setRule(rules[1].id, enabled: false)
        XCTAssertTrue(model.conflictingRuleIDs.isEmpty)
    }

    func testSleepPausesAutomationAndStoresThat() throws {
        model.automationEnabled = true
        XCTAssertTrue(try saved().automationEnabled)
        model.engine.handle(.willSleep)
        model.engine.handle(.didWake)
        XCTAssertFalse(model.automationEnabled)
        XCTAssertFalse(try saved().automationEnabled)
    }

    func testSleepKeepsAutomationOnIfAllowed() throws {
        model.resumesAfterInterruption = true
        model.automationEnabled = true
        model.engine.handle(.willSleep)
        model.engine.handle(.didWake)
        XCTAssertTrue(model.automationEnabled)
        XCTAssertTrue(try saved().automationEnabled)
    }

    func testRecoveryTurnsEverythingOff() throws {
        model.createSnapshot()
        let snapshot = try XCTUnwrap(model.session.snapshots.first)
        model.setRule(model.session.rules[0].id, enabled: true)
        model.automationEnabled = true
        model.allowsScripts = true
        model.restoreSnapshot(snapshot)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.engine.configuration.automationEnabled)
        XCTAssertFalse(model.allowsScripts)
        XCTAssertTrue(model.session.rules.allSatisfy { !$0.enabled })
        model.restoreBackup()
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.session.rules.allSatisfy { !$0.enabled })
        model.deleteSnapshot(snapshot)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.session.snapshots.isEmpty)
    }

    func testASecondInstanceCannotChangeOrRunAnything() throws {
        model.addRule()
        let bytes = try Data(contentsOf: url)
        let second = AppModel(configurationURL: url)
        defer { second.shutdown() }
        XCTAssertTrue(second.session.isReadOnly)
        XCTAssertNotNil(second.errorMessage)
        second.automationEnabled = true
        XCTAssertFalse(second.automationEnabled)
        second.runRule(AutomationRule(actions: [AutomationAction(.delay(seconds: 0))]))
        XCTAssertFalse(second.engine.isExecuting)
        second.restoreBackup()
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testMissingCapabilities() {
        let rule = AutomationRule(actions: [AutomationAction(.window(.leftHalf)), AutomationAction(.notification("test")),
                                            AutomationAction(.shellScript("exit 0"))])
        model.engine.permissions = PermissionState()
        XCTAssertEqual(model.engine.missingCapabilities(for: rule, automatic: true), AutomationCapability.allCases)
        model.engine.permissions = PermissionState(accessibility: true, notifications: true)
        model.allowsScripts = true
        XCTAssertEqual(model.engine.missingCapabilities(for: rule, automatic: false), [])
    }

    func testShutdownStoresPendingEdits() throws {
        model.session.rules[0].name = "Before quitting"
        model.shutdown()
        XCTAssertEqual(try saved().rules[0].name, "Before quitting")
        XCTAssertEqual(model.engine.interception, .blocked)
    }
}
