import SwiftUI

struct MCPIntegrityView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var workspace: Workspace
    let operations: OperationsCoordinator

    @State var current: MCPIntegritySnapshot?
    @State var baseline: MCPIntegritySnapshot?
    @State private var thread: String?
    @State private var selected: MCPIntegrityDifference.ID?
    @State private var busy = false
    @State private var confirming = false
    @State private var error: String?

    private var scope: MCPIntegrityScope? { workspace.mcpIntegrityScope(thread: thread) }
    private var differences: [MCPIntegrityDifference] {
        current.map { MCPIntegrityDifference.compare($0, baseline: baseline) } ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("MCP Tool Integrity").font(.title2.bold())
                Spacer()
                Button("Check Tools") { Task { await check() } }.disabled(busy || scope == nil)
                Button("Approve Baseline…") { confirming = true }
                    .disabled(busy || current?.canApprove != true || current?.scope != scope || current?.id == baseline?.id)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(16)
            Divider()
            HStack(spacing: 15) {
                Picker("Scope", selection: $thread) {
                    Text("Server configuration").tag(nil as String?)
                    if let thread, !workspace.mcpLoadedSessions.contains(where: { $0.id == thread }) {
                        Text("Last selected session").tag(Optional(thread))
                    }
                    ForEach(workspace.mcpLoadedSessions) { session in Text(session.title).tag(Optional(session.id)) }
                }.fixedSize().disabled(busy || !workspace.connected)
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                if let current {
                    Text("Checked \(current.time.formatted(date: .abbreviated, time: .shortened))")
                        .foregroundStyle(.secondary)
                }
                if let baseline {
                    Text("Baseline \(baseline.time.formatted(date: .abbreviated, time: .shortened))")
                        .foregroundStyle(.secondary)
                }
            }.padding(12)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary).padding([.horizontal, .bottom], 12)
            }
            if let current, scope == nil {
                Label(current.scope.connection, systemImage: "clock.arrow.circlepath")
                    .foregroundStyle(.secondary).padding([.horizontal, .bottom], 12)
            }
            Divider()
            if differences.isEmpty {
                ContentUnavailableView(current == nil ? "Check the MCP tool inventory" : "No MCP tools in this scope",
                                       systemImage: "checkmark.shield")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    Table(differences, selection: $selected) {
                        TableColumn("Server") { Text($0.id.server) }
                        TableColumn("Tool") { Text($0.id.tool ?? "—") }
                        TableColumn("Status") { row in
                            Text(row.status.title).foregroundStyle(row.status == .unchanged ? Color.secondary : Color.primary)
                        }.width(148)
                    }.frame(minWidth: 410)
                    if let row = differences.first(where: { $0.id == selected }) {
                        detail(row)
                    } else {
                        ContentUnavailableView("Select a tool or server", systemImage: "checkmark.shield")
                            .frame(minWidth: 265, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .frame(width: 855, height: 540).background(.background)
        .confirmationDialog("Approve this tool inventory?", isPresented: $confirming) {
            Button("Approve Baseline") { Task { await approve() } }
        } message: {
            Text("Future checks for this scope will compare against the displayed definitions.")
        }
        .onChange(of: scope) {
            Task { await restore() }
        }
    }

    private func detail(_ row: MCPIntegrityDifference) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(row.id.tool ?? row.id.server).font(.title3.bold())
                Text(row.status.title).foregroundStyle(.secondary)
                if let status = current?.servers[row.id.server]?.authentication {
                    LabeledContent("Authentication", value: authentication(status))
                }
                if !row.fields.isEmpty {
                    Text("Changed fields").font(.headline)
                    ForEach(row.fields, id: \.self) { Text($0) }
                }
                if let hash = row.digest {
                    Text("Definition SHA-256").font(.caption).foregroundStyle(.secondary)
                    code(hash)
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(minWidth: 265, idealWidth: 300)
    }

    private func authentication(_ status: String) -> String {
        switch status {
        case "unsupported": "No authentication reported"
        case "notLoggedIn": "Signed out"
        case "bearerToken": "Bearer token"
        case "oAuth": "OAuth"
        default: "Unknown"
        }
    }

    private func check() async {
        busy = true
        defer { busy = false }
        error = nil
        do {
            let value = try await operations.checkMCPIntegrity(thread: thread)
            guard value.scope == scope else { throw MCPIntegrityError.connectionChanged }
            let prior = try await operations.mcpBaseline(value.scope)
            guard value.scope == scope else { throw MCPIntegrityError.connectionChanged }
            current = value
            baseline = prior
            selected = nil
        } catch { self.error = error.localizedDescription }
    }

    private func restore() async {
        let target = scope
        do {
            let value = try await operations.lastMCPCheck(scope: target)
            let approved: MCPIntegritySnapshot?
            if let value { approved = try await operations.mcpBaseline(value.scope) }
            else { approved = nil }
            guard scope == target else { return }
            current = value
            baseline = approved
            selected = nil
        } catch { self.error = error.localizedDescription }
    }

    private func approve() async {
        guard let current, current.scope == scope else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            try await operations.approveMCPBaseline(current)
            if current.scope == scope { baseline = current }
        } catch { self.error = error.localizedDescription }
    }
}
