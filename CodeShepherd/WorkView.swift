import SwiftUI
import UniformTypeIdentifiers

struct WorkView: View {
    private static let moduleSidebarWidth: CGFloat = 231
    private static let sessionListWidth: CGFloat = 218
    private static let inspectorSplitPreferredWidth = WorkbenchSidebarLayout.inspectorPreferred * 2

    @ObservedObject var workspace: Workspace
    @State private var dialog: Compose?
    @State private var prompt = ""
    @State private var directory = FileManager.default.homeDirectoryForCurrentUser.path
    @State private var sessionInput: Workspace.SessionInput = .task
    @State private var startWithClaude = false
    @State private var choosingDirectory = false
    @State private var confirmStop = false
    @State private var reviewTarget = "Working tree"
    @State private var reviewReference = ""
    @State private var showReviewSheet = false
    @State private var runTab: RunsView.Tab = .templates
    @State private var selectedRunRecord: UUID?
    @State private var selectedEval: UUID?
    @State private var sessionTraces: SessionTraces?
    @State private var evidenceThreads: Set<String>?

    private struct SessionTraces: Identifiable {
        let id: String
        let records: [TelemetryRecord]
    }
    @State private var availableEvidence: [SourceEvidence] = []
    @State private var sharedEvidence: Set<UUID> = []
    @State private var insightSection: InsightSection = .overview
    @State private var insightPeriod: InsightPeriod = .week
    @State private var insightProject: String?

    enum Module: String, CaseIterable {
        case sessions = "Sessions", insights = "Insights", finops = "FinOps", security = "Security"
        case evaluation = "Evaluation", multiAgent = "Multi-Agent", configuration = "Agent Configuration"

        var destination: Workspace.Page {
            switch self {
            case .sessions: .work
            case .insights: .insights
            case .finops: .finops
            case .security: .security
            case .evaluation: .evals
            case .multiAgent: .runs
            case .configuration: .setup
            }
        }

        var icon: String {
            switch self {
            case .sessions: "chart.bar.xaxis"
            case .insights: "chart.line.uptrend.xyaxis"
            case .finops: "chart.pie"
            case .security: "shield"
            case .evaluation: "checkmark.seal"
            case .multiAgent: "point.3.connected.trianglepath.dotted"
            case .configuration: "gearshape"
            }
        }

        func contains(_ page: Workspace.Page) -> Bool {
            page == destination ||
                (self == .multiAgent && [.approvals, .topology, .workflows].contains(page))
        }
    }

    private enum Compose: String, Identifiable {
        case newSession = "New Session"
        case resume = "Resume session"
        case steer = "Steer session"
        var id: String { rawValue }
    }

    var body: some View {
        WorkbenchSidebarLayout(
            sidebar: .leading(Self.moduleSidebarWidth),
            minimumFillPaneWidth: workspace.page == .work ? Self.sessionListWidth + Self.inspectorSplitPreferredWidth : nil,
            paneHasDivider: true
        ) {
            sidebar
            Divider()
            Group {
                if workspace.page == .work {
                    work
                } else {
                    secondaryPage
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
        }
        .tint(Theme.accent)
        .sheet(item: $dialog) { mode in compose(mode) }
        .sheet(isPresented: $showReviewSheet) { reviewSheet }
        .sheet(item: $sessionTraces) { traces in
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Session Traces").font(.title2.bold())
                    Spacer()
                    Button("Done") { sessionTraces = nil }.keyboardShortcut(.cancelAction)
                }
                Divider()
                if traces.records.isEmpty {
                    ContentUnavailableView("No matching traces", systemImage: "point.3.connected.trianglepath.dotted")
                } else {
                    List(traces.records) { record in
                        Button {
                            guard let focus = record.spanFocus else { return }
                            sessionTraces = nil
                            workspace.openTrace(focus)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(record.name)
                                Text(record.spanFocus?.traceID ?? "").font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.plain)
                    }
                }
            }.padding(16).frame(width: 510, height: 380)
        }
        .sheet(isPresented: Binding(get: { evidenceThreads != nil }, set: { if !$0 { evidenceThreads = nil } })) {
            SourceEvidenceView(operations: workspace.operations, workspace: workspace,
                               sessionThreads: evidenceThreads, library: EvidenceLibrary())
        }
        .sheet(isPresented: $workspace.showingCommandPalette) { CommandPalette(workspace: workspace) }
        .confirmationDialog("Stop this turn?", isPresented: $confirmStop) {
            if let id = workspace.selectedSession {
                Button("Stop turn", role: .destructive) { Task { await workspace.stop(id) } }
            }
        }
        .alert("CodeShepherd", isPresented: Binding(
            get: { workspace.error != nil }, set: { if !$0 { workspace.error = nil } }
        )) {
            Button("OK") { workspace.error = nil }
        } message: {
            Text(workspace.error ?? "")
        }
    }

