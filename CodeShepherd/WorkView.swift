import Carbon.HIToolbox
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class SessionViewState {
    @Observable final class Value<T> {
        var current: T
        init(_ current: T) { self.current = current }
    }

    private var values: [String: Any] = [:]

    func value<T>(_ key: String, initial: @autoclosure () -> T) -> Value<T> {
        if let saved = values[key] as? Value<T> { return saved }
        let saved = Value(initial())
        values[key] = saved
        return saved
    }

    func disclosure(_ key: String, initiallyExpanded: Bool = false, preferenceKey: String? = nil) -> Binding<Bool> {
        let state = value(key, initial: preferenceKey.flatMap { UserDefaults.standard.object(forKey: $0) as? Bool }
            ?? initiallyExpanded)
        return Binding(get: { state.current }, set: { expanded in
            state.current = expanded
            if let preferenceKey { UserDefaults.standard.set(expanded, forKey: preferenceKey) }
        })
    }
}

extension EnvironmentValues {
    @Entry var sessionViewState: SessionViewState? = nil
    @Entry var sessionViewScope = ""
}

@MainActor
@propertyWrapper
struct SessionRemembered<Value>: DynamicProperty {
    @Environment(\.sessionViewState) private var session
    @Environment(\.sessionViewScope) private var scope
    @State private var fallback: Value
    private let key: String

    init(wrappedValue: Value, _ key: String) {
        self.key = key
        _fallback = State(initialValue: wrappedValue)
    }

    var wrappedValue: Value {
        get {
            guard let session else { return fallback }
            return session.value(scope + "/" + key, initial: fallback).current
        }
        nonmutating set {
            if let session { session.value(scope + "/" + key, initial: fallback).current = newValue }
            else { fallback = newValue }
        }
    }

    var projectedValue: Binding<Value> { Binding(get: { wrappedValue }, set: { wrappedValue = $0 }) }
}

@MainActor
final class SessionScrollOffset {
    var point: CGPoint?
}

// Place this marker inside the scroll content so it binds to the nearest scroll view.
private struct SessionScrollMemory: NSViewRepresentable {
    let saved: SessionScrollOffset
    let restore: Bool

    func makeNSView(context: Context) -> Marker { Marker(saved: saved, restore: restore) }

    func updateNSView(_ view: Marker, context: Context) {
        view.connect()
    }

    final class Marker: NSView {
        private let saved: SessionScrollOffset
        private let restore: Bool
        private weak var clip: NSClipView?
        private var ready = false

        init(saved: SessionScrollOffset, restore: Bool) {
            self.saved = saved
            self.restore = restore
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            connect()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            connect()
        }

        func connect() {
            let scroll = enclosingScrollView
            let nextClip = window == nil ? nil : scroll?.contentView
            guard clip !== nextClip else { return }
            NotificationCenter.default.removeObserver(self)
            clip = nextClip
            ready = false
            guard let nextClip else { return }

            nextClip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(storeOffset),
                                                   name: NSView.boundsDidChangeNotification, object: nextClip)
            // Wait for AppKit to lay out the new document before replaying its offset.
            DispatchQueue.main.async { [weak self, weak scroll, weak nextClip] in
                guard let self, let nextClip, self.clip === nextClip,
                      let scroll, self.enclosingScrollView === scroll else { return }
                scroll.layoutSubtreeIfNeeded()
                if self.restore, let point = self.saved.point {
                    nextClip.scroll(to: point)
                    scroll.reflectScrolledClipView(nextClip)
                }
                self.ready = true
                self.storeOffset()
            }
        }

        @objc private func storeOffset() {
            if ready, let clip { saved.point = clip.bounds.origin }
        }
    }
}

private struct RememberSessionScroll: ViewModifier {
    @Environment(\.sessionViewState) private var session
    @Environment(\.sessionViewScope) private var scope
    let key: String
    let restore: Bool

