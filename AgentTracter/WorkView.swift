import SwiftUI
import UniformTypeIdentifiers

struct WorkView: View {
    @ObservedObject var workspace: Workspace
    @State private var dialog: Compose?
    @State private var prompt = ""
    @State private var directory = FileManager.default.homeDirectoryForCurrentUser.path
    @State private var sessionInput: Workspace.SessionInput = .task
    @State private var choosingDirectory = false
    @State private var confirmStop = false
    @State private var reviewTarget = "Working tree"
    @State private var reviewReference = ""
    @State private var showReviewSheet = false
    @State private var runTab: RunsView.Tab = .templates
    @State private var selectedRunRecord: UUID?
    @State private var selectedEval: UUID?
    @State private var showingSessions = false
    @State private var availableEvidence: [SourceEvidence] = []
    @State private var sharedEvidence: Set<UUID> = []

    enum Module: String, CaseIterable {
        case observability = "Observability", finops = "FinOps", security = "Security"
        case evaluation = "Evaluation", multiAgent = "Multi-Agent", configuration = "Agent Configuration"

        var destination: Workspace.Page {
            switch self {
            case .observability: .work
            case .finops: .finops
            case .security: .security
            case .evaluation: .evals
            case .multiAgent: .runs
            case .configuration: .setup
            }
        }

        var icon: String {
            switch self {
            case .observability: "chart.bar.xaxis"
            case .finops: "chart.pie"
            case .security: "shield"
            case .evaluation: "checkmark.seal"
            case .multiAgent: "point.3.connected.trianglepath.dotted"
            case .configuration: "gearshape"
            }
        }