    private var secondaryPage: AnyView {
        switch workspace.page {
        case .insights:
            AnyView(InsightsView(workspace: workspace, telemetry: workspace.telemetry,
                                 section: $insightSection, period: $insightPeriod, project: $insightProject))
        case .runs, .approvals, .topology, .workflows: AnyView(multiAgent)
        case .evals:
            AnyView(RunsView(operations: workspace.operations, workspace: workspace,
                             tab: .constant(.evals), selected: $selectedEval,
                             evaluationOnly: true, navigate: openRunOrEval))
        case .finops: AnyView(finops)
        case .security: AnyView(security)
        case .setup: AnyView(ProjectSetupView(workspace: workspace))
        case .work: AnyView(EmptyView())
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "square.3.layers.3d")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 33, height: 33)
                    .background(.blue.gradient, in: RoundedRectangle(cornerRadius: 9))
                Text("CodeShepherd").font(.title3.bold())
                Spacer(minLength: 0)
            }
            .padding([.horizontal, .top], 17)
            .padding(.bottom, 15)

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    let pending = workspace.pending
                    let ruleHits = workspace.attentionRuleHits
                    let attentionCount = pending.count + ruleHits.count
                    HStack {
                        Text("Needs you").font(.headline)
                        Spacer()
                        if attentionCount > 0 {
                            Text(attentionCount, format: .number)
                                .font(.caption.monospacedDigit().bold())
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Color.orange.opacity(0.17), in: RoundedRectangle(cornerRadius: 5))
                                .foregroundStyle(.primary)
                        }
                    }
                    .padding(.horizontal, 8)
                    if attentionCount == 0 {
                        Text(workspace.connected || workspace.claudeConnected ? "You’re all caught up" : "Live requests unavailable")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .padding(.horizontal, 8).padding(.vertical, 7)
                    }
                    ForEach(pending) { request in
                        sideRow(workspace.sessions[request.thread]?.alias ??
                                workspace.sessions[workspace.root(for: request.thread)]?.title ?? "Codex session",
                                detail: request.title, icon: request.questions.isEmpty ? "exclamationmark.triangle" : "text.bubble",
                                selected: workspace.selectedRequest == request.id, attention: true,
                                showArrow: true) { workspace.select(request) }
                    }
                    ForEach(ruleHits.reversed()) { hit in
                        sideRow(workspace.sessions[hit.thread]?.title ?? "Codex session",
                                detail: hit.rule.name, icon: "bell.badge",
                                selected: workspace.selectedRuleHit?.id == hit.id,
                                attention: true, showArrow: true) { workspace.selectRuleHit(hit) }
                    }
                    Divider().padding(.vertical, 12)
                    ForEach(Module.allCases, id: \.self) { module in
                        sideRow(module.rawValue, icon: module.icon, selected: module.contains(workspace.page),
                                notice: module == .finops ? workspace.executionNoticeCount : 0) {
                            if !module.contains(workspace.page) { workspace.page = module.destination }
                        }
                    }
                }
                .padding(.horizontal, 11)
            }
        }
        .frame(width: Self.moduleSidebarWidth)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var sessionList: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                TextField("Find sessions", text: $workspace.query).textFieldStyle(.roundedBorder)
                Button("New Session", systemImage: "plus") {
                    if let selected = workspace.selected, !selected.cwd.isEmpty { directory = selected.cwd }
                    prompt = ""
                    sessionInput = .task
                    startWithClaude = false
                    sharedEvidence.removeAll()
                    dialog = .newSession
                }.labelStyle(.iconOnly).help("New Session").disabled(workspace.startingSession)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(workspace.workbenchTasks, id: \.session.id) { task in
                        sideRow(task.session.title, detail: ClaudeCode.contains(task.session.id) ? "Claude Code · " + task.status : task.status,
                                summary: task.turn.flatMap(workspace.taskProgress),
                                icon: task.status == "Failed" ? "exclamationmark.circle" :
                                    task.status == "Running" ? "circle.fill" : "text.alignleft",
                                selected: workspace.selectedSession == task.session.id,
                                attention: task.status == "Needs you" || task.status == "Failed",
                                active: task.status == "Running") {
                            Task { await workspace.selectTask(task.session.id,
                                                              failedTurn: task.status == "Failed" ? task.turn : nil) }
                        }
                    }
                    if workspace.connected && workspace.historyCursor != nil {
                        Button("Load more") { Task { await workspace.loadSessions(more: true) } }
                            .buttonStyle(.link).padding(8)
                    }
                }
            }
        }.padding(12).frame(width: Self.sessionListWidth).frame(maxHeight: .infinity)
    }

    private var multiAgent: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Multi-Agent").font(.title3.bold())
                Spacer()
                Picker("Multi-Agent section", selection: $workspace.page) {
                    Text("Runs").tag(Workspace.Page.runs)
                    Text("Workflows").tag(Workspace.Page.workflows)
                    Text("Topology").tag(Workspace.Page.topology)
                    Text("Approvals").tag(Workspace.Page.approvals)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }.padding(.horizontal, 16).padding(.vertical, 9)
            Divider()
            if workspace.page == .runs {
                RunsView(operations: workspace.operations, workspace: workspace,
                         tab: $runTab, selected: $selectedRunRecord, navigate: openRunOrEval)
            } else if workspace.page == .topology {
                AgentTopologyView(workspace: workspace)
            } else if workspace.page == .workflows {
                WorkflowOperationsView(operations: workspace.operations, focusedExecution: workspace.workflowFocus,
                    openSchedule: { id in openRunOrEval(.schedules, id) }) { id in openRunOrEval(.runs, id) }
            } else {
                HSplitView {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            if workspace.pending.isEmpty {
                                ContentUnavailableView("No pending requests", systemImage: "checkmark.circle")
                            }
                            ForEach(workspace.pending) { request in
                                let agent = workspace.sessions[request.thread]
                                sideRow(request.title, detail: agent?.alias ?? agent?.title, icon: "exclamationmark.triangle",
                                        selected: workspace.selectedRequest == request.id, attention: true, showArrow: true) {
                                    workspace.select(request)
                                }
                            }
                        }.padding(12)
                    }.frame(minWidth: 220, idealWidth: 260, maxWidth: 345, maxHeight: .infinity)
                    InspectorView(workspace: workspace)
                        .frame(minWidth: 350, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func openRunOrEval(_ target: RunsView.Tab, _ id: UUID) {
        if target == .evals {
            selectedEval = id
            workspace.page = .evals
        } else {
            runTab = target
            selectedRunRecord = id
            workspace.page = .runs
        }
    }

    private var finops: some View {
        FinOpsView(telemetry: workspace.telemetry, workspace: workspace, operations: workspace.operations)
    }

    private var security: some View {
        SecurityView(workspace: workspace, operations: workspace.operations)
    }

    private func sideRow(_ title: String, detail: String? = nil, summary: String? = nil, icon: String,
                         selected: Bool, attention: Bool = false, active: Bool = false, showArrow: Bool = false,
                         notice: Int = 0,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon).font(.system(size: active ? 8 : 13, weight: .medium))
                    .foregroundStyle(active ? Color.green : attention ? Color.orange : Color.secondary)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: selected ? .semibold : .regular)).lineLimit(1)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    if let summary { Text(summary).font(.caption2).foregroundStyle(.secondary).lineLimit(1).help(summary) }
                }
                Spacer(minLength: 0)
                if notice > 0 {
                    Text(notice, format: .number)
                        .font(.caption.monospacedDigit().bold())
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Color.orange.opacity(0.17), in: RoundedRectangle(cornerRadius: 4))
                        .accessibilityLabel("\(notice) rule alerts")
                }
                if showArrow { Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 9).padding(.vertical, detail == nil ? 7 : 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? (attention ? Color.orange.opacity(0.15) : Theme.accent.opacity(0.15)) : .clear,
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
    }

    private var work: AnyView {
        AnyView(WorkbenchStatusLayout() {
            HStack {
                if !workspace.connected {
                    Label(workspace.connecting && workspace.lastRefreshed == nil ? "Connecting to Codex"
                          : workspace.claudeConnected ? "Codex offline" : "Offline",
                          systemImage: "bolt.horizontal")
                    if let date = workspace.lastRefreshed {
                        Text("Last updated \(date.formatted(.dateTime.month().day().hour().minute()))")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("Sessions").fontWeight(.semibold)
                }
                Spacer()
            }
            .font(.callout).padding()
            Divider()
            WorkbenchSidebarLayout(sidebar: .leading(Self.sessionListWidth),
                                   minimumFillPaneWidth: Self.inspectorSplitPreferredWidth) {
                AnyView(sessionList)
                Divider()
                AnyView(sessionDetail)
            }
        })
    }

    @ViewBuilder
    private var sessionDetail: some View {
        if let session = workspace.selected {
            let showsTranscript = ClaudeCode.contains(session.id) && workspace.liveTurns[session.id] == nil
                && (session.claudeManaged != true || !workspace.hasActivities(in: session.id))
                && workspace.claudeHistory[session.id]?.isEmpty == false
            let showsInspector = workspace.pane == .workflow && !showsTranscript &&
                (workspace.selectedRequest != nil || workspace.selectedActivity != nil ||
                 workspace.selectedTurn != nil || workspace.selectedRuleHit != nil || workspace.selectedWorkflowAgent != nil)
            let detailLayout = showsInspector ? AnyLayout(WorkbenchSidebarLayout(
                sidebar: .inspector, minimumFillPaneWidth: WorkbenchSidebarLayout.inspectorPreferred))
                : AnyLayout(HStackLayout(spacing: 0))
            detailLayout {
                VStack(alignment: .leading, spacing: 0) {
                    header(session)
                    tabs(session)
                    Divider()
                    switch workspace.pane {
                    case .workflow:
                        if showsTranscript, let history = workspace.claudeHistory[session.id] {
                            claudeTranscript(history)
                        } else {
                            WorkflowView(workspace: workspace, root: session.id)
                        }
                    case .changes: changes(session.id)
                    case .review: review(session.id)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                if showsInspector {
                    Divider()
                    InspectorView(workspace: workspace, close: workspace.clearInspectorSelection)
                        .frame(minWidth: WorkbenchSidebarLayout.inspectorMinimum,
                               idealWidth: WorkbenchSidebarLayout.inspectorPreferred,
                               maxWidth: WorkbenchSidebarLayout.inspectorPreferred)
                }
            }
        } else {
            ContentUnavailableView {
                Label(workspace.sessions.isEmpty ? "No sessions yet" : "Choose a session",
                      systemImage: "rectangle.split.3x1")
            } description: {
                if workspace.startingSession { ProgressView("Starting session") }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func header(_ session: Session) -> some View {
        let isClaude = ClaudeCode.contains(session.id)
        let status = workspace.workbenchStatus(session)
        let count = workspace.usage[session.id]?.object("total")?.number("totalTokens")
        let tint: Color = status == "Running" ? .green
            : status == "Needs you" || status.hasPrefix("Awaiting") ? .orange : .gray
        let badge = StatusBadge(title: status, tint: tint)
        return HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text(session.title)
                    .font(.system(size: 24, weight: .semibold))
                    .lineLimit(2)
                    .help(session.title)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        badge
                        sessionMetadata(session, count: count)
                    }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 6) {
                        badge
                        sessionMetadata(session, count: count)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            sessionActions(session, isClaude: isClaude)
        }
        .padding(16)
    }

    private func sessionMetadata(_ session: Session, count: Double?) -> some View {
        HStack(spacing: 8) {
            if !session.cwd.isEmpty {
                Label(URL(fileURLWithPath: session.cwd).lastPathComponent, systemImage: "folder")
                    .lineLimit(1).truncationMode(.middle).help(session.cwd)
                Text("·").accessibilityHidden(true)
            }
            Text(count.map { $0.formatted(.number.precision(.fractionLength(0))) + " tokens" }
                 ?? "Token usage unknown")
                .monospacedDigit().fixedSize()
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    private func sessionActions(_ session: Session, isClaude: Bool) -> some View {
        HStack(spacing: 8) {
            if workspace.liveTurns[session.id] != nil {
                if !isClaude {
                    Button("Steer", systemImage: "slider.horizontal.3") { prompt = ""; dialog = .steer }
                        .buttonStyle(.bordered)
                }
                Button("Stop", systemImage: "stop.fill") { confirmStop = true }
                    .buttonStyle(PrimaryButtonStyle())
            } else {
                if !isClaude || session.claudeManaged == true {
                    Button("Resume", systemImage: "play") { prompt = ""; dialog = .resume }
                        .buttonStyle(.bordered)
                }
                if !isClaude {
                    Button("Fork", systemImage: "arrow.branch") { Task { await workspace.fork(session.id) } }
                        .buttonStyle(.bordered)
                }
            }
        }
        .fixedSize()
        .padding(.top, 2)
        .disabled(isClaude ? !ClaudeCode.available : !workspace.connected)
    }

    private func claudeTranscript(_ history: [JSONObject]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(Array(history.enumerated()), id: \.offset) { _, entry in
                    if let message = entry.object("message") {
                        let contents = message.string("content") ?? message.objects("content").compactMap { block in
                            block.string("text") ?? block.string("name") ?? block.string("content")
                        }.joined(separator: "\n\n")
                        if !contents.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.string("type") == "user" ? "You" : "Claude Code").font(.caption.bold())
                                Text(EvaluationPrivacy.redact(contents)).textSelection(.enabled)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }.padding(16)
        }
    }

    private func tabs(_ session: Session) -> some View {
        let count = workspace.changeCount(for: session.id)
        return HStack(spacing: 13) {
            ForEach(Workspace.Pane.allCases.filter { !ClaudeCode.contains(session.id) || $0 != .review }, id: \.self) { pane in
                Button {
                    workspace.pane = pane
                } label: {
                    VStack(spacing: 9) {
                        Text(pane == .changes && count > 0 ? "Changes (\(count))" : pane.rawValue)
                            .font(.system(size: 14, weight: workspace.pane == pane ? .semibold : .medium))
                            .foregroundStyle(workspace.pane == pane ? Theme.accent : Color.secondary)
                        Rectangle().fill(workspace.pane == pane ? Theme.accent : .clear).frame(height: 2)
                    }.fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(workspace.pane == pane ? .isSelected : [])
            }
            Spacer(minLength: 0)
            Menu("Session evidence", systemImage: "doc.text.magnifyingglass") {
                Button("Session Traces") {
                    Task {
                        do {
                            sessionTraces = SessionTraces(id: session.id, records: try await workspace.traces(forSession: session.id))
                        } catch { workspace.error = error.localizedDescription }
                    }
                }
                Button("Source Evidence") {
                    evidenceThreads = Set(workspace.lanes(session.id).map { $0.session.id })
                }
            }.labelStyle(.iconOnly).fixedSize().help("Session evidence")
        }
        .padding(.horizontal, 16)
    }

    private func changes(_ id: String) -> some View {
        let items = workspace.changeItems(for: id)
        let combined = workspace.diffs[id] ?? [:]
        return ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                if items.isEmpty && combined.isEmpty {
                    ContentUnavailableView("No changes reported", systemImage: "doc.badge.ellipsis")
                }
                ForEach(items) { activity in
                    ForEach(Array(activity.changes.enumerated()), id: \.offset) { _, change in
                        DisclosureGroup {
                            code(change.string("diff") ?? "Diff unavailable")
                                .padding(.top, 8)
                        } label: {
                            Label(change.string("path") ?? "File", systemImage: "doc")
                                .font(.subheadline).textSelection(.enabled)
                        }
                    }
                }
                ForEach(combined.keys.sorted(), id: \.self) { key in
                    DisclosureGroup("Combined diff") { code(combined[key] ?? "") }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
        }
    }

    private func review(_ id: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Review").font(.title2.bold())
                    Spacer()
                    Button("Start review", systemImage: "checkmark.message") { showReviewSheet = true }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(!workspace.connected)
                }
                let findings = workspace.reviewItems(for: id)
                if findings.isEmpty {
                    ContentUnavailableView("No review findings", systemImage: "checkmark.message")
                }
                ForEach(findings) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.title).font(.headline)
                        Text(item.detail ?? "Review completed.").textSelection(.enabled)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
        }
    }

    private var reviewSheet: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Start review").font(.title2.bold())
            Picker("Review", selection: $reviewTarget) {
                ForEach(["Working tree", "Base branch", "Commit"], id: \.self) { Text($0) }
            }
            if reviewTarget != "Working tree" {
                TextField(reviewTarget == "Base branch" ? "Branch name" : "Commit SHA", text: $reviewReference)
                    .textFieldStyle(.roundedBorder)
            }
            HStack {
                Spacer()
                Button("Cancel") { showReviewSheet = false }.keyboardShortcut(.cancelAction)
                Button("Start review") {
                    let value = reviewReference.trimmingCharacters(in: .whitespacesAndNewlines)
                    let target: JSONObject = reviewTarget == "Working tree" ? ["type": "uncommittedChanges"]
                        : reviewTarget == "Base branch" ? ["type": "baseBranch", "branch": value]
                        : ["type": "commit", "sha": value]
                    if let id = workspace.selectedSession { Task { await workspace.review(id, target: target) } }
                    showReviewSheet = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(reviewTarget != "Working tree" && reviewReference.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(23).frame(width: 390)
    }

    private func compose(_ mode: Compose) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(mode.rawValue).font(.title2.bold())
            if mode == .newSession {
                Picker("Runtime", selection: $startWithClaude) {
                    Text("Codex").tag(false)
                    Text("Claude Code").tag(true)
                }
                HStack {
                    TextField("Project folder", text: $directory).textFieldStyle(.roundedBorder)
                    Button("Choose Folder…") { choosingDirectory = true }
                }
                if !startWithClaude {
                    Picker("Start with", selection: $sessionInput) {
                        ForEach(Workspace.SessionInput.allCases, id: \.self) { input in
                            Text(input.rawValue).tag(input)
                        }
                    }.pickerStyle(.segmented)
                }
                if !startWithClaude && !availableEvidence.isEmpty {
                    Menu {
                        ForEach(availableEvidence) { snapshot in
                            Toggle(snapshot.label, isOn: Binding(
                                get: { sharedEvidence.contains(snapshot.id) },
                                set: { enabled in
                                    if enabled { sharedEvidence.insert(snapshot.id) }
                                    else { sharedEvidence.remove(snapshot.id) }
                                }
                            ))
                        }
                    } label: {
                        Label(sharedEvidence.isEmpty ? "Share source excerpts…" : "\(sharedEvidence.count) source excerpts shared",
                              systemImage: "doc.text")
                    }.help("Selected excerpts are available to Codex in this session while connected.")
                }
            }
            Text(mode == .newSession && !startWithClaude ? sessionInput.rawValue : "Message")
                .font(.subheadline).foregroundStyle(.secondary)
            TextEditor(text: $prompt).font(.body).frame(minHeight: 105)
                .padding(5).background(.background, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.quaternary))
            HStack {
                Spacer()
                Button("Cancel") { dialog = nil }.keyboardShortcut(.cancelAction)
                    .disabled(mode == .newSession && workspace.startingSession)
                Button(mode == .newSession ? "Start" : "Send") {
                    let input = prompt
                    let cwd = (directory as NSString).expandingTildeInPath
                    let submission = sessionInput
                    let useClaude = startWithClaude
                    let evidence = sharedEvidence
                    let id = workspace.selectedSession
                    let active = id.flatMap { workspace.liveTurns[$0] }
                    if mode != .newSession { dialog = nil }
                    Task {
                        if mode == .newSession {
                            let started = useClaude
                                ? await workspace.newClaudeSession(cwd: cwd, prompt: input)
                                : await workspace.newSession(cwd: cwd, prompt: input, input: submission, evidence: evidence)
                            if started { dialog = nil }
                        } else if let id {
                            if mode == .steer && active == nil { workspace.error = "This turn has already ended."; return }
                            do { try await workspace.send(input, thread: id, active: mode == .steer ? active : nil) }
                            catch { workspace.error = error.localizedDescription }
                        }
                    }
                }.keyboardShortcut(.defaultAction)
                    .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              (mode == .newSession && (directory.isEmpty || workspace.startingSession)))
                if mode == .newSession && workspace.startingSession { ProgressView().controlSize(.small) }
            }
        }.padding(24).frame(width: 500)
            .task {
                guard mode == .newSession else { return }
                do { availableEvidence = try await workspace.operations.evidenceSnapshots().filter(\.excerptIsIntact) }
                catch { availableEvidence = [] }
            }
            .fileImporter(isPresented: $choosingDirectory, allowedContentTypes: [.folder]) { result in
                if case .success(let folder) = result { directory = folder.path }
            }
    }
}

