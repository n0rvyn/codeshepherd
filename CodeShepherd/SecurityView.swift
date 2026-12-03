import SwiftUI

struct SecurityView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var operations: OperationsCoordinator
    @State private var events: [SecurityAuditEvent] = []
    @State private var selected: UUID?
    @State private var category: SecurityAuditEvent.SensitiveCategory?
    @State private var error: String?
    @State private var showingSources = false
    @State private var openingSources = false
    @State private var sourceLibrary = EvidenceLibrary()
    @State private var mcpPresentation: MCPPresentation?
    @State private var openingMCP = false

    private struct MCPPresentation: Identifiable {
        let id = UUID()
        let current: MCPIntegritySnapshot?
        let baseline: MCPIntegritySnapshot?
    }

    private struct Request: Identifiable {
        let latest: SecurityAuditEvent
        let events: [SecurityAuditEvent]
        var id: UUID { latest.receipt }
    }

    private var requests: [Request] {
        var groups = Dictionary(grouping: events, by: \.receipt)
        return events.compactMap { event in
            guard let reverse = groups.removeValue(forKey: event.receipt) else { return nil }
            return Request(latest: event, events: reverse.reversed())
        }
    }

    var body: some View {
        let allRequests = requests
        let visible = category.map { category in
            allRequests.filter { $0.events.contains { $0.sensitiveCategories?.contains(category) == true } }
        } ?? allRequests
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Security").font(.largeTitle.bold())
                Spacer()
                Button("MCP Tool Integrity…") { Task { await openMCP() } }.disabled(openingMCP)
                Button("Source Evidence…") { Task { await openSources() } }.disabled(openingSources)
            }.padding(24)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary).padding(.horizontal, 24).padding(.bottom, 12)
            }
            Picker("Sensitive category", selection: $category) {
                Text("All categories").tag(nil as SecurityAuditEvent.SensitiveCategory?)
                ForEach(SecurityAuditEvent.SensitiveCategory.allCases) { value in
                    Text(value.title).tag(Optional(value))
                }
            }
            .fixedSize()
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
            Divider()
            if visible.isEmpty {
                ContentUnavailableView(allRequests.isEmpty ? "No approval activity yet" : "No matching approvals",
                                       systemImage: "shield")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    Table(visible, selection: $selected) {
                        TableColumn("Request") { request in Text(request.latest.requestTitle) }
                        TableColumn("Session") { request in
                            if let thread = request.latest.thread {
                                Text(workspace.sessions[thread]?.title ?? thread).lineLimit(1)
                            } else {
                                Text("Unavailable").foregroundStyle(.secondary)
                            }
                        }
                        TableColumn("Last event") { request in Text(request.latest.phase.title) }
                        TableColumn("Time") { request in
                            Text(request.latest.time, format: .dateTime.month().day().hour().minute())
                        }
                    }.frame(minWidth: 375)
                    if let request = visible.first(where: { $0.id == selected }) {
                        inspector(request)
                    } else {
                        ContentUnavailableView("Select an approval", systemImage: "hand.raised")
                            .frame(minWidth: 275, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .task(id: operations.securityAuditRevision) {
            do {
                let result = try await operations.securityAudit()
                guard !Task.isCancelled else { return }
                events = result
                if selected == nil { selected = workspace.auditFocus?.receipt }
                error = nil
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        .onChange(of: category) {
            if !visible.contains(where: { $0.id == selected }) { selected = nil }
        }
        .onChange(of: workspace.auditFocus) { _, focus in
            category = nil
            selected = focus?.receipt
        }
        .sheet(isPresented: $showingSources) {
            SourceEvidenceView(operations: operations, workspace: workspace, library: sourceLibrary)
        }
        .sheet(item: $mcpPresentation) { value in
            MCPIntegrityView(workspace: workspace, operations: operations, current: value.current, baseline: value.baseline)
        }
    }

    private func openMCP() async {
        openingMCP = true
        defer { openingMCP = false }
        do {
            let current = try await operations.lastMCPCheck(scope: workspace.mcpIntegrityScope(thread: nil))
            let baseline: MCPIntegritySnapshot?
            if let current { baseline = try await operations.mcpBaseline(current.scope) }
            else { baseline = nil }
            mcpPresentation = MCPPresentation(current: current, baseline: baseline)
        } catch { self.error = error.localizedDescription }
    }

    private func openSources() async {
        openingSources = true
        defer { openingSources = false }
        do {
            sourceLibrary = try await operations.evidenceLibrary()
            showingSources = true
        } catch { self.error = error.localizedDescription }
    }

    private func inspector(_ request: Request) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(request.latest.requestTitle).font(.title2.bold())
                if let live = workspace.pending.first(where: { $0.receipt == request.id }) {
                    Button("Open Approval") { workspace.select(live) }
                } else if let thread = request.latest.thread {
                    Button("Open Session") { Task { await workspace.openTelemetrySession(thread) } }
                }
                Divider()
                ForEach(request.events) { event in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(event.phase.title).font(.headline)
                        if let decision = event.decision { Text(decision.title) }
                        if let grant = event.grant {
                            Text(grant.capabilities.map(\.title).joined(separator: " · "))
                            if let duration = grant.duration { Text(duration.title).foregroundStyle(.secondary) }
                        }
                        if let categories = event.sensitiveCategories, !categories.isEmpty {
                            LabeledContent("Sensitive categories", value: categories.map(\.title).joined(separator: " · "))
                                .font(.caption)
                        }
                        Text(event.time, format: .dateTime.month().day().hour().minute().second())
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(minWidth: 275, idealWidth: 330)
    }
}
