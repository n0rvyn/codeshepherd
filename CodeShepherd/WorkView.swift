import SwiftUI
import UniformTypeIdentifiers

struct WorkView: View {
    @MainActor static var sessionRowTarget: (id: String, locate: (CGPoint) -> Void)?
    @MainActor static var sessionIssueTarget: ((CGPoint) -> Void)?
    @MainActor static var sessionInsightTarget: (id: String, locate: (CGPoint) -> Void)?
    @MainActor static var sessionTabTarget: ((Workspace.Pane, CGRect) -> Void)?
    @MainActor static var stopButtonTarget: ((Bool) -> Void)?
    @MainActor static var sessionChatTranscriptRead: (() -> Void)?

    private static let moduleSidebarWidth: CGFloat = 231
    private static let inspectorSplitPreferredWidth = WorkbenchSidebarLayout.inspectorPreferred * 2

    @ObservedObject var workspace: Workspace
    @State private var workflowLayout = WorkflowView.LayoutCache()
    @State private var showingNewSession = false
    @State private var chatSession: String?
    @State private var chatDrafts: [String: SessionChatDraft] = [:]
    @State private var chatSending: Set<String> = []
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
    @State private var eventExplanation: WorkflowEventExplanation?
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
    @StateObject private var sessionJudgments = SessionTurnJudgments()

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

    private var inspectorSelection: [String] {
        [workspace.selectedRequest, workspace.selectedActivity, workspace.selectedTurn,
         workspace.selectedRuleHit?.id.uuidString, workspace.selectedWorkflowAgent,
         workspace.selectedSessionIssue].compactMap { $0 }
    }

