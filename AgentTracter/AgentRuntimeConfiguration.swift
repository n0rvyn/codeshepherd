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
