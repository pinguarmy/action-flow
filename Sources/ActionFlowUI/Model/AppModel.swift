import AppKit
import Observation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
import ActionFlowCore
import ActionFlowRuntime

/// Connects the interface with the configuration file (`session`) and the running automation (`engine`),
/// and holds what the interface itself remembers.
@MainActor
@Observable
final class AppModel {
    let session: ConfigurationSession
    let engine: AutomationEngine

    var selection: UUID? {
        didSet { if selection != oldValue { engine.stopRecordingShortcut() } }
    }
    var section: SidebarSection = .rules
    var query = RuleQuery() {
        didSet { if query != oldValue { hideFilteredSelection() } }
    }
    var statusMessage: LocalizableMessage?
    var errorMessage: LocalizableMessage?

    @ObservationIgnored private var conflictCache: (rules: [AutomationRule], conflicts: [RuleConflict]) = ([], [])

    init(configurationURL: URL = AppModel.defaultConfigurationURL, engine: AutomationEngine = AutomationEngine()) {
        session = ConfigurationSession(url: configurationURL, initialRules: AutomationRule.exampleRules.map(\.localized))
        self.engine = engine
        selection = session.rules.first?.id
        if let error = session.openingError {
            errorMessage = LocalizableMessage(session.isReadOnly
                ? "This configuration is unavailable for writing. Automation is disabled in this instance. %@"
                : "Your saved configuration could not be loaded. The original file was left untouched. %@", .message(.describing(error)))
        }
        session.onAppliedChange = { [weak self] in self?.engine.apply($0) }
        session.onCommitFailure = { [weak self] in self?.show($0, as: Self.commitFailure) }
        engine.onStatus = { [weak self] in self?.statusMessage = $0 }
        engine.onInterruption = { [weak self] in self?.pauseAfterInterruption() }
        engine.onTermination = { [weak self] in self?.shutdown() }
        engine.apply(session.applied)
        engine.refreshPermissions()
    }

    static var defaultConfigurationURL: URL {
        URL.applicationSupportDirectory.appending(path: "ActionFlow/configuration.json", directoryHint: .notDirectory)
    }

    func shutdown() {
        session.close()
        engine.shutdown()
    }

    // MARK: Rules

    var selectedRule: AutomationRule? { session.rules.first { $0.id == selection } }
    var filteredRules: [AutomationRule] {
        // What the list shows, but never the content of actions.
        query.apply(to: session.rules) { rule in
            ([AppLocalization.text(rule.trigger.summary), AppLocalization.text(rule.trigger.kind.title)]
                + rule.actions.map { AppLocalization.text($0.kind.title) }).joined(separator: "\n")
        }
    }
    var enabledRuleCount: Int { session.applied.rules.count(where: \.enabled) }
    var isFiltering: Bool { query != RuleQuery() }
    func clearFilters() { query = RuleQuery() }

    private func hideFilteredSelection() {
        if let selection, !filteredRules.contains(where: { $0.id == selection }) { self.selection = nil }
    }

    /// Selects the rule and makes sure the list shows it.
    func show(_ rule: AutomationRule) {
        section = .rules
        if !filteredRules.contains(where: { $0.id == rule.id }) { clearFilters() }
        selection = rule.id
    }

    /// Enabled rules with overlapping triggers. Views ask on every render.
    var conflicts: [RuleConflict] {
        let rules = session.rules
        if conflictCache.rules != rules { conflictCache = (rules, RuleValidator.conflicts(in: rules)) }
        return conflictCache.conflicts
    }
    var conflictingRuleIDs: Set<UUID> { Set(conflicts.flatMap { [$0.first.id, $0.second.id] }) }
    func rulesConflicting(with id: UUID) -> [AutomationRule] {
        conflicts.compactMap { $0.first.id == id ? $0.second : $0.second.id == id ? $0.first : nil }
    }

    func addRule() { insert(AutomationRule(name: AppLocalization.text("Untitled rule"))) }

    func duplicateRule(_ rule: AutomationRule) {
        var copy = rule
        copy.id = UUID()
        copy.name = AppLocalization.format("%@ copy", rule.name)
        copy.enabled = false
        for index in copy.actions.indices { copy.actions[index].id = UUID() }
        insert(copy)
    }

    private func insert(_ rule: AutomationRule) {
        session.rules.append(rule)
        show(rule)
        commit()
    }

    func deleteRule(_ id: UUID) {
        session.rules.removeAll { $0.id == id }
        if selection == id { selection = session.rules.first?.id }
        commit()
    }

    /// Offsets are positions in the unfiltered list.
    func moveRules(fromOffsets source: IndexSet, toOffset destination: Int) {
        session.rules.move(fromOffsets: source, toOffset: destination)
        commit()
    }

    func setRule(_ id: UUID, enabled: Bool) {
        updateRule(id) { $0.enabled = enabled }
        commit()
    }

    func updateRule(_ id: UUID, _ change: (inout AutomationRule) -> Void) {
        guard let index = session.rules.firstIndex(where: { $0.id == id }) else { return }
        change(&session.rules[index])
    }

    func addTemplate(_ template: RuleTemplate) {
        let rules = template.makeRules().map(\.localized)
        attempt(orShow: "Template was not added: %@") {
            try session.append(rules)
            if let first = rules.first { show(first) }
            statusMessage = LocalizableMessage("Added %lld disabled template rules. Automation and script settings were not changed.", .number(rules.count))
        }
    }

    // MARK: Storing

    private static let commitFailure = "Could not save configuration. Automation was paused: %@"

    private func commit() { attempt(orShow: Self.commitFailure) { try session.commit() } }

