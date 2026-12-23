import AppKit
import ActionFlowCore

/// Captures one key chord pressed while ActionFlow is active.
@MainActor
final class ShortcutRecorder {
    private static let escapeKeyCode: UInt16 = 53
    private var monitor: Any?
    private var timeout: Task<Void, Never>?

    /// Calls `onEnd` once: with the chord, or with nil after Escape or 15 seconds.
    func start(onEnd: @escaping @MainActor ((keyCode: UInt16, modifiers: ModifierKeys)?) -> Void) {
        stop()
        func finish(_ recorded: (keyCode: UInt16, modifiers: ModifierKeys)?) {
            stop()
            onEnd(recorded)
        }
        // Local monitors are called on the main thread. Every key press is kept from the interface.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != actionFlowEventMarker else { return }
                finish(event.keyCode == Self.escapeKeyCode ? nil : (event.keyCode, ModifierKeys(event.modifierFlags)))
            }
            return nil
        }
        timeout = Task {
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { finish(nil) }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        timeout?.cancel()
        timeout = nil
    }
}

private extension ModifierKeys {
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.command) { insert(.command) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.control) { insert(.control) }
        if flags.contains(.shift) { insert(.shift) }
    }
}
