import XCTest
import ActionFlowCore
@testable import ActionFlowRuntime

/// Drives the engine with synthetic events, a synthetic session and a synthetic foreground app.
@MainActor
final class AutomationEngineTests: XCTestCase {
    private var engine: AutomationEngine!
    private let isSessionActive = Locked(true)
    private let frontmost = Locked(ExecutionContext(processIdentifier: 101, bundleIdentifier: "com.example.first"))

    override func setUp() async throws {
        let isSessionActive = isSessionActive, frontmost = frontmost
        engine = AutomationEngine(desktop: DesktopSession(probe: { isSessionActive.value }), frontmostApplication: { frontmost.value })
    }
    override func tearDown() async throws { engine.shutdown() }

    private func rule(_ name: String, key: UInt16, seconds: Double = 0) -> AutomationRule {
        AutomationRule(name: name, enabled: true, trigger: Trigger(keyCode: key, modifiers: [.control, .option]), actions: [.delay(seconds)])
    }
    private func configure(_ rules: [AutomationRule], automation: Bool = true, resumes: Bool = false) {
        engine.apply(Configuration(rules: rules, automationEnabled: automation, resumeAfterInterruption: resumes))
    }
    private func press(_ key: UInt16) { engine.handle(InputEvent(keyCode: key, modifiers: [.control, .option])) }
    private var messages: [String] { engine.activity.reversed().map { "\($0.ruleName): \($0.message.english)" } }

    func testATriggeredRuleRunsAndIsRecorded() async throws {
        configure([rule("First", key: 1)])
        press(2)
        press(1)
        XCTAssertTrue(engine.isExecuting)
        try await waitUntil("the rule finished") { !engine.isExecuting }
        XCTAssertEqual(messages, ["First: Completed 1 action."])
        XCTAssertEqual(engine.activity.first?.success, true)
        XCTAssertEqual(engine.activity.first?.progress?.completedActions, 1)
        XCTAssertNil(engine.progress)
    }

    func testNothingRunsWhilePausedInTheEditorOrWhenLocked() async throws {
        configure([rule("First", key: 1)], automation: false)
        press(1)
        configure([rule("First", key: 1)])
        frontmost.value.bundleIdentifier = AppIdentity.bundleIdentifier.lowercased()
        press(1)
        frontmost.value.bundleIdentifier = "com.example.first"
        engine.startRecordingShortcut { _, _ in }
        press(1)
        engine.stopRecordingShortcut()
        isSessionActive.value = false
        // The answer is remembered for a moment.
        try await Task.sleep(for: .milliseconds(300))
        press(1)
        XCTAssertFalse(engine.isExecuting)
        XCTAssertEqual(messages, [])
    }

    func testRulesQueueBehindARunningChainAndDropsAreRecordedOnce() async throws {
        configure([rule("Long", key: 1, seconds: 0.4), rule("Queued", key: 2), rule("Elsewhere", key: 3)])
        press(1)
        press(2)
        // Cooldown is 0.25 seconds. Triggers after it are dropped because the rule already waits.
        for _ in 0..<2 {
            try await Task.sleep(for: .milliseconds(5))
            press(2)
        }
        frontmost.value = ExecutionContext(processIdentifier: 202, bundleIdentifier: "com.example.second")
        press(3)
        frontmost.value = ExecutionContext(processIdentifier: 101, bundleIdentifier: "com.example.first")
        try await waitUntil("everything finished") { !engine.isExecuting }
        XCTAssertEqual(messages, ["Long: Completed 1 action.", "Queued: Completed 1 action.",
                                  "Elsewhere: Skipped: the active app changed while the rule was waiting. No actions were run."])
    }

    func testPausingStopsTheRunningChain() async throws {
        configure([rule("Long", key: 1, seconds: 20)])
        press(1)
        configure([rule("Long", key: 1, seconds: 20)], automation: false)
        try await waitUntil("the chain stopped") { !engine.isExecuting }
        XCTAssertEqual(messages, ["Long: Stopped before the remaining actions ran."])
    }

