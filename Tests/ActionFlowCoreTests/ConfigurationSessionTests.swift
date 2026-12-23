import XCTest
@testable import ActionFlowCore

@MainActor
final class ConfigurationSessionTests: XCTestCase {
    private func makeURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ConfigurationSession-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("configuration.json")
    }
    private func saved(_ url: URL) throws -> Configuration { try ConfigurationStore(url: url).load() }

    func testOpeningAndEditingAloneWriteNothing() async throws {
        let url = try makeURL()
        let session = ConfigurationSession(url: url)
        session.rules[0].name = "Edited"
        XCTAssertTrue(session.hasUnsavedChanges)
        XCTAssertNotEqual(session.applied.rules[0].name, "Edited")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        try session.commit()
        XCTAssertFalse(session.hasUnsavedChanges)
        XCTAssertEqual(session.applied, try saved(url))
        XCTAssertEqual(session.applied.rules[0].name, "Edited")
    }

    func testAnUnfinishedRuleKeepsItsAppliedVersionWithoutBlockingOthers() async throws {
        let url = try makeURL()
        let session = ConfigurationSession(url: url)
        session.rules[0].enabled = true
        try session.commit()
        let running = session.applied.rules[0]

        session.rules[0].trigger.modifiers = []
        session.rules[1].name = "Other rule"
        try session.commit()
        XCTAssertEqual(session.applied.rules[0], running)
        XCTAssertEqual(session.applied.rules[1].name, "Other rule")
        XCTAssertEqual(try saved(url), session.applied)
        XCTAssertEqual(session.issues.count, 1)
        guard case .rule(1, running.id, _, let issue)? = session.issues.first else { return XCTFail("Unexpected issue") }
        XCTAssertEqual(issue.field, .trigger)
        XCTAssertTrue(session.hasUnsavedChanges)

        // Automation can still be paused, and disabling the unfinished rule stores it as a draft.
        try session.set(\.automationEnabled, to: true)
        try session.set(\.automationEnabled, to: false)
        XCTAssertFalse(try saved(url).automationEnabled)
        XCTAssertTrue(session.hasUnsavedChanges)
        session.rules[0].enabled = false
        try session.commit()
        XCTAssertTrue(session.issues.isEmpty)
        XCTAssertEqual(try saved(url).rules, session.rules)
    }

    func testTakingAnUnfinishedEditBackClearsItsIssues() async throws {
        var rule = AutomationRule.exampleRules[0]
        rule.enabled = true
        let session = ConfigurationSession(url: try makeURL(), initialRules: [rule])
        XCTAssertEqual(session.rules, [rule])
        session.rules[0].trigger.modifiers = []
        try session.commit()
        XCTAssertFalse(session.issues.isEmpty)
        session.rules[0] = rule
        XCTAssertTrue(session.issues.isEmpty)
        XCTAssertFalse(session.hasUnsavedChanges)
    }

    func testProblemsOfTheWholeConfigurationAreReportedAndStoreNothing() async throws {
        let url = try makeURL()
        let session = ConfigurationSession(url: url)
        session.rules.append(session.rules[0])
        try session.commit()
        XCTAssertEqual(session.issues, [.duplicateRuleIdentifiers])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testEditsAreStoredAfterAPause() async throws {
        let url = try makeURL()
        let session = ConfigurationSession(url: url, commitDelay: .milliseconds(50))
        session.rules[0].name = "Autosaved"
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        for _ in 0..<200 where session.hasUnsavedChanges { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(try saved(url).rules[0].name, "Autosaved")
    }

    func testClosingStoresPendingEditsOnceAndReleasesTheLease() async throws {
        let url = try makeURL()
        let session = ConfigurationSession(url: url)
        session.rules[0].name = "Before quitting"
        session.close()
        session.close()
        XCTAssertEqual(try saved(url).rules[0].name, "Before quitting")
        XCTAssertTrue(session.isReadOnly)
        let next = ConfigurationSession(url: url)
        XCTAssertEqual(next.access, .writable)
    }

    func testASecondSessionIsReadOnlyAndInert() async throws {
        let url = try makeURL()
        var configuration = Configuration()
        configuration.automationEnabled = true
        configuration.rules[0].enabled = true
        try ConfigurationStore(url: url).save(configuration)
        let first = ConfigurationSession(url: url)
        let bytes = try Data(contentsOf: url)
        let second = ConfigurationSession(url: url)
        XCTAssertTrue(second.isReadOnly)
        XCTAssertNotNil(second.openingError)
        XCTAssertFalse(second.applied.automationEnabled)
        XCTAssertTrue(second.applied.rules.allSatisfy { !$0.enabled })
        second.rules[0].name = "Must not be written"
        XCTAssertThrowsError(try second.commit()) { XCTAssertEqual($0 as? ConfigurationSessionError, .readOnly) }
        XCTAssertThrowsError(try second.set(\.automationEnabled, to: true))
        XCTAssertFalse(second.applied.automationEnabled)
        XCTAssertThrowsError(try second.append([AutomationRule()]))
        XCTAssertThrowsError(try second.restoreBackup())
        XCTAssertThrowsError(try second.deleteSnapshot(id: UUID().uuidString))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        withExtendedLifetime(first) {}
    }

    func testAnUnreadableFileIsNeverOverwrittenButCanBeRecovered() async throws {
        let url = try makeURL()
        let store = ConfigurationStore(url: url)
        try store.save(Configuration(rules: [AutomationRule(name: "Backed up", enabled: true)]))
        try store.save(Configuration(rules: []))
        let damaged = Data("{\"schemaVersion\":2,".utf8)
        try damaged.write(to: url)
        let session = ConfigurationSession(url: url)
        XCTAssertEqual(session.access, .unavailable(.unreadable))
        XCTAssertThrowsError(try session.commit()) { XCTAssertEqual($0 as? ConfigurationSessionError, .unreadable) }
        XCTAssertEqual(try Data(contentsOf: url), damaged)
        let preserved = try XCTUnwrap(try session.restoreBackup())
        XCTAssertEqual(try Data(contentsOf: preserved), damaged)
        XCTAssertEqual(session.access, .writable)
        XCTAssertEqual(session.rules.map(\.name), ["Backed up"])
        XCTAssertFalse(session.rules[0].enabled)
    }

    func testAFailedRestoreLeavesAutomationOffAndTheFileAlone() async throws {
        let url = try makeURL()
        let session = ConfigurationSession(url: url)
        try session.set(\.automationEnabled, to: true)
        try session.set(\.allowScripts, to: true)
        let bytes = try Data(contentsOf: url)
        try Data("not a backup".utf8).write(to: url.appendingPathExtension("backup"))
        XCTAssertThrowsError(try session.restoreBackup())
        XCTAssertFalse(session.applied.automationEnabled)
        XCTAssertFalse(session.applied.allowScripts)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        // Turning automation on again stores it.
        try session.set(\.automationEnabled, to: true)
        XCTAssertEqual(try saved(url), session.applied)
    }

    func testAFailedWriteTurnsAutomationOff() async throws {
        let url = try makeURL()
        let session = ConfigurationSession(url: url)
        try session.set(\.automationEnabled, to: true)
        var applied: [Bool] = []
        session.onAppliedChange = { applied.append($0.automationEnabled) }
        let future = Data("{\"schemaVersion\":999}".utf8)
        try future.write(to: url)
        session.rules[0].name = "Cannot be stored"
        XCTAssertThrowsError(try session.commit())
        XCTAssertEqual(applied, [false])
        XCTAssertEqual(try Data(contentsOf: url), future)
        XCTAssertEqual(session.rules[0].name, "Cannot be stored")
    }

    func testBackupRotationKeepsTheStartOfTheSessionAndTheStateBeforeAnImport() async throws {
        let url = try makeURL()
        let backup = url.appendingPathExtension("backup")
        try ConfigurationStore(url: url).save(Configuration())
        let session = ConfigurationSession(url: url)
        let atStart = try Data(contentsOf: url)
        session.rules[0].name = "First edit"
        try session.commit()
        XCTAssertEqual(try Data(contentsOf: backup), atStart)
        session.rules[0].name = "Second edit"
        try session.commit()
        XCTAssertEqual(try Data(contentsOf: backup), atStart)
        let beforeImport = try Data(contentsOf: url)
        try session.commit()
        try session.append([AutomationRule(name: "Imported")])
        XCTAssertEqual(try Data(contentsOf: backup), beforeImport)
        XCTAssertEqual(try saved(url).rules, session.rules)
    }

    func testAppendingKeepsUnfinishedEdits() async throws {
        let session = ConfigurationSession(url: try makeURL())
        session.rules[0].enabled = true
        try session.commit()
        session.rules[0].name = ""
        try session.append([AutomationRule(name: "Added")])
        XCTAssertEqual(session.rules[0].name, "")
        XCTAssertNotEqual(session.applied.rules[0].name, "")
        XCTAssertEqual(session.applied.rules.last?.name, "Added")
    }

    func testReadRulesAreDisabledWithUniqueIdentities() async throws {
        let session = ConfigurationSession(url: try makeURL())
        let source = try makeURL()
        var configuration = Configuration(rules: session.rules)
        for index in configuration.rules.indices { configuration.rules[index].enabled = true }
        try ConfigurationStore(url: source).save(configuration)
        let read = try session.readRules(from: source)
        XCTAssertEqual(read.map(\.name), session.rules.map(\.name))
        XCTAssertTrue(read.allSatisfy { !$0.enabled })
        XCTAssertTrue(Set(read.map(\.id)).isDisjoint(with: session.rules.map(\.id)))
        XCTAssertEqual(session.rules.count, configuration.rules.count)
    }

    func testSnapshotsAreCreatedRestoredAndDeleted() async throws {
        let url = try makeURL()
        let session = ConfigurationSession(url: url)
        session.rules[0].name = "In the snapshot"
        try session.createSnapshot()
        let snapshot = try XCTUnwrap(session.snapshots.first)
        session.rules[0].name = "Later"
        try session.commit()
        let replaced = try Data(contentsOf: url)
        let preserved = try XCTUnwrap(try session.restoreSnapshot(id: snapshot.id))
        XCTAssertEqual(try Data(contentsOf: preserved), replaced)
        XCTAssertEqual(session.rules[0].name, "In the snapshot")
        XCTAssertFalse(session.hasUnsavedChanges)
        try session.deleteSnapshot(id: snapshot.id)
        XCTAssertTrue(session.snapshots.isEmpty)
    }
}