        func contains(_ page: Workspace.Page) -> Bool {
            page == destination || (self == .observability && page == .insights) ||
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
        HStack(spacing: 0) {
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
        .tint(Theme.accent)
        .sheet(item: $dialog) { mode in compose(mode) }
        .sheet(isPresented: $showReviewSheet) { reviewSheet }
        .sheet(isPresented: $workspace.showingCommandPalette) { CommandPalette(workspace: workspace) }
        .confirmationDialog("Stop this turn?", isPresented: $confirmStop) {
            if let id = workspace.selectedSession {
                Button("Stop turn", role: .destructive) { Task { await workspace.stop(id) } }
            }
        }
        .alert("AgentTracter", isPresented: Binding(
            get: { workspace.error != nil }, set: { if !$0 { workspace.error = nil } }
        )) {
            Button("OK") { workspace.error = nil }
        } message: {
            Text(workspace.error ?? "")
        }
    }

    private var secondaryPage: AnyView {
        switch workspace.page {
        case .insights: AnyView(observability)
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
                Text("AgentTracter").font(.title3.bold())
                Spacer(minLength: 0)
            }
            .padding([.horizontal, .top], 17)
            .padding(.bottom, 15)

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Module.allCases, id: \.self) { module in
                        sideRow(module.rawValue, icon: module.icon, selected: module.contains(workspace.page),
                                notice: module == .finops ? workspace.executionNoticeCount : 0) {
                            if !module.contains(workspace.page) { workspace.page = module.destination }
                        }
                    }
                    Divider().padding(.vertical, 12)

                    HStack {
                        Text("Needs you").font(.headline)
                        Spacer()
                        if !workspace.pending.isEmpty {
                            Text(workspace.pending.count, format: .number)
                                .font(.caption.monospacedDigit().bold())
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Color.orange.opacity(0.17), in: RoundedRectangle(cornerRadius: 5))
                                .foregroundStyle(.primary)
                        }
                    }
                    .padding(.horizontal, 8)
                    if workspace.pending.isEmpty {
                        Text(workspace.connected ? "You’re all caught up" : "Live requests unavailable")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .padding(.horizontal, 8).padding(.vertical, 7)
                    }
                    ForEach(workspace.pending) { request in
                        sideRow(workspace.sessions[request.thread]?.alias ??
                                workspace.sessions[workspace.root(for: request.thread)]?.title ?? "Codex session",
                                detail: request.title, icon: request.questions.isEmpty ? "exclamationmark.triangle" : "text.bubble",
                                selected: workspace.selectedRequest == request.id, attention: true,
                                showArrow: true) { workspace.select(request) }
                    }

                }
                .padding(.horizontal, 11)
            }
        }
        .frame(width: 231)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var observability: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Observability").font(.title3.bold())
                Spacer()
                observabilityControls
            }.padding(.horizontal, 16).padding(.vertical, 9)
            Divider()
            InsightsView(workspace: workspace, telemetry: workspace.telemetry)
        }
    }

    private var observabilityControls: some View {
        HStack {
            Picker("Observability section", selection: $workspace.page) {
                Text("Sessions").tag(Workspace.Page.work)
                Text("Insights").tag(Workspace.Page.insights)
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
            if workspace.page == .work {
                Button("Browse Sessions", systemImage: "list.bullet") { showingSessions.toggle() }
                    .popover(isPresented: $showingSessions, arrowEdge: .bottom) { sessionBrowser }
            }
        }
    }

    private var sessionBrowser: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Sessions").font(.headline)
                Spacer()
                Button("New Session", systemImage: "plus") {
                    showingSessions = false
                    if let selected = workspace.selected, !selected.cwd.isEmpty { directory = selected.cwd }
                    prompt = ""
                    sessionInput = .task
                    sharedEvidence.removeAll()
                    dialog = .newSession
                }.disabled(workspace.startingSession)
            }
            TextField("Find sessions", text: $workspace.query).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(workspace.roots) { session in
                        sideRow(session.title, icon: session.status == "active" ? "circle.fill" : "text.alignleft",
                                selected: workspace.selectedSession == session.id, active: session.status == "active") {
                            showingSessions = false
                            Task { await workspace.select(session.id) }
                        }
                    }
                    if workspace.connected && workspace.historyCursor != nil {
                        Button("Load more") { Task { await workspace.loadSessions(more: true) } }
                            .buttonStyle(.link).padding(8)
                    }
                }
            }
        }.padding(14).frame(width: 330, height: 460)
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

    private func sideRow(_ title: String, detail: String? = nil, icon: String,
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

    private var work: some View {
        VStack(spacing: 0) {
            HStack {
                if !workspace.connected {
                    Label(workspace.connecting && workspace.lastRefreshed == nil ? "Connecting to Codex" : "Offline",
                          systemImage: "bolt.horizontal")
                    if let date = workspace.lastRefreshed {
                        Text("Last updated \(date.formatted(.dateTime.month().day().hour().minute()))")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("Observability").fontWeight(.semibold)
                }
                Spacer()
            }
            .font(.callout).padding()
            .overlay(alignment: .trailing) { observabilityControls.padding(.trailing, 16) }
            if let session = workspace.selected {
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        header(session)
                        tabs(session)
                        Divider()
                        switch workspace.pane {
                        case .workflow: WorkflowView(workspace: workspace, root: session.id)
                        case .changes: changes(session.id)
                        case .review: review(session.id)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    if workspace.pane == .workflow {
                        Divider()
                        InspectorView(workspace: workspace)
                            .frame(width: 304)
                    }
                }
            } else {
                ContentUnavailableView {
                    Label(workspace.sessions.isEmpty ? "No sessions yet" : "Choose a session",
                          systemImage: "rectangle.split.3x1")
                } description: {
                    if workspace.startingSession { ProgressView("Starting session") }
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    private func header(_ session: Session) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text(session.title).font(.system(size: 28, weight: .bold)).lineLimit(2)
                if !session.cwd.isEmpty {
                    Text(URL(fileURLWithPath: session.cwd).lastPathComponent)
                        .font(.subheadline).foregroundStyle(.secondary)
                        .help(session.cwd)
                }
                if let count = workspace.usage[session.id]?.object("total")?.number("totalTokens") {
                    Text(count.formatted(.number.precision(.fractionLength(0))) + " tokens")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            let status = workspace.status(session)
            StatusBadge(title: status, tint: status == "Running" ? .green
                        : status == "Needs you" || status.hasPrefix("Awaiting") ? .orange : .gray)
            Spacer(minLength: 4)
            if workspace.liveTurns[session.id] != nil {
                Button("Steer", systemImage: "slider.horizontal.3") { prompt = ""; dialog = .steer }
                    .buttonStyle(.bordered)
                Button("Stop", systemImage: "stop.fill") { confirmStop = true }
                    .buttonStyle(PrimaryButtonStyle())
            } else {
                Button("Resume", systemImage: "play") { prompt = ""; dialog = .resume }
                    .buttonStyle(.bordered)
                Button("Fork", systemImage: "arrow.branch") { Task { await workspace.fork(session.id) } }
                    .buttonStyle(.bordered)
            }
        }.padding(23)
        .disabled(!workspace.connected)
    }

    private func tabs(_ session: Session) -> some View {
        let count = workspace.changeCount(for: session.id)
        return HStack(spacing: 23) {
            ForEach(Workspace.Pane.allCases, id: \.self) { pane in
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
            Spacer()
        }
        .padding(.horizontal, 24)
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
                HStack {
                    TextField("Project folder", text: $directory).textFieldStyle(.roundedBorder)
                    Button("Choose Folder…") { choosingDirectory = true }
                }
                Picker("Start with", selection: $sessionInput) {
                    ForEach(Workspace.SessionInput.allCases, id: \.self) { input in
                        Text(input.rawValue).tag(input)
                    }
                }.pickerStyle(.segmented)
                if !availableEvidence.isEmpty {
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
            Text(mode == .newSession ? sessionInput.rawValue : "Message")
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
                    let evidence = sharedEvidence
                    let id = workspace.selectedSession
                    let active = id.flatMap { workspace.liveTurns[$0] }
                    if mode != .newSession { dialog = nil }
                    Task {
                        if mode == .newSession {
                            if await workspace.newSession(cwd: cwd, prompt: input, input: submission, evidence: evidence) { dialog = nil }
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
