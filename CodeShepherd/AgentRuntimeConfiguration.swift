import Foundation
import SwiftUI

struct AgentRuntimeConfiguration: Equatable {
    struct Setting: Equatable, Identifiable {
        let label: String
        let value: String
        var id: String { label }
    }

    let session: [Setting]
    let project: [Setting]

    init(thread: JSONObject, defaults: JSONObject?) {
        session = Self.settings(thread, fields: [
            ("Model", "model"), ("Provider", "modelProvider"), ("Reasoning Effort", "reasoningEffort"),
            ("History Mode", "historyMode"), ("Codex CLI", "cliVersion")
        ])
        project = Self.settings(defaults ?? [:], fields: [
            ("Model", "model"), ("Provider", "model_provider"), ("Reasoning Effort", "model_reasoning_effort"),
            ("Approval Policy", "approval_policy"), ("Sandbox", "sandbox_mode"), ("Service Tier", "service_tier")
        ])
    }

    private static func settings(_ object: JSONObject, fields: [(String, String)]) -> [Setting] {
        fields.map { label, key in
            let value = object.string(key).flatMap { $0.isEmpty ? nil : EvaluationPrivacy.redact($0) }
            return Setting(label: label, value: value ?? "Not reported")
        }
    }
}

struct ConfigurationSessionPage {
    let sessions: [Session]
    let nextCursor: String?
}

enum AgentConfigurationError: LocalizedError {
    case savedValueUnavailable, missingSession, activeSession, invalidName

    var errorDescription: String? {
        switch self {
        case .savedValueUnavailable: "Codex did not confirm the requested value."
        case .missingSession: "Codex did not return the selected session."
        case .activeSession: "Finish the active turn or resolve its request before archiving this session."
        case .invalidName: "Enter a session name."
        }
    }
}

struct AgentRuntimeConfigurationView: View {
    @ObservedObject var workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var archived = false
    @State private var roster: [Session] = []
    @State private var selected: String?
    @State private var cursor: String?
    @State private var loadingRoster = false
    @State private var reading = false
    @State private var changing = false
    @State private var runtime: AgentRuntimeConfiguration?
    @State private var runtimeError: String?
    @State private var notice: String?
    @State private var error: String?
    @State private var renaming = false
    @State private var name = ""
    @State private var confirmArchive = false
    @State private var showingSessionSettings = true
    @State private var showingProjectDefaults = false

    private struct RosterRefresh: Hashable {
        let connected: Bool
        let archived: Bool
    }

