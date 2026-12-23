import AppKit

enum AppIdentity {
    /// ActionFlow itself. The fallback applies to processes that are not an app bundle, such as tests.
    static let bundleIdentifier = Bundle.main.bundleIdentifier ?? "io.github.pinguarmy.actionflow"
    static let loginWindow = "com.apple.loginwindow"

    /// Whether manual runs may bring this app to the front and act on it.
    static func isExternalTarget(_ app: NSRunningApplication) -> Bool {
        app.activationPolicy == .regular && !app.isTerminated &&
            app.bundleIdentifier != bundleIdentifier && app.bundleIdentifier != loginWindow
    }
}
