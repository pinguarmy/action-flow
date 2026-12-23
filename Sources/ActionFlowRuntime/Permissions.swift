import AppKit
import ApplicationServices
import UserNotifications
import ActionFlowCore

/// The macOS permissions granted to ActionFlow. Reading them never prompts.
package struct PermissionState: Equatable, Sendable {
    package var accessibility = false
    package var inputMonitoring = false
    package var notifications = false

    package init(accessibility: Bool = false, inputMonitoring: Bool = false, notifications: Bool = false) {
        self.accessibility = accessibility
        self.inputMonitoring = inputMonitoring
        self.notifications = notifications
    }

    @MainActor
    static func current() async -> PermissionState {
        PermissionState(accessibility: AXIsProcessTrusted(), inputMonitoring: CGPreflightListenEventAccess(),
                        notifications: await notificationsAreAuthorized())
    }

    private static func notificationsAreAuthorized() async -> Bool {
        // The notification center traps in processes that are not an app bundle, such as tests.
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundleURL.pathExtension == "app" else { return false }
        return await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings {
                continuation.resume(returning: [.authorized, .provisional].contains($0.authorizationStatus))
            }
        }
    }
}

/// Explicit requests, made only by a command in the interface.
@MainActor
package enum PermissionRequest {
    package static func accessibility() {
        // The literal value of kAXTrustedCheckOptionPrompt, a global variable Swift considers mutable.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        openPrivacyPane("Privacy_Accessibility")
    }
    package static func inputMonitoring() {
        _ = CGRequestListenEventAccess()
        openPrivacyPane("Privacy_ListenEvent")
    }
    package static func notifications() async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }
    private static func openPrivacyPane(_ anchor: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else { return }
        NSWorkspace.shared.open(url)
    }
}
