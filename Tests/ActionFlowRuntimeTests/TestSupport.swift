import XCTest
import ActionFlowCore
@testable import ActionFlowRuntime

/// Mutable state for `@Sendable` closures.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
    @discardableResult
    func update<Result>(_ change: (inout Value) -> Result) -> Result { lock.withLock { change(&stored) } }
}

extension XCTestCase {
    /// Runs `body` and returns the error it is expected to throw.
    @MainActor
    func error(file: StaticString = #filePath, line: UInt = #line, _ body: @MainActor () async throws -> Void) async -> (any Error)? {
        do {
            try await body()
            XCTFail("Expected an error", file: file, line: line)
            return nil
        } catch { return error }
    }

    @MainActor
    func waitUntil(_ description: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting until \(description)", file: file, line: line)
    }
}

extension AutomationAction {
    static func delay(_ seconds: Double = 0) -> AutomationAction { AutomationAction(.delay(seconds: seconds)) }
}