    var body: some View {
        GroupBox("Session Runtime") {
            VStack(alignment: .leading, spacing: 13) {
                if workspace.connected {
                    HStack {
                        Picker("Sessions", selection: $archived) {
                            Text("Current").tag(false)
                            Text("Archived").tag(true)
                        }.pickerStyle(.segmented).fixedSize()
                        Spacer()
                        Button("Refresh", systemImage: "arrow.clockwise") {
                            perform {
                                try await loadRoster()
                                await loadRuntime()
                            }
                        }
                    }
                    if !roster.isEmpty {
                        Picker("Session", selection: $selected) {
                            Text("Select").tag(nil as String?)
                            ForEach(roster) { session in
                                Text(shortName(session)).tag(Optional(session.id))
                            }
                        }
                        if cursor != nil {
                            Button("Load More") { perform { try await loadRoster(more: true) } }.buttonStyle(.link)
                        }
                    } else {
                        Text(loadingRoster ? "Loading sessions…" : archived ? "No archived sessions" : "No sessions reported")
                            .foregroundStyle(.secondary)
                    }
                    if let session = roster.first(where: { $0.id == selected }) {
                        LabeledContent("Session ID", value: session.id).textSelection(.enabled)
                        lifecycle(session)
                        if reading { ProgressView().controlSize(.small) }
                        if let runtime {
                            configuration("Reported by the Session", settings: runtime.session, expanded: $showingSessionSettings)
                            configuration("Project Defaults", settings: runtime.project, expanded: $showingProjectDefaults)
                        }
                        if let runtimeError { Text(runtimeError).foregroundStyle(.secondary) }
                    }
                    if let notice { Text(notice).foregroundStyle(.secondary) }
                } else {
                    Text("Connect to Codex to inspect runtime settings and manage sessions.")
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(changing)
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: RosterRefresh(connected: workspace.connected, archived: archived)) {
            roster = []
            cursor = nil
            selected = nil
            guard workspace.connected else { return }
            do { try await loadRoster() }
            catch is CancellationError { return }
            catch { self.error = error.localizedDescription }
        }
        .task(id: selected) { await loadRuntime() }
        .onChange(of: selected) { notice = nil }
        .alert("Rename Session", isPresented: $renaming) {
            TextField("Session Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                guard let selected else { return }
                perform {
                    let renamed = try await workspace.renameConfiguredSession(selected, name: name)
                    if let index = roster.firstIndex(where: { $0.id == renamed.id }) { roster[index] = renamed }
                    notice = "Name confirmed by Codex."
                }
            }
        }
        .confirmationDialog("Archive Session?", isPresented: $confirmArchive, titleVisibility: .visible) {
            Button("Archive", role: .destructive) {
                guard let selected else { return }
                perform {
                    try await workspace.setConfigurationArchived(true, id: selected)
                    try await loadRoster()
                    notice = "Archive confirmed by Codex."
                }
            }
        } message: {
            Text("Move this session to Archived. You can restore it there.")
        }
        .alert("Session Runtime", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
    }

    private func lifecycle(_ session: Session) -> some View {
        HStack {
            if archived {
                Button("Restore Session") {
                    perform {
                        try await workspace.setConfigurationArchived(false, id: session.id)
                        try await loadRoster()
                        notice = "Restore confirmed by Codex."
                    }
                }
            } else {
                Button("Open Session") {
                    perform {
                        _ = try await workspace.resumeConfiguredSession(session.id)
                        await workspace.select(session.id)
                        dismiss()
                    }
                }
                Button("Rename…") {
                    name = session.title
                    renaming = true
                }
                Button("Archive…") { confirmArchive = true }
                    .disabled(workspace.liveTurns[session.id] != nil || workspace.pending.contains { $0.thread == session.id })
            }
        }
    }

    private func configuration(_ title: String, settings: [AgentRuntimeConfiguration.Setting],
                               expanded: Binding<Bool>) -> some View {
        DisclosureGroup(title, isExpanded: expanded) {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(settings) { setting in
                    LabeledContent(setting.label, value: setting.value)
                }
            }
            .padding(.vertical, 7)
            .textSelection(.enabled)
        }
    }

    private func shortName(_ session: Session) -> String {
        session.title.split(whereSeparator: \.isNewline).first.map(String.init) ?? session.title
    }

    private func loadRoster(more: Bool = false) async throws {
        let filter = archived
        loadingRoster = true
        defer { if !Task.isCancelled { loadingRoster = false } }
        let page = try await workspace.configurationSessions(archived: filter, cursor: more ? cursor : nil)
        guard !Task.isCancelled, archived == filter else { return }
        if more {
            let known = Set(roster.map(\.id))
            roster.append(contentsOf: page.sessions.filter { !known.contains($0.id) })
        } else {
            roster = page.sessions
            if !filter {
                let reported = Set(roster.map(\.id))
                roster.append(contentsOf: workspace.mcpLoadedSessions.filter { !reported.contains($0.id) })
            }
        }
        cursor = page.nextCursor
        if !roster.contains(where: { $0.id == selected }) {
            selected = (roster.first { $0.id == workspace.selectedSession } ?? roster.first)?.id
        }
    }

    private func loadRuntime() async {
        runtime = nil
        runtimeError = nil
        guard let selected else { reading = false; return }
        reading = true
        defer { if !Task.isCancelled { reading = false } }
        do {
            let value = try await workspace.readRuntimeConfiguration(thread: selected)
            guard !Task.isCancelled, self.selected == selected else { return }
            runtime = value
        } catch is CancellationError {
            return
        } catch {
            if self.selected == selected { runtimeError = error.localizedDescription }
        }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !changing else { return }
        changing = true
        Task {
            defer { changing = false }
            do { try await action() }
            catch { self.error = error.localizedDescription }
        }
    }
}

@Observable
private final class ClaudeRuntimeEditor {
    var runtimes = [ClaudeRuntime.subscription]
    var selectedID = ClaudeRuntime.subscriptionID
    var draft = ClaudeConnection()
    var name = ""
    var models = ""
    var defaultModel = ""
    var adding = false
    var message: String?
    var failed = false
    var loaded = false
    var saving = false

    var availableModels: [String] {
        models.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    var selected: ClaudeRuntime? { runtimes.first { $0.id == selectedID } }

    var canStartEditing: Bool { loaded && !saving && !adding && selected?.connection == nil }

    var changed: Bool {
        adding || draft != selected?.connection || name != selected?.name
            || availableModels != selected?.models || (defaultModel.isEmpty ? nil : defaultModel) != selected?.defaultModel
    }

    func select(_ id: String) {
        selectedID = id
        adding = false
        draft = selected?.connection ?? ClaudeConnection()
        name = selected?.name ?? ""
        models = selected?.models.joined(separator: ", ") ?? ""
        defaultModel = selected?.defaultModel ?? ""
        message = nil
        failed = false
    }

    func addGateway() {
        adding = true
        draft = ClaudeConnection()
        name = ""
        models = ""
        defaultModel = ""
        message = nil
        failed = false
    }
}

private struct ClaudeConnectionView: View {
    let workspace: Workspace
    let subscriptionEnabled: Bool
    @Bindable var editor: ClaudeRuntimeEditor

    private typealias Style = Theme.AgentConfiguration.Claude

    var body: some View {
        VStack(alignment: .leading, spacing: Style.sectionSpacing) {
            HStack(spacing: Style.actionSpacing) {
                if subscriptionEnabled {
                    Text("Subscription").font(.subheadline.weight(.medium))
                    Spacer(minLength: 0)
                    Button("Remove", role: .destructive) {
                        workspace.setClaudeSubscriptionEnabled(false)
                    }
                    .accessibilityLabel("Remove Claude Code Subscription")
                } else {
                    Button("Add Subscription") { workspace.setClaudeSubscriptionEnabled(true) }
                    Spacer(minLength: 0)
                }
            }
            if editor.adding {
                GroupBox {
                    VStack(alignment: .leading, spacing: Style.cardSpacing) {
                        Text("New Gateway").font(.headline).accessibilityAddTraits(.isHeader)
                        Divider()
                        gatewayFields
                    }
                }
            }
            ForEach(editor.runtimes.filter { $0.connection != nil }) { runtime in
                GroupBox {
                    VStack(alignment: .leading, spacing: Style.cardSpacing) {
                        HStack(spacing: Style.actionSpacing) {
                            Text(runtime.name)
                                .font(.headline)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityAddTraits(.isHeader)
                            Spacer(minLength: 0)
                            if runtime.id != editor.selectedID || editor.adding {
                                Button("Edit…") { editor.select(runtime.id) }
                                    .accessibilityLabel("Edit " + runtime.name)
                                    .disabled(!editor.canStartEditing)
                            }
                        }
                        Divider()
                        if runtime.id == editor.selectedID && !editor.adding {
                            gatewayFields
                        } else {
                            gatewaySummary(runtime)
                        }
                    }
                }
            }
            if let message = editor.message {
                Text(message).font(.caption).foregroundStyle(editor.failed ? Color.red : Color.secondary)
            } else if !editor.loaded {
                ProgressView().accessibilityLabel("Loading Claude Code runtimes")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .controlSize(Style.controlSize)
        .groupBoxStyle(AgentConfigurationPanelStyle(inset: Style.cardInset, spacing: Style.cardSpacing,
                                                     showsLabel: false))
        .disabled(editor.saving)
        .task(id: workspace.claudeConnectionRevision) {
            do {
                let catalog = try await ClaudeRuntimeStore.read()
                try Task.checkCancellation()
                let keepDraft = editor.loaded && (editor.adding || (editor.selected?.connection != nil && editor.changed))
                let previous = editor.selected
                editor.runtimes = catalog.runtimes
                if !editor.loaded || (!keepDraft && previous != editor.selected) {
                    editor.select(editor.selectedID)
                }
                editor.loaded = true
            } catch {
                guard !Task.isCancelled else { return }
                editor.message = error.localizedDescription
                editor.failed = true
            }
        }
    }

    private func gatewaySummary(_ runtime: ClaudeRuntime) -> some View {
        VStack(alignment: .leading, spacing: Style.summarySpacing) {
            if let connection = runtime.connection {
                LabeledContent("Base URL") {
                    Text(connection.baseURL).font(.system(.caption, design: .monospaced))
                }
            }
            if !runtime.models.isEmpty {
                LabeledContent("Models", value: runtime.models.joined(separator: ", "))
            }
            LabeledContent("Default model", value: runtime.defaultModel ?? "Runtime default")
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var gatewayFields: some View {
        VStack(alignment: .leading, spacing: Style.rowSpacing) {
            LabeledContent("Name") {
                TextField("Name", text: $editor.name)
                    .labelsHidden().textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("claude-runtime-name")
            }
            LabeledContent("Base URL") {
                TextField("Base URL", text: $editor.draft.baseURL)
                    .labelsHidden().textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("claude-connection-base-url")
            }
            LabeledContent("Models") {
                TextField("Comma-separated model IDs", text: $editor.models)
                    .labelsHidden().textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("claude-runtime-models")
            }
            Picker("Default model", selection: $editor.defaultModel) {
                Text("Runtime default").tag("")
                ForEach(Array(Set(editor.availableModels)).sorted(), id: \.self) { Text($0).tag($0) }
            }
            .onChange(of: editor.availableModels) { _, available in
                if !available.contains(editor.defaultModel) { editor.defaultModel = "" }
            }
            Picker("Authentication", selection: $editor.draft.authentication) {
                ForEach(ClaudeConnection.Authentication.allCases, id: \.self) {
                    Text($0.environmentKey).tag($0)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: Style.summarySpacing) {
                Text(editor.draft.authentication.environmentKey).font(.caption)
                SecureField(editor.draft.authentication.environmentKey, text: $editor.draft.credential)
                    .labelsHidden().textFieldStyle(.roundedBorder)
            }
            DisclosureGroup("Headers") {
                LabeledContent("Custom headers") {
                    SecureField("Name: Value", text: $editor.draft.customHeaders).textFieldStyle(.roundedBorder)
                }
                LabeledContent("Gateway hint headers") {
                    SecureField("Gateway hint headers", text: $editor.draft.gatewayHints).textFieldStyle(.roundedBorder)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { editor.select(ClaudeRuntime.subscriptionID) }
                if editor.saving { ProgressView().controlSize(.small) }
                Button("Save", action: save).disabled(!editor.loaded || !editor.changed)
            }
        }
    }

    private func save() {
        let runtime = ClaudeRuntime(id: editor.adding ? UUID().uuidString : editor.selectedID,
                                    name: editor.name, connection: editor.draft, models: editor.availableModels,
                                    defaultModel: editor.defaultModel.isEmpty ? nil : editor.defaultModel)
        editor.saving = true
        Task {
            defer { editor.saving = false }
            do {
                editor.runtimes = try await workspace.saveClaudeRuntime(runtime).runtimes
                editor.select(ClaudeRuntime.subscriptionID)
                editor.message = "Saved"
            } catch {
                editor.message = error.localizedDescription
                editor.failed = true
            }
        }
    }
}

private struct AgentConfigurationPanelStyle: GroupBoxStyle {
    var inset: CGFloat = 16
    var spacing: CGFloat = 14
    var showsLabel = true

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            if showsLabel {
                configuration.label.font(.headline).accessibilityAddTraits(.isHeader)
                Divider()
            }
            configuration.content
        }
        .padding(inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(Color.secondary.opacity(0.23))
            .allowsHitTesting(false))
    }
}

enum SettingsSection: String, Hashable {
    case workflow = "Workflow", insight = "Insight", shortcuts = "Shortcuts", notifications = "Notifications"
    case runtime = "Runtime"
    case apiConfiguration = "API Configuration"
    case evaluationProfiles = "Evaluation Profiles"

    var icon: String {
        switch self {
        case .workflow: "chart.bar.xaxis"
        case .insight: "text.magnifyingglass"
        case .shortcuts: "keyboard"
        case .notifications: "bell"
        case .runtime: "gearshape"
        case .apiConfiguration: "network"
        case .evaluationProfiles: "list.bullet.clipboard"
        }
    }
}

struct SettingsCenter: View {
    @ObservedObject var workspace: Workspace
    let shortcut: CommandPaletteShortcut
    let reminders: ApprovalReminders

    private typealias Design = Theme.Settings

    var body: some View {
        HStack(spacing: .zero) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Sidebar.groupSpacing) {
                    group("Agents", sections: [.runtime, .apiConfiguration, .evaluationProfiles])
                    group("Workspace", sections: [.workflow, .insight, .shortcuts, .notifications])
                }
                .padding(Theme.Sidebar.inset)
            }
            .frame(width: Design.sidebarWidth)
            .background(Theme.Sidebar.background)
            .accessibilityLabel("Settings categories")

            Divider()

            VStack(alignment: .leading, spacing: .zero) {
                Text(workspace.settingsSection.rawValue)
                    .font(Theme.Inspector.titleFont)
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Design.contentInset)
                Divider()
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
        .frame(minWidth: Design.minimumWidth, minHeight: Design.minimumHeight)
        .tint(Theme.accent)
        .disclosureGroupStyle(Theme.disclosureGroup)
    }

    private func group(_ title: String, sections: [SettingsSection]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Sidebar.rowSpacing) {
            Text(title)
                .font(Theme.Sidebar.groupHeadingFont)
                .foregroundStyle(.secondary)
                .padding(.horizontal, Theme.Sidebar.rowInset)
                .accessibilityAddTraits(.isHeader)
            ForEach(sections, id: \.self) { section in
                let selected = workspace.settingsSection == section
                SidebarRow(icon: section.icon, selected: selected, action: {
                    workspace.settingsSection = section
                }) {
                    Text(section.rawValue).font(Theme.Sidebar.titleFont(selected: selected))
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    @ViewBuilder private var detail: some View {
        switch workspace.settingsSection {
        case .runtime:
            AgentConfigurationCenter(workspace: workspace)
        case .apiConfiguration:
            APIConfigurationView(workspace: workspace)
        case .evaluationProfiles:
            SessionEvaluationProfilesView(coordinator: workspace.sessionEvaluation, workspace: workspace)
        case .workflow:
            WorkflowSettingsView(workspace: workspace)
                .scrollContentBackground(.hidden)
        case .insight:
            SessionTurnJudgeSettings(workspace: workspace)
        case .shortcuts:
            CommandPaletteShortcutSettings(shortcut: shortcut)
                .scrollContentBackground(.hidden)
        case .notifications:
            ApprovalReminderSettings(reminders: reminders)
                .scrollContentBackground(.hidden)
        }
    }
}

struct SettingsSectionLink: View {
    @Environment(\.openSettings) private var openSettings
    let title: String
    let section: SettingsSection
    let workspace: Workspace

    var body: some View {
        Button(title) {
            workspace.settingsSection = section
            openSettings()
        }
    }
}

private struct APIConfigurationView: View {
    private typealias Design = Theme.Settings
    @ObservedObject var workspace: Workspace
    @State private var inherited: [(name: String, target: EvaluationJudgeTarget)] = []
    @State private var editor: APIConfigurationEditor.Destination?
    @State private var error: String?
    @State private var removing: ConfiguredLLMAPI?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Design.sectionSpacing) {
                HStack {
                    Text("Saved APIs").font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Add API", systemImage: "plus") { editor = .managed(nil) }
                        .buttonStyle(PrimaryButtonStyle())
                }
                if workspace.configuredLLMAPIs.isEmpty {
                    Text("No APIs added").foregroundStyle(.secondary)
                }
                ForEach(workspace.configuredLLMAPIs) { api in
                    connectionRow(api.name, target: api.target, models: api.models) {
                        Button("Edit") { editor = .managed(api) }
                            .accessibilityLabel("Edit \(api.name)")
                        Button("Remove", role: .destructive) { removing = api }
                            .accessibilityLabel("Remove \(api.name)")
                    }
                }
                if !inherited.isEmpty {
                    Text("From Codex").font(.headline).accessibilityAddTraits(.isHeader)
                    ForEach(inherited, id: \.target.provider) { connection in
                        connectionRow(connection.name, target: connection.target, models: []) {
                            if connection.target.credentialEnvironment != nil {
                                Button("Manage Key") { editor = .inherited(connection.name, connection.target) }
                                    .accessibilityLabel("Manage \(connection.name) Key")
                            }
                        }
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .frame(maxWidth: Design.detailWidth, alignment: .leading)
            .padding(Design.contentInset)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: workspace.connected) {
            inherited = []
            do {
                let connections = try await workspace.legacyEvaluationAPIs()
                if !Task.isCancelled { inherited = connections }
            } catch {
                if !Task.isCancelled, workspace.connected { self.error = error.localizedDescription }
            }
        }
        .sheet(item: $editor) { APIConfigurationEditor(workspace: workspace, destination: $0) }
        .confirmationDialog("Remove API?", isPresented: Binding(get: { removing != nil }, set: { showing in
            if !showing { removing = nil }
        }), titleVisibility: .visible, presenting: removing) { api in
            Button("Remove \(api.name)", role: .destructive) {
                do { try workspace.removeLLMAPI(api) }
                catch { self.error = error.localizedDescription }
            }
        } message: { api in
            Text("CodeShepherd will remove this connection and any saved key. Profiles using \(api.name) will need another connection.")
        }
    }

    private func connectionRow<Actions: View>(_ name: String, target: EvaluationJudgeTarget, models: [String],
                                               @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .top, spacing: Design.rowSpacing) {
            VStack(alignment: .leading, spacing: Design.rowSpacing) {
                Label(name, systemImage: "network").font(.headline)
                Text(target.endpoint.absoluteString).foregroundStyle(.secondary).textSelection(.enabled)
                if !models.isEmpty {
                    Text(models.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: Design.rowSpacing)
            HStack(spacing: Design.rowSpacing, content: actions)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard()
    }
}

private struct APIConfigurationEditor: View {
    enum Destination: Identifiable {
        case managed(ConfiguredLLMAPI?)
        case inherited(String, EvaluationJudgeTarget)

        var id: String {
            switch self {
            case .managed(let api): api?.id ?? "new"
            case .inherited(_, let target): target.provider
            }
        }

        var title: String {
            switch self {
            case .managed(nil): "Add API"
            case .managed: "Edit API"
            case .inherited(let name, _): name + " API Key"
            }
        }

        var savedTarget: EvaluationJudgeTarget? {
            switch self {
            case .managed(let api): api?.target
            case .inherited(_, let target): target
            }
        }
    }

    private typealias Design = Theme.Settings
    @Environment(\.dismiss) private var dismiss
    let workspace: Workspace
    let destination: Destination
    @State private var vendor: LLMAPIVendor
    @State private var name: String
    @State private var endpoint: String
    @State private var models: String
    @State private var key = ""
    @State private var hasKey = false
    @State private var error: String?

    init(workspace: Workspace, destination: Destination) {
        self.workspace = workspace
        self.destination = destination
        if case .managed(let api) = destination {
            _vendor = State(initialValue: api?.vendor ?? .openAI)
            _name = State(initialValue: api?.name ?? "")
            _endpoint = State(initialValue: api?.vendor == .custom ? api?.endpoint.absoluteString ?? "" : "")
            _models = State(initialValue: api?.models.joined(separator: ", ") ?? "")
        } else {
            _vendor = State(initialValue: .custom)
            _name = State(initialValue: "")
            _endpoint = State(initialValue: "")
            _models = State(initialValue: "")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.sectionSpacing) {
            Text(destination.title).font(Theme.Inspector.titleFont).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: Design.rowSpacing) {
                if case .managed = destination {
                    SettingsFieldRow(title: "Vendor") {
                        Picker("Vendor", selection: $vendor) {
                            ForEach(LLMAPIVendor.allCases) { Text($0.name).tag($0) }
                        }
                        .onChange(of: vendor) { models = "" }
                    }
                    SettingsFieldRow(title: "Name") {
                        TextField("Name", text: $name, prompt: Text("Connection name"))
                    }
                    if vendor == .custom {
                        SettingsFieldRow(title: "Responses URL") {
                            TextField("Responses URL", text: $endpoint, prompt: Text("https://api.example.com/v1/responses"))
                        }
                    } else {
                        SettingsFieldRow(title: "Base URL") {
                            Text(vendor.baseURL).foregroundStyle(.secondary).textSelection(.enabled)
                                .accessibilityLabel("Base URL, \(vendor.baseURL)")
                        }
                    }
                } else if let target = destination.savedTarget {
                    Text(target.endpoint.absoluteString).foregroundStyle(.secondary).textSelection(.enabled)
                }
                SettingsFieldRow(title: "API key") {
                    SecureField("API key", text: $key, prompt: Text(hasKey ? "Leave blank to keep the saved key" : "API key"))
                }
                if case .managed = destination {
                    if vendor == .custom {
                        modelField
                    } else {
                        DisclosureGroup("Models") { modelField.padding(.top, Design.rowSpacing) }
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .textFieldStyle(.roundedBorder)
            HStack(spacing: Design.rowSpacing) {
                if case .inherited(_, let target) = destination, hasKey {
                    Button("Remove Key", role: .destructive) {
                        do { try SessionTurnJudgeKeychain.remove(target); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.bordered).keyboardShortcut(.cancelAction)
                Button("Save", action: save).buttonStyle(.borderedProminent)
            }
        }
        .padding(Design.contentInset)
        .frame(width: Design.connectionEditorWidth)
        .onAppear {
            if let target = destination.savedTarget {
                do {
                    hasKey = try SessionTurnJudgeKeychain.contains(target)
                        || (target.managedAPI == true && target.credentialEnvironment.flatMap(EvaluationJudgeTarget.environmentKey) != nil)
                }
                catch { self.error = error.localizedDescription }
            }
        }
    }

    private var modelField: some View {
        SettingsFieldRow(title: "Model IDs") {
            TextField("Model IDs", text: $models, prompt: Text(vendor.defaultModel ?? "Separate model IDs with commas"))
        }
    }

    private func save() {
        do {
            switch destination {
            case .managed(let previous):
                let keepEnvironment = vendor == .openAI && previous?.target.credentialEnvironment != nil
                    && key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let api = try ConfiguredLLMAPI(id: previous?.id ?? workspace.newLLMAPIID(for: vendor), name: name,
                                               endpoint: endpoint, models: models, vendor: vendor,
                                               usesLegacyEnvironment: keepEnvironment)
                try workspace.saveLLMAPI(api, key: key)
            case .inherited(_, let target):
                try SessionTurnJudgeKeychain.save(key, for: target)
            }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

private struct AgentConfigurationCenter: View {
    private enum PlatformPage: String, CaseIterable, Identifiable {
        case codex = "Codex"
        case claudeCode = "Claude Code"
        case deepSeek = "DeepSeek Harness"
        case qcoder = "Qcoder"

        var id: Self { self }

        var platform: AgentPlatform? {
            switch self {
            case .codex: .codex
            case .claudeCode: .claudeCode
            case .deepSeek, .qcoder: nil
            }
        }

        var icon: String {
            switch self {
            case .codex: "terminal"
            case .claudeCode: "sparkle"
            case .deepSeek: "point.3.connected.trianglepath.dotted"
            case .qcoder: "chevron.left.forwardslash.chevron.right"
            }
        }

        var tint: Color {
            switch self {
            case .codex: .blue
            case .claudeCode: .orange
            case .deepSeek: .indigo
            case .qcoder: .teal
            }
        }
    }

    private enum SetupCheck {
        case checking
        case available([AgentModelChoice])
        case failed(String)
    }

    private enum CodexTool: String, Identifiable {
        case mcp = "Codex MCP Servers"
        case sessionRuntime = "Session Runtime"

        var id: Self { self }
    }

    @ObservedObject var workspace: Workspace
    @State private var page: PlatformPage?
    @State private var scrollPosition = ScrollPosition(edge: .top)
    @State private var claudeEditor = ClaudeRuntimeEditor()
    @State private var checks: [AgentPlatform: SetupCheck] = [:]
    @State private var checkTasks: [AgentPlatform: Task<Void, Never>] = [:]
    @State private var codexTool: CodexTool?
    @State private var checkedClaudeRuntimeName: String?

    private typealias Style = Theme.AgentConfiguration

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: page == .claudeCode ? Style.Claude.sectionSpacing : Style.sectionSpacing) {
                if let page {
                    detail(page)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Style.platformCardMinimumWidth),
                                                spacing: Style.platformCardSpacing)],
                              spacing: Style.platformCardSpacing) {
                        ForEach(PlatformPage.allCases, content: platformCard)
                    }
                }
            }
            .frame(maxWidth: page == .claudeCode ? Style.Claude.contentWidth : Style.contentWidth, alignment: .topLeading)
            .padding(Style.contentInset)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollPosition($scrollPosition)
        .onChange(of: page) { scrollPosition.scrollTo(edge: .top) }
        .groupBoxStyle(AgentConfigurationPanelStyle())
        .sheet(item: $codexTool) { tool in
            ConfigurationSheet(title: tool.rawValue) {
                switch tool {
                case .mcp:
                    MCPManagementView(workspace: workspace)
                case .sessionRuntime:
                    AgentRuntimeConfigurationView(workspace: workspace)
                }
            }
        }
        .onChange(of: workspace.claudeConnectionRevision) { _, _ in invalidateCheck(.claudeCode) }
        .onChange(of: workspace.claudeSubscriptionEnabled) { _, _ in invalidateCheck(.claudeCode) }
        .onChange(of: workspace.connected) { _, connected in
            if !connected, case .available = checks[.codex] { invalidateCheck(.codex) }
        }
        .onDisappear {
            for platform in Array(checkTasks.keys) { invalidateCheck(platform) }
        }
    }

    private func platformCard(_ item: PlatformPage) -> some View {
        let status = status(for: item)
        return Button {
            page = item
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    platformIcon(item)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Text(item.rawValue).font(.headline)
                StatusBadge(title: status.title, tint: status.tint)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(17)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.secondary.opacity(0.25)).allowsHitTesting(false))
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.rawValue)
        .accessibilityValue(status.title)
    }

    private func platformIcon(_ item: PlatformPage) -> some View {
        Image(systemName: item.icon)
            .font(.system(size: 19, weight: .medium))
            .foregroundStyle(item.tint)
            .frame(width: 42, height: 42)
            .background(item.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityHidden(true)
    }

    @ViewBuilder private func detail(_ item: PlatformPage) -> some View {
        let status = status(for: item)
        if item == .claudeCode {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Style.Claude.actionSpacing) {
                    backToConfiguration.fixedSize()
                    Spacer(minLength: 0)
                    claudeActions.fixedSize()
                }
                VStack(alignment: .leading, spacing: Style.Claude.rowSpacing) {
                    backToConfiguration
                    claudeActions
                }
            }
            .controlSize(Style.Claude.controlSize)
        } else {
            backToConfiguration
        }

        HStack(spacing: 12) {
            platformIcon(item)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.rawValue).font(.system(size: 27, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                StatusBadge(title: status.title, tint: status.tint)
            }
            Spacer()
            if let platform = item.platform, platform != .claudeCode {
                if case .checking = checks[platform] {
                    ProgressView().controlSize(.small).accessibilityLabel("Checking " + item.rawValue)
                } else {
                    Button("Check Setup") { check(platform) }
                        .accessibilityLabel("Check " + item.rawValue + " Setup")
                }
            }
        }

        if let platform = item.platform {
            switch platform {
            case .codex: codexConnection
            case .claudeCode:
                ClaudeConnectionView(workspace: workspace, subscriptionEnabled: workspace.claudeSubscriptionEnabled,
                                     editor: claudeEditor)
            }
            setupResult(for: platform)
            if platform == .codex {
                GroupBox {
                    HStack {
                        Label("MCP Servers", systemImage: "server.rack").font(.headline)
                        Spacer()
                        Button("Manage…") { codexTool = .mcp }
                            .accessibilityLabel("Manage MCP Servers")
                    }
                }
                .groupBoxStyle(.automatic)
                Button("Session Runtime…", systemImage: "clock") { codexTool = .sessionRuntime }
            }
        } else {
            GroupBox("Connection") {
                Text("Setup is unavailable until CodeShepherd adds this integration.")
                    .foregroundStyle(.secondary)
            }
            GroupBox("Telemetry") {
                Text("No metrics collected").foregroundStyle(.secondary)
            }
        }
    }

    private var backToConfiguration: some View {
        Button { page = nil } label: {
            Label("Runtime", systemImage: "chevron.left")
        }
        .buttonStyle(.link)
        .accessibilityLabel("Back to Runtime")
    }

    private var claudeActions: some View {
        let runtimes = claudeEditor.runtimes.filter {
            $0.id != ClaudeRuntime.subscriptionID || workspace.claudeSubscriptionEnabled
        }
        return HStack(spacing: Style.Claude.actionSpacing) {
            if case .checking = checks[.claudeCode] {
                ProgressView().accessibilityLabel("Checking Claude Code")
            } else if runtimes.count > 1 {
                Menu("Check Setup") {
                    ForEach(runtimes) { runtime in
                        Button(runtime.name) { check(.claudeCode, runtime: runtime) }
                    }
                }
            } else if let runtime = runtimes.first {
                Button("Check Setup") { check(.claudeCode, runtime: runtime) }
            }
            Button("Add Gateway…", action: claudeEditor.addGateway)
                .disabled(!claudeEditor.canStartEditing)
        }
    }

    private func status(for page: PlatformPage) -> (title: String, tint: Color) {
        guard let platform = page.platform else { return ("Not integrated", .gray) }
        return platformStatus(platform)
    }

    private func platformStatus(_ item: AgentPlatform) -> (title: String, tint: Color) {
        if case .checking = checks[item] { return ("Checking", .orange) }
        if case .failed = checks[item] { return ("Check failed", .orange) }
        switch item {
        case .codex:
            return workspace.connected ? ("Connected", .green) : (workspace.connecting ? "Connecting" : "Offline", .gray)
        case .claudeCode:
            if case .available = checks[item] { return ("Models available", .green) }
            if workspace.claudeConnected { return ("SDK available", .blue) }
            return ClaudeCode.available ? ("CLI detected", .gray) : ("Unavailable", .gray)
        }
    }

    @ViewBuilder private func setupResult(for platform: AgentPlatform) -> some View {
        if let check = checks[platform] {
            switch check {
            case .checking:
                EmptyView()
            case .failed(let reason):
                Label(reason, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).textSelection(.enabled)
            case .available(let models):
                GroupBox(platform == .claudeCode ? checkedClaudeRuntimeName.map { "Model catalog · " + $0 } ?? "Model catalog"
                         : "Model catalog") {
                    VStack(alignment: .leading, spacing: Theme.Insight.rowSpacing) {
                        LabeledContent("Available models", value: models.count.formatted())
                        if let configured = models.first(where: \.isDefault) {
                            LabeledContent("Default model", value: configured.name)
                        }
                        DisclosureGroup("Browse models") {
                            ForEach(models) { model in
                                LabeledContent(model.name, value: model.efforts.map { $0.capitalized }.joined(separator: ", "))
                            }
                        }
                        if platform == .claudeCode {
                            Text("This check reads the SDK model catalog. Authentication is verified when a request reaches the provider.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(6)
                }
            }
        }
    }

    private func check(_ item: AgentPlatform, runtime: ClaudeRuntime? = nil) {
        guard checkTasks[item] == nil else { return }
        if item == .claudeCode { checkedClaudeRuntimeName = runtime?.name }
        checks[item] = .checking
        let selectedDirectory = workspace.selected?.cwd ?? ""
        let cwd = selectedDirectory.isEmpty ? FileManager.default.homeDirectoryForCurrentUser.path
            : (selectedDirectory as NSString).expandingTildeInPath
        let runtimeID = runtime?.id
        checkTasks[item] = Task {
            do {
                let models = try await workspace.sessionLaunchModels(cwd: cwd, platform: item, claudeRuntimeID: runtimeID, checkSDK: true)
                try Task.checkCancellation()
                checks[item] = models.isEmpty ? .failed("The runtime returned no selectable models.") : .available(models)
            } catch {
                guard !Task.isCancelled else { return }
                checks[item] = .failed(EvaluationPrivacy.redact(error.localizedDescription))
            }
            checkTasks[item] = nil
        }
    }

    private func invalidateCheck(_ item: AgentPlatform) {
        checkTasks.removeValue(forKey: item)?.cancel()
        checks[item] = nil
    }

    private var codexConnection: some View {
        GroupBox("Connection") {
            VStack(alignment: .leading, spacing: Theme.Insight.rowSpacing) {
                LabeledContent("Server", value: workspace.mode?.rawValue ?? "Offline")
                LabeledContent("Executable") {
                    TextField("Codex executable", text: $workspace.executable)
                        .labelsHidden().textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .frame(maxWidth: 490)
                }
                if let date = workspace.lastRefreshed {
                    LabeledContent("Last updated", value: date.formatted(.dateTime.month().day().hour().minute()))
                }
                if let detail = workspace.attachmentMessage { Text(detail).foregroundStyle(.secondary).textSelection(.enabled) }
                if let detail = workspace.cacheError { Text(detail).foregroundStyle(.secondary).textSelection(.enabled) }
                ForEach(workspace.configurationWarnings.keys.sorted(), id: \.self) { key in
                    Label(workspace.configurationWarnings[key] ?? key, systemImage: "exclamationmark.triangle")
                        .textSelection(.enabled)
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

}

struct ConfigurationSheet<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(16)
            Divider()
            ScrollView {
                content.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
        }
        .frame(idealWidth: 680, minHeight: 380, idealHeight: 510)
        .disclosureGroupStyle(Theme.disclosureGroup)
    }
}

struct ProjectToolsView: View {
    @ObservedObject var workspace: Workspace
    @State var directory: String
    @State private var loading = false
    @State private var inspectedDirectory: String?

    private var projectDirectory: String {
        (directory.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
    }

    var body: some View {
        GroupBox("Project") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    TextField("Project folder", text: $directory).textFieldStyle(.roundedBorder)
                        .disabled(loading)
                    Button("Inspect") {
                        loading = true
                        let cwd = projectDirectory
                        inspectedDirectory = nil
                        Task {
                            await workspace.inspectProject(cwd: cwd)
                            inspectedDirectory = cwd
                            loading = false
                        }
                    }.disabled(projectDirectory.isEmpty || !workspace.connected || loading)
                }
                if loading { ProgressView().controlSize(.small) }
                ForEach(["Skills", "Hooks", "MCP connections"], id: \.self) { category in
                    DisclosureGroup(category) {
                        if category == "MCP connections" {
                            ForEach(workspace.mcpStartupErrors.keys.sorted(), id: \.self) { server in
                                Label(server + " · " + (workspace.mcpStartupErrors[server] ?? ""),
                                      systemImage: "exclamationmark.triangle").textSelection(.enabled)
                            }
                        }
                        if inspectedDirectory == projectDirectory, let result = workspace.setup[category] {
                            VStack(alignment: .leading, spacing: 8) {
                                if category == "MCP connections" {
                                    Text(workspace.mcpSetupScope).font(.caption).foregroundStyle(.secondary)
                                }
                                if result.entries.isEmpty && result.issues.isEmpty {
                                    Text("None found").foregroundStyle(.secondary)
                                }
                                ForEach(Array(result.entries.enumerated()), id: \.offset) { _, entry in
                                    VStack(alignment: .leading, spacing: 3) {
                                        LabeledContent(entry.title, value: entry.status ?? "")
                                        if let detail = entry.detail {
                                            Text(detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                        }
                                    }
                                }
                                ForEach(Array(result.issues.enumerated()), id: \.offset) { _, issue in
                                    Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                                }
                            }.padding(.vertical, 6)
                        } else {
                            Text("Inspect this project to load \(category.lowercased()).").foregroundStyle(.secondary)
                        }
                    }
                }
            }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
