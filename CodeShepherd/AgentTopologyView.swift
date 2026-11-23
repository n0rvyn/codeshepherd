import SwiftUI

struct AgentTopologyView: View {
    @ObservedObject var workspace: Workspace
    @State private var root: String?
    @State private var selected: String?
    @State private var loading = false

    private struct Refresh: Hashable {
        let root: String?
        let online: Bool
    }

    var body: some View {
        let lanes = root.map(workspace.lanes) ?? []
        VStack(spacing: 0) {
            HStack {
                Picker("Session", selection: Binding(get: { root }, set: { changed in
                    workspace.clearAgentFocus()
                    root = changed
                    selected = changed
                })) {
                    Text("Select").tag(nil as String?)
                    ForEach(workspace.topologyRoots) { session in
                        Text(agentName(session)).tag(Optional(session.id))
                    }
                }.frame(maxWidth: 420)
                if loading { ProgressView().controlSize(.small) }
                Spacer()
                if workspace.connected && workspace.historyCursor != nil {
                    Button("Load More Sessions") { Task { await workspace.loadSessions(more: true) } }
                }
            }.padding(12)
            Divider()
            HSplitView {
                List(selection: $selected) {
                    ForEach(lanes, id: \.session.id) { lane in
                        node(lane.session, depth: lane.depth).tag(lane.session.id)
                    }
                }
                .frame(minWidth: 220, idealWidth: 285, maxWidth: 365, maxHeight: .infinity)
                Group {
                    if let agent = lanes.first(where: { $0.session.id == selected })?.session {
                        detail(agent, lanes: lanes.map(\.session))
                    } else {
                        ContentUnavailableView(root == nil ? "Select a session" : "Select an agent",
                                               systemImage: "point.3.connected.trianglepath.dotted")
                    }
                }
                .frame(minWidth: 390, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            await workspace.restoreSavedData()
            selectRoot()
        }
        .onChange(of: workspace.topologyRoots.map(\.id)) { selectRoot() }
        .onChange(of: workspace.agentFocus) { selectRoot() }
        .task(id: Refresh(root: root, online: workspace.connected)) {
            guard let root else { return }
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            await workspace.loadAgentTopology(root)
        }
    }

    private func selectRoot() {
        let roots = workspace.topologyRoots
        if let focused = workspace.agentFocus, workspace.sessions[focused] != nil {
            root = workspace.root(for: focused)
            selected = focused
            return
        }
        guard !roots.contains(where: { $0.id == root }) else { return }
        let selectedRoot = workspace.selectedSession.map(workspace.root)
        root = roots.first(where: { $0.id == selectedRoot })?.id ?? roots.first?.id
        selected = root
    }

    private func node(_ session: Session, depth: Int) -> some View {
        let state = topologyStatus(session)
        return HStack(spacing: 8) {
            Image(systemName: depth == 0 ? "person.crop.circle" : "arrow.turn.down.right")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(agentName(session)).font(.callout.weight(.semibold)).lineLimit(1)
                Text(state).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.leading, min(CGFloat(depth) * 13, 65))
        .padding(.vertical, 3)
        .accessibilityLabel(agentName(session) + ", " + state)
    }

    private func detail(_ session: Session, lanes: [Session]) -> some View {
        let selectedID = session.id
        let approvals = workspace.pending.filter { $0.thread == selectedID }
        let handoffs = lanes.flatMap { workspace.activities(in: $0.id) }.filter { activity in
            guard let handoff = activity.delegation else { return false }
            return handoff.sender == selectedID || handoff.recipients.contains { $0.thread == selectedID }
        }.sorted { ($0.timelineDate, $0.id) > ($1.timelineDate, $1.id) }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                Text(agentName(session)).font(.title2.bold()).lineLimit(1)
                LabeledContent("Status", value: topologyStatus(session))
                if let parent = session.parent {
                    LabeledContent("Parent", value: name(parent)).lineLimit(1)
                }
                LabeledContent("Session ID", value: session.id).textSelection(.enabled)
                Button("Open Session", systemImage: "arrow.up.right") {
                    Task { await workspace.select(selectedID) }
                }
                if !approvals.isEmpty {
                    Divider()
                    Text("Needs You").font(.headline)
                    ForEach(approvals) { request in
                        Button(request.title, systemImage: "exclamationmark.triangle") {
                            workspace.select(request)
                        }
                    }
                }
                if session.parent != nil,
                   let response = workspace.activity(for: selectedID).last(where: { $0.messagePhase == "final_answer" && $0.finished != nil }),
                   let text = response.detail {
                    Divider()
                    Text("Final Response").font(.headline)
                    Text(EvaluationPrivacy.redact(text)).textSelection(.enabled)
                }
                Divider()
                Text("Handoffs").font(.headline)
                if handoffs.isEmpty {
                    Text("No handoffs in the available history.").foregroundStyle(.secondary)
                } else {
                    ForEach(handoffs) { activity in
                        if let handoff = activity.delegation { handoffCard(handoff, activity: activity) }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private func handoffCard(_ handoff: AgentHandoff, activity: Activity) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(handoff.tool.title).font(.headline)
                    Spacer()
                    if let result = activity.result { Text(result.capitalized).foregroundStyle(.secondary) }
                }
                LabeledContent(activity.kind == "subAgentActivity" ? "Reported By" : "From",
                               value: name(handoff.sender)).lineLimit(1)
                ForEach(handoff.recipients) { recipient in
                    LabeledContent("To", value: name(recipient.thread))
                    if let status = recipient.status {
                        LabeledContent("Reported Status", value: status.capitalized)
                    }
                    if let model = recipient.model { LabeledContent("Model", value: model) }
                    if let effort = recipient.effort { LabeledContent("Reasoning Effort", value: effort) }
                    if let message = recipient.message, !message.isEmpty {
                        Text(message).textSelection(.enabled)
                    }
                }
                if activity.kind != "subAgentActivity", let prompt = activity.detail, !prompt.isEmpty {
                    DisclosureGroup("Sent Prompt") { Text(EvaluationPrivacy.redact(prompt)).textSelection(.enabled) }
                }
                Button("Open Handoff in Workflow", systemImage: "arrow.up.right") {
                    Task {
                        await workspace.select(activity.thread)
                        workspace.select(activity)
                    }
                }.buttonStyle(.link)
            }
            .padding(6)
        }
    }

    private func agentName(_ session: Session) -> String {
        session.alias ?? session.title.split(whereSeparator: \.isNewline).first.map(String.init) ?? session.title
    }

    private func topologyStatus(_ session: Session) -> String {
        let status = workspace.status(session)
        guard status == "History", let last = workspace.turns.values.lazy.filter({ $0.thread == session.id }).max(by: {
            ($0.finished ?? $0.started ?? .distantPast, $0.id) < ($1.finished ?? $1.started ?? .distantPast, $1.id)
        }) else { return status }
        switch last.status {
        case "completed": return "Last turn completed"
        case "failed": return "Last turn failed"
        case "interrupted": return "Last turn interrupted"
        default: return status
        }
    }

    private func name(_ id: String) -> String {
        workspace.sessions[id].map(agentName) ?? id
    }
}