    func body(content: Content) -> some View {
        content.background {
            if let session {
                SessionScrollMemory(saved: session.value(scope + "/scroll/" + key, initial: SessionScrollOffset()).current,
                                    restore: restore)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

extension View {
    func rememberSessionScroll(_ key: String, when restore: Bool = true) -> some View {
        modifier(RememberSessionScroll(key: key, restore: restore))
    }
}

extension FocusedValues {
    @Entry var openNewSession: (() -> Void)?
}

struct WorkView: View {
    @MainActor static var sessionRowTarget: (id: String, locate: (CGPoint) -> Void)?
    @MainActor static var sessionRowsTarget: ((String, CGPoint) -> Void)?
    @MainActor static var sessionIssueTarget: ((CGPoint) -> Void)?
    @MainActor static var sessionInsightTarget: (id: String, locate: (CGPoint) -> Void)?
    @MainActor static var openTabTarget: ((String, CGRect) -> Void)?
    @MainActor static var sessionTabTarget: ((Workspace.Pane, CGRect) -> Void)?
    @MainActor static var shellInspectorTarget: ((SessionShellCommand) -> Void)?
    @MainActor static var stopButtonTarget: ((Bool) -> Void)?

    private static let moduleSidebarWidth: CGFloat = 231
    private static let inspectorSplitPreferredWidth = WorkbenchSidebarLayout.inspectorPreferred * 2

    @ObservedObject var workspace: Workspace
    @Environment(\.openSettings) private var openSettings
    @State private var workflowLayouts = NSCache<NSString, WorkflowView.LayoutCache>()
    @State private var sessionInsightProjection = SessionInsightView.ProjectionCache()
    @State private var showingNewSession = false
    @State private var showingLaunchProfiles = false
    @State private var launchProfilesAfterPalette = false
    @State private var inspectedShells: [String: UUID] = [:]
    @State private var offscreenWorkflowCard: String?
    @State private var workflowCardToLocate: String?
    @State private var composerFocus: (thread: String, request: UUID)?
    @State private var workflowMessage: [String: UUID] = [:]
    @AppStorage(WorkflowView.orientationKey) private var workflowOrientation = WorkflowView.Orientation.vertical
    @State private var directory = FileManager.default.homeDirectoryForCurrentUser.path
    @State private var confirmStop = false
    @State private var showReviewSheet = false
    @State private var runTab: RunsView.Tab = .runs
    @State private var selectedRunRecord: UUID?
    @State private var selectedEval: UUID?
    @State private var evaluationSection: RunsView.EvaluationSection = .checks
    @State private var sessionTraces: SessionTraces?
    @State private var eventExplanation: WorkflowEventExplanation?
    @State private var evidenceThreads: Set<String>?

    private struct SessionTraces: Identifiable {
        let id: String
        let records: [TelemetryRecord]
    }
    @State private var insightSection: InsightSection = .overview
    @State private var insightPeriod: InsightPeriod = .week
    @State private var insightProject: String?
    @StateObject private var sessionJudgments = SessionTurnJudgments()

    enum Module: String, CaseIterable {
        case sessions = "Sessions", projects = "Projects", insights = "Insights", finops = "FinOps", security = "Security"
        case evaluation = "Evaluation", multiAgent = "Multi-Agent"

        var destination: Workspace.Page {
            switch self {
            case .sessions: .work
            case .projects: .projects
            case .insights: .insights
            case .finops: .finops
            case .security: .security
            case .evaluation: .evals
            case .multiAgent: .runs
            }
        }

        var icon: String {
            switch self {
            case .sessions: "chart.bar.xaxis"
            case .projects: "folder"
            case .insights: "chart.line.uptrend.xyaxis"
            case .finops: "chart.pie"
            case .security: "shield"
            case .evaluation: "checkmark.seal"
            case .multiAgent: "point.3.connected.trianglepath.dotted"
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
            AnyView(sidebar)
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
        .contentShape(Rectangle())
        .overlay {
            // Receive files ahead of TextEditor's path-only insertion without intercepting clicks.
            Color.clear.contentShape(Rectangle())
                .onDrop(of: [.fileURL], delegate: SessionFileDrop(workspace: workspace))
                .allowsHitTesting(false)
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
        .background {
            SessionSwitchKeys(workspace: workspace)
        }
        .focusedSceneValue(\.openNewSession, canOpenNewSession ? openNewSession : nil)
        .sheet(isPresented: $showingNewSession) {
            AnyView(NewSessionSheet(workspace: workspace, directory: $directory))
        }
        .sheet(isPresented: $showingLaunchProfiles) {
            AnyView(ConfigurationSheet(title: "Launch Profiles") {
                AgentLaunchProfilesView(operations: workspace.operations, workspace: workspace)
            })
        }
        .onChange(of: inspectorSelection) { _, selection in
            if !selection.isEmpty, let thread = workspace.selectedSession {
                inspectedShells.removeValue(forKey: thread)
            }
        }
        .sheet(isPresented: $showReviewSheet) { AnyView(reviewSheet) }
        .sheet(item: $sessionTraces) { traces in
            AnyView(VStack(alignment: .leading, spacing: 12) {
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
            }.padding(16).frame(width: 510, height: 380))
        }
        .sheet(isPresented: Binding(get: { evidenceThreads != nil }, set: { if !$0 { evidenceThreads = nil } })) {
            AnyView(SourceEvidenceView(operations: workspace.operations, workspace: workspace,
                                       sessionThreads: evidenceThreads, library: EvidenceLibrary()))
        }
        .sheet(isPresented: $workspace.showingCommandPalette, onDismiss: {
            guard launchProfilesAfterPalette else { return }
            launchProfilesAfterPalette = false
            showingLaunchProfiles = true
        }) {
            AnyView(CommandPalette(workspace: workspace, openLaunchProfiles: { launchProfilesAfterPalette = true }))
        }
        .sheet(item: $eventExplanation) { request in
            AnyView(WorkflowEventExplanationSheet(workspace: workspace, request: request) { selection in
                eventExplanation = nil
                switch selection {
                case .activity(let id):
                    if let activity = workspace.workflowActivity(id) { workspace.revealWorkflowActivity(activity) }
                case .request(let id):
                    if let request = workspace.requests[id] { workspace.revealWorkflowRequest(request) }
                }
            })
        }
        .confirmationDialog("Stop this turn?", isPresented: $confirmStop) {
            if let id = workspace.selectedSession {
                Button("Stop turn", role: .destructive) { Task { await workspace.stop(id) } }
            }
        }
        .errorAlert("CodeShepherd", error: $workspace.error) { !showingNewSession }
        .disclosureGroupStyle(Theme.disclosureGroup)
    }

    private var secondaryPage: AnyView {
        switch workspace.page {
        case .projects: AnyView(ProjectsView(workspace: workspace))
        case .insights:
            AnyView(InsightsView(workspace: workspace, telemetry: workspace.telemetry,
                                 section: $insightSection, period: $insightPeriod, project: $insightProject))
        case .runs, .approvals, .topology, .workflows: AnyView(multiAgent)
        case .evals:
            AnyView(RunsView(operations: workspace.operations, workspace: workspace,
                             tab: .constant(.evals), selected: $selectedEval,
                             evaluationSection: $evaluationSection,
                             evaluationOnly: true, navigate: openRunOrEval))
        case .finops: AnyView(finops)
        case .security: AnyView(security)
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
                VStack(alignment: .leading, spacing: Theme.Sidebar.rowSpacing) {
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
                                showArrow: true) {
                            if request.questions.isEmpty { workspace.select(request) }
                            else { workspace.selectWorkflowRequest(request) }
                        }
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
                    sideRow("Settings", icon: "gearshape", selected: false) { openSettings() }
                    if workspace.page == .work || workspace.page == .evals || Module.multiAgent.contains(workspace.page) {
                        Divider().padding(.vertical, Theme.Insight.sectionSpacing)
                        if workspace.page == .work {
                            sessionList
                        } else if workspace.page == .evals {
                            evaluationSidebar
                        } else {
                            multiAgentSidebar
                        }
                    }
                }
                .padding(.horizontal, Theme.Sidebar.inset)
            }
        }
        .frame(width: Self.moduleSidebarWidth)
        .background(Theme.Sidebar.background)
    }

    private var evaluationSidebar: some View {
        ForEach(RunsView.EvaluationSection.allCases) { section in
            sideRow(section.rawValue, icon: section.icon, selected: evaluationSection == section) {
                evaluationSection = section
            }
            .accessibilityAddTraits(evaluationSection == section ? .isSelected : [])
        }
    }

    private var multiAgentSidebar: some View {
        let sections: [(page: Workspace.Page, icon: String)] = [
            (.workflows, "point.topleft.down.to.point.bottomright.curvepath"),
            (.topology, "point.3.connected.trianglepath.dotted"),
            (.approvals, "checkmark.shield")
        ]
        return Group {
            Text("Runs")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, Theme.Inspector.rowPadding)
            ForEach([RunsView.Tab.schedules, .runs]) { section in
                let selected = workspace.page == .runs && runTab == section
                sideRow(section.rawValue, icon: section.icon, selected: selected) {
                    if runTab != section {
                        selectedRunRecord = nil
                        runTab = section
                    }
                    if workspace.page != .runs { workspace.page = .runs }
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            ForEach(sections, id: \.page) { section in
                let selected = workspace.page == section.page
                sideRow(section.page.rawValue, icon: section.icon, selected: selected) {
                    if !selected { workspace.page = section.page }
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private var canOpenNewSession: Bool {
        !workspace.startingSession && !showingNewSession
    }

    private func openNewSession() {
        guard canOpenNewSession else { return }
        if let selected = workspace.selected, !selected.cwd.isEmpty { directory = selected.cwd }
        showingNewSession = true
    }

    // Manual closure is independent of the runtime and never changes row ordering.
    static func sidebarStatus(_ status: String, closed: Bool) -> String {
        guard closed else { return status == "Closed" ? "Shut down" : status }
        switch status {
        case "Idle", "Completed", "History", "Closed": return "Closed"
        default: return status + " · Closed"
        }
    }

    private var sessionList: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                TextField("Find sessions", text: $workspace.query).textFieldStyle(.roundedBorder)
                Button("New Session", systemImage: "plus", action: openNewSession)
                    .labelStyle(.iconOnly).help("New Session (⌘N)").sessionControlHover().disabled(!canOpenNewSession)
            }
            LazyVStack(alignment: .leading, spacing: 3) {
                ForEach(workspace.workbenchTasks, id: \.session.id) { task in
                    let measuresRow = Self.sessionRowTarget?.id == task.session.id || Self.sessionRowsTarget != nil
                    let favorite = workspace.favoriteSessions.contains(task.session.id)
                    let closed = workspace.closedSessions.contains(task.session.id)
                    let status = Self.sidebarStatus(task.status, closed: closed)
                    let live = task.status == "Running" || task.session.isIdleClaudeTerminal
                    sideRow(task.session.title, detail: task.session.platform == .claudeCode ? "Claude Code · " + status : status,
                            summary: task.turn.flatMap(workspace.taskProgress),
                            icon: task.status == "Failed" ? "exclamationmark.circle" :
                                live ? "circle.fill" : closed ? "checkmark.circle" : "text.alignleft",
                            selected: workspace.selectedSession == task.session.id,
                            attention: task.status == "Needs you" || task.status == "Failed",
                            active: live, unread: workspace.unreadSessions.contains(task.session.id),
                            evaluationSession: task.session.id,
                            sessionActivity: { workspace.sessionLastActivity(task.session.id) },
                            removeFavorite: favorite ? {
                                Task { await workspace.setSessionFavorite(false, for: task.session.id) }
                            } : nil) {
                        let failedTurn = task.status == "Failed" ? task.turn : nil
                        Task { await workspace.selectTask(task.session.id, failedTurn: failedTurn) }
                    }
                    .contextMenu {
                        Button(favorite ? "Remove from Favorites" : "Add to Favorites",
                               systemImage: favorite ? "star.slash" : "star") {
                            Task { await workspace.setSessionFavorite(!favorite, for: task.session.id) }
                        }
                        Button(closed ? "Reopen Session" : "Mark as Closed",
                               systemImage: closed ? "arrow.uturn.backward.circle" : "checkmark.circle") {
                            Task { await workspace.setSessionClosed(!closed, for: task.session.id) }
                        }
                    }
                    .onGeometryChange(for: CGRect.self) { proxy in
                        measuresRow ? proxy.frame(in: .global) : .zero
                    } action: { frame in
                        guard !frame.isEmpty else { return }
                        let point = CGPoint(x: frame.midX, y: frame.midY)
                        if Self.sessionRowTarget?.id == task.session.id { Self.sessionRowTarget?.locate(point) }
                        Self.sessionRowsTarget?(task.session.id, point)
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
            if workspace.page != .runs && workspace.page != .approvals {
                Text(workspace.page.rawValue)
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.Subtab.horizontalInset)
                    .padding(.vertical, Theme.Insight.rowSpacing)
                Divider()
            }
            if workspace.page == .runs {
                RunsView(operations: workspace.operations, workspace: workspace,
                         tab: $runTab, selected: $selectedRunRecord,
                         evaluationSection: $evaluationSection, navigate: openRunOrEval)
            } else if workspace.page == .topology {
                AgentTopologyView(workspace: workspace)
            } else if workspace.page == .workflows {
                WorkflowOperationsView(operations: workspace.operations, focusedExecution: workspace.workflowFocus,
                    openSchedule: { id in openRunOrEval(.schedules, id) }) { id in openRunOrEval(.runs, id) }
            } else {
                ApprovalsView(workspace: workspace, operations: workspace.operations)
            }
        }
    }

    private func openRunOrEval(_ target: RunsView.Tab, _ id: UUID) {
        if target == .evals {
            evaluationSection = .checks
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
                         notice: Int = 0, unread: Bool = false, evaluationSession: String? = nil,
                         sessionActivity: (() -> Date?)? = nil,
                         removeFavorite: (() -> Void)? = nil,
                         action: @escaping () -> Void) -> some View {
        let spacing = Theme.Sidebar.labelSpacing
        let horizontalInset = Theme.Sidebar.rowInset
        let unreadSize: CGFloat = 7
        let favoriteHitPadding: CGFloat = 5
        let leading = evaluationSession.map { session in
            AnyView(SessionEvaluationRowIcons(
                session: session, status: workspace.sessionEvaluation.sidebarStatus,
                sessionIcon: SidebarRowIcon(icon: icon, attention: attention, active: active)))
        }
        return SidebarRow(icon: icon, selected: selected, attention: attention, active: active,
                          multiline: detail != nil, sessionSelection: sessionActivity != nil,
                          leading: leading, action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.Sidebar.titleFont(selected: selected)).lineLimit(1)
                if let detail {
                    HStack(spacing: 4) {
                        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if let sessionActivity {
                            Spacer(minLength: 0)
                            SessionActivityAge(date: sessionActivity).font(.caption2)
                        }
                    }
                }
                if let summary { Text(summary).font(.caption2).foregroundStyle(.secondary).lineLimit(1).help(summary) }
            }
            Spacer(minLength: 0)
            if removeFavorite != nil {
                Image(systemName: "star.fill")
                    .font(.caption2)
                    .hidden()
                    .accessibilityHidden(true)
            }
            if unread {
                Image(systemName: "circle.fill")
                    .font(.system(size: unreadSize))
                    .foregroundStyle(Color(nsColor: .systemBlue))
                    .frame(width: unreadSize)
                    .accessibilityLabel("Unread")
                    .help("Unread")
            }
            if notice > 0 {
                Text(notice, format: .number)
                    .font(.caption.monospacedDigit().bold())
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Color.orange.opacity(0.17), in: RoundedRectangle(cornerRadius: 4))
                    .accessibilityLabel("\(notice) rule alerts")
            }
            if showArrow { Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary) }
        }
        .accessibilityAddTraits(selected && sessionActivity != nil ? .isSelected : [])
        .help(title)
        .overlay(alignment: .trailing) {
            if let removeFavorite {
                Button(action: removeFavorite) {
                    Image(systemName: "star.fill")
                        .font(.caption2)
                        .foregroundStyle(Color.yellow)
                        .padding(favoriteHitPadding)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .sessionControlHover()
                .accessibilityLabel("Remove \(title) from Favorites")
                .help("Remove from Favorites")
                .padding(.trailing, horizontalInset - favoriteHitPadding + (unread ? spacing + unreadSize : 0))
            }
        }
    }

    private var work: AnyView {
        AnyView(WorkbenchStatusLayout(fillsWorkflow: workspace.pane == .workflow && workspace.selectedSession != nil) {
            VStack(spacing: 0) {
                if !workspace.openSessionIDs.isEmpty {
                    OpenSessionStrip(workspace: workspace)
                }
                if !workspace.connected || workspace.openSessionIDs.isEmpty {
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
                }
            }
            AnyView(sessionDetail)
        })
    }

    @ViewBuilder
    private var sessionDetail: some View {
        if let session = workspace.selected {
            let shell = inspectedShells[session.id].flatMap { id in
                inspectorSelection.isEmpty ? workspace.chatShellCommands[session.id]?.first { $0.id == id } : nil
            }
            let showsInspector = workspace.pane == .workflow && (shell != nil || !inspectorSelection.isEmpty)
            let cardID = shell?.id.uuidString ?? workspace.selectedActivity ?? workspace.selectedRequest
            let locateCard: (() -> Void)? = cardID.flatMap { id in
                offscreenWorkflowCard == id ? { workflowCardToLocate = id } : nil
            }
            let detailLayout = showsInspector ? AnyLayout(WorkbenchSidebarLayout(
                sidebar: .inspector,
                minimumFillPaneWidth: WorkbenchSidebarLayout.inspectorPreferred))
                : AnyLayout(HStackLayout(spacing: 0))
            detailLayout {
                WorkbenchSessionLayout(fillsWorkflow: workspace.pane == .workflow) {
                    header(session)
                    tabs(session)
                    Divider()
                    sessionPane(session, shell: shell)
                        .id(workspace.pane == .workflow ? nil : session.id)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                if showsInspector {
                    Divider()
                    Group {
                        if let shell {
                            WorkflowShellInspector(command: shell, locateCard: locateCard) {
                                inspectedShells.removeValue(forKey: session.id)
                            }
                        } else {
                            InspectorView(workspace: workspace, close: workspace.clearInspectorSelection,
                                          explain: explainEvent, locateCard: locateCard)
                        }
                    }
                    .frame(minWidth: WorkbenchSidebarLayout.inspectorMinimum,
                           idealWidth: WorkbenchSidebarLayout.inspectorPreferred,
                           maxWidth: WorkbenchSidebarLayout.inspectorPreferred)
                    .id(session.id)
                }
            }
            .onPreferenceChange(WorkflowView.OffscreenCard.self) { offscreenWorkflowCard = $0 }
            .environment(\.sessionViewState, workspace.sessionViewState(for: session.id))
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

    private func sessionPane(_ session: Session, shell: SessionShellCommand?) -> AnyView {
        switch workspace.pane {
        case .workflow:
            AnyView(WorkflowView(workspace: workspace, deliveryHistory: workspace.sessionEvaluation.deliveryHistory,
                                 root: session.id, layoutCache: workflowLayout(for: session.id),
                                 composer: composer(for: session), inspectedShellID: shell?.id, openShell: { command in
                if shell?.id == command.id {
                    inspectedShells.removeValue(forKey: session.id)
                    return
                }
                workspace.clearInspectorSelection()
                inspectedShells[session.id] = command.id
            }, explain: explainEvent, cardToLocate: $workflowCardToLocate, submittedMessage: workflowMessage[session.id]))
        case .changes: AnyView(changes(session.id))
        case .review: AnyView(review(session.id))
        case .insight:
            AnyView(SessionInsightView(workspace: workspace, judgments: sessionJudgments, session: session.id,
                                       cache: sessionInsightProjection) { item in
                workspace.closeWorkflowTurn()
                workspace.revealWorkflowActivity(item)
            }.id(session.id))
        case .evaluation:
            AnyView(SessionEvaluationView(coordinator: workspace.sessionEvaluation, workspace: workspace, session: session.id)
                .id(session.id))
        }
    }

    private func workflowLayout(for session: String) -> WorkflowView.LayoutCache {
        let key = session as NSString
        if let existing = workflowLayouts.object(forKey: key) { return existing }
        let layout = WorkflowView.LayoutCache()
        workflowLayouts.setObject(layout, forKey: key)
        return layout
    }

    private func header(_ session: Session) -> some View {
        let status = workspace.workbenchStatus(session)
        let count = SessionTokenUsage(workspace.usage[session.id]).total
        let tint: Color = status == "Running" || session.isIdleClaudeTerminal ? .green
            : status == "Needs you" || status.hasPrefix("Awaiting") ? .orange : .gray
        let badge = StatusBadge(title: status, tint: tint)
        return HStack(spacing: 16) {
            SessionMetadataLayout {
                badge
                sessionMetadata(session, count: count)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                if workspace.sessionIssue(for: session.id) != nil {
                    Button("Session error", systemImage: "exclamationmark.triangle.fill") {
                        workspace.revealSessionIssue(session.id)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(SessionActionStyle())
                    .foregroundStyle(.orange)
                    .help("Show session error")
                    .sessionActionSurface()
                    .background {
                        if Self.sessionIssueTarget != nil {
                            GeometryReader { proxy in
                                let frame = proxy.frame(in: .global)
                                Color.clear.onAppear { Self.sessionIssueTarget?(CGPoint(x: frame.midX, y: frame.midY)) }
                            }.allowsHitTesting(false)
                        }
                    }
                }
                sessionActions(session,
                               isRunning: status == "Running" && workspace.runtimeConnected(for: session.id))
            }
        }
        .padding(16)
    }

    private func sessionMetadata(_ session: Session, count: UInt64?) -> some View {
        HStack(spacing: 8) {
            Text(session.platform.title)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("Platform: \(session.platform.title)")
            Text("·").accessibilityHidden(true)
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

    private func sessionActions(_ session: Session, isRunning: Bool) -> some View {
        HStack(spacing: 8) {
            if session.parent == nil {
                SessionAutomationControl(coordinator: workspace.sessionEvaluation, workspace: workspace,
                    session: session.id, openSettings: {
                        workspace.settingsSection = .evaluationProfiles
                        openSettings()
                    })
                    .id(session.id)
            }
            runtimeActions(session, isRunning: isRunning)
        }
        .fixedSize()
        .padding(.top, 2)
    }

    private func runtimeActions(_ session: Session, isRunning: Bool) -> some View {
        HStack(spacing: 8) {
            if workspace.liveTurns[session.id] != nil {
                if workspace.supports(.steer, for: session.id) {
                    Button("Steer", systemImage: "slider.horizontal.3") {
                        workspace.pane = .workflow
                        composerFocus = (session.id, UUID())
                    }
                        .buttonStyle(SessionActionStyle())
                        .sessionActionSurface()
                        .background { AutomationProbe(key: "steer") }
                }
                Button { confirmStop = true } label: {
                    Label {
                        Text("Stop")
                    } icon: {
                        SessionStopGlyph(isRunning: isRunning)
                    }
                }
                    .accessibilityValue(isRunning ? Text("Session running") : Text(""))
                    .buttonStyle(SessionActionStyle())
                    .sessionActionSurface()
                    .background { AutomationProbe(key: "stop") }
                    .background {
                        if Self.stopButtonTarget != nil {
                            Color.clear.onChange(of: isRunning, initial: true) {
                                Self.stopButtonTarget?(isRunning)
                            }.allowsHitTesting(false)
                        }
                    }
            } else {
                if workspace.supports(.fork, for: session.id) {
                    Button("Fork", systemImage: "arrow.branch") { Task { await workspace.fork(session.id) } }
                        .buttonStyle(SessionActionStyle())
                        .sessionActionSurface()
                        .background { AutomationProbe(key: "fork") }
                }
            }
        }
        .disabled(!workspace.sessionControlsAvailable(for: session.id))
    }

    private func explainEvent(_ selection: Workspace.WorkflowSelection) {
        eventExplanation = WorkflowEventExplanation(workspace: workspace, selection: selection)
    }

    private func composer(for session: Session) -> SessionChatComposer {
        let thread = session.id
        let draft = SessionChatDraft.saved(in: workspace, thread: thread)
        let action = workspace.sessionChatAction(for: thread)
        func submit(_ action: Workspace.SessionChatAction) {
            guard draft.canSubmit else { return }
            draft.isSending = true
            let input = draft.text
            let commands = draft.slashSelections
            let screenshots = draft.droppedScreenshots
            draft.edit("")
            let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            let pending = workflowOrientation == .vertical && !text.isEmpty && !input.hasPrefix("!")
                ? workspace.beginWorkflowMessage(text, thread: thread) : nil
            if let pending { workflowMessage[thread] = pending }
            Task {
                defer { draft.isSending = false }
                do {
                    let submission = try await TemporaryScreenshot.submission(input, copies: screenshots)
                    try await workspace.sendSessionChat(submission, thread: thread, action: action,
                                                        slashSelections: commands, workflowMessage: pending)
                } catch {
                    if let pending {
                        workspace.clearWorkflowMessage(pending, thread: thread)
                        if workflowMessage[thread] == pending { workflowMessage[thread] = nil }
                    }
                    if draft.text.isEmpty && !input.isEmpty {
                        draft.edit(input)
                        draft.slashSelections = commands
                        draft.droppedScreenshots = screenshots
                    }
                    draft.error = error.localizedDescription
                }
            }
        }
        let sendNow: (() -> Void)? = if action == .queue {
            { submit(.sendNow(workspace.liveTurns[thread])) }
        } else { nil }
        let hasQueuedMessages = workspace.claudeMessageQueues[thread]?.isEmpty == false
        return SessionChatComposer(action: action, draft: draft,
                                   shellDirectory: session.cwd,
                                   slashContext: workspace.supports(.slashCompletion, for: thread)
                                       ? .init(workspace: workspace, cwd: session.cwd) : nil,
                                   focusRequest: composerFocus?.thread == thread ? composerFocus?.request : nil,
                                   sendNow: sendNow, hasQueuedMessages: hasQueuedMessages, shortcutSession: thread,
                                   messageHistory: { workspace.sentMessageHistory(in: thread) }) {
            submit(action)
        }
    }

    private func tabs(_ session: Session) -> some View {
        let count = workspace.changeCount(for: session.id)
        return HStack(spacing: Theme.Subtab.spacing) {
            ForEach(Workspace.Pane.allCases.filter { workspace.supports(.review, for: session.id) || $0 != .review }, id: \.self) { pane in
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
            SessionActivityAge { workspace.sessionLastActivity(session.id) }
                .font(.caption)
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
        .padding(.horizontal, Theme.Subtab.horizontalInset)
    }

    @ViewBuilder
    static func sessionInsightProbe(_ id: String) -> some View {
        if let target = sessionInsightTarget, target.id == id {
            Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                if !frame.isEmpty { target.locate(CGPoint(x: frame.midX, y: frame.midY)) }
            }
            .allowsHitTesting(false)
        }
    }

    private func changes(_ id: String) -> some View {
        let changes = workspace.sessionChanges(for: id)
        let state = workspace.sessionViewState(for: id)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if changes.hasUnknownFiles {
                    Label("Some changes are only available in turn history", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                } else if changes.files.isEmpty {
                    ContentUnavailableView(changes.history.isEmpty ? "No changes reported" : "No remaining changes",
                                           systemImage: "doc.badge.ellipsis")
                        .frame(maxWidth: .infinity)
                }
                ForEach(changes.files) { file in
                    DisclosureGroup(isExpanded: state.disclosure("net/" + file.path, initiallyExpanded: changes.files.count == 1)) {
                        if file.incomplete {
                            Label("Incomplete diff · See turn history", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.secondary)
                        } else if !file.diff.isEmpty {
                            patchText(file.diff)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "doc")
                            Text(file.originalPath == file.path ? file.path : file.originalPath + " → " + file.path)
                                .font(.headline).textSelection(.enabled)
                            if let kind = file.kind { Text(kind).foregroundStyle(.secondary) }
                            Spacer()
                            if file.incomplete {
                                Text("Incomplete").foregroundStyle(.secondary)
                            } else {
                                Text("+\(file.additions)").foregroundStyle(.green)
                                Text("−\(file.deletions)").foregroundStyle(.red)
                            }
                        }.monospacedDigit()
                    }
                }
                if !changes.history.isEmpty {
                    Divider()
                    DisclosureGroup("Turn history", isExpanded: state.disclosure("changes/history")) {
                        ForEach(Array(changes.history.enumerated()), id: \.offset) { _, report in
                            DisclosureGroup("Turn " + report.turn, isExpanded: state.disclosure("history/" + report.turn)) {
                                ForEach(Array(report.changes.enumerated()), id: \.offset) { _, change in
                                    Text(change.string("path") ?? "File").textSelection(.enabled)
                                    code(change.string("diff") ?? change.string("evaluationDiff") ?? "Diff unavailable")
                                }
                                if let diff = report.combined, !diff.isEmpty {
                                    DisclosureGroup("Combined diff", isExpanded: state.disclosure("combined-diff/" + report.turn)) {
                                        code(diff)
                                    }
                                }
                            }
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
            .rememberSessionScroll("changes")
        }
    }

    private func patchText(_ diff: String) -> some View {
        var text = AttributedString()
        for line in diff.split(separator: "\n") {
            var row = AttributedString(String(line) + "\n")
            row.foregroundColor = line.first == "+" ? Color.green : line.first == "-" ? Color.red : Color.secondary
            text += row
        }
        return ScrollView(.horizontal) {
            Text(text).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                .fixedSize().padding(12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
    }

    private func review(_ id: String) -> some View {
        let runs = workspace.reviews(for: id)
        let pending = workspace.startingReviews.contains(id)
        let running = pending || runs.first?.state == .running
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Review").font(.title2.bold())
                    Spacer()
                    Button("Start review", systemImage: "checkmark.message") { showReviewSheet = true }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(!workspace.connected || running)
                }
                if running {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Review in progress").font(.headline)
                    }
                } else if let latest = runs.first {
                    reviewHeading(latest)
                    reviewResult(latest)
                } else {
                    ContentUnavailableView("Review not started", systemImage: "checkmark.message",
                        description: workspace.connected ? nil : Text("Connect to Codex to start a review."))
                        .frame(maxWidth: .infinity).padding(.top, 32)
                }
                let previous = runs.dropFirst(pending && runs.first?.state != .running ? 0 : 1)
                if !previous.isEmpty {
                    Divider()
                    Text("Previous reviews").font(.headline)
                    ForEach(previous) { run in
                        if run.findings.isEmpty && run.summary == nil {
                            reviewHeading(run)
                        } else {
                            DisclosureGroup(isExpanded: workspace.sessionViewState(for: id).disclosure("review/run/" + run.id)) {
                                reviewResult(run)
                            } label: {
                                reviewHeading(run)
                            }
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
            .rememberSessionScroll("review")
        }
    }

    private func reviewHeading(_ run: SessionReview) -> some View {
        HStack {
            Label(run.state.rawValue, systemImage: run.state == .clean ? "checkmark.circle" : "checkmark.message")
                .font(.headline)
            if run.date != .distantPast {
                Text(run.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
            }
        }
    }

    private func reviewResult(_ run: SessionReview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let summary = run.summary {
                Text(summary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            ForEach(Array(run.findings.enumerated()), id: \.offset) { _, finding in
                VStack(alignment: .leading, spacing: 8) {
                    Text(finding.title).font(.headline)
                    if let location = finding.location {
                        Label(location, systemImage: "doc").font(.callout.monospaced()).foregroundStyle(.secondary)
                    }
                    if !finding.detail.isEmpty { Text(finding.detail).lineSpacing(3) }
                }
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private var reviewSheet: some View {
        let session = workspace.selectedSession
        let state = workspace.sessionViewState(for: session ?? "")
        @Bindable var reviewTarget = state.value("review/target", initial: "Working tree")
        @Bindable var reviewReference = state.value("review/reference", initial: "")
        return VStack(alignment: .leading, spacing: 15) {
            Text("Start review").font(.title2.bold())
            Picker("Review", selection: $reviewTarget.current) {
                ForEach(["Working tree", "Base branch", "Commit"], id: \.self) { Text($0) }
            }
            if reviewTarget.current != "Working tree" {
                TextField(reviewTarget.current == "Base branch" ? "Branch name" : "Commit SHA", text: $reviewReference.current)
                    .textFieldStyle(.roundedBorder)
            }
            HStack {
                Spacer()
                Button("Cancel") { showReviewSheet = false }.keyboardShortcut(.cancelAction)
                Button("Start review") {
                    let value = reviewReference.current.trimmingCharacters(in: .whitespacesAndNewlines)
                    let target: JSONObject = reviewTarget.current == "Working tree" ? ["type": "uncommittedChanges"]
                        : reviewTarget.current == "Base branch" ? ["type": "baseBranch", "branch": value]
                        : ["type": "commit", "sha": value]
                    if let session { Task { await workspace.review(session, target: target) } }
                    showReviewSheet = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(reviewTarget.current != "Working tree" &&
                          reviewReference.current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(23).frame(width: 390)
    }

}

private struct SavedProjectFolders: DynamicProperty {
    @AppStorage("projects.saved-folders") private var data = Data()

    var paths: [String] {
        get { (try? JSONDecoder().decode([String].self, from: data)) ?? [] }
        nonmutating set {
            if let encoded = try? JSONEncoder().encode(newValue) { data = encoded }
        }
    }

    static func name(for path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }
}

private struct ProjectsView: View {
    private typealias Style = Theme.Projects
    @ObservedObject var workspace: Workspace
    @Environment(\.appearsActive) private var appearsActive
    private var projects = SavedProjectFolders()
    @State private var choosingFolder = false

    init(workspace: Workspace) {
        self.workspace = workspace
    }

    var body: some View {
        let paths = projects.paths
        VStack(alignment: .leading, spacing: Style.sectionSpacing) {
            HStack {
                Text("Projects").font(.largeTitle.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    choosingFolder = true
                } label: {
                    Label("Add Folder", systemImage: "plus")
                        .foregroundStyle(appearsActive ? Color.white : Color.primary)
                }
                .buttonStyle(.borderedProminent)
            }
            if paths.isEmpty {
                ContentUnavailableView("No saved projects", systemImage: "folder")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let summaries = workspace.projectActivity(for: Set(paths))
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Style.cardMinimumWidth),
                                                 spacing: Style.cardSpacing)], spacing: Style.cardSpacing) {
                        ForEach(paths, id: \.self) { path in
                            projectCard(path, summary: summaries[path, default: .init()])
                        }
                    }
                }
            }
        }
        .padding(Style.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let folder) = result {
                let path = folder.standardizedFileURL.path
                let saved = projects.paths
                if !saved.contains(path) { projects.paths = saved + [path] }
            }
        }
    }

    private func projectCard(_ path: String, summary: Workspace.ProjectActivity) -> some View {
        let name = SavedProjectFolders.name(for: path)
        return VStack(alignment: .leading, spacing: Style.cardSpacing) {
            HStack {
                Image(systemName: "folder")
                    .foregroundStyle(.teal)
                    .frame(width: Style.iconSize, height: Style.iconSize)
                    .background(.teal.opacity(0.12), in: RoundedRectangle(cornerRadius: Style.iconRadius))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Style.labelSpacing) {
                    Text(verbatim: name).font(.title3.weight(.semibold)).lineLimit(1)
                    Text(verbatim: (path as NSString).abbreviatingWithTildeInPath)
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .help(path)
                }
                Spacer(minLength: 0)
                projectActions(path: path, name: name)
            }
            if summary.needsYou > 0 || summary.running > 0 {
                HStack {
                    if summary.needsYou > 0 { projectBadge(Text("\(summary.needsYou) Needs you"), color: .orange) }
                    if summary.running > 0 { projectBadge(Text("\(summary.running) Running"), color: .green) }
                }
            }
            Spacer(minLength: 0)
            Divider()
            Group {
                if let latest = summary.latest {
                    VStack(alignment: .leading, spacing: Style.labelSpacing) {
                        Text("Latest session").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        HStack {
                            Text(verbatim: latest.title).lineLimit(1).help(latest.title)
                            Spacer(minLength: 0)
                            if let date = latest.updated {
                                TimelineView(.periodic(from: .now, by: 60)) { context in
                                    Text(context.date, format: Date.AnchoredRelativeFormatStyle(
                                        anchor: date, presentation: .named, unitsStyle: .abbreviated))
                                }
                                .font(.caption).foregroundStyle(.secondary).fixedSize()
                            }
                        }
                    }
                } else {
                    Text("No sessions yet").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: Style.footerHeight, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, minHeight: Style.cardMinimumHeight, alignment: .leading)
        .padding(Style.cardInset)
        .background(Theme.accent.opacity(0.075), in: RoundedRectangle(cornerRadius: Style.cardRadius))
        .overlay {
            RoundedRectangle(cornerRadius: Style.cardRadius)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.55))
                .allowsHitTesting(false)
        }
    }

    private func projectBadge(_ label: Text, color: Color) -> some View {
        label.font(.caption.weight(.semibold))
            .padding(.horizontal, Style.badgeInset).padding(.vertical, Style.labelSpacing)
            .background(color.opacity(0.16), in: Capsule())
    }

    private func projectActions(path: String, name: String) -> some View {
        Menu {
            Button("Show in Finder", systemImage: "finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            }
            Button(role: .destructive) {
                projects.paths = projects.paths.filter { $0 != path }
            } label: {
                Label("Remove from Projects", systemImage: "minus.circle")
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Actions for \(name)")
    }
}

struct NewSessionSheet: View {
    @ObservedObject var workspace: Workspace
    @Binding var directory: String
    private var projects = SavedProjectFolders()
    private let claudeGatewaysOverride: [ClaudeRuntime]?

    init(workspace: Workspace, directory: Binding<String>, claudeGatewaysOverride: [ClaudeRuntime]? = nil) {
        self.workspace = workspace
        _directory = directory
        self.claudeGatewaysOverride = claudeGatewaysOverride
    }

    var body: some View {
        NewSessionForm(workspace: workspace, directory: $directory, folder: directory,
                       savedProjects: projects.paths, claudeGatewaysOverride: claudeGatewaysOverride, status: .init(
            starting: workspace.startingSession, skillCatalogRevision: workspace.codexSkillCatalogRevision,
            claudeConnectionRevision: workspace.claudeConnectionRevision,
            claudeSubscriptionEnabled: workspace.claudeSubscriptionEnabled
        )).equatable()
            .errorAlert("CodeShepherd", error: $workspace.error)
    }
}

@MainActor
private final class NewSessionSelection: ObservableObject {
    @Published var value = SessionLaunchOptions()
}

private struct NewSessionForm: View, Equatable {
    struct Status: Equatable {
        let starting: Bool
        let skillCatalogRevision: UUID
        let claudeConnectionRevision: UUID
        let claudeSubscriptionEnabled: Bool
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.workspace === rhs.workspace && lhs.folder == rhs.folder
            && lhs.savedProjects == rhs.savedProjects && lhs.status == rhs.status
            && lhs.claudeGatewaysOverride == rhs.claudeGatewaysOverride
    }

    private struct CatalogRequest: Equatable {
        let cwd: String
        let platform: AgentPlatform
        let claudeRuntimeID: String?
        let connectionRevision: UUID?
    }

    @Environment(\.dismiss) private var dismiss
    @FocusState private var editingPrompt: Bool
    let workspace: Workspace
    @Binding var directory: String
    let folder: String
    let savedProjects: [String]
    let claudeGatewaysOverride: [ClaudeRuntime]?
    let status: Status
    @State private var prompt = ""
    @State private var screenshots = OpeningScreenshots()
    @State private var pendingDrops = 0
    @State private var preparing = false
    @State private var recalledPrompts: [String] = []
    @State private var recallIndex: Int?
    @State private var remainingRecallSessions: ArraySlice<Session>?
    @State private var recallTask: Task<Void, Never>?
    @State private var slashSelections: [CodexSlashCommand] = []
    @State private var input: Workspace.SessionInput = .task
    @State private var runtimeID = AgentPlatform.codex.rawValue
    @State private var claudeGateways: [ClaudeRuntime] = []
    @State private var selection = NewSessionSelection()
    @State private var models: [AgentModelChoice] = []
    @State private var previousCatalogRequest: CatalogRequest?
    @State private var catalogError = false
    @State private var availableEvidence: [SourceEvidence] = []
    @State private var sharedEvidence: Set<UUID> = []

    private var platform: AgentPlatform { runtimeID == AgentPlatform.codex.rawValue ? .codex : .claudeCode }

    private var claudeRuntimes: [ClaudeRuntime] {
        (status.claudeSubscriptionEnabled ? [.subscription] : []) + (claudeGatewaysOverride ?? claudeGateways)
    }

    private var catalogRequest: CatalogRequest {
        CatalogRequest(cwd: cwd, platform: platform,
                       claudeRuntimeID: platform == .claudeCode ? runtimeID : nil,
                       connectionRevision: platform == .claudeCode ? status.claudeConnectionRevision : nil)
    }

    private var cwd: String {
        if savedProjects.contains(folder) { return folder }
        return (folder.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
    }

    private var placeholder: String {
        if !platform.supports(.goals) { return "Write a message…" }
        return input == .goal ? "Describe the goal…" : "Describe the task…"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.NewSession.sectionSpacing) {
            Text("New Session").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            NewSessionConfiguration(runtimeID: $runtimeID, claudeRuntimes: claudeRuntimes, selection: selection,
                                    models: previousCatalogRequest == catalogRequest ? models : [],
                                    catalogError: previousCatalogRequest == catalogRequest && catalogError, disabled: status.starting)

            VStack(alignment: .leading, spacing: Theme.NewSession.labelSpacing) {
                Text("Project folder").font(.subheadline.weight(.medium))
                ProjectFolderField(directory: $directory, savedProjects: savedProjects)
            }

            if platform.supports(.goals) {
                Picker("Start with", selection: $input) {
                    ForEach(Workspace.SessionInput.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: editablePrompt)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .focused($editingPrompt)
                    .background { ComposerEditorLayout().allowsHitTesting(false) }
                    .accessibilityLabel(!platform.supports(.goals) ? "Message" : input.rawValue)
                    .modifier(ComposerCompletion(text: editablePrompt, selections: $slashSelections,
                        context: platform.supports(.slashCompletion) ? .init(workspace: workspace, cwd: cwd) : nil,
                        projectDirectory: cwd, focused: editingPrompt,
                        goalOnly: input == .goal, above: false, historyKey: recallOpeningPrompt))
                if prompt.isEmpty {
                    Text(placeholder)
                        .foregroundStyle(.secondary)
                        .padding(Theme.Conversation.placeholderInset)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(Theme.Conversation.composerInset)
            .frame(minHeight: Theme.NewSession.editorHeight)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: Theme.Conversation.composerRadius))
            .overlay(RoundedRectangle(cornerRadius: Theme.Conversation.composerRadius).strokeBorder(.quaternary))

            Divider()
            HStack(spacing: Theme.NewSession.controlSpacing) {
                if platform.supports(.sourceSharing) && !availableEvidence.isEmpty { evidenceMenu }
                Spacer()
                if status.starting { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(status.starting)
                Button("Start", action: start)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("Start (⌘↩)")
                    .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              cwd.isEmpty || pendingDrops > 0 || preparing || status.starting || runtimeID.isEmpty || subscriptionWasRemoved)
            }
        }
        .disabled(preparing)
        .padding(Theme.NewSession.inset)
        .frame(width: Theme.NewSession.width)
        .overlay {
            Color.clear.contentShape(Rectangle())
                .onDrop(of: [UTType.fileURL], isTargeted: nil, perform: receiveFiles)
                .allowsHitTesting(false)
        }
        .task {
            await Task.yield()
            editingPrompt = true
        }
        .task(id: status.claudeConnectionRevision) {
            guard claudeGatewaysOverride == nil else { return }
            if let catalog = try? await ClaudeRuntimeStore.read(), !Task.isCancelled {
                claudeGateways = catalog.gateways
            }
        }
        .onChange(of: status.claudeSubscriptionEnabled) { _, _ in
            if subscriptionWasRemoved { runtimeID = "" }
        }
        .task(id: catalogRequest) { await loadCatalog(catalogRequest) }
        .task {
            do { availableEvidence = try await workspace.operations.evidenceSnapshots().filter(\.excerptIsIntact) }
            catch { availableEvidence = [] }
        }
        .onDisappear { recallTask?.cancel() }
        .onChange(of: editingPrompt) { _, focused in
            if !focused { cancelPromptLookup() }
        }
    }

    private func receiveFiles(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty, !preparing, !status.starting else { return false }
        let expected = providers.count
        pendingDrops += 1
        TemporaryScreenshot.loadFiles(providers, dragItems: NSPasteboard(name: .drag).pasteboardItems ?? []) { files in
            defer { pendingDrops -= 1 }
            if files.count != expected { workspace.error = TemporaryScreenshot.dropError }
            guard !files.isEmpty else { return }
            screenshots.record(files)
            editablePrompt.wrappedValue = TemporaryScreenshot.appending(files, to: prompt)
        }
        return true
    }

    private var editablePrompt: Binding<String> {
        Binding(get: { prompt }, set: { text in
            if prompt != text {
                cancelPromptLookup()
                recallIndex = nil
                recalledPrompts = []
                remainingRecallSessions = nil
                screenshots.retainPaths(in: text)
                prompt = text
            }
        })
    }

    private func cancelPromptLookup() {
        recallTask?.cancel()
        recallTask = nil
    }

    private func recallOpeningPrompt(_ key: Int, editor: NSTextView) -> Bool {
        guard editingPrompt, !status.starting, editor.selectedRange().length == 0,
              key == kVK_UpArrow || key == kVK_DownArrow else { return false }
        if key == kVK_DownArrow {
            guard recallIndex != nil || recallTask != nil else { return false }
            cancelPromptLookup()
            if let index = recallIndex { showRecalledPrompt(at: index == 0 ? nil : index - 1) }
            return true
        }
        guard recallIndex != nil || prompt.isEmpty else { return false }
        let next = recallIndex.map { $0 + 1 } ?? 0
        if next < recalledPrompts.count {
            showRecalledPrompt(at: next)
        } else if recallTask == nil {
            let sessions = remainingRecallSessions ?? workspace.sessionsForOpeningPromptRecall()[...]
            guard !sessions.isEmpty else { return recallIndex != nil }
            recallTask = Task { @MainActor in
                for session in sessions {
                    let text = await workspace.openingPrompt(for: session)
                    guard !Task.isCancelled else { return }
                    remainingRecallSessions = (remainingRecallSessions ?? sessions).dropFirst()
                    if let text {
                        recalledPrompts.append(text)
                        showRecalledPrompt(at: next)
                        break
                    }
                }
                recallTask = nil
            }
        }
        return true
    }

    private func showRecalledPrompt(at index: Int?) {
        recallIndex = index
        slashSelections = []
        screenshots = OpeningScreenshots()
        prompt = index.map { recalledPrompts[$0] } ?? ""
    }

    private var evidenceMenu: some View {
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
        }
        .help("Selected excerpts are available to Codex in this session while connected.")
    }

    private func loadCatalog(_ request: CatalogRequest) async {
        let editingFolder = previousCatalogRequest.map {
            $0.cwd != request.cwd && $0.platform == request.platform && $0.claudeRuntimeID == request.claudeRuntimeID
                && $0.connectionRevision == request.connectionRevision
        } ?? false
        previousCatalogRequest = request
        if selection.value != .init() { selection.value = .init() }
        models = []
        catalogError = false
        guard !request.cwd.isEmpty, !runtimeID.isEmpty else { return }
        do {
            if editingFolder { try await Task.sleep(for: .milliseconds(250)) }
            let available = try await workspace.sessionLaunchModels(cwd: request.cwd, platform: request.platform,
                                                                    claudeRuntimeID: request.claudeRuntimeID)
            try Task.checkCancellation()
            models = available
            catalogError = available.isEmpty
        } catch {
            if !Task.isCancelled { catalogError = true }
        }
    }

    private var subscriptionWasRemoved: Bool {
        runtimeID == ClaudeRuntime.subscriptionID && !status.claudeSubscriptionEnabled
    }

    private func start() {
        guard !preparing, pendingDrops == 0, !status.starting, !runtimeID.isEmpty, !subscriptionWasRemoved else { return }
        let folder = cwd
        let text = prompt
        let mode = input
        var launch = previousCatalogRequest == catalogRequest ? selection.value : .init()
        launch.claudeRuntimeID = catalogRequest.claudeRuntimeID
        let commands = slashSelections
        let evidence = sharedEvidence
        let platform = platform
        preparing = true
        Task {
            let submission: String
            do {
                defer { preparing = false }
                submission = try await screenshots.submission(text)
            } catch {
                workspace.error = error.localizedDescription
                return
            }
            await workspace.newSession(platform: platform, cwd: folder, prompt: submission, input: mode,
                                       evidence: evidence, options: launch, slashSelections: commands) {
                dismiss()
            }
        }
    }
}

private struct ProjectFolderField: View {
    private typealias Style = Theme.NewSession
    private static let historyKey = "new-session.recent-project-folders"
    @Binding var directory: String
    let savedProjects: [String]
    @AppStorage(historyKey) private var historyData = Data()
    @State private var menuWidth: CGFloat = 0
    @State private var choosingDirectory = false

    private var recentFolders: [String] {
        (try? JSONDecoder().decode([String].self, from: historyData)) ?? []
    }

    var body: some View {
        let saved = Set(savedProjects)
        let recent = recentFolders.filter { !saved.contains($0) }
        HStack(spacing: Style.controlSpacing) {
            RoundedProjectPathField(text: $directory, trailingInset: menuWidth)
                .overlay(alignment: .trailing) {
                    Menu {
                        if !savedProjects.isEmpty {
                            Section("Saved Projects") {
                                ForEach(savedProjects, id: \.self) { path in
                                    folderChoice(path, title: SavedProjectFolders.name(for: path))
                                }
                            }
                        }
                        if !recent.isEmpty {
                            Section("Recent folders") {
                                ForEach(recent, id: \.self) { path in
                                    folderChoice(path, title: (path as NSString).abbreviatingWithTildeInPath)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.down").imageScale(.small)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(savedProjects.isEmpty && recent.isEmpty)
                    .help("Project folders")
                    .accessibilityLabel("Project folders")
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { menuWidth = $0 }
                }
            Button("Choose Folder…") { choosingDirectory = true }
        }
        .fileImporter(isPresented: $choosingDirectory, allowedContentTypes: [.folder]) { result in
            if case .success(let folder) = result { selectFolder(folder.standardizedFileURL.path) }
        }
    }

    private func folderChoice(_ path: String, title: String) -> some View {
        Button(action: { selectFolder(path) }) {
            if directory == path {
                Label(title, systemImage: "checkmark")
            } else {
                Text(verbatim: title)
            }
        }.help(path)
    }

    private func selectFolder(_ path: String) {
        directory = path
        let updated = [path] + recentFolders.filter { $0 != path }
        if let encoded = try? JSONEncoder().encode(updated) { historyData = encoded }
    }
}

private struct RoundedProjectPathField: NSViewRepresentable {
    @Binding var text: String
    let trailingInset: CGFloat

    final class PathCell: NSTextFieldCell {
        var trailingInset: CGFloat = 0

        override func drawingRect(forBounds rect: NSRect) -> NSRect {
            var textRect = super.drawingRect(forBounds: rect)
            textRect.size.width = max(0, textRect.width - trailingInset)
            return textRect
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>

        init(text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { text.wrappedValue = field.stringValue }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(frame: .zero)
        field.cell = PathCell(textCell: "")
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.isEditable = true
        field.isSelectable = true
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.placeholderString = String(localized: "Project folder")
        field.setAccessibilityLabel(String(localized: "Project folder"))
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
        if let cell = field.cell as? PathCell, cell.trailingInset != trailingInset {
            cell.trailingInset = trailingInset
            field.needsDisplay = true
        }
    }
}

private struct NewSessionConfiguration: View {
    @Binding var runtimeID: String
    let claudeRuntimes: [ClaudeRuntime]
    @ObservedObject var selection: NewSessionSelection
    let models: [AgentModelChoice]
    let catalogError: Bool
    let disabled: Bool

    var body: some View {
        let supported = efforts(for: selection.value.model)
        VStack(alignment: .leading, spacing: Theme.NewSession.labelSpacing) {
            HStack(alignment: .top, spacing: Theme.NewSession.controlSpacing) {
                field("Runtime") {
                    Picker("Runtime", selection: $runtimeID) {
                        if runtimeID.isEmpty { Text("Select Runtime").tag("") }
                        Text(AgentPlatform.codex.title).tag(AgentPlatform.codex.rawValue)
                        ForEach(claudeRuntimes) { Text($0.title).tag($0.id) }
                    }
                }
                field("Model") {
                    Picker("Model", selection: Binding(get: { selection.value.model ?? "" }, set: chooseModel)) {
                        Text("Default").tag("")
                        ForEach(models.filter { $0.id != "default" }) { model in
                            Text(model.name).tag(model.id)
                        }
                    }
                    .disabled(models.isEmpty)
                }
                field("Reasoning effort") {
                    Picker("Reasoning effort", selection: Binding(get: { selection.value.effort ?? "" }, set: chooseEffort)) {
                        Text("Default").tag("")
                        ForEach(supported, id: \.self) { effort in
                            Text(effort == "xhigh" ? "Extra high" : effort.capitalized).tag(effort)
                        }
                    }
                    .disabled(supported.isEmpty)
                }
            }
            .disabled(disabled)
            if catalogError {
                Text("Model options are unavailable. Start will use the runtime defaults.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func efforts(for model: String?) -> [String] {
        (model.flatMap { id in models.first { $0.id == id } }
            ?? models.first(where: \.isDefault))?.efforts ?? []
    }

    private func chooseModel(_ id: String) {
        var options = selection.value
        options.model = id.isEmpty ? nil : id
        if let effort = options.effort, !efforts(for: options.model).contains(effort) { options.effort = nil }
        if options != selection.value { selection.value = options }
    }

    private func chooseEffort(_ id: String) {
        let effort = id.isEmpty ? nil : id
        if effort != selection.value.effort { selection.value.effort = effort }
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Theme.NewSession.labelSpacing) {
            Text(label).font(.subheadline.weight(.medium)).accessibilityHidden(true)
            content().labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
final class SessionChatDraft: ObservableObject {
    @Published var text: String
    @Published var error: String?
    @Published fileprivate(set) var isSending = false
    @Published private var pendingDrops = 0
    var canSubmit: Bool { !isSending && pendingDrops == 0 }
    var slashSelections: [CodexSlashCommand] = []
    var droppedScreenshots: [String: URL] = [:]
    private var recalledMessages: [String] = []
    private var recalledIndex: Int?

    init(_ text: String = "") {
        self.text = text
    }

    static func saved(in workspace: Workspace, thread: String) -> SessionChatDraft {
        workspace.sessionViewState(for: thread).value("workflow.draft", initial: SessionChatDraft()).current
    }

    // A stable key-path binding keeps SwiftUI from replacing marked text on session updates.
    var editableText: String {
        get { text }
        set { edit(newValue) }
    }

    func edit(_ value: String) {
        if value != text { clearRecall() }
        replaceText(value)
    }

    func receiveFiles(_ providers: [NSItemProvider], dragItems: [NSPasteboardItem] = []) {
        let expected = providers.count
        pendingDrops += 1
        TemporaryScreenshot.loadFiles(providers, dragItems: dragItems) { files in
            defer { self.pendingDrops -= 1 }
            if !files.isEmpty {
                for item in files {
                    if let copy = item.screenshot { self.droppedScreenshots[item.path] = copy }
                }
                self.edit(TemporaryScreenshot.appending(files, to: self.text))
            }
            if files.count != expected { self.error = TemporaryScreenshot.dropError }
        }
    }

    func recallMessage(older: Bool, history: () -> [String]) -> Bool {
        guard !isSending else { return false }
        if let index = recalledIndex {
            if older, index == recalledMessages.count - 1 { return true }
            if !older, index == 0 {
                clearRecall()
                replaceText("")
                return true
            }
            recalledIndex = index + (older ? 1 : -1)
        } else {
            guard older, text.isEmpty else { return false }
            let messages = history()
            guard !messages.isEmpty else { return false }
            recalledMessages = messages
            recalledIndex = 0
        }
        if let recalledIndex { replaceText(recalledMessages[recalledIndex]) }
        return true
    }

    private func clearRecall() {
        recalledMessages = []
        recalledIndex = nil
    }

    private func replaceText(_ value: String) {
        slashSelections.removeAll { $0.ranges(in: value).isEmpty }
        if !droppedScreenshots.isEmpty {
            droppedScreenshots = droppedScreenshots.filter { value.contains($0.key) }
        }
        text = value
        if error != nil { error = nil }
    }
}

private struct SessionFileDrop: DropDelegate {
    let workspace: Workspace

    func validateDrop(info: DropInfo) -> Bool {
        workspace.page == .work && workspace.selected != nil
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: validateDrop(info: info) ? .copy : .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        guard workspace.page == .work, let session = workspace.selected else { return false }
        let providers = info.itemProviders(for: [.fileURL])
        guard !providers.isEmpty else { return false }
        let draft = SessionChatDraft.saved(in: workspace, thread: session.id)
        draft.receiveFiles(providers, dragItems: NSPasteboard(name: .drag).pasteboardItems ?? [])
        return true
    }
}

struct OpeningScreenshots {
    private var paths: Set<String> = []
    private var copies: [String: URL] = [:]

    mutating func record(_ files: [TemporaryScreenshot.File]) {
        for file in files where TemporaryScreenshot.matches(file.path) {
            paths.insert(file.path)
            if let copy = file.screenshot { copies[file.path] = copy }
        }
    }

    mutating func retainPaths(in text: String) {
        paths = paths.filter { text.contains($0) }
        copies = copies.filter { paths.contains($0.key) }
    }

    func submission(_ text: String) async throws -> String {
        guard !paths.isEmpty else { return text }
        return try await TemporaryScreenshot.submission(text, copies: copies, droppedPaths: paths)
    }
}

enum TemporaryScreenshot {
    typealias File = (path: String, screenshot: URL?)
    static let dropError = String(localized: "Couldn’t read one or more file paths. Drop the missing files again.")

    static func appending(_ files: [File], to text: String) -> String {
        let separator = text.isEmpty || text.hasSuffix("\n") ? "" : "\n"
        return text + separator + files.map(\.path).joined(separator: "\n")
    }

    private struct ImageData: Sendable {
        let bytes: Data
        let fileExtension: String
    }

    // A macOS screenshot can arrive with an empty SwiftUI provider. Read the URL and
    // bytes from the same pasteboard item while the drag is active.
    @MainActor private static func snapshot(_ item: NSPasteboardItem) -> (URL, ImageData?)? {
        guard let raw = item.string(forType: .fileURL), let url = URL(string: raw), url.isFileURL else { return nil }
        if matches(url.path) {
            for type in item.types {
                guard let ext = transferFormats[type.rawValue],
                      let bytes = item.data(forType: type), !bytes.isEmpty else { continue }
                return (url, ImageData(bytes: bytes, fileExtension: ext))
            }
        }
        return (url, nil)
    }

    @MainActor private static func representation(_ provider: NSItemProvider, type: String) -> AsyncStream<Data> {
        AsyncStream { stream in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                if let data, !data.isEmpty { stream.yield(data) }
                stream.finish()
            }
        }
    }

    @MainActor static func loadFiles(_ providers: [NSItemProvider], dragItems: [NSPasteboardItem] = [],
                                     complete: @escaping @MainActor ([File]) -> Void) {
        let items = dragItems.compactMap(snapshot)
        var images: [String: ImageData] = [:]
        for (url, image) in items { images[url.path] = image }
        // Only use positional fallback for a complete set. A partial set could associate
        // the wrong file with an unreadable provider.
        let files = providers.enumerated().map { index, provider -> Task<File?, Never> in
            let fallback = items.count == providers.count ? items[index].0 : nil
            let address = representation(provider, type: UTType.fileURL.identifier)
            let format = provider.registeredTypeIdentifiers.first { transferFormats[$0] != nil }
            let payload = format.map { representation(provider, type: $0) }
            return Task.detached(priority: .utility) { [images] in
                let data = await address.first { _ in true }
                let provided = data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                guard let url = provided ?? fallback, url.isFileURL else { return nil }
                guard matches(url.path) else { return (url.path, nil) }
                var source = images[url.path]
                if source == nil, let format, let ext = transferFormats[format],
                   let bytes = await payload?.first(where: { _ in true }) {
                    source = ImageData(bytes: bytes, fileExtension: ext)
                }
                if let source {
                    let name = url.deletingPathExtension().lastPathComponent + "." + source.fileExtension
                    if let copy = try? stage(source.bytes, named: name) { return (url.path, copy) }
                }
                return (url.path, try? stage(Data(contentsOf: url), named: url.lastPathComponent))
            }
        }
        Task { @MainActor in
            var results: [File] = []
            for file in files {
                if let item = await file.value { results.append(item) }
            }
            complete(results)
        }
    }

    private static let pathPattern =
        #"(?:/private)?/var/folders/[^/\s]+/[^/\s]+/T/TemporaryItems/NSIRD_screencaptureui_[^/\s]+/[^/\r\n"'<>]+?\.(?:png|jpe?g|heic|heif|tiff?)(?=$|[\s"',.)\]>])"#
    private static let transferFormats: [String: String] = [
        UTType.png.identifier: "png", UTType.jpeg.identifier: "jpg", UTType.tiff.identifier: "tiff",
        UTType.heic.identifier: "heic", UTType.heif.identifier: "heif"
    ]

    static func matches(_ path: String) -> Bool {
        path.range(of: "^\(pathPattern)$", options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func submission(_ input: String, copies: [String: URL], droppedPaths: Set<String>? = nil) async throws -> String {
        guard (droppedPaths != nil || !input.hasPrefix("!")), input.contains("/TemporaryItems/NSIRD_screencaptureui_") else { return input }
        return try await Task.detached(priority: .utility) {
            let expression = try NSRegularExpression(pattern: pathPattern, options: .caseInsensitive)
            let matches = expression.matches(in: input, range: NSRange(input.startIndex..., in: input))
            var submission = input
            var available = copies
            for match in matches.reversed() {
                guard let range = Range(match.range, in: input) else { continue }
                let path = String(input[range])
                if let droppedPaths, !droppedPaths.contains(path) { continue }
                let source = URL(fileURLWithPath: path)
                let copy: URL
                do {
                    if let saved = available[path] ?? available[source.path],
                       (try? Data(contentsOf: saved, options: .mappedIfSafe)) != nil {
                        copy = saved
                    } else {
                        copy = try stage(Data(contentsOf: source), named: source.lastPathComponent)
                        available[path] = copy
                    }
                } catch {
                    let failure = error as NSError
                    let missing = failure.domain == NSCocoaErrorDomain && failure.code == NSFileReadNoSuchFileError
                    throw RPCError.rejected(missing
                        ? String(localized: "This temporary screenshot is gone. Take a new screenshot and drop it here.")
                        : String(localized: "Can’t read this temporary screenshot. Drop the screenshot itself or save it to a folder and use that path."))
                }
                if let updatedRange = Range(match.range, in: submission) {
                    submission.replaceSubrange(updatedRange, with: copy.path)
                }
            }
            return submission
        }.value
    }

    private static func stage(_ data: Data, named name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "CodeShepherd-Screenshots", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let copy = directory.appending(path: name)
        try data.write(to: copy, options: .atomic)
        return copy
    }
}

private struct WorkflowShellInspector: View {
    let command: SessionShellCommand
    let locateCard: (() -> Void)?
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Inspector.pageSpacing) {
            HStack {
                Label("Local shell", systemImage: "terminal").font(Theme.Inspector.titleFont)
                Spacer()
                if let locateCard { WorkflowLocateCardButton(action: locateCard) }
                Button("Close shell output", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
            Text(command.command).font(.body.monospaced()).textSelection(.enabled)
            if let error = command.launchError {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            } else if let result = command.result {
                Text(result.signal ? "Signal \(result.exitStatus)" : "Exit \(result.exitStatus)")
                    .foregroundStyle(.secondary)
                ScrollView {
                    Text(verbatim: result.output).font(.body.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ProgressView("Running")
            }
            Spacer(minLength: 0)
        }
        .padding(Theme.Inspector.pagePadding)
        .onAppear { WorkView.shellInspectorTarget?(command) }
    }
}

struct SessionChatComposer: View {
    private typealias Style = Theme.Conversation
    private typealias ActivityStyle = Theme.LiveActivity

    let action: Workspace.SessionChatAction
    @ObservedObject var draft: SessionChatDraft
    let shellDirectory: String?
    let slashContext: CodexSlashContext?
    var focusRequest: UUID? = nil
    var sendNow: (() -> Void)? = nil
    var hasQueuedMessages = false
    var shortcutSession: String? = nil
    var messageHistory: (() -> [String])? = nil
    let send: () -> Void
    @FocusState private var editing: Bool
    @State private var editorHeight: CGFloat = ActivityStyle.controlHeight - ActivityStyle.rowSpacing
    @State private var sendNowPrefix = false
    @AppStorage(CommandPaletteShortcutSettings.enterSendsChatKey) private var enterSends = false

    private var canSend: Bool {
        draft.canSubmit && limitation == nil && !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canSendNow: Bool {
        sendNow != nil && draft.canSubmit && !sendsShellCommand && (canSend || hasQueuedMessages)
    }

    private func handleSendNowShortcut(_ press: KeyPress) -> KeyPress.Result {
        guard editing, canSendNow, (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true else {
            sendNowPrefix = false
            return .ignored
        }
        guard press.phase == .down else {
            return sendNowPrefix && press.modifiers == .control && press.key == "x" ? .handled : .ignored
        }
        let armed = sendNowPrefix
        sendNowPrefix = press.modifiers == .control && press.key == "x"
        if sendNowPrefix { return .handled }
        if armed, press.modifiers == .control, press.key == "s" {
            sendNow?()
            return .handled
        }
        return .ignored
    }

    private func handleHistoryKey(_ key: Int, editor: NSTextView) -> Bool {
        guard let messageHistory, key == kVK_UpArrow || key == kVK_DownArrow,
              editor.selectedRange().length == 0 else { return false }
        return draft.recallMessage(older: key == kVK_UpArrow, history: messageHistory)
    }

    private var limitation: String? {
        if sendsShellCommand {
            return shellDirectory?.hasPrefix("/") == true ? nil : "This session has no working folder."
        }
        if case .unavailable(let reason) = action { return reason }
        return nil
    }

    private var isSteering: Bool {
        if case .steer = action { return true }
        return false
    }

    private var sendsShellCommand: Bool { draft.text.hasPrefix("!") }
    private var sendTitle: String {
        if sendsShellCommand { return "Run command" }
        if isSteering { return "Steer turn" }
        return action == .queue ? "Queue" : "Send"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ActivityStyle.rowSpacing) {
            Divider()
            HStack(alignment: .top, spacing: ActivityStyle.columnSpacing) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: ActivityStyle.rowHeight, height: ActivityStyle.controlHeight)
                    .accessibilityHidden(true)
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $draft.editableText)
                        .font(.caption.monospaced())
                        .scrollContentBackground(.hidden)
                        .focused($editing)
                        .accessibilityLabel("Message")
                        .onKeyPress(phases: [.down, .repeat], action: handleSendNowShortcut)
                        .onChange(of: editing) { sendNowPrefix = false }
                        .onChange(of: shortcutSession) { sendNowPrefix = false }
                        .background {
                            ComposerEditorLayout { height in editorHeight = height }
                                .allowsHitTesting(false)
                        }
                        .onKeyPress(keys: [.return], phases: [.down, .repeat]) { press in
                            guard (press.modifiers == .command || enterSends && press.modifiers.isEmpty),
                                  (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true else {
                                return .ignored
                            }
                            if press.phase == .down, canSend { send() }
                            return .handled
                        }
                        .modifier(ComposerCompletion(text: $draft.editableText,
                            selections: Binding(get: { draft.slashSelections }, set: { draft.slashSelections = $0 }),
                            context: sendsShellCommand ? nil : slashContext,
                            projectDirectory: sendsShellCommand ? nil : shellDirectory, focused: editing && limitation == nil,
                            above: true, historyKey: messageHistory == nil ? nil : handleHistoryKey))
                    if draft.text.isEmpty {
                        Text("Message this session")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(Style.placeholderInset)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .frame(height: max(ActivityStyle.controlHeight - ActivityStyle.rowSpacing, editorHeight))
                .padding(.top, ActivityStyle.rowSpacing)
                if draft.isSending {
                    ProgressView().controlSize(.small)
                        .frame(height: ActivityStyle.controlHeight)
                        .accessibilityLabel("Sending")
                }
                if let sendNow, !sendsShellCommand {
                    Button("Send now", action: sendNow)
                        .font(.caption.weight(.medium))
                        .frame(minHeight: ActivityStyle.controlHeight)
                        .help("Send queued messages and the draft now (Ctrl+X, Ctrl+S)")
                        .sessionControlHover()
                        .disabled(!canSendNow)
                }
                Button(action: send) {
                    Label(sendTitle, systemImage: action == .queue && !sendsShellCommand ? "clock" : "arrow.up")
                        .font(.caption.weight(.medium))
                        .labelStyle(.titleAndIcon)
                        .fixedSize()
                        .padding(.horizontal, ActivityStyle.actionInset)
                        .frame(minHeight: ActivityStyle.controlHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(SessionSendButtonStyle())
                .foregroundStyle(canSend ? Color.primary : Color.secondary)
                .help("\(sendTitle) \(enterSends ? "↩" : "⌘↩")")
                .sessionControlHover()
                .disabled(!canSend)
            }
            if let error = draft.error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let limitation {
                Text(limitation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, ActivityStyle.rowHeight + ActivityStyle.columnSpacing)
            }
        }
        .onChange(of: focusRequest, initial: true) { _, request in
            if request != nil { editing = true }
        }
    }
}

private struct SessionSendButtonStyle: PrimitiveButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        if isEnabled {
            PlainButtonStyle().makeBody(configuration: configuration)
        } else {
            // Match the plain button's disabled tint without an opacity layer over each glyph.
            configuration.label
                .foregroundStyle(Color.secondary.opacity(0.5))
                .accessibilityAddTraits(.isButton)
        }
    }
}

private struct ComposerEditorLayout: NSViewRepresentable {
    var onHeightChange: ((CGFloat) -> Void)? = nil

    final class Marker: NSView {
        private weak var editor: NSTextView?
        var onHeightChange: ((CGFloat) -> Void)?
        private var measurementPending = false
        private var reportedHeight: CGFloat?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { editor = nil; return }
            measureAfterLayout()
        }

        override func layout() {
            super.layout()
            configureEditor()
            measureAfterLayout()
        }

        func measureAfterLayout() {
            guard !measurementPending else { return }
            measurementPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.measurementPending = false
                self.configureEditor()
                guard let onHeightChange = self.onHeightChange, let editor = self.editor, let window = editor.window,
                      let container = editor.textContainer, container.size.width > 0,
                      let layout = editor.layoutManager else { return }
                // Leave room for Live activity. Longer drafts scroll in the native editor.
                let availableHeight = ((window.contentView?.bounds.height ?? window.frame.height) / 3).rounded(.down)
                let verticalInsets = 2 * editor.textContainerInset.height
                let visibleHeight = max(1, availableHeight - verticalInsets)
                var textBottom = layout.usedRect(for: container).maxY
                // Reuse valid layout when it already fills the viewport or covers the entire draft.
                if textBottom < visibleHeight,
                   layout.firstUnlaidCharacterIndex() < (editor.textStorage?.length ?? 0) {
                    let visibleText = CGRect(x: 0, y: 0, width: container.size.width, height: visibleHeight)
                    layout.ensureLayout(forBoundingRect: visibleText, in: container)
                    textBottom = layout.usedRect(for: container).maxY
                }
                textBottom = max(textBottom, layout.extraLineFragmentRect.maxY)
                let height = min(ceil(textBottom + verticalInsets), availableHeight)
                guard self.reportedHeight != height else { return }
                self.reportedHeight = height
                onHeightChange(height)
            }
        }

        private func configureEditor() {
            guard let window, !bounds.isEmpty else { return }
            if editor?.window !== window {
                let center = convert(CGPoint(x: bounds.midX, y: bounds.midY), to: nil)
                func editorAtCenter(in view: NSView) -> NSTextView? {
                    guard !view.isHidden else { return nil }
                    if let editor = view as? NSTextView, editor.isEditable {
                        let viewport = editor.enclosingScrollView?.contentView as NSView? ?? editor
                        return viewport.convert(viewport.bounds, to: nil).contains(center) ? editor : nil
                    }
                    guard view.convert(view.bounds, to: nil).contains(center) else { return nil }
                    return view.subviews.lazy.compactMap { editorAtCenter(in: $0) }.first
                }
                editor = window.contentView.flatMap { editorAtCenter(in: $0) }
            }
            guard let editor else { return }
            if editor.isAutomaticTextReplacementEnabled {
                editor.isAutomaticTextReplacementEnabled = false
            }
            if onHeightChange != nil, editor.isAutomaticDashSubstitutionEnabled {
                editor.isAutomaticDashSubstitutionEnabled = false
            }
        }
    }

    func makeNSView(context: Context) -> Marker { Marker(frame: .zero) }
    func updateNSView(_ view: Marker, context: Context) {
        view.onHeightChange = onHeightChange
        view.measureAfterLayout()
    }
}

struct CodexSlashContext {
    let workspace: Workspace
    let cwd: String
}

private struct ProjectPathCompletion {
    struct Directory: Equatable, Sendable {
        let root: String
        let relativePath: String

        func entries() -> [Entry] {
            let rootURL = URL(fileURLWithPath: root, isDirectory: true)
            let directory = rootURL.appendingPathComponent(relativePath, isDirectory: true).standardizedFileURL
            let resolvedRoot = rootURL.resolvingSymlinksInPath().pathComponents
            guard directory.resolvingSymlinksInPath().pathComponents.starts(with: resolvedRoot),
                  let children = try? FileManager.default.contentsOfDirectory(
                    at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
                  ) else { return [] }
            return children.compactMap { child -> Entry? in
                guard let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
                else { return nil }
                if values.isSymbolicLink == true {
                    let target = child.resolvingSymlinksInPath()
                    guard target.pathComponents.starts(with: resolvedRoot),
                          let targetValues = try? target.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey]),
                          targetValues.isDirectory == true || targetValues.isRegularFile == true else { return nil }
                    return Entry(url: child, isDirectory: targetValues.isDirectory == true)
                }
                guard values.isDirectory == true || values.isRegularFile == true else { return nil }
                return Entry(url: child, isDirectory: values.isDirectory == true)
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    struct Entry: Sendable {
        let url: URL
        let isDirectory: Bool
        var name: String { url.lastPathComponent }
    }

    struct Mention: Equatable {
        let directory: Directory
        let prefix: String
        let range: NSRange
    }

    private static let tokenStart = try! NSRegularExpression(pattern: #"(?<!\S)@((?:[^\s\\]|\\[^\r\n])*)\z"#)
    private static let tokenEnd = try! NSRegularExpression(pattern: #"(?:[^\s\\]|\\[^\r\n])*"#)
    private static let escapedCharacter = try! NSRegularExpression(pattern: #"\\([^\r\n])"#)

    static func mention(in text: String, at offset: Int, root: String?) -> Mention? {
        guard let root, root.hasPrefix("/"), offset > 0,
              let caret = Range(NSRange(location: offset, length: 0), in: text)?.lowerBound else { return nil }
        let beforeCaret = String(text[..<caret])
        guard let start = tokenStart.firstMatch(in: beforeCaret, range: NSRange(location: 0, length: offset)),
              let query = Range(start.range(at: 1), in: beforeCaret) else { return nil }
        let escaped = String(beforeCaret[query])
        let path = escapedCharacter.stringByReplacingMatches(in: escaped,
            range: NSRange(escaped.startIndex..., in: escaped), withTemplate: "$1")
        guard !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return nil }

        let directory = path.lastIndex(of: "/").map { String(path[...$0]) } ?? ""
        let suffix = tokenEnd.firstMatch(in: text, options: .anchored,
            range: NSRange(caret..., in: text))?.range.length ?? 0
        return Mention(directory: Directory(root: root, relativePath: directory),
                       prefix: String(path.dropFirst(directory.count)),
                       range: NSRange(location: start.range.location, length: start.range.length + suffix))
    }

    static func escape(_ path: String) -> String {
        String(path.flatMap { character in
            character.isWhitespace || character == "\\" ? ["\\", character] : [character]
        })
    }
}

private struct ComposerCompletion: ViewModifier {
    private typealias Style = Theme.SlashCompletion

    private struct CatalogKey: Equatable {
        let cwd: String
        let connected: Bool
        let revision: UUID
    }

    private enum Suggestion: Identifiable {
        case command(CodexSlashCommand)
        case path(ProjectPathCompletion.Entry)

        var id: String {
            switch self {
            case .command(let command): command.id
            case .path(let entry): entry.url.path
            }
        }
    }

    @Binding var text: String
    @Binding var selections: [CodexSlashCommand]
    let context: CodexSlashContext?
    let projectDirectory: String?
    let focused: Bool
    var goalOnly = false
    let above: Bool
    var historyKey: ((Int, NSTextView) -> Bool)? = nil
    @State private var inventory: [CodexSlashCommand] = []
    @State private var loadedCatalog: CatalogKey?
    @State private var dismissedMention: CodexSlashCommand.Mention?
    @State private var dismissedPath: ProjectPathCompletion.Mention?
    @State private var pathEntries: [ProjectPathCompletion.Entry] = []
    @State private var listedDirectory: ProjectPathCompletion.Directory?
    @State private var insertionOffset: Int?
    @State private var highlighted = 0

    private var catalog: CatalogKey? {
        context.map { CatalogKey(cwd: $0.cwd, connected: $0.workspace.connected,
                                 revision: $0.workspace.codexSkillCatalogRevision) }
    }

    private var mention: CodexSlashCommand.Mention? {
        guard context != nil, focused, pathMention == nil, text.contains("/") else { return nil }
        return CodexSlashCommand.mention(in: text, at: insertionOffset ?? text.utf16.count)
    }

    private var pathMention: ProjectPathCompletion.Mention? {
        guard focused, projectDirectory != nil, text.contains("@") else { return nil }
        return ProjectPathCompletion.mention(in: text, at: insertionOffset ?? text.utf16.count, root: projectDirectory)
    }

    private func pathSuggestions(for token: ProjectPathCompletion.Mention) -> [Suggestion] {
        guard listedDirectory == token.directory, token != dismissedPath else { return [] }
        return pathEntries.filter { entry in
            guard token.prefix.hasPrefix(".") || !entry.name.hasPrefix(".") else { return false }
            return token.prefix.isEmpty ||
                entry.name.range(of: token.prefix, options: [.anchored, .caseInsensitive]) != nil
        }.map(Suggestion.path)
    }

    private func suggestions(for mention: CodexSlashCommand.Mention?) -> [CodexSlashCommand] {
        guard let mention, mention != dismissedMention else { return [] }
        let skills = !goalOnly && loadedCatalog == catalog ? inventory : []
        return ((mention.leading ? [.goal] : []) + skills).filter { $0.matchesPrefix(mention.query) }
    }

    private var completedRanges: [NSRange] {
        guard context != nil, !selections.isEmpty else { return [] }
        return selections.flatMap { $0.ranges(in: text) }
    }

    func body(content: Content) -> some View {
        let path = pathMention
        let matches = path.map(pathSuggestions) ?? suggestions(for: mention).map(Suggestion.command)
        content
            .background {
                let ranges = completedRanges
                if !ranges.isEmpty {
                    SlashCommandTextStyle(ranges: ranges, text: text)
                }
                if (focused && (context != nil || projectDirectory != nil)) || historyKey != nil {
                    MessageEditorKeys(onSelection: { offset in
                        if insertionOffset != offset { insertionOffset = offset }
                    }, handle: { code, editor in
                        (focused && handleKey(code, editor: editor)) ||
                            historyKey?(Int(code), editor) == true
                    })
                }
            }
            .overlay(alignment: .topLeading) {
                if !matches.isEmpty {
                    menu(matches, paths: path != nil)
                        .offset(y: above
                            ? -(menuHeight(for: matches.count) + 2 * Style.menuInset + Style.gap)
                            : Style.editorLineHeight)
                }
            }
            .onChange(of: mention) {
                if dismissedMention != nil { dismissedMention = nil }
                if highlighted != 0 { highlighted = 0 }
            }
            .onChange(of: path) {
                dismissedPath = nil
                highlighted = 0
            }
            .task(id: path?.directory) {
                listedDirectory = nil
                pathEntries = []
                guard let directory = path?.directory else { return }
                let entries = await Task.detached(priority: .userInitiated) { directory.entries() }.value
                guard !Task.isCancelled else { return }
                pathEntries = entries
                listedDirectory = directory
            }
            .onChange(of: focused) { if !focused { insertionOffset = nil } }
            .onChange(of: catalog?.cwd) { selections = [] }
            .onChange(of: text) {
                if !selections.isEmpty { selections.removeAll { $0.ranges(in: text).isEmpty } }
            }
            .task(id: goalOnly ? nil : catalog) {
                guard !goalOnly, let key = catalog, key.connected,
                      loadedCatalog != key, let context else { return }
                do {
                    let skills = try await context.workspace.codexSlashSkills(cwd: key.cwd)
                    try Task.checkCancellation()
                    inventory = skills
                    loadedCatalog = key
                } catch { }
            }
    }

    private func menu(_ matches: [Suggestion], paths: Bool) -> some View {
        let current = matches[min(highlighted, matches.count - 1)].id
        let commands = matches.compactMap { match -> CodexSlashCommand? in
            if case .command(let command) = match { return command }
            return nil
        }
        let duplicateNames = Set(Dictionary(grouping: commands, by: \.name).filter { $0.value.count > 1 }.keys)
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(matches) { match in
                        let active = match.id == current
                        Button {
                            let editor = NSApp.keyWindow?.firstResponder as? NSTextView
                            switch match {
                            case .command(let command):
                                if let mention { complete(command, token: mention, editor: editor) }
                            case .path(let entry):
                                if let pathMention { complete(entry, token: pathMention, editor: editor, descend: false) }
                            }
                        } label: {
                            Group {
                                switch match {
                                case .command(let command):
                                    VStack(alignment: .leading, spacing: Style.rowSpacing) {
                                        Text("/" + command.name).font(.system(.callout, design: .monospaced).weight(.medium))
                                        Text((duplicateNames.contains(command.name) ? command.skillPath : nil)
                                            .map { ($0 as NSString).deletingLastPathComponent } ?? command.detail)
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                case .path(let entry):
                                    Label(entry.name + (entry.isDirectory ? "/" : ""),
                                          systemImage: entry.isDirectory ? "folder" : "doc")
                                        .font(.system(.callout, design: .monospaced))
                                }
                            }
                            .lineLimit(1)
                            .padding(.horizontal, Style.rowInset)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: Style.rowHeight)
                            .background(active ? Theme.accent.opacity(0.48) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: Style.radius))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .id(match.id)
                    }
                }
            }
            .frame(height: menuHeight(for: matches.count))
            .onChange(of: current) { _, id in reader.scrollTo(id) }
        }
        .padding(Style.menuInset)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: Style.radius))
        .overlay {
            RoundedRectangle(cornerRadius: Style.radius).strokeBorder(.quaternary).allowsHitTesting(false)
        }
        .shadow(radius: Style.radius)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(paths ? "Project path suggestions" : "Codex command suggestions")
    }

    private func menuHeight(for count: Int) -> CGFloat {
        min(Style.menuHeight, Style.rowHeight * CGFloat(count))
    }

    private func handleKey(_ code: UInt16, editor: NSTextView) -> Bool {
        let key = Int(code)
        guard [kVK_UpArrow, kVK_DownArrow, kVK_Tab, kVK_Escape, kVK_Return, kVK_ANSI_KeypadEnter].contains(key),
              editor.selectedRange().length == 0 else { return false }
        let offset = editor.selectedRange().location
        let path = editor.string.contains("@")
            ? ProjectPathCompletion.mention(in: editor.string, at: offset, root: projectDirectory) : nil
        let command = path == nil && context != nil
            ? CodexSlashCommand.mention(in: editor.string, at: offset) : nil
        let matches = path.map(pathSuggestions) ?? suggestions(for: command).map(Suggestion.command)
        guard !matches.isEmpty else { return false }
        let index = min(highlighted, matches.count - 1)
        switch key {
        case kVK_UpArrow: highlighted = (index + matches.count - 1) % matches.count
        case kVK_DownArrow: highlighted = (index + 1) % matches.count
        case kVK_Escape:
            dismissedPath = path
            dismissedMention = command
        default:
            switch matches[index] {
            case .command(let match):
                guard key == kVK_Tab, let command else { return false }
                complete(match, token: command, editor: editor)
            case .path(let entry):
                guard let path else { return false }
                complete(entry, token: path, editor: editor, descend: key == kVK_Tab && entry.isDirectory)
            }
        }
        return true
    }

    private func complete(_ entry: ProjectPathCompletion.Entry, token: ProjectPathCompletion.Mention,
                          editor: NSTextView?, descend: Bool) {
        let draft = editor?.string ?? text
        guard let range = Range(token.range, in: draft) else { return }
        let replacement = descend
            ? "@" + ProjectPathCompletion.escape(token.directory.relativePath + entry.name) + "/"
            : entry.url.path + (range.upperBound == draft.endIndex ? " " : "")
        let completed = draft.replacingCharacters(in: range, with: replacement)
        if let editor {
            editor.insertText(replacement, replacementRange: token.range)
        }
        if text != completed { text = completed }
    }

    private func complete(_ command: CodexSlashCommand, token: CodexSlashCommand.Mention, editor: NSTextView?) {
        let draft = editor?.string ?? text
        guard let range = Range(token.range, in: draft) else { return }
        let followedBySpace = range.upperBound != draft.endIndex && draft[range.upperBound].isWhitespace
        let replacement = "/" + command.name + (range.upperBound == draft.endIndex ? " " : "")
        let completed = draft.replacingCharacters(in: range, with: replacement)
        if let editor, editor.string == draft {
            editor.insertText(replacement, replacementRange: token.range)
            if followedBySpace {
                let next = draft.index(after: range.upperBound)
                let offset = NSRange(range.upperBound..<next, in: draft).length
                editor.setSelectedRange(NSRange(location: token.range.location + replacement.utf16.count + offset, length: 0))
            }
        }
        if text != completed { text = completed }
        selections.removeAll { $0.name == command.name }
        selections.append(command)
    }
}

private struct SlashCommandTextStyle: NSViewRepresentable {
    let ranges: [NSRange]
    let text: String

    final class Marker: NSView {
        private weak var editor: NSTextView?
        private var applied: [NSRange] = []
        private var pending: ([NSRange], String)?
        private var scheduled = false

        func update(ranges: [NSRange], text: String) {
            pending = (ranges, text)
            schedule()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            schedule()
        }

        private func schedule() {
            guard pending != nil, window != nil, !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scheduled = false
                self.apply()
            }
        }

        private func apply() {
            guard let (ranges, text) = pending, let window else { return }
            let target = editor ?? window.firstResponder as? NSTextView
            guard let target, target.window === window, target.string == text,
                  target.convert(target.visibleRect, to: nil).intersects(convert(bounds, to: nil)) else { return }
            if applied != ranges { clear() }
            editor = target
            for range in ranges { render(range, color: Theme.SlashCompletion.commandColor, in: target) }
            applied = ranges
        }

        func clear() {
            if let editor { for range in applied { render(range, color: nil, in: editor) } }
            applied = []
        }

        func detach() {
            pending = nil
            clear()
        }

        private func render(_ range: NSRange, color: NSColor?, in editor: NSTextView) {
            let valid = NSIntersectionRange(range, NSRange(location: 0, length: editor.string.utf16.count))
            guard valid.length > 0 else { return }
            if let layout = editor.textLayoutManager, let content = layout.textContentManager {
                guard let start = content.location(content.documentRange.location, offsetBy: valid.location),
                      let end = content.location(start, offsetBy: valid.length),
                      let span = NSTextRange(location: start, end: end) else { return }
                if let color { layout.addRenderingAttribute(.foregroundColor, value: color, for: span) }
                else { layout.removeRenderingAttribute(.foregroundColor, for: span) }
            } else if let layout = editor.layoutManager {
                if let color { layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: valid) }
                else { layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: valid) }
            }
        }
    }

    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ view: Marker, context: Context) {
        view.update(ranges: ranges, text: text)
    }

    static func dismantleNSView(_ view: Marker, coordinator: Void) {
        view.detach()
    }
}

private struct MessageEditorKeys: NSViewRepresentable {
    let onSelection: (Int?) -> Void
    let handle: (UInt16, NSTextView) -> Bool

    final class Monitor: NSView {
        var token: Any?
        var handle: ((UInt16, NSTextView) -> Bool)?
        var onSelection: ((Int?) -> Void)?

        func install() {
            NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged(_:)),
                name: NSTextView.didChangeSelectionNotification, object: nil)
            token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window, window.isKeyWindow,
                      let editor = window.firstResponder as? NSTextView, !editor.hasMarkedText(),
                      self.contains(editor),
                      event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty else {
                    return event
                }
                return self.handle?(event.keyCode, editor) == true ? nil : event
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let self, let editor = self.window?.firstResponder as? NSTextView else { return }
                self.reportSelection(editor)
            }
        }

        @objc private func selectionChanged(_ notification: Notification) {
            if let editor = notification.object as? NSTextView { reportSelection(editor) }
        }

        private func reportSelection(_ editor: NSTextView) {
            guard editor === window?.firstResponder, contains(editor) else { return }
            let selection = editor.selectedRange()
            guard editor.string.contains("/") || editor.string.contains("@") else { onSelection?(nil); return }
            onSelection?(selection.length == 0 && selection.location != NSNotFound ? selection.location : -1)
        }

        private func contains(_ editor: NSTextView) -> Bool {
            editor.convert(editor.visibleRect, to: nil).intersects(convert(bounds, to: nil))
        }

        func remove() {
            NotificationCenter.default.removeObserver(self)
            if let token { NSEvent.removeMonitor(token) }
            token = nil
            handle = nil
            onSelection = nil
        }
    }

    func makeNSView(context: Context) -> Monitor {
        let view = Monitor()
        view.install()
        return view
    }

    func updateNSView(_ view: Monitor, context: Context) {
        view.handle = handle
        view.onSelection = onSelection
    }

    static func dismantleNSView(_ view: Monitor, coordinator: Void) {
        view.remove()
    }
}

struct SessionSwitchKeys: NSViewRepresentable {
    let workspace: Workspace

    final class Monitor: NSView {
        weak var workspace: Workspace?
        private var token: Any?

        func install() {
            token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let workspace, workspace.page == .work else { return event }
            let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
            guard let window, window.isKeyWindow, event.window === window, window.attachedSheet == nil,
                  Int(event.keyCode) == kVK_Tab, modifiers == .control || modifiers == [.control, .shift] else {
                return event
            }
            workspace.switchSessionTab(backward: modifiers.contains(.shift))
            return nil
        }

        func remove() {
            if let token { NSEvent.removeMonitor(token) }
            token = nil
        }
    }

    func makeNSView(context: Context) -> Monitor {
        let monitor = Monitor()
        monitor.workspace = workspace
        monitor.install()
        return monitor
    }

    func updateNSView(_ view: Monitor, context: Context) { view.workspace = workspace }

    static func dismantleNSView(_ view: Monitor, coordinator: Void) { view.remove() }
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

extension EnvironmentValues {
    @Entry var automationTarget: ((String, CGRect) -> Void)? = nil
}

private struct AutomationProbe: View {
    @Environment(\.automationTarget) private var report
    let key: String

    var body: some View {
        if let report {
            Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                report(key, frame)
            }
            .id(key)
            .allowsHitTesting(false)
        }
    }
}

private struct SessionAutomationControl: View {
    @ObservedObject var coordinator: SessionEvaluationCoordinator
    let workspace: Workspace
    let session: String
    let openSettings: () -> Void

    @State private var presented = false
    @State private var busy = false
    @State private var review: SessionEvaluation.Automation?
    @State private var error: String?

    private var evaluationEnabled: Bool { coordinator.automation(session)?.enabled == true }
    private var feedbackEnabled: Bool { coordinator.feedbackEnabled(session) }
    private var task: SessionEvaluation? { coordinator.active(session) }

    private typealias Style = Theme.SessionAction

    var body: some View {
        let enabled = evaluationEnabled || feedbackEnabled
        HStack(spacing: 0) {
            if enabled && workspace.pane != .evaluation {
                AutomationStatus(coordinator: coordinator, sidebarStatus: coordinator.sidebarStatus,
                    session: session, open: { workspace.pane = .evaluation })
                Divider().frame(height: 16)
            }
            Button {
                presented.toggle()
            } label: {
                HStack(spacing: Style.spacing) {
                    Text("Automation")
                    Text(enabled ? "On" : "Off")
                        .frame(minWidth: 21)
                        .foregroundStyle(enabled ? Color(nsColor: .linkColor) : Color.secondary)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(SessionActionStyle())
            .background { AutomationProbe(key: enabled ? "menu" : "off") }
            .accessibilityIdentifier("session-automation")
            .accessibilityLabel("Automation")
            .accessibilityValue(Text(enabled ? "On" : "Off"))
            .help("Open automation settings")
            .popover(isPresented: $presented, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(review == nil ? "Automation" : "Review Evaluation Destinations").font(.headline)
                    Divider()
                    if let review {
                        destinationReview(review)
                    } else {
                        options
                    }
                    if busy { ProgressView().controlSize(.small) }
                    if let error { Text(error).font(.caption).foregroundStyle(.red) }
                }
                .padding(13)
                .frame(width: review == nil ? 248 : 320)
                .background { AutomationProbe(key: "options") }
                .background(Color(nsColor: .windowBackgroundColor))
            }
            .onChange(of: presented) {
                if !presented { review = nil; error = nil }
            }
        }
        .sessionActionSurface()
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 8) {
            automationToggle("Auto Evaluation", isOn: Binding(get: { evaluationEnabled }, set: { enabled in
                perform {
                    if enabled { review = try await coordinator.automationReview(session) }
                    else { try await coordinator.disableAutomaticEvaluation(session) }
                }
            }))
            .accessibilityIdentifier("session-auto-evaluation")
            automationToggle("Auto Feedback", isOn: Binding(get: { feedbackEnabled }, set: { enabled in
                perform { try await coordinator.setAutomaticFeedback(session, enabled: enabled) }
            }))
            .accessibilityIdentifier("session-auto-feedback")
            .disabled(!evaluationEnabled && !feedbackEnabled)
            Text("Sends follow-ups to this session").font(.caption).foregroundStyle(.secondary)
            if coordinator.profiles.count < SessionEvaluationRole.allCases.count {
                Button("Set up Evaluation Profiles") { presented = false; openSettings() }
                    .buttonStyle(.link)
            } else if task?.destinationReviewRequired == true {
                Button("Review destinations") { perform { review = try await coordinator.automationReview(session) } }
                    .buttonStyle(.link)
            }
        }
        .disabled(busy)
    }

    private func automationToggle(_ title: LocalizedStringKey, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
    }

    private func destinationReview(_ value: SessionEvaluation.Automation) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("After the main agent hands off work, these destinations receive the task and session evidence.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(SessionEvaluationRole.allCases) { role in
                if let target = value.targets[role], let profile = value.profiles.first(where: { $0.role == role }) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(role.title).font(.subheadline.weight(.medium))
                        Text("\(target.destination) · \(profile.model)").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                Button("Cancel") { review = nil }
                Spacer()
                Button(evaluationEnabled ? "Approve destinations" : "Turn on Auto Evaluation") {
                    perform {
                        try await coordinator.enableAutomaticEvaluation(value)
                        review = nil
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .disabled(busy)
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await action() }
            catch { self.error = error.localizedDescription }
        }
    }
}

enum SessionAutomationStatus {
    case waiting, generating, checking, paused, needsReview, failed, passed
    case preparingFeedback, feedbackWaiting, sendingFeedback, feedbackSent

    init(task: SessionEvaluation?, generating: Bool, judging: Bool, feedbackEnabled: Bool) {
        if generating { self = .generating; return }
        if judging { self = .checking; return }
        guard let task else { self = .waiting; return }
        if task.completed { self = .passed; return }
        if task.paused { self = .paused; return }
        if task.destinationReviewRequired == true || task.needsSpecificationConfirmation ||
            task.specification?.question != nil {
            self = .needsReview
            return
        }
        switch task.pendingRepair?.state {
        case .reserved: self = task.issue == nil ? .preparingFeedback : .feedbackWaiting
        case .sending: self = .sendingFeedback
        case .accepted, .confirmed: self = .feedbackSent
        case .uncertain: self = .needsReview
        case .rejected, nil:
            if task.issue != nil {
                let waiting = feedbackEnabled && task.latestAttempt.map({ task.canRepair($0) }) == true
                self = waiting ? .feedbackWaiting : .needsReview
            } else if task.latestAttempt?.results.contains(where: { $0.verdict == .fail }) == true {
                self = .failed
            } else { self = .waiting }
        }
    }

    var label: (value: String, icon: String, tint: Color) {
        switch self {
        case .waiting: ("Waiting for delivery", "clock.fill", .secondary)
        case .generating: ("Generating criteria", "ellipsis.circle.fill", .cyan)
        case .checking: ("Evaluating", "ellipsis.circle.fill", .cyan)
        case .paused: ("Evaluation paused", "pause.circle.fill", .orange)
        case .needsReview: ("Needs review", "exclamationmark.circle.fill", .orange)
        case .failed: ("Evaluation failed", "xmark.circle.fill", .red)
        case .passed: ("Evaluation passed", "checkmark.circle.fill", .green)
        case .preparingFeedback: ("Preparing feedback", "ellipsis.circle.fill", .cyan)
        case .feedbackWaiting: ("Feedback waiting", "clock.fill", .orange)
        case .sendingFeedback: ("Sending feedback", "arrow.up.circle.fill", .cyan)
        case .feedbackSent: ("Feedback sent", "arrow.right.circle.fill", .cyan)
        }
    }
}

private struct AutomationStatus: View {
    @ObservedObject var coordinator: SessionEvaluationCoordinator
    @ObservedObject var sidebarStatus: SessionEvaluationCoordinator.SidebarStatus
    let session: String
    let open: () -> Void

    var body: some View {
        let label = SessionAutomationStatus(task: coordinator.active(session),
            generating: sidebarStatus.generatingSpecification.contains(session),
            judging: sidebarStatus.judging.contains(session),
            feedbackEnabled: coordinator.feedbackEnabled(session)).label
        Button(action: open) {
            HStack(spacing: Theme.SessionAction.spacing) {
                Image(systemName: label.icon)
                    .foregroundStyle(label.tint)
                    .accessibilityHidden(true)
                Text(label.value)
            }
            .frame(width: Theme.SessionAction.statusWidth, alignment: .leading)
        }
        .buttonStyle(SessionActionStyle())
        .background { AutomationProbe(key: label.value) }
        .accessibilityIdentifier("session-evaluation-status")
        .accessibilityLabel(Text(label.value))
        .help("Open this session’s Evaluation")
    }
}

private struct OpenSessionStrip: View {
    @ObservedObject var workspace: Workspace
    @Environment(\.displayScale) private var scale

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(workspace.openSessionIDs, id: \.self) { id in
                        if let session = workspace.sessions[id] {
                            OpenSessionTab(workspace: workspace, session: session,
                                           selected: workspace.selectedSession == id)
                                // Include the outer gutters in the scroll targets at both ends.
                                .padding(.leading, id == workspace.openSessionIDs.first ? Theme.SessionTabs.inset : 0)
                                .padding(.trailing, id == workspace.openSessionIDs.last ? Theme.SessionTabs.inset : 0)
                                .id(id)
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
            // Keep the horizontal scroll view below the window title bar safe area.
            .padding(.top, Theme.SessionTabs.topInset)
            .background(alignment: .bottom) {
                Theme.SessionTabs.line.frame(height: 1 / scale)
            }
            .background(Theme.SessionTabs.strip)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in
                if let id = workspace.selectedSession { reader.scrollTo(id) }
            }
            .onChange(of: workspace.selectedSession, initial: true) { _, id in
                if let id { reader.scrollTo(id) }
            }
        }
    }
}

private struct OpenSessionTab: View {
    typealias Style = Theme.SessionTabs
    let workspace: Workspace
    let session: Session
    let selected: Bool
    @State private var hovering = false
    @Environment(\.displayScale) private var scale

    var body: some View {
        Group {
            if selected {
                SessionHeaderTitle(title: session.title, canRename: workspace.canRenameSession(session.id)) { name in
                    do { _ = try await workspace.renameConfiguredSession(session.id, name: name) }
                    catch { workspace.error = error.localizedDescription }
                }
                .accessibilityAddTraits(.isSelected)
                .help(session.title)
            } else {
                Text(session.title).lineLimit(1)
                    .frame(maxWidth: Style.titleWidth, alignment: .leading)
                    .accessibilityHidden(true)
            }
        }
        .font(Theme.Sidebar.titleFont(selected: selected))
        .padding(.leading, Style.inset)
        .padding(.trailing, Theme.Sidebar.rowSpacing + Style.closeSize + Style.inset)
        .frame(height: Style.height)
        .background {
            let shape = UnevenRoundedRectangle(topLeadingRadius: Style.radius, topTrailingRadius: Style.radius)
            if selected {
                shape.fill(Style.surface)
                    .overlay {
                        shape.strokeBorder(Style.line, lineWidth: 1 / scale)
                            .padding(.bottom, -1 / scale).clipped()
                    }
            } else if hovering {
                shape.fill(Color.primary.opacity(0.04))
            }
        }
        .overlay {
            if !selected {
                SessionTabActivation(title: session.title) {
                    workspace.activateSessionTab(session.id)
                }
            }
        }
        .overlay(alignment: .trailing) {
            if selected || hovering {
                Button {
                    workspace.closeSessionTab(session.id)
                } label: {
                    Image(systemName: "xmark").font(.caption)
                        .frame(width: Style.closeSize, height: Style.closeSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .sessionControlHover()
                .accessibilityLabel("Close tab \(session.title)")
                .help("Close tab")
                .padding(.trailing, Style.inset)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .background {
            if WorkView.openTabTarget != nil {
                Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    WorkView.openTabTarget?(session.id, frame)
                }.allowsHitTesting(false)
            }
        }
    }
}

// Keep native click tracking independent of the SwiftUI label and its hover decoration.
private struct SessionTabActivation: NSViewRepresentable {
    let title: String
    let activate: () -> Void

    final class ActivationButton: NSButton {
        var activate: (() -> Void)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        @objc func selectTab() { activate?() }
    }

    func makeNSView(context: Context) -> ActivationButton {
        let button = ActivationButton(frame: .zero)
        button.isBordered = false
        button.isTransparent = true
        button.target = button
        button.action = #selector(ActivationButton.selectTab)
        return button
    }

    func updateNSView(_ button: ActivationButton, context: Context) {
        button.title = title
        button.toolTip = title
        button.activate = activate
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ActivationButton, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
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
        .frame(maxWidth: Theme.SessionTabs.titleWidth, alignment: .leading)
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
        Text(title).lineLimit(1)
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
            VStack(spacing: Theme.Subtab.underlineSpacing) {
                Text(title)
                    .font(.system(size: Theme.Subtab.labelSize, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Theme.accent : hovered ? Color.primary : Color.secondary)
                Rectangle().fill(selected ? Theme.accent : .clear).frame(height: Theme.Subtab.underlineHeight)
            }
            .fixedSize(horizontal: true, vertical: false)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct SessionEvaluationRowIcons: View {
    let session: String
    @ObservedObject var status: SessionEvaluationCoordinator.SidebarStatus
    let sessionIcon: SidebarRowIcon

    private typealias Design = Theme.Sidebar

    var body: some View {
        let generating = status.generatingSpecification.contains(session)
        let judging = status.judging.contains(session)
        let busy = generating || judging
        let unread = status.unread.contains(session)
        VStack(spacing: Design.stackedIconSpacing) {
            sessionIcon
            if busy || unread {
                let label = indicatorLabel(generating: generating, judging: judging, unread: unread)
                Image(systemName: generating ? "doc.text" : "checklist")
                    .font(.system(size: Design.evaluationIconSize, weight: .semibold))
                    .foregroundStyle(busy ? Design.evaluationRunningTint : Color.secondary)
                    .overlay(alignment: .bottomTrailing) {
                        if unread {
                            Circle()
                                .fill(Design.evaluationUnreadTint)
                                .frame(width: Design.evaluationUnreadSize, height: Design.evaluationUnreadSize)
                                .overlay { Circle().strokeBorder(Design.background, lineWidth: 0.75) }
                                .offset(x: 2, y: 2)
                                .accessibilityHidden(true)
                        }
                    }
                    .accessibilityLabel(label)
                    .help(label)
            }
        }
    }

    private func indicatorLabel(generating: Bool, judging: Bool, unread: Bool) -> LocalizedStringKey {
        if generating {
            return unread ? "Generating specification, unread Evaluation result" : "Generating specification"
        }
        if judging {
            return unread ? "Evaluation running, unread Evaluation result" : "Evaluation running"
        }
        return "Unread Evaluation result"
    }
}

private struct SessionActivityAge: View {
    let date: () -> Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            if let date = date() {
                let format = Date.AnchoredRelativeFormatStyle(
                    anchor: date, presentation: .named, unitsStyle: .abbreviated)
                let reference = context.date.timeIntervalSince(date) < 60 ? date : context.date
                let label = format.format(reference)
                Text(label)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .help(date.formatted(date: .abbreviated, time: .standard))
                    .accessibilityLabel("Last active \(label)")
            }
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

private struct SessionMetadataLayout: Layout {
    struct Cache {
        var row: AnyLayout.Cache
        var column: AnyLayout.Cache
    }

    private let row = AnyLayout(HStackLayout(spacing: 10))
    private let column = AnyLayout(VStackLayout(alignment: .leading, spacing: 6))

    func makeCache(subviews: Subviews) -> Cache {
        Cache(row: row.makeCache(subviews: subviews), column: column.makeCache(subviews: subviews))
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        row.updateCache(&cache.row, subviews: subviews)
        column.updateCache(&cache.column, subviews: subviews)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let ideal = row.sizeThatFits(proposal: ProposedViewSize(width: nil, height: proposal.height),
                                     subviews: subviews, cache: &cache.row)
        if proposal.width.map({ $0 < ideal.width }) == true {
            return column.sizeThatFits(proposal: proposal, subviews: subviews, cache: &cache.column)
        }
        return ideal
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let fixed = ProposedViewSize(width: nil, height: proposal.height)
        let ideal = row.sizeThatFits(proposal: fixed, subviews: subviews, cache: &cache.row)
        if proposal.width.map({ $0 < ideal.width }) == true {
            column.placeSubviews(in: bounds, proposal: proposal, subviews: subviews, cache: &cache.column)
        } else {
            row.placeSubviews(in: bounds, proposal: fixed, subviews: subviews, cache: &cache.row)
        }
    }
}

private struct WorkbenchSessionLayout: Layout {
    let fillsWorkflow: Bool
    private let stack = AnyLayout(VStackLayout(alignment: .leading, spacing: 0))

    static var layoutProperties: LayoutProperties {
        var properties = LayoutProperties()
        properties.stackOrientation = .vertical
        return properties
    }

    func makeCache(subviews: Subviews) -> AnyLayout.Cache {
        stack.makeCache(subviews: subviews)
    }

    func updateCache(_ cache: inout AnyLayout.Cache, subviews: Subviews) {
        stack.updateCache(&cache, subviews: subviews)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout AnyLayout.Cache) -> CGSize {
        if fillsWorkflow, let width = proposal.width, let height = proposal.height,
           width.isFinite, height.isFinite, width > 0, height > 0 {
            return CGSize(width: width, height: height)
        }
        return stack.sizeThatFits(proposal: proposal, subviews: subviews, cache: &cache)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout AnyLayout.Cache) {
        guard fillsWorkflow, let pane = subviews.last else {
            stack.placeSubviews(in: bounds, proposal: proposal, subviews: subviews, cache: &cache)
            return
        }
        let chrome = subviews.dropLast()
        let width = ProposedViewSize(width: bounds.width, height: nil)
        let heights = chrome.map { $0.sizeThatFits(width).height }
        let remaining = bounds.height - heights.reduce(0, +)
        guard remaining > 0 else {
            stack.placeSubviews(in: bounds, proposal: proposal, subviews: subviews, cache: &cache)
            return
        }
        // The headers use their intrinsic heights. Workflow fills the rest.
        var y = bounds.minY
        for (view, height) in zip(chrome, heights) {
            view.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                       proposal: ProposedViewSize(width: bounds.width, height: height))
            y += height
        }
        pane.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                   proposal: ProposedViewSize(width: bounds.width, height: remaining))
    }
}

private struct WorkbenchStatusLayout: Layout {
    let fillsWorkflow: Bool

    static var layoutProperties: LayoutProperties {
        var properties = LayoutProperties()
        properties.stackOrientation = .vertical
        return properties
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let height = proposal.height.flatMap { $0.isFinite ? $0 : nil }
        // The Workflow consumes the remaining finite pane. Defer measuring its
        // view tree until placement supplies the exact area below the status row.
        if fillsWorkflow, let width, let height, height > 0,
           width >= WorkbenchSidebarLayout.inspectorPreferred * 2 {
            return CGSize(width: width, height: height)
        }
        let top = ProposedViewSize(width: width, height: nil)
        let status = subviews[0].sizeThatFits(top)
        let reserved = status.height
        let content = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: height.map { max(0, $0 - reserved) }))
        return CGSize(width: max(status.width, content.width), height: reserved + content.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let top = ProposedViewSize(width: bounds.width, height: nil)
        let status = subviews[0].sizeThatFits(top).height
        let heights = [status, max(0, bounds.height - status)]
        var y = bounds.minY
        for (subview, height) in zip(subviews, heights) {
            subview.place(at: CGPoint(x: bounds.midX, y: y), anchor: .top,
                          proposal: ProposedViewSize(width: bounds.width, height: height))
            y += height
        }
    }
}

private struct SessionInsightView: View {
    fileprivate enum Evidence: String, CaseIterable {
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
    let cache: ProjectionCache
    let open: (Activity) -> Void
    @SessionRemembered("insight.turn") private var selectedEvent: String? = nil
    @State private var inspecting: SessionInsightStatistics.Series?
    @State private var explaining: SessionChartExplanationRequest?
    @SessionRemembered("insight.sessionActivity") private var showSessionActivity = false

    fileprivate struct Projection {
        let groups: [Evidence: [Activity]]
        let choices: [Activity]
        let turnNumbers: [String: Int]
        let defaultEvent: Activity?
        let statistics: SessionInsightStatistics
        let repeated: SessionRepeatedActivity
        let elapsed: SessionElapsedTiming?
        let tools: [Activity]
        let turns: [TurnSpan]
    }

    @MainActor
    final class ProjectionCache {
        private struct Thread: Equatable {
            let id: String
            let directory: String
            let revision: UInt64
        }

        private weak var workspace: Workspace?
        private var root: String?
        private var structureRevision: UInt64?
        private var members: [Thread] = []
        private var latest: Projection?

        fileprivate func resolve(workspace: Workspace, root: String, lanes: [Session],
                                 build: () -> Projection) -> Projection {
            let threads = lanes.map { Thread(id: $0.id, directory: $0.cwd,
                                             revision: workspace.workflowActivityRevision(for: $0.id)) }
            let revision = workspace.workflowStructureRevision
            if self.workspace === workspace, self.root == root, structureRevision == revision,
               members == threads, let latest {
                return latest
            }
            let projection = build()
            self.workspace = workspace
            self.root = root
            structureRevision = revision
            members = threads
            latest = projection
            return projection
        }
    }

    private static func evidence(for activities: [Activity]) -> [Evidence: [Activity]] {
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

    private func project(lanes: [Session]) -> Projection {
        let laneIDs = Set(lanes.map(\.id))
        let activities = lanes.flatMap { workspace.activities(in: $0.id) }
        let sessionTurns = workspace.turns.values.filter { laneIDs.contains($0.thread) }
        let groups = Self.evidence(for: activities)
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
        let directories = Dictionary(uniqueKeysWithValues: lanes.map { ($0.id, $0.cwd) })
        let statistics = SessionInsightStatistics(hooks: groups[.hooks, default: []], commands: commands,
                                                   skillEvents: groups[.skills, default: []],
                                                   changes: groups[.changes, default: []],
                                                   generated: groups[.artifacts, default: []], directories: directories)
        let tools = activities.filter(\.isToolCall)
        let elapsed = SessionElapsedTiming(turns: sessionTurns, activities: tools,
            requests: workspace.requests.values.filter { laneIDs.contains($0.thread) })
        return Projection(groups: groups, choices: choices, turnNumbers: turnNumbers,
                          defaultEvent: replies.first { $0.thread == session && !$0.turn.isEmpty } ?? choices.first,
                          statistics: statistics, repeated: SessionRepeatedActivity(commands: commands),
                          elapsed: elapsed, tools: tools, turns: sessionTurns)
    }

    var body: some View {
        let lanes = workspace.lanes(session).map(\.session)
        let projection = cache.resolve(workspace: workspace, root: session, lanes: lanes) { project(lanes: lanes) }
        let selected = selectedEvent.flatMap(workspace.workflowActivity) ?? projection.defaultEvent
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if let root = workspace.sessions[session] {
                    SessionRuntimeSummary(session: root)
                }
                SessionTokenBreakdown(lanes: lanes, root: session, usage: workspace.usage)
                SessionElapsedTimingCard(timing: projection.elapsed) { source in
                    switch source {
                    case .tool(let activity): open(activity)
                    case .request(let request):
                        workspace.closeWorkflowTurn()
                        workspace.revealWorkflowRequest(request)
                    }
                }
                SessionInsightDashboard(workspace: workspace, statistics: projection.statistics,
                                        tools: projection.tools,
                                        agents: Array(lanes.dropFirst()), turns: projection.turns, open: open)
                SessionRepeatedActivityCard(statistics: projection.repeated, open: open)
                VStack(alignment: .leading, spacing: 12) {
                    Text("Turn review").font(.headline).accessibilityAddTraits(.isHeader)
                    if let selected {
                        let title = turnTitle(selected, numbers: projection.turnNumbers)
                        SessionTurnJudgePanel(workspace: workspace, judgments: judgments, event: selected,
                                              title: title, open: open,
                                              turnPicker: AnyView(turnPicker(title, choices: projection.choices, numbers: projection.turnNumbers)),
                                              activityChart: AnyView(activityChart(projection.groups, turn: SessionInsightTurn(selected))))
                            .environment(\.sessionViewScope, "insight/turn/" + selected.turn)
                            .id(SessionInsightTurn(selected))
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("No recorded turns", systemImage: "circle.dashed").foregroundStyle(.secondary)
                            activityChart(projection.groups, turn: nil)
                        }
                    }
                }
            }
            .rememberSessionScroll("insight")
        }
        .padding(16)
        .sessionInsightSheets(workspace: workspace, explaining: $explaining, inspecting: $inspecting, open: open)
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
