import AppKit
import SwiftUI
import XCTest
import ActionFlowCore
@testable import ActionFlowRuntime
@testable import ActionFlowUI

/// Draws the interface offscreen. With ACTIONFLOW_RENDER_DIRECTORY the pictures are kept for review.
@MainActor
final class RenderingTests: XCTestCase {
    private var directory: URL!
    private var model: AppModel!

    override func setUp() async throws {
        _ = NSApplication.shared
        UserDefaults.standard.removeObject(forKey: GettingStartedCard.dismissedKey)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("RenderingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        model = AppModel(configurationURL: directory.appendingPathComponent("configuration.json"))
    }
    override func tearDown() async throws {
        model.shutdown()
        try FileManager.default.removeItem(at: directory)
    }

    private func render(_ name: String, width: CGFloat = 1220, height: CGFloat = 790, dark: Bool = false, _ view: some View) async throws {
        let size = NSSize(width: width, height: height)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view.environment(model).environment(\.locale, Locale(identifier: AppLocalization.language)))
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(size)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let image = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        // A single color would compress to almost nothing.
        XCTAssertGreaterThan(image.count, 5_000, name)
        if let output = ProcessInfo.processInfo.environment["ACTIONFLOW_RENDER_DIRECTORY"] {
            let output = URL(fileURLWithPath: output, isDirectory: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try image.write(to: output.appendingPathComponent("\(name)-\(AppLocalization.language)\(dark ? "-dark" : "").png"))
        }
    }

    func testEverySection() async throws {
        for section in SidebarSection.allCases {
            model.section = section
            for dark in [false, true] {
                try await render("\(section)", height: dark ? 680 : 790, dark: dark, MainView())
            }
        }
    }

    func testARuleWithProblems() async throws {
        model.session.rules[0].enabled = true
        model.session.rules[0].trigger.modifiers = []
        model.session.rules[0].name = ""
        try await render("problems", MainView())
    }

    func testAReadOnlyInstance() async throws {
        let owner = model!
        defer { owner.shutdown() }
        model = AppModel(configurationURL: owner.session.url)
        model.errorMessage = nil
        XCTAssertTrue(model.session.isReadOnly)
        try await render("read-only", MainView())
    }

    func testTheGettingStartedCardUntilDismissed() async throws {
        model.engine.permissions = PermissionState()
        XCTAssertTrue(GettingStartedCard.isVisible(model: model, dismissed: false))
        XCTAssertFalse(GettingStartedCard.isVisible(model: model, dismissed: true))
        try await render("getting-started", width: 285, height: 420, GettingStartedCard())
    }

    func testEveryActionEditor() async throws {
        let editors = VStack {
            ForEach(ActionKind.allCases) { kind in
                ActionEditor(action: .constant(AutomationAction(ActionContent(defaultFor: kind))), number: 1, count: 1, allowScripts: false,
                             issues: [], moveUp: {}, moveDown: {}, remove: {})
            }
        }
        try await render("action-editors", width: 592, height: 2200, editors.padding(16))
    }

    func testSheets() async throws {
        let menu = AutomationRule(actions: [AutomationAction(.menuCommand(pathJSON: #"["File", "New"]"#)), AutomationAction(.delay(seconds: 1))])
        try await render("preview", width: 600, height: 700, ExecutionPlanPreview(plan: ExecutionPlan(rule: menu)))
        try await render("templates", width: 650, height: 680, TemplateLibraryView())
    }
}
