import Foundation
import ActionFlowCore

/// Everything that stops a running action chain, checkable from any thread: Stop, the time limit, an
/// unavailable desktop session and a changed foreground app.
struct ChainGuard: Sendable {
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }

    private let cancelled = Flag()
    private let deadline: TimeInterval
    private let isSessionAvailable: @Sendable () -> Bool
    private let foregroundProcessIdentifier: @Sendable () -> pid_t?

    init(deadline: TimeInterval, isSessionAvailable: @escaping @Sendable () -> Bool,
         foregroundProcessIdentifier: @escaping @Sendable () -> pid_t?) {
        self.deadline = deadline
        self.isSessionAvailable = isSessionAvailable
        self.foregroundProcessIdentifier = foregroundProcessIdentifier
    }

    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    var isCancelled: Bool { cancelled.isSet || Task.isCancelled }
    func cancel() { cancelled.set() }

    var foreground: pid_t? { foregroundProcessIdentifier() }

    func check() throws {
        guard !isCancelled else { throw CancellationError() }
        guard isSessionAvailable() else {
            throw RuntimeError("Automation stopped because the desktop session is locked, inactive or unavailable. Nothing will resume automatically from this chain.")
        }
        guard Self.now < deadline else { throw RuntimeError("The action chain reached its 120-second time limit.") }
    }

    /// `check`, and the app `focus` expects is still in front. Returns its process.
    @discardableResult
    func check(_ focus: FocusContext) throws -> pid_t {
        try check()
        return try focus.validate(currentProcessIdentifier: foreground)
    }

    func pause(_ seconds: TimeInterval) async throws {
        let end = Self.now + seconds
        while true {
            try check()
            let remaining = min(0.05, end - Self.now)
            guard remaining > 0 else { return }
            try await Task.sleep(for: .seconds(remaining))
        }
    }

    /// Asks `body` repeatedly until it returns a value, for at most until `limit`.
    func poll<Value>(until limit: TimeInterval, orThrow timeout: RuntimeError, isolation: isolated (any Actor)? = #isolation,
                     _ body: () throws -> Value?) async throws -> Value {
        while true {
            try check()
            if let value = try body() { return value }
            guard Self.now < limit else { throw timeout }
            try await pause(0.025)
        }
    }

    /// Waits for the completion handler of a system API that offers no cancellation.
    func result<Value: Sendable>(until limit: TimeInterval, orThrow timeout: RuntimeError, isolation: isolated (any Actor)? = #isolation,
                                 of start: (@escaping @Sendable (Result<Value, any Error>) -> Void) -> Void) async throws -> Value {
        let box = ResultBox<Value>()
        start { box.set($0) }
        return try await poll(until: limit, orThrow: timeout) { try box.value?.get() }
    }

    private final class ResultBox<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Result<Value, any Error>?
        var value: Result<Value, any Error>? { lock.withLock { stored } }
        func set(_ result: Result<Value, any Error>) { lock.withLock { stored = result } }
    }
}
