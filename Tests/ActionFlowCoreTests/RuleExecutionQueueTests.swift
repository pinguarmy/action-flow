import XCTest
@testable import ActionFlowCore

final class RuleExecutionQueueTests: XCTestCase {
    private let app = ExecutionContext(processIdentifier: 100, bundleIdentifier: "com.example.Editor")
    private func rule(_ name: String = "Rule") -> AutomationRule { AutomationRule(name: name, enabled: true) }

    func testRunsInOrderAndReportsWhyARuleIsNotQueued() {
        var queue = RuleExecutionQueue(capacity: 2)
        let a = rule("A"), b = rule("B"), c = rule("C")
        XCTAssertNil(queue.append(a, context: app, runningRuleID: nil, now: 0))
        XCTAssertEqual(queue.append(a, context: app, runningRuleID: nil, now: 0), .alreadyQueued)
        XCTAssertNil(queue.append(b, context: app, runningRuleID: nil, now: 0))
        XCTAssertEqual(queue.append(c, context: app, runningRuleID: nil, now: 0), .queueFull)
        XCTAssertEqual(queue.append(c, context: app, runningRuleID: c.id, now: 0), .alreadyRunning)
        XCTAssertEqual(queue.next(rules: [a, b, c], context: app, now: 1).rule?.id, a.id)
        XCTAssertEqual(queue.next(rules: [a, b, c], context: app, now: 1).rule?.id, b.id)
        XCTAssertNil(queue.next(rules: [a, b, c], context: app, now: 1).rule)
    }

    func testEntriesExpireAndTheNextFreshOneRuns() {
        var queue = RuleExecutionQueue()
        let old = rule("Old"), fresh = rule("Fresh")
        XCTAssertNil(queue.append(old, context: app, runningRuleID: nil, now: 10))
        XCTAssertNil(queue.append(fresh, context: app, runningRuleID: nil, now: 12))
        let next = queue.next(rules: [old, fresh], context: app, now: 12 + RuleExecutionQueue.maximumWait)
        XCTAssertEqual(next.rule, fresh)
        XCTAssertEqual(next.dropped, [RuleExecutionQueue.Drop(rule: old, reason: .expired)])
    }

    func testBrokenClockExpiresEntries() {
        for now in [Double.nan, -1] {
            var queue = RuleExecutionQueue()
            XCTAssertNil(queue.append(rule(), context: app, runningRuleID: nil, now: 0))
            XCTAssertNil(queue.next(rules: [rule()], context: app, now: now).rule)
        }
    }

    func testAnotherProcessOfTheSameAppIsAnotherTarget() {
        var queue = RuleExecutionQueue()
        let r = rule()
        XCTAssertNil(queue.append(r, context: app, runningRuleID: nil, now: 0))
        let other = ExecutionContext(processIdentifier: 101, bundleIdentifier: app.bundleIdentifier)
        let next = queue.next(rules: [r], context: other, now: 0)
        XCTAssertNil(next.rule)
        XCTAssertEqual(next.dropped.map(\.reason), [.targetChanged])
        XCTAssertEqual(queue.count, 0)
    }

    func testDeletedDisabledAndExcludedRulesDisappearSilently() {
        var disabled = rule(), excluded = rule()
        let deleted = rule()
        var queue = RuleExecutionQueue()
        for r in [disabled, excluded, deleted] { XCTAssertNil(queue.append(r, context: app, runningRuleID: nil, now: 0)) }
        disabled.enabled = false
        excluded.conditions.excludedAppBundleIdentifiers = [app.bundleIdentifier]
        let next = queue.next(rules: [disabled, excluded], context: app, now: 0)
        XCTAssertNil(next.rule)
        XCTAssertTrue(next.dropped.isEmpty)
    }
}