    func testWithdrawingScriptPermissionStopsTheRunningChain() async throws {
        let script = AutomationRule(name: "Script", enabled: true, trigger: Trigger(keyCode: 1, modifiers: [.control, .option]),
                                    actions: [AutomationAction(.shellScript("/bin/sleep 20"))])
        engine.apply(Configuration(rules: [script], automationEnabled: true, allowScripts: true))
        press(1)
        XCTAssertTrue(engine.isExecuting)
        engine.apply(Configuration(rules: [script], automationEnabled: true))
        try await waitUntil("the chain stopped") { !engine.isExecuting }
        XCTAssertEqual(engine.activity.first?.success, false)
    }

    func testMissingPermissionsPreventTheRun() {
        let window = AutomationRule(name: "Window", enabled: true, trigger: Trigger(keyCode: 1, modifiers: [.control, .option]),
                                    actions: [AutomationAction(.window(.leftHalf))])
        configure([window])
        engine.permissions = PermissionState(inputMonitoring: false)
        press(1)
        XCTAssertFalse(engine.isExecuting)
        XCTAssertEqual(messages, ["Window: Skipped: missing Accessibility. No actions were run."])
    }

    func testSleepAsksForAPauseByDefault() {
        var interruptions = 0
        engine.onInterruption = { interruptions += 1 }
        configure([rule("First", key: 1)], automation: false)
        engine.handle(.willSleep)
        engine.handle(.didWake)
        XCTAssertEqual(interruptions, 0)
        configure([rule("First", key: 1)])
        engine.handle(.willSleep)
        XCTAssertEqual(interruptions, 1)
        XCTAssertFalse(engine.interception.automaticExecutionAllowed)
    }

    func testAutomationContinuesAfterSleepIfAllowed() async throws {
        engine.onInterruption = { XCTFail("Asked for a pause") }
        configure([rule("Long", key: 1, seconds: 20), rule("Short", key: 2)], resumes: true)
        press(1)
        engine.handle(.willSleep)
        press(2)
        // Waking up does not end the suspension while another user is active.
        engine.handle(.sessionResigned)
        engine.handle(.didWake)
        press(2)
        try await waitUntil("the chain stopped") { !engine.isExecuting }
        XCTAssertEqual(messages, ["Long: Stopped before the remaining actions ran."])
        engine.handle(.sessionBecameActive)
        press(2)
        try await waitUntil("the rule finished") { !engine.isExecuting }
        XCTAssertEqual(messages.last, "Short: Completed 1 action.")
    }

    func testInterestAndInterceptionFollowTheConfiguration() {
        var scroll = AutomationRule(enabled: true, trigger: Trigger(kind: .scroll, scrollDirection: .down), actions: [.delay()])
        configure([scroll])
        XCTAssertEqual(engine.interest, [.scroll])
        scroll.enabled = false
        configure([scroll])
        XCTAssertEqual(engine.interest, [])

        var shortcut = rule("First", key: 1)
        configure([shortcut])
        XCTAssertEqual(engine.interest, [.keyboard, .shortcutInterception])
        XCTAssertTrue(engine.interception.consumes(keyCode: 1, modifiers: [.control, .option]))
        engine.startRecordingShortcut { _, _ in }
        XCTAssertFalse(engine.interception.automaticExecutionAllowed)
        engine.stopRecordingShortcut()
        XCTAssertTrue(engine.interception.automaticExecutionAllowed)
        configure([shortcut], automation: false)
        XCTAssertFalse(engine.interception.automaticExecutionAllowed)
        shortcut.trigger.passThrough = true
        configure([shortcut])
        XCTAssertEqual(engine.interest, [.keyboard])
        XCTAssertTrue(engine.interception.index.isEmpty)
        engine.shutdown()
        XCTAssertEqual(engine.interception, .blocked)
    }

    func testTheActivityListIsBounded() {
        for index in 0..<(AutomationEngine.activityCapacity + 5) {
            engine.record(ActivityEntry(ruleName: "\(index)", message: "Completed 1 action.", success: true))
        }
        XCTAssertEqual(engine.activity.count, AutomationEngine.activityCapacity)
        XCTAssertEqual(engine.activity.first?.ruleName, "\(AutomationEngine.activityCapacity + 4)")
        engine.clearActivity()
        XCTAssertTrue(engine.activity.isEmpty)
    }
}