// Each split has a sidebar, a native divider, and a pane that uses the rest of the width.
private struct WorkbenchSidebarLayout: Layout {
    enum Sidebar {
        case leading(CGFloat), inspector

        var index: Int {
            switch self {
            case .leading: 0
            case .inspector: 2
            }
        }

        func width(in available: CGFloat?) -> CGFloat {
            switch self {
            case .leading(let width): width
            case .inspector:
                min(inspectorPreferred, max(inspectorMinimum, available.map { $0 / 2 } ?? inspectorPreferred))
            }
        }
    }

    static let inspectorMinimum: CGFloat = 240
    static let inspectorPreferred: CGFloat = 304
    let sidebar: Sidebar
    let minimumFillPaneWidth: CGFloat?
    var paneHasDivider = false

    static var layoutProperties: LayoutProperties {
        var properties = LayoutProperties()
        properties.stackOrientation = .horizontal
        return properties
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let height = proposal.height.flatMap { $0.isFinite ? $0 : nil }
        let divider = subviews[1].sizeThatFits(ProposedViewSize(width: nil, height: height)).width
        let sidebarWidth = sidebar.width(in: width.map { $0 - divider })
        let reserved = sidebarWidth + divider
        // The pane fills a finite proposal when it can fit the workbench's preferred columns.
        if let width, let height, let minimumFillPaneWidth, height > 0,
           width - reserved >= minimumFillPaneWidth + (paneHasDivider ? divider : 0) {
            return CGSize(width: width, height: height)
        }
        let pane = subviews[2 - sidebar.index].sizeThatFits(
            ProposedViewSize(width: width.map { max(0, $0 - reserved) }, height: height))
        let contentHeight = height ?? max(pane.height,
            subviews[sidebar.index].sizeThatFits(ProposedViewSize(width: sidebarWidth, height: nil)).height)
        return CGSize(width: reserved + pane.width, height: contentHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let divider = subviews[1].sizeThatFits(ProposedViewSize(width: nil, height: bounds.height)).width
        let sidebarWidth = sidebar.width(in: bounds.width - divider)
        var widths = [sidebarWidth, divider, max(0, bounds.width - sidebarWidth - divider)]
        if sidebar.index == 2 { widths.swapAt(0, 2) }
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths) {
            subview.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width
        }
    }
}

