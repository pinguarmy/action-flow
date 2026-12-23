import AppKit
import SwiftUI
import ActionFlowCore

public struct ActionFlowApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()
    @Environment(\.openWindow) private var openWindow

    public init() {}

    public var body: some Scene {
        Window(Text(verbatim: "ActionFlow"), id: "main") {
            MainView()
                .environment(model)
                .onAppear { delegate.openEditor = { openWindow(id: "main") } }
        }
        .defaultSize(width: 1220, height: 790)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(AppLocalization.text("New Rule")) { model.addRule() }.keyboardShortcut("n")
                    .disabled(model.session.isReadOnly)
                Button(AppLocalization.text("Import Rules…")) { model.importRules() }.keyboardShortcut("o")
                    .disabled(model.session.isReadOnly)
                Button(AppLocalization.text("Export Rules…")) { model.exportRules() }.keyboardShortcut("e", modifiers: [.command, .shift])
            }
            CommandMenu(AppLocalization.text("Automation")) {
                automationButton
                Button(AppLocalization.text("Stop Current Action Chain")) { model.engine.stopExecution() }.keyboardShortcut(".")
                Divider()
                Button(AppLocalization.text("Permissions")) {
                    model.section = .permissions
                    showEditor()
                }
            }
        }
        MenuBarExtra {
            Text(verbatim: "ActionFlow").font(.headline)
            Button(AppLocalization.text("Open Rule Editor")) { showEditor() }
            Divider()
            automationButton
            Button(AppLocalization.text("Stop Current Actions")) { model.engine.stopExecution() }.disabled(!model.engine.isExecuting)
            Text(AppLocalization.format("%lld enabled rules", Int64(model.enabledRuleCount)))
            Divider()
            Button(AppLocalization.text("Quit ActionFlow")) { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
        } label: {
            Image(systemName: model.automationEnabled ? "hand.draw.fill" : "hand.draw")
                .accessibilityLabel(AppLocalization.text(model.automationEnabled ? "ActionFlow running" : "ActionFlow paused"))
        }
    }

    private var automationButton: some View {
        Button(AppLocalization.text(model.automationEnabled ? "Pause Automation" : "Resume Automation")) { model.automationEnabled.toggle() }
            .disabled(model.session.isReadOnly)
    }

    private func showEditor() {
        NSApplication.shared.activate(ignoringOtherApps: true)
        openWindow(id: "main")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var openEditor: (() -> Void)?

    // The menu bar item keeps working without a window.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { openEditor?() }
        return true
    }
}