    var body: some View {
        WorkbenchSidebarLayout(
            sidebar: .leading(Self.moduleSidebarWidth),
            minimumFillPaneWidth: workspace.page == .work ? Self.inspectorSplitPreferredWidth : nil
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
        .overlayPreferenceValue(SessionTitleEditBounds.self) { edit in
            if let edit {
                GeometryReader { proxy in
                    let bounds = proxy[edit.bounds]
                    let outside = Path { path in
                        path.addRect(CGRect(origin: .zero, size: proxy.size))
                        path.addRect(bounds)
                    }
                    Color.clear
                        .contentShape(.interaction, outside, eoFill: true)
                        .onTapGesture(perform: edit.finish)
                        .accessibilityHidden(true)
                }
            }
        }
        .tint(Theme.accent)
        .sheet(isPresented: $showingNewSession) { composeNewSession }
        .onChange(of: inspectorSelection) { _, selection in
            if !selection.isEmpty { chatSession = nil }
        }
        .onChange(of: workspace.selectedSession) { _, session in
            if chatSession != session { chatSession = nil }
        }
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
        .sheet(item: $eventExplanation) { request in
            WorkflowEventExplanationSheet(workspace: workspace, request: request) { selection in
                eventExplanation = nil
                switch selection {
                case .activity(let id):
                    if let activity = workspace.workflowActivity(id) { workspace.revealWorkflowActivity(activity) }
                case .request(let id):
                    if let request = workspace.requests[id] { workspace.revealWorkflowRequest(request) }
                }
            }
        }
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
        .disclosureGroupStyle(Theme.disclosureGroup)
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
                    if workspace.page == .work {
                        Divider().padding(.vertical, 12)
                        sessionList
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
                    showingNewSession = true
                }.labelStyle(.iconOnly).help("New Session").sessionControlHover().disabled(workspace.startingSession)
            }
            LazyVStack(alignment: .leading, spacing: 3) {
                ForEach(workspace.workbenchTasks, id: \.session.id) { task in
                    let measuresRow = Self.sessionRowTarget?.id == task.session.id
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
                    .onGeometryChange(for: CGRect.self) { proxy in
                        measuresRow ? proxy.frame(in: .global) : .zero
                    } action: { frame in
                        if !frame.isEmpty { Self.sessionRowTarget?.locate(CGPoint(x: frame.midX, y: frame.midY)) }
                    }
                }
                if workspace.connected && workspace.historyCursor != nil {
                    Button("Load more") { Task { await workspace.loadSessions(more: true) } }
                        .buttonStyle(.link).padding(8)
                }
            }
        }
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
        .sessionControlHover()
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
            AnyView(sessionDetail)
        })
    }

    @ViewBuilder
    private var sessionDetail: some View {
        if let session = workspace.selected {
            let showsTranscript = ClaudeCode.contains(session.id) && workspace.liveTurns[session.id] == nil
                && (session.claudeManaged != true || !workspace.hasActivities(in: session.id))
                && workspace.claudeHistory[session.id]?.isEmpty == false
            let showsChat = workspace.pane == .workflow && chatSession == session.id
            let showsInspector = workspace.pane == .workflow && !showsChat && !inspectorSelection.isEmpty
                && (!showsTranscript || workspace.selectedSessionIssue != nil || workspace.selectedActivity != nil)
            let detailLayout = showsInspector || showsChat ? AnyLayout(WorkbenchSidebarLayout(
                sidebar: .inspector,
                minimumFillPaneWidth: WorkbenchSidebarLayout.inspectorPreferred))
                : AnyLayout(HStackLayout(spacing: 0))
            detailLayout {
                VStack(alignment: .leading, spacing: 0) {
                    header(session)
                    tabs(session)
                    Divider()
                    switch workspace.pane {
                    case .workflow:
                        if showsTranscript, let history = workspace.claudeHistory[session.id] {
                            SessionMessageButton(height: 46, isOpen: showsChat) { openChat(session.id) }
                            Divider()
                            claudeTranscript(history)
                        } else {
                            WorkflowView(workspace: workspace, root: session.id, layoutCache: workflowLayout,
                                         chatOpen: showsChat,
                                         openChat: { openChat(session.id) }, explain: explainEvent)
                        }
                    case .changes: changes(session.id)
                    case .review: review(session.id)
                    case .insight:
                        SessionInsightView(workspace: workspace, judgments: sessionJudgments, session: session.id) { item in
                            chatSession = nil
                            workspace.closeWorkflowTurn()
                            workspace.revealWorkflowActivity(item)
                        }
                        .id(session.id)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                if showsChat || showsInspector {
                    Divider()
                    Group {
                        if showsChat, let draft = chatDrafts[session.id] { chat(session, storedDraft: draft) }
                        else { InspectorView(workspace: workspace, close: workspace.clearInspectorSelection,
                                             explain: explainEvent) }
                    }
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
        let count = SessionTokenUsage(workspace.usage[session.id]).total
        let tint: Color = status == "Running" ? .green
            : status == "Needs you" || status.hasPrefix("Awaiting") ? .orange : .gray
        let badge = StatusBadge(title: status, tint: tint)
        return HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                SessionHeaderTitle(title: session.title, canRename: !isClaude && workspace.connected) { name in
                    do { _ = try await workspace.renameConfiguredSession(session.id, name: name) }
                    catch { workspace.error = error.localizedDescription }
                }
                .id(session.id)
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
            HStack(spacing: 8) {
                if workspace.sessionIssue(for: session.id) != nil {
                    Button("Session error", systemImage: "exclamationmark.triangle.fill") {
                        chatSession = nil
                        workspace.revealSessionIssue(session.id)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
                    .foregroundStyle(.orange)
                    .help("Show session error")
                    .sessionControlHover()
                    .background {
                        if Self.sessionIssueTarget != nil {
                            GeometryReader { proxy in
                                let frame = proxy.frame(in: .global)
                                Color.clear.onAppear { Self.sessionIssueTarget?(CGPoint(x: frame.midX, y: frame.midY)) }
                            }.allowsHitTesting(false)
                        }
                    }
                }
                sessionActions(session, isClaude: isClaude,
                               isRunning: status == "Running" && workspace.runtimeConnected(for: session.id))
            }
        }
        .padding(16)
    }

    private func sessionMetadata(_ session: Session, count: UInt64?) -> some View {
        HStack(spacing: 8) {
            if !session.cwd.isEmpty {
                Label(URL(fileURLWithPath: session.cwd).lastPathComponent, systemImage: "folder")
                    .lineLimit(1).truncationMode(.middle).help(session.cwd)
                Text("·").accessibilityHidden(true)
            }
            if let count {
                Text("\(count.formatted(.number.notation(.compactName).precision(.fractionLength(0...2)))) cumulative tokens")
                    .monospacedDigit().fixedSize()
                    .help("\(count.formatted()) cumulative tokens · \(session.titleForLane)")
                    .accessibilityLabel("\(count.formatted()) cumulative tokens")
            } else {
                Text("Token usage unknown").fixedSize()
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    private func sessionActions(_ session: Session, isClaude: Bool, isRunning: Bool) -> some View {
        HStack(spacing: 8) {
            if workspace.liveTurns[session.id] != nil {
                if !isClaude {
                    Button("Steer", systemImage: "slider.horizontal.3") { openChat(session.id) }
                        .buttonStyle(.bordered)
                        .sessionControlHover()
                }
                Button { confirmStop = true } label: {
                    Label {
                        Text("Stop")
                    } icon: {
                        SessionStopGlyph(isRunning: isRunning)
                    }
                }
                    .accessibilityValue(isRunning ? Text("Session running") : Text(""))
                    .buttonStyle(PrimaryButtonStyle())
                    .sessionControlHover()
                    .background {
                        if Self.stopButtonTarget != nil {
                            Color.clear.onChange(of: isRunning, initial: true) {
                                Self.stopButtonTarget?(isRunning)
                            }.allowsHitTesting(false)
                        }
                    }
            } else {
                if !isClaude || session.claudeManaged == true {
                    Button("Resume", systemImage: "play") { openChat(session.id) }
                        .buttonStyle(.bordered)
                        .sessionControlHover()
                }
                if !isClaude {
                    Button("Fork", systemImage: "arrow.branch") { Task { await workspace.fork(session.id) } }
                        .buttonStyle(.bordered)
                        .sessionControlHover()
                }
            }
        }
        .fixedSize()
        .padding(.top, 2)
        .disabled(isClaude ? !ClaudeCode.available : !workspace.connected)
    }

    private func openChat(_ thread: String) {
        workspace.clearInspectorSelection()
        workspace.pane = .workflow
        if chatDrafts[thread] == nil { chatDrafts[thread] = SessionChatDraft() }
        chatSession = thread
    }

    private func explainEvent(_ selection: Workspace.WorkflowSelection) {
        eventExplanation = WorkflowEventExplanation(workspace: workspace, selection: selection)
    }

    private func chat(_ session: Session, storedDraft: SessionChatDraft) -> some View {
        let thread = session.id
        let action = workspace.sessionChatAction(for: thread)
        return SessionChatPanel(
            title: session.title, messages: chatMessages(thread), action: action, draft: storedDraft,
            sending: chatSending.contains(thread),
            close: { chatSession = nil },
            reveal: { item in workspace.revealWorkflowActivity(item); chatSession = nil }
        ) {
            guard chatSending.insert(thread).inserted else { return }
            let input = storedDraft.text
            storedDraft.error = nil
            Task {
                defer { chatSending.remove(thread) }
                do {
                    try await workspace.sendSessionChat(input, thread: thread, action: action)
                    if storedDraft.text == input { storedDraft.text = "" }
                } catch {
                    storedDraft.error = error.localizedDescription
                }
            }
        }
        .id(thread)
    }

    private func chatMessages(_ thread: String) -> [SessionChatMessage] {
        Self.sessionChatTranscriptRead?()
        let live = workspace.activities(in: thread).compactMap { item -> SessionChatMessage? in
            guard item.kind == "userMessage" || item.kind == "agentMessage",
                  let text = item.detail, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return SessionChatMessage(id: item.id, fromUser: item.kind == "userMessage", text: text, activity: item)
        }
        if !live.isEmpty {
            return live.sorted {
                ($0.activity?.timelineDate ?? .distantPast, $0.id) < ($1.activity?.timelineDate ?? .distantPast, $1.id)
            }
        }
        return (workspace.claudeHistory[thread] ?? []).enumerated().compactMap { index, entry in
            let type = entry.string("type")
            guard type == "user" || type == "assistant",
                  let message = entry.object("message") else { return nil }
            let text = message.string("content") ?? message.objects("content").compactMap { $0.string("text") }
                .joined(separator: "\n\n")
            guard !text.isEmpty else { return nil }
            return SessionChatMessage(id: "transcript/\(index)", fromUser: type == "user",
                                      text: EvaluationPrivacy.redact(text), activity: nil)
        }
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
                SessionTabButton(title: pane == .changes && count > 0 ? "Changes (\(count))" : pane.rawValue,
                                 selected: workspace.pane == pane) {
                    if workspace.pane != pane { workspace.pane = pane }
                }
                .background {
                    if Self.sessionTabTarget != nil {
                        Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                            Self.sessionTabTarget?(pane, frame)
                        }
                        .allowsHitTesting(false)
                    }
                    if pane == .insight { Self.sessionInsightProbe("tab") }
                }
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
            }.labelStyle(.iconOnly).fixedSize().help("Session evidence").sessionControlHover()
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    static func sessionInsightProbe(_ id: String) -> some View {
        if let target = sessionInsightTarget, target.id == id {
            GeometryReader { proxy in
                let frame = proxy.frame(in: .global)
                Color.clear.onAppear { target.locate(CGPoint(x: frame.midX, y: frame.midY)) }
            }
            .allowsHitTesting(false)
        }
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

    private var composeNewSession: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Session").font(.title2.bold())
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
            Text(startWithClaude ? "Message" : sessionInput.rawValue)
                .font(.subheadline).foregroundStyle(.secondary)
            TextEditor(text: $prompt).font(.body).frame(minHeight: 105)
                .padding(5).background(.background, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.quaternary))
            HStack {
                Spacer()
                Button("Cancel") { showingNewSession = false }.keyboardShortcut(.cancelAction)
                    .disabled(workspace.startingSession)
                Button("Start") {
                    let input = prompt
                    let cwd = (directory as NSString).expandingTildeInPath
                    let submission = sessionInput
                    let useClaude = startWithClaude
                    let evidence = sharedEvidence
                    Task {
                        let started = useClaude
                            ? await workspace.newClaudeSession(cwd: cwd, prompt: input)
                            : await workspace.newSession(cwd: cwd, prompt: input, input: submission, evidence: evidence)
                        if started { showingNewSession = false }
                    }
                }.keyboardShortcut(.defaultAction)
                    .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              directory.isEmpty || workspace.startingSession)
                if workspace.startingSession { ProgressView().controlSize(.small) }
            }
        }.padding(24).frame(width: 500)
            .task {
                do { availableEvidence = try await workspace.operations.evidenceSnapshots().filter(\.excerptIsIntact) }
                catch { availableEvidence = [] }
            }
            .fileImporter(isPresented: $choosingDirectory, allowedContentTypes: [.folder]) { result in
                if case .success(let folder) = result { directory = folder.path }
            }
    }
}

@MainActor
final class SessionChatDraft: ObservableObject {
    @Published var text: String
    @Published var error: String?

    init(_ text: String = "") {
        self.text = text
    }

    func edit(_ value: String) {
        text = value
        if error != nil { error = nil }
    }
}

struct SessionChatMessage: Identifiable {
    let id: String
    let fromUser: Bool
    let text: String
    let activity: Activity?
}

struct SessionMessageButton: View {
    @MainActor static var interactionTarget: ((CGRect) -> Void)?

    let height: CGFloat
    let isOpen: Bool
    let action: () -> Void

    var body: some View {
        let measuresTarget = Self.interactionTarget != nil
        Button(action: action) {
            HStack(spacing: 5) {
                Text("Your messages").lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "plus").font(.caption.weight(.semibold))
                    .foregroundStyle(isOpen ? Color.primary : Color.secondary)
                    .frame(width: 22, height: 22)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sessionControlHover()
        .help("Message this session")
        .accessibilityLabel("Message this session")
        .accessibilityAddTraits(isOpen ? .isSelected : [])
        .onGeometryChange(for: CGRect.self) { proxy in
            measuresTarget ? proxy.frame(in: .global) : .zero
        } action: { frame in
            if !frame.isEmpty { Self.interactionTarget?(frame) }
        }
    }
}

struct SessionChatPanel: View {
    private typealias Style = Theme.Conversation
    private enum ScrollAnchor { case latest }
    static let latestProximity: CGFloat = 24

    private struct ScrollMetrics: Equatable {
        let contentHeight: CGFloat
        let viewportHeight: CGFloat
        let offsetY: CGFloat
        let isNearLatest: Bool

        init(_ geometry: ScrollGeometry) {
            contentHeight = geometry.contentSize.height
            viewportHeight = geometry.containerSize.height
            offsetY = geometry.contentOffset.y
            isNearLatest = contentHeight + geometry.contentInsets.bottom - geometry.visibleRect.maxY <= SessionChatPanel.latestProximity
        }

        func hasSameSize(as other: Self) -> Bool {
            contentHeight == other.contentHeight && viewportHeight == other.viewportHeight
        }
    }

    let title: String
    let messages: [SessionChatMessage]
    let action: Workspace.SessionChatAction
    let draft: SessionChatDraft
    let sending: Bool
    let close: () -> Void
    let reveal: (Activity) -> Void
    let send: () -> Void
    @State private var followsLatest = true

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: Style.itemSpacing) {
                VStack(alignment: .leading, spacing: Style.captionSpacing) {
                    Text("Conversation").font(.headline)
                    Text(title).font(.callout).foregroundStyle(.secondary).lineLimit(2).help(title)
                }
                Spacer(minLength: Style.captionSpacing)
                Button("Close conversation", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .sessionControlHover()
            }
            .padding(Style.headerInset)
            Divider()
            if messages.isEmpty {
                ContentUnavailableView("No messages yet", systemImage: "bubble.left.and.bubble.right")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geometry in
                    transcript(viewportHeight: geometry.size.height)
                }
            }
            Divider()
            SessionChatComposer(action: action, draft: draft, sending: sending, send: send)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func transcript(viewportHeight: CGFloat) -> some View {
        let recentCount = max(1, Int(ceil(viewportHeight / Style.minimumMessageFootprint)))
        let recent = messages.suffix(recentCount)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: Style.messageSpacing) {
                    if messages.count > recent.count {
                        LazyVStack(spacing: Style.messageSpacing) {
                            ForEach(messages.dropLast(recent.count)) { message in bubble(message) }
                        }
                    }
                    // Keep the first viewport measured while the older rows remain lazy.
                    ForEach(recent) { message in bubble(message) }
                    Color.clear.frame(height: 0).id(ScrollAnchor.latest).accessibilityHidden(true)
                }
                .padding(Style.transcriptInset)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .onScrollGeometryChange(for: ScrollMetrics.self, of: ScrollMetrics.init) { old, new in
                // Revealing older lazy rows can change the estimated content height while scrolling up.
                let movedTowardHistory = new.viewportHeight == old.viewportHeight && new.offsetY < old.offsetY
                if new.hasSameSize(as: old) || movedTowardHistory {
                    followsLatest = new.isNearLatest
                } else if followsLatest && !new.isNearLatest {
                    proxy.scrollTo(ScrollAnchor.latest, anchor: .bottom)
                }
            }
            .overlay(alignment: .bottom) {
                if !followsLatest {
                    Button("Jump to latest message", systemImage: "arrow.down") {
                        followsLatest = true
                        proxy.scrollTo(ScrollAnchor.latest, anchor: .bottom)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                    .sessionControlHover()
                    .help("Jump to latest message")
                    .padding(.bottom, Style.jumpButtonInset)
                }
            }
        }
    }

    private func bubble(_ message: SessionChatMessage) -> some View {
        let body = message.fromUser ? AttributedString(message.text)
            : (try? AttributedString(markdown: message.text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                ?? AttributedString(message.text)
        return VStack(alignment: .leading, spacing: Style.bubbleContentSpacing) {
            HStack(spacing: Style.controlSpacing) {
                Text(message.fromUser ? "You" : "Agent").font(.caption.weight(.semibold))
                if message.activity?.isSteeredUserMessage == true {
                    Label("Steered", systemImage: "arrow.turn.down.right")
                        .font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                }
                Spacer(minLength: Style.captionSpacing)
                if let item = message.activity {
                    Button { reveal(item) } label: {
                        HStack(spacing: Style.timelineLinkSpacing) {
                            if item.timelineDate != .distantPast {
                                Text(item.timelineDate.formatted(date: .omitted, time: .shortened)).monospacedDigit()
                            }
                            Image(systemName: "arrow.up.right")
                        }
                        .font(.caption2.weight(.medium))
                        .padding(Style.timelineLinkInset)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .sessionControlHover()
                    .help("Locate in timeline").accessibilityLabel("Locate in timeline")
                }
            }
            Text(body).font(.callout).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Style.bubbleInset)
        .background(Color.primary.opacity(message.fromUser ? Style.userBubbleOpacity : Style.agentBubbleOpacity),
                    in: RoundedRectangle(cornerRadius: Style.bubbleRadius))
        .padding(message.fromUser ? .leading : .trailing, Style.bubbleIndent)
    }
}

private struct SessionChatComposer: View {
    private typealias Style = Theme.Conversation

    let action: Workspace.SessionChatAction
    @ObservedObject var draft: SessionChatDraft
    let sending: Bool
    let send: () -> Void
    @FocusState private var editing: Bool
    @AppStorage(CommandPaletteShortcutSettings.enterSendsChatKey) private var enterSends = false

    private var canSend: Bool {
        !sending && limitation == nil && !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var limitation: String? {
        if case .unavailable(let reason) = action { return reason }
        return nil
    }

    private var isSteering: Bool {
        if case .steer = action { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Style.controlSpacing) {
            if let error = draft.error {
                Label(error, systemImage: "exclamationmark.circle").font(.caption)
                    .foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if let limitation {
                Text(limitation).font(.caption).foregroundStyle(.secondary)
            }
            ZStack(alignment: .topLeading) {
                TextEditor(text: Binding(get: { draft.text }, set: draft.edit)).font(.body)
                    .scrollContentBackground(.hidden)
                    .focused($editing)
                    .accessibilityLabel("Message")
                    .onKeyPress(keys: [.return], phases: [.down, .repeat]) { press in
                        guard enterSends, press.modifiers.isEmpty,
                              (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true else {
                            return .ignored
                        }
                        if press.phase == .down, canSend { send() }
                        return .handled
                    }
                if draft.text.isEmpty {
                    Text("Message this session")
                        .foregroundStyle(.secondary)
                        .padding(Style.placeholderInset)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .frame(height: Style.composerHeight)
            .padding(Style.composerInset)
            .background(.background, in: RoundedRectangle(cornerRadius: Style.composerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: Style.composerRadius).strokeBorder(.quaternary).allowsHitTesting(false)
            }
            HStack(spacing: Style.itemSpacing) {
                if sending { ProgressView().controlSize(.small).accessibilityLabel("Sending") }
                else if limitation == nil {
                    Text(isSteering ? "Current turn" : "New turn").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(isSteering ? "Steer turn" : "Send", systemImage: "arrow.up", action: send)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: [.command])
                    .sessionControlHover()
                    .disabled(!canSend)
            }
        }
        .padding(Style.transcriptInset)
        .onAppear { editing = true }
    }
}

private struct SessionTitleEditBounds: PreferenceKey {
    struct Edit {
        let bounds: Anchor<CGRect>
        let finish: () -> Void
    }

    static let defaultValue: Edit? = nil

    static func reduce(value: inout Edit?, nextValue: () -> Edit?) {
        value = nextValue() ?? value
    }
}

private struct SessionHeaderTitle: View {
    let title: String
    let canRename: Bool
    let rename: (String) async -> Void
    @State private var editing = false
    @State private var confirming = false
    @State private var renaming = false
    @State private var draft = ""
    @State private var selection: TextSelection?
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if editing {
                TextField("Session name", text: $draft, selection: $selection)
                    .textFieldStyle(.plain)
                    .fixedSize(horizontal: false, vertical: true)
                    .focused($focused)
                    .onAppear { focused = true }
                    .onChange(of: focused) { _, focused in
                        if focused { selection = TextSelection(range: draft.startIndex..<draft.endIndex) }
                    }
                    .onSubmit(confirm)
                    .onExitCommand { editing = false }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                    .anchorPreference(key: SessionTitleEditBounds.self, value: .bounds) {
                        SessionTitleEditBounds.Edit(bounds: $0, finish: confirm)
                    }
                    .padding(.horizontal, -5)
            } else if canRename && !renaming {
                titleLabel
                    .onTapGesture(count: 2, perform: beginEditing)
                    .accessibilityAction(named: Text("Rename Session"), beginEditing)
            } else {
                titleLabel
            }
        }
        .font(.system(size: 24, weight: .semibold))
        .alert("Rename Session?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let name = draft
                renaming = true
                Task {
                    await rename(name)
                    renaming = false
                }
            }
        } message: {
            Text("Rename “\(title)” to “\(draft)”?")
        }
    }

    private var titleLabel: some View {
        Text(title).lineLimit(2).help(title)
    }

    private func beginEditing() {
        draft = title
        selection = nil
        editing = true
    }

    private func confirm() {
        guard editing else { return }
        editing = false
        draft = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !draft.isEmpty && draft != title { confirming = true }
    }
}

private struct SessionTabButton: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 9) {
                Text(title)
                    .font(.system(size: 14, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Theme.accent : hovered ? Color.primary : Color.secondary)
                Rectangle().fill(selected ? Theme.accent : .clear).frame(height: 2)
            }
            .fixedSize(horizontal: true, vertical: false)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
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
           width - reserved >= minimumFillPaneWidth {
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

private struct SessionInsightView: View {
    private enum Evidence: String, CaseIterable {
        case prompts = "Prompts", skills = "Skills", hooks = "Hooks", results = "Results", commands = "Commands"
        case changes = "Changes", artifacts = "Artifacts"

        var tint: Color {
            switch self {
            case .prompts, .results: .blue
            case .skills, .artifacts: .cyan
            case .hooks: .green
            case .commands: .teal
            case .changes: .purple
            }
        }
    }

    @ObservedObject var workspace: Workspace
    @ObservedObject var judgments: SessionTurnJudgments
    let session: String
    let open: (Activity) -> Void
    @State private var selectedEvent: String?
    @State private var inspecting: SessionInsightStatistics.Series?
    @State private var explaining: SessionChartExplanationRequest?
    @State private var showSessionActivity = false

    private func evidence(for activities: [Activity]) -> [Evidence: [Activity]] {
        let order = activities.enumerated()
            .map { (index: $0.offset, date: $0.element.timelineDate, id: $0.element.id) }
            .sorted { ($0.date, $0.id) > ($1.date, $1.id) }
        var groups: [Evidence: [Activity]] = [:]
        for key in order {
            let item = activities[key.index]
            switch item.kind {
            case "userMessage": groups[.prompts, default: []].append(item)
            case "skillRequest": groups[.skills, default: []].append(item)
            case "hookRun": groups[.hooks, default: []].append(item)
            case "fileChange": groups[.changes, default: []].append(item)
            case "imageGeneration": groups[.artifacts, default: []].append(item)
            case "commandExecution":
                groups[.commands, default: []].append(item)
                if item.skillReadPaths != nil { groups[.skills, default: []].append(item) }
            case "agentMessage" where item.messagePhase == "final_answer":
                groups[.results, default: []].append(item)
            default: break
            }
        }
        return groups
    }

    var body: some View {
        let lanes = workspace.lanes(session)
        let laneIDs = Set(lanes.map { $0.session.id })
        let activities = lanes.flatMap { workspace.activities(in: $0.session.id) }
        let sessionTurns = workspace.turns.values.filter { laneIDs.contains($0.thread) }
        let groups = evidence(for: activities)
        let replies = groups[.results, default: []]
        let commands = groups[.commands, default: []]
        let allRecords = replies + groups.values.flatMap { $0 }
        var seen: Set<SessionInsightTurn> = []
        let choices = allRecords.filter { item in
            !item.turn.isEmpty && seen.insert(SessionInsightTurn(item)).inserted
        }.sorted { ($0.timelineDate, $0.id) > ($1.timelineDate, $1.id) }
        let threads = Set(choices.map(\.thread))
        let turnNumbers = Dictionary(grouping: sessionTurns.filter { threads.contains($0.thread) }, by: \.thread)
            .values.reduce(into: [String: Int]()) { numbers, turns in
                let ordered = turns.sorted { ($0.started ?? $0.finished ?? .distantFuture, $0.id)
                    < ($1.started ?? $1.finished ?? .distantFuture, $1.id) }
                for (offset, turn) in ordered.enumerated() { numbers[turn.id] = offset + 1 }
            }
        let selected = selectedEvent.flatMap(workspace.workflowActivity)
            ?? replies.first(where: { $0.thread == session && !$0.turn.isEmpty }) ?? choices.first
        let directories = Dictionary(uniqueKeysWithValues: lanes.map { ($0.session.id, $0.session.cwd) })
        let statistics = SessionInsightStatistics(hooks: groups[.hooks, default: []], commands: commands,
                                                   skillEvents: groups[.skills, default: []],
                                                   changes: groups[.changes, default: []],
                                                   generated: groups[.artifacts, default: []], directories: directories)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                SessionTokenBreakdown(lanes: lanes.map(\.session), root: session, usage: workspace.usage)
                SessionElapsedTimingCard(timing: SessionElapsedTiming(turns: sessionTurns, activities: activities,
                    requests: workspace.requests.values.filter { laneIDs.contains($0.thread) })) { source in
                    switch source {
                    case .tool(let activity): open(activity)
                    case .request(let request):
                        workspace.closeWorkflowTurn()
                        workspace.revealWorkflowRequest(request)
                    }
                }
                SessionInsightDashboard(workspace: workspace, statistics: statistics, open: open)
                SessionRepeatedActivityCard(statistics: SessionRepeatedActivity(commands: commands), open: open)
                VStack(alignment: .leading, spacing: 12) {
                    Text("Turn review").font(.headline).accessibilityAddTraits(.isHeader)
                    if let selected {
                        let title = turnTitle(selected, numbers: turnNumbers)
                        SessionTurnJudgePanel(workspace: workspace, judgments: judgments, event: selected,
                                              title: title, open: open,
                                              turnPicker: AnyView(turnPicker(title, choices: choices, numbers: turnNumbers)),
                                              activityChart: AnyView(activityChart(groups, turn: SessionInsightTurn(selected))))
                            .id(SessionInsightTurn(selected))
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("No recorded turns", systemImage: "circle.dashed").foregroundStyle(.secondary)
                            activityChart(groups, turn: nil)
                        }
                    }
                }
            }
        }
        .padding(16)
        .sheet(item: $explaining) { request in
            SessionInsightChartExplanation(workspace: workspace, request: request) { activity in
                explaining = nil
                open(activity)
            }
        }
        .sheet(item: $inspecting) { metric in
            SessionInsightEvidenceSheet(metric: metric) { activity in
                inspecting = nil
                open(activity)
            }
        }
    }

    private func turnPicker(_ title: String, choices: [Activity], numbers: [String: Int]) -> some View {
        Menu {
            ForEach(choices) { event in
                Button(turnTitle(event, numbers: numbers)) { selectedEvent = event.id }
            }
        } label: {
            Text(title).font(.headline)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityHint("Choose a turn")
    }

    private func activityChart(_ groups: [Evidence: [Activity]], turn: SessionInsightTurn?) -> some View {
        let scope = showSessionActivity ? nil : turn
        let title = scope == nil ? "Session activity" : "Turn activity"
        let scoped = groups.mapValues { items in
            guard let scope else { return items }
            return items.filter { SessionInsightTurn($0) == scope }
        }
        let series = Evidence.allCases.map { category in
            let rows = scoped[category, default: []].map { item in
                SessionInsightStatistics.Row(activity: item, label: self.title(item, in: category))
            }
            return SessionInsightStatistics.Series(title: category.rawValue, tint: category.tint, evidence: rows)
        }
        let outcomes = SessionInsightCommandOutcomes(scoped[.commands, default: []])
        let commandFailures = outcomes.failures
        let failures = SessionInsightStatistics.Series(title: "Reported command failures", tint: .orange,
            evidence: commandFailures.map { item in
                let command = WorkflowOverviewLabel.commandLabel(item.command ?? item.title)
                let status = item.exitCode.map { "Exit \($0)" } ?? "Failed"
                return SessionInsightStatistics.Row(activity: item, label: "\(command) · \(status)")
            })
        let unmatched = Set(outcomes.unmatchedFailures.map(\.id))
        let followUp = SessionInsightStatistics.Series(title: "Failures without a matched retry", tint: .orange,
            evidence: failures.evidence?.filter { unmatched.contains($0.activity.id) })
        let retried = SessionInsightStatistics.Series(title: "Failures followed by a matched success", tint: .green,
            evidence: failures.evidence?.filter { !unmatched.contains($0.activity.id) })
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if turn != nil {
                    Picker("Activity scope", selection: $showSessionActivity) {
                        Text("Turn").tag(false)
                        Text("Session").tag(true)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                Button("Explain", systemImage: "sparkles") {
                    explaining = SessionChartExplanationRequest(title: title,
                        decision: "Does the activity show a risk worth checking? Focus on recorded outcomes and whether a follow-up is visible. Routine hook volume is not a risk signal.",
                        measurement: "Counts of recorded events. Skill reads are also counted as commands. The command outcome metrics split reported failures by whether an exact later success was recorded. Exit status alone does not identify task impact.",
                        series: series + [failures, followUp, retried])
                }
                .controlSize(.small)
                .disabled(series.allSatisfy { $0.count == 0 })
            }
            SessionInsightMetricBars(series: series) { inspecting = $0 }
            if !commandFailures.isEmpty {
                Button {
                    inspecting = failures
                } label: {
                    Label("\(commandFailures.count.formatted()) \(commandFailures.count == 1 ? "reported command failure" : "reported command failures")",
                          systemImage: "exclamationmark.circle")
                }
                .buttonStyle(.link)
                .foregroundStyle(.orange)
                .help("Open the exit outcomes in Workflow")
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.quaternary) }
    }

    private func turnTitle(_ event: Activity, numbers: [String: Int]) -> String {
        let turn = numbers[event.turn].map { "Turn \($0)" } ?? "Recorded turn"
        guard event.thread != session, let name = workspace.sessions[event.thread]?.title else { return turn }
        return "\(turn) · \(name)"
    }

    private func title(_ item: Activity, in category: Evidence) -> String? {
        switch category {
        case .commands: return item.command ?? item.title
        case .prompts, .results:
            if let detail = item.detail, !detail.isEmpty { return detail }
            return item.title
        case .skills where item.kind == "commandExecution" && !item.readSkillInstructions:
            return item.skillReadPaths?.first ?? item.title
        case .skills, .hooks: return nil
        case .changes, .artifacts: return item.detail ?? item.title
        }
    }
}

struct SessionInsightCommandOutcomes {
    private struct Command: Hashable {
        let thread: String
        let text: String
    }

    let failures: [Activity]
    let laterSuccesses: [Activity]
    let unmatchedFailures: [Activity]

    init(_ commands: [Activity]) {
        var failures: [Activity] = []
        var laterSuccesses: [Activity] = []
        var matched: Set<String> = []
        var pending: [Command: [Activity]] = [:]
        // Use the actual completion time of each failure before considering a subsequent invocation.
        let ordered = commands.sorted { ($0.timelineDate, $0.id) < ($1.timelineDate, $1.id) }
        for item in ordered {
            let command = item.command.flatMap { $0.isEmpty ? nil : Command(thread: item.thread, text: $0) }
            if item.exitCode.map({ $0 != 0 }) == true || item.result == "failed" || item.result == "errored" {
                failures.append(item)
                if let command, item.finished != nil, item.finishedWithTurn != true {
                    pending[command, default: []].append(item)
                }
            } else if let command, item.exitCode == 0, item.result == "completed", let start = item.started,
                      item.finished != nil, item.finishedWithTurn != true, let earlier = pending[command] {
                let confirmed = earlier.filter { $0.finished.map { $0 < start } == true }
                if !confirmed.isEmpty {
                    laterSuccesses.append(item)
                    matched.formUnion(confirmed.map(\.id))
                    pending[command] = earlier.filter { !matched.contains($0.id) }
                }
            }
        }
        self.failures = failures
        self.laterSuccesses = laterSuccesses
        unmatchedFailures = failures.filter { !matched.contains($0.id) }
    }
}

private struct SessionStopGlyph: View {
    private typealias Style = Theme.StopIndicator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isRunning: Bool

    var body: some View {
        ZStack {
            if isRunning {
                let ring = Circle().strokeBorder(Style.tint, lineWidth: Style.lineWidth)
                if reduceMotion {
                    ring.opacity(Style.staticOpacity)
                } else {
                    ring.phaseAnimator([true, false]) { content, bright in
                        content.opacity(bright ? 1 : Style.dimOpacity)
                    } animation: { _ in
                        .easeInOut(duration: Style.halfCycle)
                    }
                }
            }
            Image(systemName: "stop.fill").font(.system(size: Style.glyphSize, weight: .semibold))
        }
        .frame(width: Style.diameter, height: Style.diameter)
        .accessibilityHidden(true)
    }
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