private struct WorkbenchStatusLayout: Layout {
    static var layoutProperties: LayoutProperties {
        var properties = LayoutProperties()
        properties.stackOrientation = .vertical
        return properties
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let height = proposal.height.flatMap { $0.isFinite ? $0 : nil }
        let top = ProposedViewSize(width: width, height: nil)
        let status = subviews[0].sizeThatFits(top)
        let divider = subviews[1].sizeThatFits(top).height
        let reserved = status.height + divider
        let content = subviews[2].sizeThatFits(ProposedViewSize(width: width, height: height.map { max(0, $0 - reserved) }))
        return CGSize(width: max(status.width, content.width), height: reserved + content.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let top = ProposedViewSize(width: bounds.width, height: nil)
        let status = subviews[0].sizeThatFits(top).height
        let divider = subviews[1].sizeThatFits(top).height
        let heights = [status, divider, max(0, bounds.height - status - divider)]
        var y = bounds.minY
        for (subview, height) in zip(subviews, heights) {
            subview.place(at: CGPoint(x: bounds.midX, y: y), anchor: .top,
                          proposal: ProposedViewSize(width: bounds.width, height: height))
            y += height
        }
    }
}

enum Theme {
    static let accent = Color(red: 0.08, green: 0.33, blue: 0.46)
}

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var size

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium))
            .padding(.horizontal, 11)
            .frame(minHeight: size == .large ? 32 : 25)
            .foregroundStyle(isEnabled ? Color.white : Color.secondary)
            .background(isEnabled ? Theme.accent.opacity(configuration.isPressed ? 0.75 : 1) : Color.secondary.opacity(0.13),
                        in: RoundedRectangle(cornerRadius: 5))
    }
}

struct StatusBadge: View {
    let title: String
    let tint: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(tint).frame(width: 6, height: 6)
            Text(title).font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 6))
    }
}

func code(_ value: String, wrap: Bool = false) -> some View {
    let content = Text(value).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
    return Group {
        if wrap {
            content.fixedSize(horizontal: false, vertical: true).padding(10)
        } else {
            ScrollView(.horizontal) {
                content.fixedSize(horizontal: true, vertical: false).padding(10)
            }
        }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
}
