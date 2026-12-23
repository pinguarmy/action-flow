import SwiftUI
import ActionFlowCore

struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @State private var pendingDeletion: AutomationRule?
    @State private var showTemplateLibrary = false
    @AppStorage(GettingStartedCard.dismissedKey) private var gettingStartedDismissed = false

    /// Drag to reorder only when the list shows every rule in stored order: with a filter active
    /// the offsets would be positions in the filtered list, so dragging is disabled.
    private var ruleMoveAction: ((IndexSet, Int) -> Void)? {
        guard !model.session.isReadOnly && !model.isFiltering else { return nil }
        return { model.moveRules(fromOffsets: $0, toOffset: $1) }
    }

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 205, max: 240)
        } detail: {
            VStack(spacing: 0) {
                if model.session.isReadOnly {
                    configurationOwnershipBanner
                }
                if (!model.engine.permissions.accessibility || !model.engine.permissions.inputMonitoring)
                    && !GettingStartedCard.isVisible(model: model, dismissed: gettingStartedDismissed) {
                    permissionBanner
                }
                switch model.section {
                case .rules:
                    ruleWorkspace
                case .activity:
                    ActivityView()
                case .permissions:
                    PermissionsView()
                case .settings:
                    AppSettingsView()
                case .gestureLab:
                    GestureLabView()
                }
                statusBar
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .tint(ForgeStyle.accent)
        // The single declaration of the window minimum: sidebar 180 + rule list 250 + editor 440 + dividers.
        .frame(minWidth: 960, minHeight: 620)
        .navigationTitle("ActionFlow")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if model.engine.isExecuting {
                    Button(action: model.engine.stopExecution) {
                        Label(AppLocalization.text("Stop actions"), systemImage: "stop.circle")
                    }
                    .help(AppLocalization.text("Cancel the current action chain"))
                }
                if model.section == .rules {
                    Button(action: model.addRule) {
                        Label(AppLocalization.text("New rule"), systemImage: "plus")
                    }
                    .keyboardShortcut("n", modifiers: .command)
                    .help(AppLocalization.text("Create a disabled rule"))
                    .disabled(model.session.isReadOnly)
                    Button { showTemplateLibrary = true } label: {
                        Label(AppLocalization.text("Templates…"), systemImage: "square.stack")
                    }
                    .help(AppLocalization.text("Browse built-in rule templates"))
                    .disabled(model.session.isReadOnly)
                    Menu {
                        Button(AppLocalization.text("Import configuration…"), action: model.importRules)
                            .disabled(model.session.isReadOnly)
                        Button(AppLocalization.text("Export configuration…"), action: model.exportRules)
                    } label: {
                        Label(AppLocalization.text("Configuration"), systemImage: "ellipsis.circle")
                    }
                    .help(AppLocalization.text("Import or export configuration"))
                }
            }
        }
        .sheet(isPresented: $showTemplateLibrary) {
            TemplateLibraryView()
        }
        .alert(AppLocalization.text("Delete rule?"), isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        )) {
            Button(AppLocalization.text("Cancel"), role: .cancel) { pendingDeletion = nil }
            Button(AppLocalization.text("Delete"), role: .destructive) {
                if let rule = pendingDeletion { model.deleteRule(rule.id) }
                pendingDeletion = nil
            }
            .disabled(model.session.isReadOnly)
        } message: {
            Text(AppLocalization.format("%@ will be removed from your configuration.", pendingDeletion?.name ?? AppLocalization.text("This rule")))
        }
        .alert("ActionFlow", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button(AppLocalization.text("OK")) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage.map { AppLocalization.text($0) } ?? "")
        }
    }

    private var sidebar: some View {
        @Bindable var model = model
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "cursorarrow.motionlines")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(ForgeStyle.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "ActionFlow").font(.headline)
                        .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.85) : Color.primary)
                    Text(AppLocalization.text("Your Mac, your rules")).font(.caption)
                        .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.65) : Color.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 23)

            List(selection: Binding<SidebarSection?>(
                get: { model.section },
                set: { if let section = $0 { model.section = section } }
            )) {
                Section(AppLocalization.text("Workspace")) {
                    ForEach(SidebarSection.allCases) { section in
                        HStack {
                            Label {
                                Text(AppLocalization.text(section.title))
                                    .foregroundStyle(model.section == section ? Color.white : (colorScheme == .dark ? Color.white.opacity(0.85) : Color.primary))
                            } icon: {
                                Image(systemName: section.systemImage)
                                    .foregroundStyle(model.section == section ? Color.white : (colorScheme == .dark ? Color.white.opacity(0.65) : Color.secondary))
                            }
                            Spacer()
                            if section == .rules {
                                Text(model.session.rules.count, format: .number)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(model.section == section ? Color.white.opacity(0.8) : (colorScheme == .dark ? Color.white.opacity(0.65) : Color.secondary))
                            }
                        }
                        .padding(.vertical, 3)
                        .listRowBackground(model.section == section ? Color(red: 0.15, green: 0.43, blue: 0.31) : Color.clear)
                        .tag(section)
                    }
                }
            }
            .listStyle(.sidebar)
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: $model.automationEnabled) {
                    Text(AppLocalization.text("Automation")).font(.system(size: 12, weight: .semibold))
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(AppLocalization.text("Enable automation"))
                .disabled(model.session.isReadOnly)
                HStack(spacing: 5) {
                    Circle()
                        .fill(model.automationEnabled ? ForgeStyle.accent : Color.secondary)
                        .frame(width: 6, height: 6)
                    Text(AppLocalization.text(model.automationEnabled ? "Enabled rules can run" : "Paused. Rules will not run automatically."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
            .padding(12)
        }
    }

    private var configurationOwnershipBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.fill")
                .foregroundStyle(.orange)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(AppLocalization.text("Configuration is locked for this instance"))
                    .font(.callout.weight(.semibold))
                Text(AppLocalization.text("Another instance may own the configuration, or its writer lock could not be safely acquired. This instance cannot save changes or run rules. Close the other instance, then restart ActionFlow. Locks are never forcibly taken over."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(AppLocalization.text("You can still inspect, preview and export. Edits made here will not be saved."))
                    .font(.caption)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.09))
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
    }

    private var permissionBanner: some View {
        HStack(spacing: 9) {
            Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
            Text(AppLocalization.text("Some actions and global inputs need macOS permission."))
                .font(.callout)
            Spacer(minLength: 8)
            Button(AppLocalization.text("Review permissions")) { model.section = .permissions }
                .controlSize(.small)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.08))
        .overlay(alignment: .bottom) { Divider() }
    }

    private var ruleWorkspace: some View {
        @Bindable var model = model
        return HSplitView {
            VStack(spacing: 0) {
                GettingStartedCard()
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(AppLocalization.text("Rules")).font(.title2.weight(.semibold))
                        Spacer()
                        Text(AppLocalization.format("%lld enabled", Int64(model.enabledRuleCount)))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    TextField(AppLocalization.text("Search rules"), text: $model.query.text)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel(AppLocalization.text("Search rules"))
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            Text(AppLocalization.text("State"))
                                .font(.caption).foregroundStyle(.secondary)
                                .frame(width: 40, alignment: .leading)
                            Picker(AppLocalization.text("Filter rules by state"), selection: $model.query.status) {
                                ForEach(RuleStatusFilter.allCases) { status in
                                    Text(AppLocalization.text(status.title)).tag(status)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel(AppLocalization.text("Filter rules by state"))
                        }
                        HStack(spacing: 8) {
                            Text(AppLocalization.text("Group"))
                                .font(.caption).foregroundStyle(.secondary)
                                .frame(width: 40, alignment: .leading)
                            Picker(AppLocalization.text("Filter rules by group"), selection: $model.query.group) {
                                Text(AppLocalization.text("All groups")).tag(Optional<String>.none)
                                ForEach(RuleQuery.groups(in: model.session.rules), id: \.self) { group in
                                    Text(group.isEmpty ? AppLocalization.text("Ungrouped") : group)
                                        .tag(Optional(group))
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel(AppLocalization.text("Filter rules by group"))
                        }
                    }
                    .controlSize(.small)
                    HStack(alignment: .firstTextBaseline) {
                        Text(AppLocalization.format("%lld of %lld rules", Int64(model.filteredRules.count), Int64(model.session.rules.count)))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        if model.isFiltering {
                            Button(AppLocalization.text("Clear filters"), action: model.clearFilters)
                                .font(.caption)
                                .buttonStyle(.borderless)
                        }
                    }
                }
                .padding(16)
                Divider()
                if model.filteredRules.isEmpty {
                    ForgeEmptyState(
                        symbol: model.isFiltering ? "line.3.horizontal.decrease.circle" : "cursorarrow.and.square.on.square.dashed",
                        title: model.isFiltering ? "No matching rules" : "Start with one rule",
                        message: model.isFiltering ? "Try another search, state or group, or clear all filters." : "Choose an input, then decide what your Mac should do."
                    ) {
                        if model.isFiltering {
                            Button(AppLocalization.text("Clear filters"), action: model.clearFilters)
                        } else {
                            Button(AppLocalization.text("New rule"), action: model.addRule)
                                .buttonStyle(.borderedProminent)
                                .disabled(model.session.isReadOnly)
                        }
                    }
                } else {
                    List(selection: $model.selection) {
                        ForEach(model.filteredRules) { rule in
                            ruleRow(rule)
                                .tag(rule.id)
                                .contextMenu {
                                    Button(AppLocalization.text("Duplicate")) { model.duplicateRule(rule) }
                                        .disabled(model.session.isReadOnly)
                                    Button(AppLocalization.text(rule.enabled ? "Disable rule" : "Enable rule")) {
                                        model.setRule(rule.id, enabled: !rule.enabled)
                                    }
                                    .disabled(model.session.isReadOnly || (!rule.enabled && !RuleValidator.isValid(rule)))
                                    Divider()
                                    Button(AppLocalization.text("Delete…"), role: .destructive) { pendingDeletion = rule }
                                        .disabled(model.session.isReadOnly)
                                }
                        }
                        .onMove(perform: ruleMoveAction)
                    }
                    .listStyle(.inset)
                }
                Divider()
                HStack {
                    Button(action: model.addRule) { Label(AppLocalization.text("New rule"), systemImage: "plus") }
                        .buttonStyle(.borderless)
                        .disabled(model.session.isReadOnly)
                    Spacer()
                    Text(AppLocalization.text("Local only")).font(.caption).foregroundStyle(.tertiary)
                }
                .padding(13)
            }
            .frame(minWidth: 250, idealWidth: 285, maxWidth: 350)
            .background(Color(nsColor: .controlBackgroundColor))

            if let rule = model.selectedRule {
                RuleEditor(
                    rule: ruleBinding(rule),
                    onDuplicate: { model.duplicateRule(rule) },
                    onDelete: { pendingDeletion = rule }
                )
                .id(rule.id)
                .frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ForgeEmptyState(
                    symbol: "slider.horizontal.3",
                    title: "A small shortcut. A useful change.",
                    message: "Select a rule to edit its trigger, app conditions and actions. New rules stay disabled until you enable them."
                ) {
                    Button(AppLocalization.text("Create a rule"), action: model.addRule)
                        .buttonStyle(.borderedProminent)
                        .disabled(model.session.isReadOnly)
                }
                .frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var statusBar: some View {
        HStack(spacing: 7) {
            Image(systemName: model.automationEnabled ? "bolt.circle" : "pause.circle")
                .foregroundStyle(model.automationEnabled ? ForgeStyle.accent : .secondary)
            Text(AppLocalization.text(model.statusMessage ?? "Configuration is stored on this Mac."))
                .lineLimit(1)
            Spacer()
            Text(AppLocalization.format("%lld rules", Int64(model.session.rules.count)))
                .monospacedDigit()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    /// Same gating as the context menu: an enabled rule can always be switched off, but a disabled
    /// rule with validation errors cannot be switched on. Nothing is switched without the lease.
    private func ruleRow(_ rule: AutomationRule) -> RuleListRow {
        let blockedByValidation = !rule.enabled && !RuleValidator.isValid(rule)
        let isEnabled = Binding<Bool>(
            get: { model.session.rules.first(where: { $0.id == rule.id })?.enabled ?? rule.enabled },
            set: { value in model.setRule(rule.id, enabled: value) }
        )
        return RuleListRow(rule: rule,
                           isEnabled: isEnabled,
                           canToggle: !model.session.isReadOnly && !blockedByValidation,
                           blockedByValidation: blockedByValidation,
                           hasConflict: model.conflictingRuleIDs.contains(rule.id))
    }

    private func ruleBinding(_ fallback: AutomationRule) -> Binding<AutomationRule> {
        Binding(
            get: { model.session.rules.first(where: { $0.id == fallback.id }) ?? fallback },
            set: { value in model.updateRule(fallback.id) { $0 = value } }
        )
    }
}

private struct RuleListRow: View {
    let rule: AutomationRule
    let isEnabled: Binding<Bool>
    let canToggle: Bool
    let blockedByValidation: Bool
    var hasConflict = false

    private static let conflictHelp = "Shares its trigger with another enabled rule"

    private var accessibilitySummary: String {
        let base = AppLocalization.format("%@, %@, %@, %lld actions", rule.name, AppLocalization.text(rule.enabled ? "enabled" : "disabled"), AppLocalization.text(rule.trigger.summary), Int64(rule.actions.count))
        return hasConflict ? base + ", " + AppLocalization.text(Self.conflictHelp) : base
    }

    private var displayName: String {
        rule.name.isEmpty ? AppLocalization.text("Untitled rule") : rule.name
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            details
            if hasConflict {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help(AppLocalization.text(Self.conflictHelp))
                    // The row's combined accessibility label already announces the conflict.
                    .accessibilityHidden(true)
            }
            // A separate accessible control: the combined text element above must not swallow it.
            Toggle(AppLocalization.format("Enable %@", displayName), isOn: isEnabled)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .disabled(!canToggle)
                .help(blockedByValidation ? AppLocalization.text("Resolve the validation messages before enabling this rule") : "")
        }
        .padding(.vertical, 8)
    }

    private var details: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: rule.trigger.kind.forgeSymbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(rule.enabled ? ForgeStyle.accent : .secondary)
                .frame(width: 28, height: 30)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                Text(AppLocalization.text(rule.trigger.summary))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(rule.group.isEmpty ? AppLocalization.text("My rules") : rule.group)
                    Text(verbatim: "·")
                    Text(String(format: AppLocalization.text(rule.actions.count == 1 ? "%lld action" : "%lld actions"), Int64(rule.actions.count)))
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilitySummary)
    }
}
