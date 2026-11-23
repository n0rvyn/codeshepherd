import SwiftUI

struct FinOpsAttributionView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var workspace: Workspace
    let operations: OperationsCoordinator
    @State var records: [FinOpsAttribution]
    let observedThreads: Set<String>

    @State private var selected: String?
    @State private var draft: FinOpsAttribution?
    @State private var search = ""
    @State private var saving = false
    @State private var saved = false
    @State private var error: String?

    private var sessionIDs: [String] {
        Set(workspace.sessions.keys).union(observedThreads).union(records.map(\.session))
            .filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) ||
                title($0).localizedCaseInsensitiveContains(search) }
            .sorted {
                let ordering = title($0).localizedStandardCompare(title($1))
                return ordering == .orderedSame ? $0 < $1 : ordering == .orderedAscending
            }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Attribution").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(16)
            Divider()
            HSplitView {
                VStack(spacing: 0) {
                    TextField("Search sessions", text: $search).textFieldStyle(.roundedBorder).padding(10)
                    List(sessionIDs, id: \.self, selection: $selected) { id in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(title(id)).lineLimit(1)
                            if let labels = records.first(where: { $0.session == id }), !labels.project.isEmpty {
                                Text(labels.project).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }.tag(id)
                    }.listStyle(.sidebar)
                }.frame(minWidth: 210, idealWidth: 230, maxWidth: 280)
                    .disabled(saving)
                if let input = Binding($draft) {
                    editor(input)
                } else {
                    ContentUnavailableView("Select a session", systemImage: "tag")
                        .frame(minWidth: 415, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }.frame(width: 740, height: 510).background(.background)
        .onChange(of: selected) { _, id in
            draft = id.map(labels)
            saved = false
            error = nil
        }
    }

    private func editor(_ input: Binding<FinOpsAttribution>) -> some View {
        let value = input.wrappedValue
        return VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    TextField("Agent", text: input.agent)
                    TextField("Project", text: input.project)
                    TextField("Team", text: input.team)
                } header: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title(value.session)).font(.headline)
                        Text(value.session).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                } footer: {
                    if !observedThreads.contains(value.session) {
                        Text("No exported usage currently identifies this session.")
                            .foregroundStyle(.secondary)
                    }
                }
            }.formStyle(.grouped).textFieldStyle(.roundedBorder)
            Divider()
            HStack {
                if let error { Text(error).foregroundStyle(.red) }
                if saved && value.trimmed == labels(value.session) {
                    Label("Saved", systemImage: "checkmark").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Save Labels") { Task { await save(value) } }
                    .disabled(saving || value.trimmed == labels(value.session))
            }.padding(12)
        }.frame(minWidth: 415, maxWidth: .infinity, maxHeight: .infinity)
    }

    private func title(_ session: String) -> String { workspace.sessions[session]?.title ?? session }

    private func labels(_ session: String) -> FinOpsAttribution {
        records.first { $0.session == session } ?? FinOpsAttribution(session: session, agent: "", project: "", team: "")
    }

    private func save(_ value: FinOpsAttribution) async {
        saving = true
        defer { saving = false }
        error = nil
        do {
            try await operations.saveFinOpsAttribution(value)
            records = try await operations.finOpsAttribution()
            saved = true
        } catch {
            self.error = error.localizedDescription
        }
    }
}
