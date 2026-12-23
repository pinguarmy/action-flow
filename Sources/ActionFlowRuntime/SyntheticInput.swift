import ApplicationServices
import ActionFlowCore

/// Posts keyboard events to the app a chain expects in front.
@AccessibilityActor
enum SyntheticInput {
    static func press(keyCode: UInt16, modifiers: ModifierKeys, focus: FocusContext, chain: ChainGuard) async throws {
        var flags: CGEventFlags = []
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        let key = try keyEvents(keyCode: keyCode, flags: flags)
        try chain.check(focus)
        key.down.post(tap: .cghidEventTap)
        // Even cancellation must release the key. No synthetic modifier key-downs are posted, so a
        // cancelled chain cannot leave modifiers held.
        defer { key.up.post(tap: .cghidEventTap) }
        try await chain.pause(0.015)
        try chain.check(focus)
    }

    /// Types the text as Unicode key events, which leaves the clipboard untouched. Some games, terminals
    /// and secure fields ignore them. Stops when another field or window gets the focus.
    static func insert(_ text: String, focus: FocusContext, chain: ChainGuard) async throws {
        let pid = try chain.check(focus)
        let element = try FocusedElementGuard { try AXFocus.readFocusedElement(pid: pid) }
        func check() throws {
            try chain.check(focus)
            try element.validate()
        }
        for character in text {
            let units = Array(String(character).utf16)
            let key = try keyEvents(keyCode: 0, flags: [])
            for event in [key.down, key.up] {
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            }
            do {
                try check()
                key.down.post(tap: .cghidEventTap)
                // Never keep the key down, also when the focus changes in the meantime.
                defer { key.up.post(tap: .cghidEventTap) }
                try await chain.pause(RuleLimits.textCharacterPauseSeconds)
                try check()
            }
            try await chain.pause(RuleLimits.textCharacterPauseSeconds)
        }
        try check()
    }

    private static func keyEvents(keyCode: UInt16, flags: CGEventFlags) throws -> (down: CGEvent, up: CGEvent) {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) else {
            throw RuntimeError("macOS could not create the keyboard event.")
        }
        for event in [down, up] {
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: actionFlowEventMarker)
        }
        return (down, up)
    }
}