    /// The Save command: also explains what keeps edits from being stored.
    func save() {
        guard attempt(orShow: Self.commitFailure, { try session.commit() }), !session.issues.isEmpty else { return }
        var lines: [LocalizableMessage] = ["Not saved yet. Fix these issues, then save again:"]
        lines += session.issues.prefix(5).map(\.message)
        if session.issues.count > 5 { lines.append(LocalizableMessage("…and %lld more.", .number(session.issues.count - 5))) }
        errorMessage = .joined(lines, separator: "\n")
    }

    /// Runs `body`. If it throws, shows `failure`, a format for the reason, and returns false.
    @discardableResult
    private func attempt(orShow failure: String, _ body: () throws -> Void) -> Bool {
        do {
            try body()
            return true
        } catch {
            show(error, as: failure)
            return false
        }
    }

    private func show(_ error: any Error, as failure: String) {
        errorMessage = error is ConfigurationSessionError ? .describing(error) : LocalizableMessage(failure, .message(.describing(error)))
    }

    // MARK: Settings

    var automationEnabled: Bool {
        get { session.applied.automationEnabled }
        set { set(\.automationEnabled, to: newValue) }
    }
    var allowsScripts: Bool {
        get { session.applied.allowScripts }
        set { set(\.allowScripts, to: newValue) }
    }
    var resumesAfterInterruption: Bool {
        get { session.applied.resumeAfterInterruption }
        set { set(\.resumeAfterInterruption, to: newValue) }
    }
    /// macOS keeps the actual registration. The configuration only mirrors it.
    private(set) var launchesAtLogin = SMAppService.mainApp.status == .enabled

    func setLaunchesAtLogin(_ value: Bool) {
        attempt(orShow: "Login item could not be changed: %@") {
            if value { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        }
        refreshLoginItem()
        set(\.launchAtLogin, to: launchesAtLogin)
    }
    func refreshLoginItem() { launchesAtLogin = SMAppService.mainApp.status == .enabled }

    private func set(_ setting: WritableKeyPath<Configuration, Bool>, to value: Bool) {
        attempt(orShow: Self.commitFailure) { try session.set(setting, to: value) }
    }

    private func pauseAfterInterruption() {
        attempt(orShow: "Automation remains paused in memory, but the paused state could not be saved: %@") {
            try session.set(\.automationEnabled, to: false)
        }
    }

    func requestNotifications() {
        Task {
            do {
                let isGranted = try await PermissionRequest.notifications()
                statusMessage = isGranted ? "Notifications are authorized."
                    : "Notifications were not authorized. You can change this in System Settings."
            } catch {
                show(error, as: "Notification permission could not be requested: %@")
            }
            engine.refreshPermissions()
        }
    }

    // MARK: Running

    var manualTargetDescription: String {
        guard let name = engine.manualTargetName else {
            return AppLocalization.text("No previous application is available. Switch to the intended target, then return to ActionFlow.")
        }
        return AppLocalization.format("%@ will be activated for this manual run.", name)
    }

    func runRule(_ rule: AutomationRule) {
        guard !session.isReadOnly else { return }
        engine.runManually(rule)
    }

    /// Records a chord into the selected rule.
    func startRecordingShortcut() {
        guard let id = selection else { return }
        engine.startRecordingShortcut { [weak self] keyCode, modifiers in
            self?.updateRule(id) { rule in
                if rule.trigger.kind != .doubleShortcut { rule.trigger.kind = .shortcut }
                rule.trigger.keyCode = keyCode
                rule.trigger.modifiers = modifiers
            }
        }
    }

    // MARK: Files

    func refreshSnapshots() {
        attempt(orShow: "Could not read snapshot history: %@") { try session.refreshSnapshots() }
    }

    func createSnapshot() {
        attempt(orShow: "Snapshot failed: %@") {
            try session.createSnapshot()
            statusMessage = "Private configuration snapshot created. No rules were run."
        }
    }

    func deleteSnapshot(_ snapshot: ConfigurationSnapshot) {
        attempt(orShow: "Snapshot could not be deleted: %@") {
            try session.deleteSnapshot(id: snapshot.id)
            statusMessage = "Snapshot deleted. Your current configuration was not changed."
        }
    }

    func restoreSnapshot(_ snapshot: ConfigurationSnapshot) {
        restore("Snapshot restored with every rule disabled.", orShow: "Snapshot restore failed: %@") {
            try session.restoreSnapshot(id: snapshot.id)
        }
    }

    func restoreBackup() {
        restore("Previous backup restored with every rule disabled.",
                orShow: "Backup restore failed. Review the saved files before retrying: %@") { try session.restoreBackup() }
    }

    private func restore(_ success: LocalizableMessage, orShow failure: String, _ body: () throws -> URL?) {
        engine.stopExecution()
        attempt(orShow: failure) {
            let preserved = try body()
            clearFilters()
            selection = session.rules.first?.id
            errorMessage = nil
            var messages = [success]
            if let preserved { messages.append(LocalizableMessage("Previous file preserved at %@.", .text(preserved.lastPathComponent))) }
            statusMessage = .joined(messages, separator: " ")
        }
    }

    func importRules() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt(orShow: "Import failed. Existing rules were kept. %@") {
            let rules = try session.readRules(from: url)
            try session.append(rules)
            statusMessage = LocalizableMessage("Imported %lld rules, all disabled. Review before enabling.", .number(rules.count))
        }
    }

    func exportRules() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "ActionFlow-rules.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt(orShow: "Export failed: %@") {
            try session.export(to: url)
            statusMessage = LocalizableMessage("Exported %lld rules. Scripts may contain personal data; review before sharing.",
                                               .number(session.rules.count))
        }
    }

    func revealConfigurationFolder() {
        let directory = session.url.deletingLastPathComponent()
        attempt(orShow: "Could not open the configuration folder: %@") {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            NSWorkspace.shared.open(directory)
        }
    }
}
