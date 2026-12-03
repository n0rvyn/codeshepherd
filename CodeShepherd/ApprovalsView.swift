import SwiftUI

struct ApprovalsView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var operations: OperationsCoordinator
    @Environment(\.openSettings) private var openSettings
    @State private var events: [SecurityAuditEvent] = []
    @State private var selectedHistory: UUID?
    @State private var historyError: String?

    private struct HistoryEntry: Identifiable {
        let latest: SecurityAuditEvent
        let decision: SecurityAuditEvent.Decision?

        var id: UUID { latest.receipt }
        var title: String { latest.requestTitle }
    }

    private var history: [HistoryEntry] {
        let pendingReceipts = Set(workspace.pending.map(\.receipt))
        return Dictionary(grouping: events, by: \.receipt).values.compactMap { events in
            guard let latest = events.first, latest.phase != .received,
                  !pendingReceipts.contains(latest.receipt) else { return nil }
            return HistoryEntry(latest: latest, decision: events.compactMap(\.decision).first)
        }.sorted { ($0.latest.time, $0.id.uuidString) > ($1.latest.time, $1.id.uuidString) }
    }

    var body: some View {
        let pending = workspace.pending
        VStack(spacing: 0) {
            HStack {
                Text("Approvals").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                profileMenu
            }
            .padding(.horizontal, Theme.Subtab.horizontalInset)
            .padding(.vertical, Theme.Insight.rowSpacing)
            Divider()
            HSplitView {
                VStack(spacing: 0) {
                    Picker("Approval list", selection: $workspace.approvalsSection) {
                        Text("Pending \(pending.count)").tag(Workspace.ApprovalsSection.pending)
                        Text("History").tag(Workspace.ApprovalsSection.history)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .padding(Theme.Sidebar.inset)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: Theme.Sidebar.rowSpacing) {
                            if workspace.approvalsSection == .pending {
                                if pending.isEmpty {
                                    ContentUnavailableView("No pending requests", systemImage: "checkmark.circle")
                                }
                                ForEach(pending, id: \.receipt) { pendingRow($0) }
                            } else {
                                historyRows
                            }
                        }.padding(.horizontal, Theme.Sidebar.inset)
                    }
                    .id(workspace.approvalsSection)
                }
                .frame(minWidth: Theme.Runs.listMinimumWidth, idealWidth: Theme.Runs.listIdealWidth,
                       maxWidth: 345, maxHeight: .infinity)

                if workspace.approvalsSection == .pending {
                    InspectorView(workspace: workspace)
                        .frame(minWidth: 350, maxWidth: .infinity, maxHeight: .infinity)
                } else if let entry = history.first(where: { $0.id == selectedHistory }) {
                    historyDetail(entry).frame(minWidth: 350, maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView("Select a past approval", systemImage: "clock")
                        .frame(minWidth: 350, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .task(id: workspace.approvalsSection == .history ? operations.securityAuditRevision : nil) {
            guard workspace.approvalsSection == .history else { return }
            do {
                let result = try await operations.securityAudit()
                guard !Task.isCancelled else { return }
                events = result
                historyError = nil
            } catch {
                if !Task.isCancelled { historyError = error.localizedDescription }
            }
        }
    }

    private var profileMenu: some View {
        Menu {
            Picker("Active profile", selection: Binding(
                get: { workspace.decisionProfiles.activeID },
                set: { workspace.selectDecisionProfile($0) }
            )) {
                Text("Off").tag(nil as UUID?)
                ForEach(workspace.decisionProfiles.profiles) { Text($0.name).tag(Optional($0.id)) }
            }
            Divider()
            Button("Manage Decision Profiles…") {
                workspace.settingsSection = .decisionProfiles
                openSettings()
            }
        } label: {
            Label(workspace.decisionProfiles.active.map { "Decision Profile: " + $0.name } ?? "Decision Profiles",
                  systemImage: "slider.horizontal.3")
        }
        .fixedSize()
        .accessibilityLabel("Decision Profile")
        .accessibilityValue(workspace.decisionProfiles.active?.name ?? "Off")
    }

    private func pendingRow(_ request: HumanRequest) -> some View {
        let selected = workspace.selectedRequest == request.id
        let facts = workspace.decisionFacts(for: request)
        let recommendation = workspace.approvalRecommendation(for: request)
        let session = workspace.sessions[request.thread]
        let sessionTitle = session?.alias ?? session?.title ?? "Session"
        let context = request.computerUseApp == nil ? sessionTitle : sessionTitle + " · Computer Use"
        return SidebarRow(icon: facts?.kind.icon ?? "exclamationmark.triangle", selected: selected,
                          multiline: true, action: { workspace.select(request) }) {
            VStack(alignment: .leading, spacing: Theme.Sidebar.rowSpacing) {
                Text(request.computerUseApp ?? request.host ?? request.title)
                    .font(Theme.Sidebar.titleFont(selected: selected)).lineLimit(1)
                HStack {
                    Text(context).lineLimit(1)
                    Spacer(minLength: 0)
                    TimelineView(.periodic(from: .now, by: 1)) { clock in
                        let elapsed = max(0, clock.date.timeIntervalSince(request.started))
                        Text(Duration.seconds(elapsed).formatted(.units(allowed: [.hours, .minutes, .seconds],
                                                                        width: .abbreviated)))
                            .monospacedDigit()
                    }
                }.font(.caption).foregroundStyle(.secondary)
                if let recommendation {
                    Text(recommendation.title).font(.caption.weight(.medium))
                        .foregroundStyle(recommendation.suggestedAction == nil
                                         ? Color.secondary : Theme.accent)
                }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var historyRows: some View {
        if let historyError {
            Label(historyError, systemImage: "exclamationmark.triangle").font(.callout)
        } else if history.isEmpty {
            ContentUnavailableView("No approval history", systemImage: "clock")
        } else {
            ForEach(history) { entry in
                SidebarRow(icon: "clock", selected: selectedHistory == entry.id, multiline: true,
                           action: { selectedHistory = entry.id }) {
                    VStack(alignment: .leading, spacing: Theme.Sidebar.rowSpacing) {
                        Text(entry.title).lineLimit(1)
                        Text(entry.decision?.title ?? entry.latest.phase.title)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityAddTraits(selectedHistory == entry.id ? .isSelected : [])
            }
        }
    }

    private func historyDetail(_ entry: HistoryEntry) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Inspector.pageSpacing) {
                Text(entry.title).font(Theme.Inspector.titleFont)
                    .accessibilityAddTraits(.isHeader)
                if let decision = entry.decision {
                    LabeledContent("Decision", value: decision.title)
                }
                LabeledContent("Status", value: entry.latest.phase.title)
                LabeledContent("Updated") {
                    Text(entry.latest.time, format: .dateTime.month().day().hour().minute())
                }
                if let thread = entry.latest.thread {
                    Button("Open Session") { Task { await workspace.openTelemetrySession(thread) } }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.Inspector.pagePadding)
        }
    }
}

struct DecisionProfilesView: View {
    enum Target: Hashable { case newProfile, edit(UUID) }
    @MainActor static var buttonTarget: ((Target, CGRect) -> Void)?

    @ObservedObject var workspace: Workspace
    @State private var draft: DecisionProfile?
    @State private var removal: DecisionProfile?

    var body: some View {
        Group {
            if let draft {
                DecisionProfileEditor(workspace: workspace, profile: draft, previewRequest: workspace.request?.receipt) {
                    self.draft = nil
                }
                .id(draft.id)
            } else {
                VStack(spacing: 0) {
                    HStack {
                        Text("Decision Profiles").font(Theme.Inspector.titleFont)
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button("New Profile", systemImage: "plus") { draft = DecisionProfile() }
                            .background { target(.newProfile) }
                    }
                    .padding(Theme.Settings.contentInset)
                    Divider()
                    profilesList
                }
            }
        }
        .alert("Delete Decision Profile?", isPresented: Binding(get: { removal != nil }, set: {
            if !$0 { removal = nil }
        })) {
            Button("Delete", role: .destructive) {
                if let removal { workspace.removeDecisionProfile(removal.id) }
                removal = nil
            }
            Button("Cancel", role: .cancel) { removal = nil }
        }
    }

    private var profilesList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Settings.sectionSpacing) {
                if workspace.decisionProfiles.profiles.isEmpty {
                    ContentUnavailableView("No decision profiles", systemImage: "checkmark.shield")
                }
                ForEach(workspace.decisionProfiles.profiles) { profile in
                    HStack {
                        VStack(alignment: .leading, spacing: Theme.Settings.rowSpacing) {
                            Text(profile.name).font(.headline)
                            Text(profile.llm?.modelId ?? "Exact rules").font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if workspace.decisionProfiles.activeID == profile.id {
                            Label("Active", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                        } else {
                            Button("Use Profile") { workspace.selectDecisionProfile(profile.id) }
                        }
                        Button("Edit Profile…") { draft = profile }
                            .background { target(.edit(profile.id)) }
                        Menu {
                            Button("Delete Profile…", role: .destructive) { removal = profile }
                        } label: {
                            Label("Profile actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                        }.fixedSize()
                    }
                    .settingsCard()
                }
            }
            .frame(maxWidth: Theme.Settings.detailWidth)
            .padding(Theme.Settings.contentInset)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func target(_ target: Target) -> some View {
        if Self.buttonTarget != nil {
            GeometryReader { proxy in
                Color.clear.onChange(of: proxy.frame(in: .global), initial: true) { _, frame in
                    Self.buttonTarget?(target, frame)
                }
            }.allowsHitTesting(false)
        }
    }
}

struct DecisionProfileEditor: View {
    enum Page: String, CaseIterable, Identifiable {
        case profile = "Profile", prompts = "Prompts", test = "Test"
        var id: Self { self }
    }
    @MainActor static var tabTarget: ((Page, CGRect) -> Void)?
    @MainActor static var testRequestTarget: ((CGRect) -> Void)?
    @MainActor static var backTarget: ((CGRect) -> Void)?
    @MainActor static var saveTarget: ((CGRect) -> Void)?

    @ObservedObject var workspace: Workspace
    @State var profile: DecisionProfile
    let close: () -> Void

    private enum Sample: Hashable { case example(DecisionProfile.Kind), pending(UUID) }
    private enum Mode: String { case rulesOnly, modelFallback }
    private enum Message: String, CaseIterable, Identifiable {
        case system = "System", user = "User", schema = "Output schema"
        var id: Self { self }
    }

    private struct PreviewInput: Equatable {
        let profile: DecisionProfile
        let context: ApprovalContext?
        let api: ConfiguredLLMAPI?
    }

    @State private var sample: Sample = .example(.command)
    @State private var message: Message = .user
    @State private var preview: ApprovalModelRequest?
    @State private var previewProfile: DecisionProfile?
    @State private var destination: EvaluationJudgeTarget?
    @State private var previewError: String?
    @State private var result: DecisionProfile.Recommendation?
    @State private var testing = false
    @State private var page: Page = .profile
    @State private var scopeOpen = false
    @State private var inactiveLLM: DecisionProfile.LLM?

    init(workspace: Workspace, profile: DecisionProfile, previewRequest: UUID? = nil, close: @escaping () -> Void = {}) {
        self.workspace = workspace
        self.close = close
        _profile = State(initialValue: profile)
        if let previewRequest, workspace.pending.contains(where: {
            $0.receipt == previewRequest && workspace.approvalContext(for: $0) != nil
        }) {
            _sample = State(initialValue: .pending(previewRequest))
        }
    }

    private var api: ConfiguredLLMAPI? {
        workspace.configuredLLMAPIs.first { $0.id == profile.llm?.connectionId }
    }

    private var context: ApprovalContext? {
        switch sample {
        case .example(let kind): return .example(kind)
        case .pending(let receipt):
            return workspace.pending.first { $0.receipt == receipt }.flatMap(workspace.approvalContext(for:))
        }
    }

    private var scope: Binding<DecisionProfile.Scope> {
        Binding(get: { profile.effectiveScope }, set: { profile.scope = $0 })
    }

    private var projectContext: Binding<DecisionProfile.ProjectContext> {
        Binding(get: { profile.effectiveProjectContext }, set: { profile.projectContext = $0 })
    }

    private var llm: Binding<DecisionProfile.LLM> {
        Binding(get: { profile.llm ?? .init() }, set: { profile.llm = $0 })
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Settings.rowSpacing) {
                Button(action: close) {
                    Label("Decision Profiles", systemImage: "chevron.left")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .keyboardShortcut(.cancelAction)
                .background { track(Self.backTarget) }
                HStack {
                    Text(profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "New Profile" : profile.name)
                        .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Save Profile") {
                        if workspace.saveDecisionProfile(profile) { close() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(saveIssue != nil)
                    .background { track(Self.saveTarget) }
                }
            }
            .padding(Theme.Settings.contentInset)
            tabBar
            switch page {
            case .profile:
                profilePage
            case .prompts:
                promptsPage
            case .test:
                testPage
            }
            if page != .test, let saveIssue {
                Divider()
                Text(saveIssue).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.Settings.contentInset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: PreviewInput(profile: profile, context: context, api: api)) {
            await refreshPreview()
        }
    }

    private var saveIssue: String? {
        let hasName = !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !hasName && profile.llm == nil && profile.rules.isEmpty { return "Enter a name and add a rule to save this profile." }
        if !hasName { return "Enter a profile name." }
        if profile.llm == nil && profile.rules.isEmpty { return "Add a rule to save this profile." }
        if let llm = profile.llm, api?.supportsModel(llm.modelId) != true {
            return "Choose a connection and model in Prompts."
        }
        return profile.isValid ? nil : "Complete the profile’s scope, rules, and prompts to save it."
    }

    private var tabBar: some View {
        HStack(spacing: Theme.Subtab.spacing) {
            ForEach(Page.allCases) { tab in
                let selected = page == tab
                Button { page = tab } label: {
                    VStack(spacing: Theme.Subtab.underlineSpacing) {
                        Text(tab.rawValue).font(.callout.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Color.primary : Color.secondary)
                        Rectangle().fill(selected ? Color.primary : .clear)
                            .frame(height: Theme.Subtab.underlineHeight)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .background {
                    if let report = Self.tabTarget { track { report(tab, $0) } }
                }
            }
            Spacer()
        }
        .padding(.horizontal, Theme.Settings.contentInset)
        .overlay(alignment: .bottom) { Divider().allowsHitTesting(false) }
    }

    @ViewBuilder private func track(_ report: ((CGRect) -> Void)?) -> some View {
        if let report {
            GeometryReader { proxy in
                Color.clear.onChange(of: proxy.frame(in: .global), initial: true) { _, frame in report(frame) }
            }.allowsHitTesting(false)
        }
    }

    private var recommendationMode: Binding<Mode> {
        Binding(get: { profile.llm == nil ? .rulesOnly : .modelFallback }, set: { mode in
            switch mode {
            case .rulesOnly:
                if let llm = profile.llm { inactiveLLM = llm }
                profile.llm = nil
            case .modelFallback:
                profile.llm = profile.llm ?? inactiveLLM ?? .init()
            }
        })
    }

    private var profilePage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Settings.sectionSpacing) {
                VStack(alignment: .leading, spacing: Theme.Settings.rowSpacing) {
                    Text("Profile name").font(.headline)
                    TextField("e.g. Approval Assistant", text: $profile.name)
                        .accessibilityLabel("Profile name")
                        .textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: Theme.Settings.rowSpacing) {
                    Text("Recommendation mode").font(.headline)
                    Picker("Recommendation mode", selection: recommendationMode) {
                        Text("Exact rules only").tag(Mode.rulesOnly)
                        Text("Use a model as fallback").tag(Mode.modelFallback)
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                Divider()
                DisclosureGroup(isExpanded: $scopeOpen) {
                    scopeEditor.padding(.top, Theme.Settings.rowSpacing)
                } label: {
                    HStack {
                        Text("Scope")
                        Spacer()
                        Text(scopeSummary).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Divider()
                rulesEditor
            }
            .padding(Theme.Settings.contentInset)
        }
    }

    private var scopeSummary: String {
        let scope = profile.effectiveScope
        let projects = scope.projects == .all ? "All projects" :
            (scope.projectIds.count == 1 ? "1 project" : "\(scope.projectIds.count) projects")
        let kinds = scope.requestKinds.count == DecisionProfile.Kind.allCases.count ? "All approval types" :
            (scope.requestKinds.count == 1 ? "1 approval type" : "\(scope.requestKinds.count) approval types")
        return projects + " · " + kinds
    }

    private var scopeEditor: some View {
        VStack(alignment: .leading, spacing: Theme.Settings.rowSpacing) {
            Picker("Projects", selection: scope.projects) {
                Text("All projects").tag(DecisionProfile.Scope.Projects.all)
                Text("Selected projects").tag(DecisionProfile.Scope.Projects.selected)
            }
            if scope.wrappedValue.projects == .selected {
                TextField("Project folders (one per line)", text: Binding(
                    get: { scope.wrappedValue.projectIds.joined(separator: "\n") },
                    set: { scope.wrappedValue.projectIds = $0.components(separatedBy: "\n") }
                ), axis: .vertical).textFieldStyle(.roundedBorder)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading) {
                ForEach(DecisionProfile.Kind.allCases) { kind in
                    Toggle(kind.title, isOn: Binding(
                        get: { scope.wrappedValue.requestKinds.contains(kind) },
                        set: { selected in
                            if selected { scope.wrappedValue.requestKinds.insert(kind) }
                            else { scope.wrappedValue.requestKinds.remove(kind) }
                        }
                    ))
                }
            }
        }
    }

    private var promptsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Settings.sectionSpacing) {
                if profile.llm == nil {
                    VStack(alignment: .leading, spacing: Theme.Settings.rowSpacing) {
                        Text("This profile uses exact rules.").font(.headline)
                        Button("Use a model as fallback") { recommendationMode.wrappedValue = .modelFallback }
                    }
                } else {
                    requestEditor
                    Divider()
                    contextEditor
                }
            }
            .padding(Theme.Settings.contentInset)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var requestEditor: some View {
        VStack(alignment: .leading, spacing: Theme.Settings.rowSpacing) {
            Text("Model connection").font(.headline)
            HStack {
                Picker("Connection", selection: Binding(
                    get: { llm.wrappedValue.connectionId },
                    set: { llm.wrappedValue.connectionId = $0; llm.wrappedValue.modelId = "" }
                )) {
                    Text("Choose connection").tag("")
                    ForEach(workspace.configuredLLMAPIs) { Text($0.name).tag($0.id) }
                }
                Picker("Model", selection: llm.modelId) {
                    Text("Choose model").tag("")
                    ForEach(api?.modelChoices ?? []) { Text($0.name).tag($0.id) }
                }.disabled(api == nil)
            }
            promptEditor("System Prompt", text: llm.systemPrompt)
            promptEditor("User Prompt Template", text: llm.userPromptTemplate)
            Menu("Insert variable") {
                ForEach(["approval_context", "allowed_actions", "project_instructions"], id: \.self) { name in
                    Button("{{\(name)}}") {
                        llm.wrappedValue.userPromptTemplate += "\n{{\(name)}}"
                    }
                }
            }.fixedSize()
            if Workspace.evaluationSupportsTemperature(llm.wrappedValue.modelId) || !modelEfforts.isEmpty {
                DisclosureGroup("Model options") {
                    if Workspace.evaluationSupportsTemperature(llm.wrappedValue.modelId) {
                        TextField("Temperature", value: llm.temperature, format: .number)
                            .textFieldStyle(.roundedBorder)
                    }
                    if !modelEfforts.isEmpty {
                        Picker("Reasoning effort", selection: llm.reasoningEffort) {
                            Text("Provider default").tag(nil as String?)
                            ForEach(modelEfforts, id: \.self) { Text($0).tag(Optional($0)) }
                        }
                    }
                }
            }
        }
    }

    private var modelEfforts: [String] {
        api?.modelChoices.first { $0.id == profile.llm?.modelId }?.efforts ?? []
    }

    private func promptEditor(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: Theme.Settings.rowSpacing) {
            Text(title).font(.headline)
            TextEditor(text: text).font(.body.monospaced()).frame(minHeight: 84)
                .border(.quaternary).accessibilityLabel(title)
        }
    }

    private var contextEditor: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: Theme.Settings.rowSpacing) {
                Picker("Include", selection: projectContext.mode) {
                    Text("Relevant excerpts").tag(DecisionProfile.ProjectContext.Mode.relevantExcerpts)
                    Text("Off").tag(DecisionProfile.ProjectContext.Mode.off)
                }
                if projectContext.wrappedValue.mode == .relevantExcerpts {
                    HStack {
                        ForEach(DecisionProfile.ProjectContext.Source.allCases) { source in
                            Toggle(source.rawValue, isOn: Binding(
                                get: { projectContext.wrappedValue.sources.contains(source) },
                                set: { selected in
                                    if selected { projectContext.wrappedValue.sources.insert(source) }
                                    else { projectContext.wrappedValue.sources.remove(source) }
                                }
                            ))
                        }
                    }
                    if let api, !api.target.allowsUnauthenticatedAPI {
                        let entry = DecisionProfile.ProjectContext.Destination(connectionId: api.id, endpoint: api.endpoint)
                        Toggle("Send project excerpts to \(api.name)", isOn: Binding(
                            get: { projectContext.wrappedValue.remoteDestinations.contains(entry) },
                            set: { selected in
                                projectContext.wrappedValue.remoteDestinations.removeAll { $0.connectionId == entry.connectionId }
                                if selected { projectContext.wrappedValue.remoteDestinations.append(entry) }
                            }
                        ))
                        Text(api.endpoint.absoluteString).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }.padding(.top, Theme.Settings.rowSpacing)
        } label: {
            HStack {
                Text("Project instructions")
                Spacer()
                Text(projectInstructionSummary).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var projectInstructionSummary: String {
        let settings = profile.effectiveProjectContext
        guard settings.mode != .off else { return "Off" }
        let sources = settings.sources.map(\.rawValue).sorted()
        return sources.isEmpty ? "No sources selected" : sources.joined(separator: " / ")
    }

    private var rulesEditor: some View {
        VStack(alignment: .leading, spacing: Theme.Settings.rowSpacing) {
            HStack {
                Text("Exact rules").font(.headline)
                Spacer()
                Button("Add Rule", systemImage: "plus") { profile.rules.append(.init()) }
            }
            if profile.rules.isEmpty {
                Text("No rules added").font(.callout).foregroundStyle(.secondary)
            }
            ForEach($profile.rules) { $rule in
                VStack(alignment: .leading, spacing: Theme.Settings.rowSpacing) {
                    Picker("Request type", selection: $rule.kind) {
                        ForEach(DecisionProfile.Kind.allCases) { Text($0.title).tag($0) }
                    }
                    TextField(rule.kind.targetLabel, text: $rule.target).textFieldStyle(.roundedBorder)
                    TextField("Project folder (optional)", text: $rule.project).textFieldStyle(.roundedBorder)
                    HStack {
                        Picker("Suggest", selection: $rule.action) {
                            Text("Choose action").tag(nil as DecisionProfile.Action?)
                            ForEach(DecisionProfile.Action.allCases) { Text($0.title(for: rule.kind)).tag(Optional($0)) }
                        }
                        Picker("Scope", selection: $rule.scope) {
                            Text("Request default").tag(nil as DecisionProfile.ActionScope?)
                            ForEach(DecisionProfile.ActionScope.allCases) { Text($0.rawValue.capitalized).tag(Optional($0)) }
                        }
                    }
                    TextField("Reason (optional)", text: Binding(
                        get: { rule.rationale ?? "" }, set: { rule.rationale = $0.isEmpty ? nil : $0 }
                    )).textFieldStyle(.roundedBorder)
                    Button("Remove Rule", role: .destructive) {
                        profile.rules.removeAll { $0.id == rule.id }
                    }
                }.padding(.vertical, Theme.Settings.rowSpacing)
                Divider()
            }
        }
    }

    private var testPage: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Settings.sectionSpacing) {
                    samplePicker
                    if let result { testResult(result) }
                    if let previewError {
                        Text(previewError).font(.callout).foregroundStyle(.secondary)
                    }
                    if let preview {
                        Divider()
                        DisclosureGroup {
                            requestDetails(preview).padding(.top, Theme.Settings.rowSpacing)
                        } label: {
                            HStack {
                                Text("Request details")
                                Spacer()
                                Text("System, User, output schema").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(Theme.Settings.contentInset)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                if testing { ProgressView().controlSize(.small) }
                Spacer()
                Button("Test request") { Task { await testRequest() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(testing || context == nil)
                    .background { track(Self.testRequestTarget) }
            }
            .padding(Theme.Settings.contentInset)
        }
    }

    private var samplePicker: some View {
        VStack(alignment: .leading, spacing: Theme.Settings.rowSpacing) {
            Text("Sample request").font(.headline)
            Picker("Sample request", selection: $sample) {
                ForEach(DecisionProfile.Kind.allCases) { kind in
                    let target = ApprovalContext.example(kind).facts.target
                    Text(kind.title + " · " + target).tag(Sample.example(kind))
                }
                let pending = workspace.pending.filter { workspace.approvalContext(for: $0) != nil }
                if !pending.isEmpty {
                    Divider()
                    ForEach(pending, id: \.receipt) { item in
                        Text(item.title + " · " + (workspace.sessions[item.thread]?.title ?? "Pending request"))
                            .tag(Sample.pending(item.receipt))
                    }
                }
            }.labelsHidden()
            if case .pending = sample, let context {
                Text(context.facts.target).font(.callout.monospaced())
                    .textSelection(.enabled).foregroundStyle(.secondary)
            }
        }
    }

    private func testResult(_ result: DecisionProfile.Recommendation) -> some View {
        VStack(alignment: .leading, spacing: Theme.Settings.rowSpacing) {
            Text(result.title).font(.headline)
            switch result {
            case .model(_, _, let reason, let evidence):
                Text(reason)
                ForEach(evidence) { item in
                    if let path = item.path, let lines = item.lineRange {
                        Text("\(path):\(lines) · \(item.excerpt ?? item.summary)")
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            case .rule(_, _, let reason), .manual(let reason):
                Text(reason)
            case .conflictingRules:
                Text("Matching rules suggest different actions.")
            case .noMatch:
                Text("No matching rule or model recommendation for this request.")
            case .suggested:
                Text("Matches an exact rule in this profile.")
            }
            if let preview, case .model = result {
                let count = preview.excerpts.count
                let excerpts = count == 1 ? "1 project excerpt" : "\(count) project excerpts"
                Text("\(excerpts) · Estimated \(preview.estimatedTokens) input tokens")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard()
    }

    private func requestDetails(_ preview: ApprovalModelRequest) -> some View {
        VStack(alignment: .leading, spacing: Theme.Settings.rowSpacing) {
            Picker("Preview content", selection: $message) {
                ForEach(Message.allCases) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
            Text(previewText(preview)).font(.system(.caption, design: .monospaced))
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                .settingsCard()
            LabeledContent("Destination", value: preview.destination).font(.caption).textSelection(.enabled)
            Text("Estimated input tokens: \(preview.estimatedTokens)").font(.caption).foregroundStyle(.secondary)
            if preview.excerptsExcluded {
                Text("Project excerpts are disabled for this connection.").font(.caption).foregroundStyle(.secondary)
            } else if !preview.excerpts.isEmpty {
                DisclosureGroup("Project excerpts (\(preview.excerpts.count))") {
                    ForEach(preview.excerpts) { item in
                        Text("\(item.path ?? item.summary):\(item.lineRange ?? "") · \(item.excerpt ?? "")")
                            .font(.caption).textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func previewText(_ preview: ApprovalModelRequest) -> String {
        switch message {
        case .system: preview.instructions
        case .user: preview.userMessage
        case .schema: ApprovalModelRequest.schema.formattedJSON
        }
    }

    private func refreshPreview() async {
        preview = nil
        previewProfile = nil
        destination = nil
        result = nil
        previewError = nil
        guard let context, profile.llm != nil else { return }
        do {
            let snapshot = profile
            let (payload, target) = try await workspace.approvalModelRequest(profile: snapshot, context: context)
            try Task.checkCancellation()
            guard profile == snapshot, self.context == context else { return }
            preview = payload
            previewProfile = snapshot
            destination = target
        } catch {
            if !Task.isCancelled { previewError = "Choose a connection and model, and include the three template variables." }
        }
    }

    private func testRequest() async {
        guard let context else { return }
        guard profile.effectiveScope.includes(context.facts) else {
            result = .manual("This request is outside the profile scope.")
            return
        }
        let exact = profile.recommendation(for: context.facts)
        guard exact == .noMatch, let preview, let destination, api?.target == destination,
              previewProfile == profile, preview.context == context else {
            result = exact
            return
        }
        let snapshot = profile
        testing = true
        defer { testing = false }
        do {
            let receipt = try await EvaluationJudgeExecutor.requestDecision(body: preview.body, model: preview.model, target: destination)
            guard profile == snapshot, self.preview?.body == preview.body else { return }
            result = try preview.recommendation(receipt.text)
        } catch {
            if profile == snapshot, self.preview?.body == preview.body {
                result = .manual("Couldn’t get a valid recommendation from the configured model.")
            }
        }
    }
}
