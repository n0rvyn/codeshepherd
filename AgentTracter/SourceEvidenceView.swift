import SwiftUI
import UniformTypeIdentifiers

struct SourceEvidenceView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var operations: OperationsCoordinator
    let workspace: Workspace
    var sessionThreads: Set<String>? = nil

    @State var library: EvidenceLibrary
    @State private var selected: UUID?
    @State private var presentation = Presentation.list
    @State private var selectedField: EvidenceLineage.Field?
    @State private var action: FileAction = .create
    @State private var importing = false
    @State private var draft: Draft?
    @State private var loading = false
    @State private var notice: String?
    @State private var error: String?
    @State private var linking: EvidenceRead?

    private enum Presentation: String, CaseIterable {
        case list = "List", graph = "Graph"
    }

    private enum FileAction {
        case create, revision(SourceEvidence), verify(SourceEvidence)
    }

    private struct Draft {
        let id = UUID()
        let file: EvidenceFile
        let source: UUID
        var title: String
        var first = 1
        var last = 1
    }

    private var current: SourceEvidence? { library.snapshots.first { $0.id == selected } }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Source Evidence").font(.title2.bold())
                Spacer()
                Picker("Source Evidence view", selection: $presentation) {
                    ForEach(Presentation.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .disabled(draft != nil || loading)
                if sessionThreads == nil {
                    Button("Import Text…") { pick(.create) }.disabled(loading)
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(16)
            Divider()
            if let error { status(error, icon: "exclamationmark.triangle") }
            if let notice { status(notice, icon: "checkmark.circle") }
            if presentation == .graph {
                SourceEvidenceGraph(lineage: EvidenceLineage(library), selection: $selectedField)
            } else {
                sourceList
            }
        }
        .frame(width: 865, height: 670).background(.background)
        .task(id: operations.evidenceRevision) { await load() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.text, .json]) { result in
            switch result {
            case .success(let url):
                let taskAction = action
                Task { await readFile(url, action: taskAction) }
            case .failure(let error): self.error = error.localizedDescription
            }
        }
        .sheet(item: $linking) { read in
            EvidenceFieldEditor(operations: operations, workspace: workspace, read: read)
        }
        .onChange(of: selected) {
            draft = nil
            notice = nil
            error = nil
        }
    }

    private var sourceList: some View {
        HSplitView {
            List(library.snapshots, selection: $selected) { snapshot in
                VStack(alignment: .leading, spacing: 4) {
                    Text(snapshot.title).lineLimit(1)
                    Text("Version \(snapshot.version) · Lines \(snapshot.firstLine)–\(snapshot.lastLine)")
                        .font(.caption).foregroundStyle(.secondary)
                }.tag(snapshot.id)
            }.listStyle(.sidebar)
                .frame(minWidth: 218, idealWidth: 240, maxWidth: 300).disabled(loading)
            if let draft {
                ExcerptEditor(value: draft, loading: loading, cancel: { self.draft = nil }) { value in
                    Task { await save(value) }
                }
                .id(draft.id)
            } else if let current {
                detail(current)
            } else {
                ContentUnavailableView(sessionThreads == nil ? "Select or import a source" :
                                        (library.snapshots.isEmpty ? "No source evidence for this session" : "Select a source"),
                                       systemImage: "doc.text.magnifyingglass")
                    .frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func status(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10).background(.quaternary.opacity(0.25))
    }

    private struct ExcerptEditor: View {
        @State var value: Draft
        let loading: Bool
        let cancel: () -> Void
        let save: (Draft) -> Void

        var body: some View {
            let text = try? value.file.excerpt(first: value.first, last: value.last)
            VStack(spacing: 0) {
                Form {
                    TextField("Title", text: $value.title)
                    TextField("First line", value: $value.first, format: .number.grouping(.never))
                    TextField("Last line", value: $value.last, format: .number.grouping(.never))
                    LabeledContent("Lines in file", value: value.file.lines.count.formatted())
                    if let text {
                        Text(text).font(.system(.body, design: .monospaced))
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.formStyle(.grouped).textFieldStyle(.roundedBorder)
                Divider()
                HStack {
                    Button("Cancel", action: cancel).disabled(loading)
                    Spacer()
                    Button("Save Excerpt") { save(value) }
                        .disabled(loading || text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false ||
                                  value.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.padding(12)
            }.frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func detail(_ snapshot: SourceEvidence) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Text(snapshot.label).font(.title3.bold())
                    Spacer()
                    Button("Verify File…") { pick(.verify(snapshot)) }
                    Button("Add Version…") { pick(.revision(snapshot)) }
                }
                LabeledContent("Lines", value: "\(snapshot.firstLine)–\(snapshot.lastLine)")
                Group {
                    digest("File SHA-256", value: snapshot.fileDigest)
                    digest("Excerpt SHA-256", value: snapshot.excerptDigest)
                }
                if snapshot.excerptIsIntact {
                    Text(snapshot.excerpt).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10).background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 6))
                } else {
                    Label("Excerpt digest mismatch", systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
                Divider()
                Text("Session reads").font(.headline)
                let history = library.reads.filter { $0.evidence == snapshot.id }
                if history.isEmpty {
                    Text("No recorded reads").foregroundStyle(.secondary)
                }
                ForEach(history) { read in readRow(read) }
            }.padding(16)
        }.frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity).disabled(loading)
    }

    private func digest(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.caption.monospaced()).textSelection(.enabled)
        }
    }

    private func readRow(_ read: EvidenceRead) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Button(workspace.sessions[read.thread]?.title ?? "Open Session") {
                    dismiss()
                    Task { await workspace.openTelemetrySession(read.thread) }
                }.buttonStyle(.link)
                Spacer()
                if read.status == .returned {
                    Button("Link Output Field…") { linking = read }
                }
            }
            Text(read.status == .returned ? "Returned to Codex" : "Delivery unconfirmed").font(.caption)
            Text(read.time, format: .dateTime.month().day().hour().minute()).font(.caption)
            ForEach(library.links.filter { $0.read == read.id }) { link in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(link.pointer).font(.caption.monospaced()).textSelection(.enabled)
                        Spacer()
                        Button("Verify Output") { Task { await verify(link) } }
                    }
                    digest("Linked value SHA-256", value: link.valueDigest)
                }
            }
            Divider()
        }.foregroundStyle(.secondary)
    }

    private func pick(_ task: FileAction) {
        action = task
        notice = nil
        error = nil
        importing = true
    }

    private func readFile(_ url: URL, action: FileAction) async {
        loading = true
        defer { loading = false }
        do {
            let file = try await Task.detached(priority: .userInitiated) { try EvidenceFile.read(url) }.value
            switch action {
            case .create:
                presentation = .list
                draft = Draft(file: file, source: UUID(), title: url.deletingPathExtension().lastPathComponent)
            case .revision(let snapshot):
                draft = Draft(file: file, source: snapshot.source, title: snapshot.title)
            case .verify(let snapshot):
                if snapshot.matchesFile(file) {
                    notice = "File and excerpt match the saved version."
                } else {
                    error = "This file does not match the saved version."
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    private func save(_ value: Draft) async {
        loading = true
        defer { loading = false }
        do {
            let snapshot = try await operations.saveEvidence(file: value.file, source: value.source, title: value.title,
                                                             first: value.first, last: value.last)
            await load()
            selected = snapshot.id
            draft = nil
        } catch { self.error = error.localizedDescription }
    }

    private func verify(_ link: EvidenceFieldLink) async {
        notice = nil
        error = nil
        do {
            if try await operations.verifyEvidenceLink(link) {
                notice = "The linked field matches the saved final response."
            } else {
                error = "The linked field could not be verified against an available final response."
            }
        } catch { self.error = error.localizedDescription }
    }

    private func load() async {
        do {
            let content = try await operations.evidenceLibrary()
            guard !Task.isCancelled else { return }
            if let sessionThreads {
                let reads = content.reads.filter { sessionThreads.contains($0.thread) }
                let sourceIDs = Set(reads.map(\.evidence))
                let readIDs = Set(reads.map(\.id))
                library = EvidenceLibrary(snapshots: content.snapshots.filter { sourceIDs.contains($0.id) },
                                          reads: reads, links: content.links.filter { readIDs.contains($0.read) })
            } else {
                library = content
            }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct EvidenceFieldEditor: View {
    @Environment(\.dismiss) private var dismiss
    let operations: OperationsCoordinator
    let workspace: Workspace
    let read: EvidenceRead

    @State private var outputs: [RunResponse] = []
    @State private var selected: String?
    @State private var pointer = ""
    @State private var loading = true
    @State private var saving = false
    @State private var error: String?

    private var value: Data? {
        guard let output = outputs.first(where: { $0.id == selected }) else { return nil }
        return try? EvidenceFieldLink.resolve(pointer, in: output.text)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Link Output Field") {
                    if loading { ProgressView() }
                    else if outputs.isEmpty { Text("No final responses are available for this read.").foregroundStyle(.secondary) }
                    else {
                        Picker("Final response", selection: $selected) {
                            ForEach(Array(outputs.enumerated()), id: \.element.id) { index, output in
                                Text("Response \(index + 1)").tag(Optional(output.id))
                            }
                        }
                        TextField("JSON pointer", text: $pointer, prompt: Text("/result/name"))
                        if let value {
                            Text(String(decoding: value, as: UTF8.self)).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
            }.formStyle(.grouped).textFieldStyle(.roundedBorder)
            Divider()
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Link Field") { Task { await save() } }.disabled(saving || value == nil)
            }.padding(12)
        }.frame(width: 520, height: 320).background(.background)
        .task {
            defer { loading = false }
            do {
                outputs = try await workspace.evidenceResponses(thread: read.thread, turn: read.turn)
                selected = outputs.first?.id
            } catch { self.error = error.localizedDescription }
        }
    }

    private func save() async {
        guard let selected else { return }
        saving = true
        defer { saving = false }
        do {
            try await operations.linkEvidence(read, response: selected, pointer: pointer)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
