import ApplicationServices
import ActionFlowCore

/// Field conversion only. Never queries permissions or the foreground app,
/// installs an event tap, reads typed text, or posts an event. Usable from any thread.
enum InputDecoder {
    /// The key-press part of `decode`. Nil for self-generated events and key codes outside the UInt16 range.
    /// Auto-repeat is decoded so repeats of an owned chord can be kept from the active app; it never
    /// triggers a rule. Double-press recognition belongs to
    /// RuleScheduler: physical key presses always enter the scheduler as ordinary shortcut signals.
    static func decodeKey(event: CGEvent) -> (keyCode: UInt16, modifiers: ModifierKeys, isRepeat: Bool)? {
        guard event.getIntegerValueField(.eventSourceUserData) != actionFlowEventMarker else { return nil }
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        guard (0...Int64(UInt16.max)).contains(keyCode) else { return nil }
        return (keyCode: UInt16(keyCode), modifiers: modifiers(from: event.flags),
                isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
    }

    /// `scrollGestures` follows scrolling across events; pass the same value for every event of one tap.
    static func decode(type: CGEventType, event: CGEvent, appBundleIdentifier: String,
                       scrollGestures: inout ScrollGestureDetector) -> InputEvent? {
        guard event.getIntegerValueField(.eventSourceUserData) != actionFlowEventMarker else { return nil }
        var input = InputEvent(appBundleIdentifier: appBundleIdentifier)
        input.modifiers = modifiers(from: event.flags)
        switch type {
        case .keyDown:
            guard let key = decodeKey(event: event) else { return nil }
            input.isRepeat = key.isRepeat
            input.kind = .shortcut
            input.keyCode = key.keyCode
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            let button = event.getIntegerValueField(.mouseEventButtonNumber)
            guard button >= 0 else { return nil }
            input.kind = .mouseButton
            input.mouseButton = Int(clamping: button)
        case .scrollWheel:
            guard let direction = scrollGestures.direction(for: scrollSample(event)) else { return nil }
            input.kind = .scroll
            input.scrollDirection = direction
        default:
            return nil
        }
        return input
    }

    private static func modifiers(from flags: CGEventFlags) -> ModifierKeys {
        var result: ModifierKeys = []
        if flags.contains(.maskCommand) { result.insert(.command) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskControl) { result.insert(.control) }
        if flags.contains(.maskShift) { result.insert(.shift) }
        return result
    }

    static func scrollSample(_ event: CGEvent) -> ScrollSample {
        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        let delta = scrollDelta(event, isContinuous: isContinuous)
        let phase: ScrollSample.Phase
        if event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0 {
            phase = .momentum
        } else {
            // CGScrollPhase: began 1, changed 2, ended 4, cancelled 8, may begin 128.
            switch event.getIntegerValueField(.scrollWheelEventScrollPhase) {
            case 1, 128: phase = .began
            case 2: phase = .changed
            case 4, 8: phase = .ended
            default: phase = .none
            }
        }
        return ScrollSample(deltaX: delta.horizontal, deltaY: delta.vertical, phase: phase, isContinuous: isContinuous,
                            time: Double(event.timestamp) / 1_000_000_000)
    }

    private static func scrollDelta(_ event: CGEvent, isContinuous: Bool) -> (vertical: Double, horizontal: Double) {
        // Choose a complete representation for both axes, never mix point and wheel units. Double reads
        // preserve fractional movement. Distances of continuous devices are measured in points only.
        var representations: [(CGEventField, CGEventField)] = [(.scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2)]
        if !isContinuous {
            representations += [(.scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2),
                                (.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2)]
        }
        for (verticalField, horizontalField) in representations {
            let vertical = event.getDoubleValueField(verticalField)
            let horizontal = event.getDoubleValueField(horizontalField)
            if vertical != 0 || horizontal != 0 { return (vertical, horizontal) }
        }
        return (0, 0)
    }
}
