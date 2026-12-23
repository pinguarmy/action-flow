import XCTest
import ActionFlowCore
@testable import ActionFlowRuntime

/// Only delays and harmless scripts run. Everything else is stopped before it could affect the desktop.
@MainActor
final class ActionExecutorTests: XCTestCase {
    private func makeExecutor(foreground: pid_t? = 101) -> ActionExecutor {
        ActionExecutor(isSessionAvailable: { true }, foregroundProcessIdentifier: { foreground })
    }
    private func progress(_ index: Int, of count: Int, _ kind: ActionKind = .delay, _ phase: ExecutionPhase) -> ExecutionProgress {
        ExecutionProgress(actionIndex: index, actionCount: count, kind: kind, phase: phase, completedActions: phase == .completed ? index : index - 1)
    }

    func testReportsEveryStep() async throws {
        var events: [ExecutionProgress] = []
        try await makeExecutor().execute([.delay(), .delay(0.01)], allowsScripts: false) { events.append($0) }
        XCTAssertEqual(events, [progress(1, of: 2, .running), progress(1, of: 2, .completed), progress(2, of: 2, .running), progress(2, of: 2, .completed)])
    }

    func testInvalidChainsAreRejectedBeforeAnythingRuns() async {
        let sessionReads = Locked(0)
        let executor = ActionExecutor(isSessionAvailable: { sessionReads.update { $0 += 1 }; return true }, foregroundProcessIdentifier: { 101 })
        let chains: [[AutomationAction]] = [
            [],
            Array(repeating: .delay(), count: 65),
            [.delay(), .delay(61)],
            [.delay(), AutomationAction(.openURL("file:///etc/passwd"))],
            [.delay(), AutomationAction(.insertText(String(repeating: "x", count: 16_385)))],
            [.delay(), AutomationAction(.menuCommand(pathJSON: #"["OnlyOne"]"#))],
            // Would take longer than the time limit of a chain.
            [AutomationAction(.insertText(String(repeating: "a", count: 5_000)))],
            [.delay(), AutomationAction(.shellScript("exit 0"))]
        ]
        for chain in chains {
            let error = await error { try await executor.execute(chain, allowsScripts: false) { _ in XCTFail("Reported progress") } }
            XCTAssertNotNil(error)
        }
        XCTAssertEqual(sessionReads.value, 0)
    }

    func testAChangedForegroundAppStopsActionsThatNeedIt() async {
        for content: ActionContent in [.keyboardShortcut(keyCode: 0, modifiers: .command), .insertText("must not be typed"),
                                       .window(.leftHalf), .menuCommand(pathJSON: #"["File", "New"]"#)] {
            let reads = Locked(0)
            let executor = ActionExecutor(isSessionAvailable: { true }, foregroundProcessIdentifier: { reads.update { $0 += 1; return $0 } == 1 ? 101 : 202 })
            let changed = await error { try await executor.execute([.delay(), AutomationAction(content)], allowsScripts: false) }
            XCTAssertEqual(changed as? FocusContextError, .changed)
            let missing = await error { try await makeExecutor(foreground: nil).execute([AutomationAction(content)], allowsScripts: false) }
            XCTAssertEqual(missing as? FocusContextError, .unavailable)
        }
    }

    func testDelaysNeedNoForegroundApp() async throws {
        try await makeExecutor(foreground: nil).execute([.delay()], allowsScripts: false)
    }

    func testCancellingFromTheProgressReportPreventsTheStep() async {
        var events: [ExecutionProgress] = []
        let executor = makeExecutor()
        let cancelled = await error {
            try await executor.execute([.delay(30)], allowsScripts: false) {
                events.append($0)
                executor.cancel()
            }
        }
        XCTAssertTrue(cancelled is CancellationError)
        XCTAssertEqual(events, [progress(1, of: 1, .running), progress(1, of: 1, .cancelled)])
    }

    func testStopAndTaskCancellationEndARunningStep() async throws {
        for action in [.delay(20), AutomationAction(.shellScript("/bin/sleep 30"))] {
            for cancelsTask in [false, true] {
                let executor = makeExecutor()
                var events: [ExecutionProgress] = []
                let start = ContinuousClock.now
                let run = Task { try await executor.execute([action], allowsScripts: true) { events.append($0) } }
                try await waitUntil("the step runs") { !events.isEmpty }
                try await Task.sleep(for: .milliseconds(60))
                if cancelsTask { run.cancel() } else { executor.cancel() }
                let cancelled = await error { try await run.value }
                XCTAssertTrue(cancelled is CancellationError)
                XCTAssertEqual(events.last?.phase, .cancelled)
                XCTAssertLessThan(ContinuousClock.now - start, .seconds(8))
            }
        }
    }

    func testAnUnavailableSessionStopsTheChain() async throws {
        let isAvailable = Locked(true)
        let executor = ActionExecutor(isSessionAvailable: { isAvailable.value }, foregroundProcessIdentifier: { 101 })
        let run = Task { try await executor.execute([.delay(20)], allowsScripts: false) }
        try await Task.sleep(for: .milliseconds(60))
        isAvailable.value = false
        let stopped = await error { try await run.value }
        XCTAssertEqual(stopped?.localizedDescription.contains("desktop session"), true)
        let locked = await error { try await executor.execute([AutomationAction(.shellScript("exit 0"))], allowsScripts: true) }
        XCTAssertEqual(locked?.localizedDescription.contains("desktop session"), true)
    }

    func testScriptsDoNotInheritTheEnvironment() async throws {
        setenv("ACTIONFLOW_TEST_SECRET", "must not be inherited", 1)
        defer { unsetenv("ACTIONFLOW_TEST_SECRET") }
        try await makeExecutor().execute([AutomationAction(.shellScript(#"test -z "${ACTIONFLOW_TEST_SECRET:-}""#))], allowsScripts: true)
    }

    func testAFailedScriptKeepsTheNumberOfCompletedSteps() async throws {
        var events: [ExecutionProgress] = []
        let failed = await error {
            try await makeExecutor().execute([.delay(), AutomationAction(.shellScript("exit 7")), .delay()], allowsScripts: true) { events.append($0) }
        }
        XCTAssertNotNil(failed)
        XCTAssertEqual(events.suffix(2), [progress(2, of: 3, .shellScript, .running), progress(2, of: 3, .shellScript, .failed)])
        // Progress must never carry the content of an action.
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(events), as: UTF8.self).contains("exit 7"))
    }

    func testOnlyOneChainRunsAtATime() async throws {
        let executor = makeExecutor()
        let run = Task { try await executor.execute([.delay(20)], allowsScripts: false) }
        try await Task.sleep(for: .milliseconds(60))
        let second = await error { try await executor.execute([.delay()], allowsScripts: false) }
        XCTAssertNotNil(second)
        executor.cancel()
        _ = await error { try await run.value }
        try await executor.execute([.delay()], allowsScripts: false)
    }
}
