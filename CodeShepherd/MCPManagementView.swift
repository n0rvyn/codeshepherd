import SwiftUI

struct MCPManagementView: View {
    @ObservedObject var workspace: Workspace
    @State private var inventory: [ConfiguredMCPServer] = []
    @State private var checks: [String: MCPConnectionCheck] = [:]
    @State private var testing: String?
    @State private var loading = false
    @State private var registering = false
    @State private var error: String?
    @State private var notice: String?

    var body: some View {
        GroupBox("MCP Servers") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Spacer()
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await reload() } }
                    Button("Register Server…", systemImage: "plus") { registering = true }
                }
                .disabled(!workspace.connected || loading || testing != nil)
                if loading {
                    ProgressView().controlSize(.small)
                } else if !workspace.connected {
                    Text("Connect to Codex to view MCP servers.").foregroundStyle(.secondary)
                } else if inventory.isEmpty, error == nil {
                    Text("No MCP servers configured").foregroundStyle(.secondary)
                }
                ForEach(inventory) { server in
                    Divider()
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(server.id).font(.headline)
                            Text(server.transport + (server.enabled ? "" : " · Disabled"))
                                .font(.caption).foregroundStyle(.secondary)
                            if let check = checks[server.id] {
                                Text(check.status + " · " + check.authentication +
                                     (check.toolCount.map { " · \($0.formatted()) tools" } ?? ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if testing == server.id { ProgressView().controlSize(.small) }
                        Button("Test Connection") { Task { await test(server.id) } }
                            .disabled(!workspace.connected || !server.enabled || loading || testing != nil)
                            .help("Ask Codex to initialize this server and discover its tools.")
                    }
                }
                if let notice { Text(notice).foregroundStyle(.secondary) }
                if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
        .task(id: workspace.connected) {
            inventory = []
            checks = [:]
            notice = nil
            error = nil
            if workspace.connected { await reload() }
        }
        .sheet(isPresented: $registering) {
            MCPRegistrationView(workspace: workspace) {
                registering = false
                Task {
                    await reload()
                    notice = "Registration verified by Codex."
                }
            }
        }
    }

    private func reload() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            let servers = try await workspace.readMCPServers()
            guard !Task.isCancelled else { return }
            inventory = servers
            checks = [:]
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    private func test(_ name: String) async {
        testing = name
        error = nil
        checks[name] = nil
        defer { testing = nil }
        do { checks[name] = try await workspace.testMCPConnection(name) }
        catch { self.error = error.localizedDescription }
    }
}

private struct MCPRegistrationView: View {
    @ObservedObject var workspace: Workspace
    let didRegister: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var destination = ""
    @State private var arguments = ""
    @State private var bearerVariable = ""
    @State private var transport: MCPRegistration.Transport = .http
    @State private var enabled = false
    @State private var review: MCPRegistrationReview?
    @State private var working = false
    @State private var saveAttempted = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(review == nil ? "Register MCP Server" : "Review MCP Registration").font(.title2.bold())
            if let review { changes(review) } else { fields }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            HStack {
                Button(saveAttempted ? "Close" : "Cancel", role: .cancel) { dismiss() }
                if review != nil && !saveAttempted {
                    Button("Back") { review = nil; error = nil }
                }
                Spacer()
                if working { ProgressView().controlSize(.small) }
                if let review {
                    Button("Confirm and Register") { Task { await apply(review) } }
                        .disabled(saveAttempted)
                } else {
                    Button("Review Changes…") { Task { await prepareReview() } }
                        .disabled(name.isEmpty || destination.isEmpty)
                }
            }.disabled(working)
        }
        .padding(22)
        .frame(width: 570)
        .interactiveDismissDisabled(working)
    }

    private var fields: some View {
        Form {
            TextField("Server Name", text: $name)
            Picker("Transport", selection: $transport) {
                ForEach(MCPRegistration.Transport.allCases, id: \.self) { Text($0.rawValue) }
            }
            if transport == .http {
                TextField("Endpoint", text: $destination, prompt: Text("https://example.com/mcp"))
                TextField("Bearer Token Environment Variable", text: $bearerVariable)
            } else {
                TextField("Executable Path", text: $destination)
                LabeledContent("Arguments, one per line") {
                    TextEditor(text: $arguments).font(.body.monospaced()).frame(height: 65)
                        .border(.quaternary)
                }
            }
            Toggle("Enable after registration", isOn: $enabled)
        }
        .formStyle(.columns)
        .disabled(working)
    }

    private func changes(_ review: MCPRegistrationReview) -> some View {
        let item = review.registration
        return VStack(alignment: .leading, spacing: 9) {
            LabeledContent("File", value: review.file)
            LabeledContent("Server", value: item.name)
            LabeledContent("Change", value: "Absent → \(item.enabled ? "Enabled" : "Disabled")")
            LabeledContent(item.transport.rawValue, value: item.destination)
            if let variable = item.bearerVariable { LabeledContent("Bearer Token Environment Variable", value: variable) }
            if !item.arguments.isEmpty {
                ForEach(item.arguments.indices, id: \.self) { index in
                    LabeledContent("Argument \(index + 1)", value: item.arguments[index].debugDescription)
                }
            }
            Text("Codex reloads MCP settings in loaded sessions. Enabled servers can start after reload.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .textSelection(.enabled)
    }

    private func prepareReview() async {
        working = true
        error = nil
        defer { working = false }
        do {
            let draft = try MCPRegistration(name: name, transport: transport, destination: destination,
                                            arguments: arguments, bearerVariable: bearerVariable, enabled: enabled)
            review = try await workspace.reviewMCPRegistration(draft)
        } catch { self.error = error.localizedDescription }
    }

    private func apply(_ review: MCPRegistrationReview) async {
        working = true
        saveAttempted = true
        error = nil
        defer { working = false }
        do {
            try await workspace.registerMCPServer(review)
            didRegister()
        } catch { self.error = error.localizedDescription }
    }
}
