import XCTest
import ActionFlowCore
@testable import ActionFlowRuntime

private final class FakeMenuNode {
    let role: String
    var title: String?
    var enabled = true
    var pid: pid_t = 101
    var submenu: FakeMenuNode?
    var children: [FakeMenuNode] = []

    init(role: String, title: String? = nil, submenu: FakeMenuNode? = nil, children: [FakeMenuNode] = []) {
        self.role = role
        self.title = title
        self.submenu = submenu
        self.children = children
    }
}

/// Plain objects instead of an application's menus.
@AccessibilityActor
private final class FakeMenuProvider: MenuCommandProvider {
    var menuBar: [FakeMenuNode] = []
    var childrenError: (any Error)?
    /// Checkpoints inside one provider call.
    var internalScanSteps = 0
    var onInfoRead: ((FakeMenuNode) -> Void)?
    private(set) var menuBarReads = 0
    /// Presses and, if recorded by the test, checkpoints.
    let events = Locked<[String]>([])

    let newItem = FakeMenuNode(role: "AXMenuItem", title: "New")

    init() {
        let closeItem = FakeMenuNode(role: "AXMenuItem", title: "Close")
        closeItem.enabled = false
        let fileMenu = FakeMenuNode(role: "AXMenu", children: [closeItem, newItem])
        menuBar = [FakeMenuNode(role: "AXMenuBarItem", title: "Edit", submenu: FakeMenuNode(role: "AXMenu")),
                   FakeMenuNode(role: "AXMenuBarItem", title: "File", submenu: fileMenu)]
    }

    func menuBarNodes(processIdentifier: pid_t, checkpoint: () throws -> Void) throws -> [AnyObject] {
        menuBarReads += 1
        return menuBar
    }
    func submenuNode(of item: AnyObject, checkpoint: () throws -> Void) throws -> AnyObject? {
        for _ in 0..<internalScanSteps { try checkpoint() }
        return (item as? FakeMenuNode)?.submenu
    }
    func childNodes(of menu: AnyObject, checkpoint: () throws -> Void) throws -> [AnyObject] {
        if let childrenError { throw childrenError }
        return (menu as? FakeMenuNode)?.children ?? []
    }
    func info(of node: AnyObject) throws -> MenuNodeInfo {
        guard let node = node as? FakeMenuNode else { throw MenuCommandError.unavailable }
        defer { onInfoRead?(node) }
        return MenuNodeInfo(role: node.role, title: node.title, enabled: node.enabled, processIdentifier: node.pid)
    }
    func press(_ node: AnyObject) throws { events.update { $0.append("press") } }
}

final class MenuCommandControllerTests: XCTestCase {
    @AccessibilityActor
    private func perform(_ provider: FakeMenuProvider, path: String = #"["File", "New"]"#,
                         checkpoint: @Sendable () throws -> Void = {}) throws {
        try MenuCommandController(provider: provider).perform(path: MenuCommandPath(parsing: path), expectedProcessIdentifier: 101,
                                                              checkpoint: checkpoint)
    }

    /// Expects `expected` and that nothing was pressed.
    @AccessibilityActor
    private func assertFails(_ expected: MenuCommandError, path: String = #"["File", "New"]"#, line: UInt = #line,
                             _ change: (FakeMenuProvider) -> Void = { _ in }) {
        let provider = FakeMenuProvider()
        change(provider)
        XCTAssertThrowsError(try perform(provider, path: path), line: line) { XCTAssertEqual($0 as? MenuCommandError, expected, line: line) }
        XCTAssertEqual(provider.events.value, [], line: line)
    }

    @AccessibilityActor
    func testPressesTheFinalItemOnceAfterCheckpoints() async throws {
        let provider = FakeMenuProvider()
        let events = provider.events
        try perform(provider) { events.update { $0.append("checkpoint") } }
        XCTAssertEqual(events.value.last, "press")
        XCTAssertEqual(events.value.count { $0 == "press" }, 1)
        XCTAssertGreaterThan(events.value.count, 3)
        XCTAssertEqual(provider.menuBarReads, 1)
    }

    @AccessibilityActor
    func testNestedMenus() async throws {
        let provider = FakeMenuProvider()
        let formatMenu = FakeMenuNode(role: "AXMenu", children: [FakeMenuNode(role: "AXMenuItem", title: "Plain Text")])
        provider.newItem.submenu = formatMenu
        try perform(provider, path: #"["File", "New", "Plain Text"]"#)
        XCTAssertEqual(provider.events.value, ["press"])
    }

    @AccessibilityActor
    func testAmbiguousOrUnavailableItemsAreNeverPressed() async {
        assertFails(.titleNotFound, path: #"["File", "Nope"]"#)
        assertFails(.disabled, path: #"["File", "Close"]"#)
        assertFails(.titleNotFound) { $0.newItem.title = nil }
        assertFails(.disabled) { $0.menuBar[1].enabled = false }
        assertFails(.submenuUnavailable) { $0.menuBar[1].submenu = nil }
        assertFails(.unexpectedProcess) { $0.menuBar[1].pid = 202 }
        assertFails(.unavailable) { $0.childrenError = MenuCommandError.unavailable }
        assertFails(.duplicateTitle) { $0.menuBar.append(FakeMenuNode(role: "AXMenuBarItem", title: "File")) }
        assertFails(.titleNotFound) { $0.menuBar[1] = FakeMenuNode(role: "AXMenuItem", title: "File") }
        assertFails(.tooManyChildren) { $0.menuBar = (0..<129).map { FakeMenuNode(role: "AXMenuBarItem", title: "Item \($0)") } }
    }

    @AccessibilityActor
    func testAnItemThatChangesBeforeThePressIsNotPressed() async {
        assertFails(.disabled) { provider in
            provider.onInfoRead = { if $0 === provider.newItem { $0.enabled = false } }
        }
        assertFails(.changed) { provider in
            provider.onInfoRead = { if $0 === provider.newItem { $0.title = "Changed" } }
        }
    }

    @AccessibilityActor
    func testCancellationStopsAtEveryCheckpoint() async throws {
        let calls = Locked(0)
        let complete = FakeMenuProvider()
        complete.internalScanSteps = 5
        try perform(complete) { calls.update { $0 += 1 } }
        for limit in 1...calls.value {
            let provider = FakeMenuProvider()
            provider.internalScanSteps = 5
            calls.value = 0
            XCTAssertThrowsError(try perform(provider) {
                if calls.update({ $0 += 1; return $0 }) == limit { throw CancellationError() }
            }) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertEqual(provider.events.value, [])
            if limit == 1 { XCTAssertEqual(provider.menuBarReads, 0) }
        }
    }
}
