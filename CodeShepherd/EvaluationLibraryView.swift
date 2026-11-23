import SwiftUI
import UniformTypeIdentifiers

struct EvaluationRevisionKey: Hashable {
    let id: UUID
    let version: Int

    init(_ revision: some EvaluationRevision) {
        id = revision.id
        version = revision.version
    }
}

struct EvaluationLibraryView: View {
    let operations: OperationsCoordinator
    let gradersOnly: Bool
    @Binding var promotedCase: EvaluationDataset.Example?
    var initialDataset: EvaluationRevisionKey? = nil

    @State private var library: EvaluationLibrary?
    @State private var datasetKey: EvaluationRevisionKey?
    @State private var graderKey: EvaluationRevisionKey?
    @State private var comparisonID: UUID?
    @State private var targetKey: EvaluationRevisionKey?
    @State private var editor: Editor?
    @State private var error: String?
    @State private var busy = false
    @State private var importing = false
    @State private var exporting = false
    @State private var document: EvaluationDocument?

    private enum Editor {
        case dataset(EvaluationDataset)
        case example(EvaluationDataset, EvaluationDataset.Example)
        case grader(EvaluationGrader)
        case candidate(EvaluationDataset, EvaluationCandidate)
    }

    private var datasets: [EvaluationDataset] { library?.datasets ?? [] }
    private var graders: [EvaluationGrader] { library?.graders ?? [] }
    private var latestDatasets: [EvaluationDataset] {
        datasets.filter { value in !datasets.contains { $0.id == value.id && $0.version > value.version } }
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                if gradersOnly {
                    List(selection: $graderKey) {
                        ForEach(graders, id: \.revisionKey) { grader in
                            revisionLabel(grader.name, version: grader.version).tag(grader.revisionKey)
                        }
                    }
                    footer {
                        Button("New Grader", systemImage: "plus") {
                            editor = .grader(.init(name: ""))
                        }
                    }
                } else {
                    List(selection: $datasetKey) {
                        ForEach(datasets, id: \.revisionKey) { dataset in
                            revisionLabel(dataset.name, version: dataset.version, subtitle: dataset.kind.rawValue)
                                .tag(dataset.revisionKey)
                        }
                    }
                    footer {
                        Button("New Dataset", systemImage: "plus") {
                            editor = .dataset(.init(name: "", kind: .golden))
                        }
                        Spacer()
                        Button("Import…") { importing = true }
                    }
                }
            }
            .disabled(busy || promotedCase != nil)
            .frame(minWidth: 218, idealWidth: 248, maxWidth: 335, maxHeight: .infinity)

            ScrollView {
                detail
                    .frame(maxWidth: 930, alignment: .topLeading)
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(minWidth: 470, maxWidth: .infinity, maxHeight: .infinity)
        }
        .task {
            await run {
                try await refresh()
                if !gradersOnly, let initialDataset, datasets.contains(where: { $0.revisionKey == initialDataset }) {
                    datasetKey = initialDataset
                }
            }
        }
        .onChange(of: gradersOnly) {
            editor = nil
            comparisonID = nil
        }
        .onChange(of: datasetKey) {
            comparisonID = nil
            if promotedCase == nil { editor = nil }
        }
        .onChange(of: graderKey) { editor = nil }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .commaSeparatedText]) { result in
            perform {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let package = try EvaluationPackage.read(Data(contentsOf: url), as: .init(url: url))
                try await operations.importEvaluation(package)
                try await refresh()
                datasetKey = package.dataset.revisionKey
            }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: document?.contentType ?? .json,
                      defaultFilename: "Evaluation Dataset") { result in
            if case let .failure(failure) = result { error = failure.localizedDescription }
        }
        .alert("Evaluation", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let promotedCase, !gradersOnly {
            promotion(promotedCase)
        } else if let editor {
            edit(editor)
        } else if gradersOnly {
            if let grader = graders.first(where: { $0.revisionKey == graderKey }) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(grader.name).font(.title2.bold())
                    LabeledContent("Version", value: grader.version.formatted())
                    if let judge = grader.modelJudge {
                        LabeledContent("Provider", value: judge.provider)
                        LabeledContent("Model", value: judge.model)
                        response("Rubric", judge.rubric)
                    } else {
                        LabeledContent("Check", value: grader.overrideCheck?.title ?? "Use each case’s check")
                    }
                    if canEdit(grader, in: graders) {
                        Button("Edit Grader") { editor = .grader(grader) }
                    }
                    if let library, grader.modelJudge != nil {
                        Divider()
                        EvaluationJudgePanel(grader: grader, library: library, operations: operations)
                            .id(grader.revisionKey)
                    }
                }
            } else {
                empty("Select a grader", icon: "checklist")
            }
        } else if let dataset = datasets.first(where: { $0.revisionKey == datasetKey }) {
            if let comparison = library?.comparisons.first(where: { $0.id == comparisonID }),
               comparison.dataset.revisionKey == dataset.revisionKey {
                comparisonDetail(comparison)
            } else {
                datasetDetail(dataset)
            }
        } else if library != nil {
            empty("Select a dataset", icon: "square.stack")
        } else {
            ProgressView().frame(maxWidth: .infinity, minHeight: 240)
        }
    }

    private func revisionLabel(_ name: String, version: Int, subtitle: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.callout.weight(.semibold)).lineLimit(1)
            Text([subtitle, "Version \(version)"].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 4)
    }

    private func footer(@ViewBuilder content: () -> some View) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(content: content).padding(10)
        }
    }

    private func empty(_ title: String, icon: String) -> some View {
        ContentUnavailableView(title, systemImage: icon).frame(maxWidth: .infinity, minHeight: 280)
    }

    private func datasetDetail(_ dataset: EvaluationDataset) -> some View {
        let candidates = (library?.candidates ?? []).filter {
            $0.dataset == dataset.id && $0.datasetVersion == dataset.version
        }
        let comparisons = (library?.comparisons ?? []).filter { $0.dataset.revisionKey == dataset.revisionKey }
        return VStack(alignment: .leading, spacing: 16) {
            Text(dataset.name).font(.title2.bold())
            LabeledContent(dataset.kind.rawValue, value: "Version \(dataset.version)")
            HStack {
                if canEdit(dataset, in: datasets) {
                    Button("Edit Dataset") { editor = .dataset(dataset) }
                    Button("Add Case", systemImage: "plus") {
                        editor = .example(dataset, .init(label: "", input: "", original: "", expected: "",
                                                          check: .exact, reviewed: false))
                    }
                }
                Menu("Export") {
                    ForEach(EvaluationPackage.FileFormat.allCases) { format in
                        Button(format.rawValue + "…") {
                            do {
                                let package = EvaluationPackage(dataset: dataset, graders: graders, candidates: candidates)
                                document = try EvaluationDocument(data: package.data(as: format), contentType: format.contentType)
                                exporting = true
                            } catch { self.error = error.localizedDescription }
                        }
                    }
                }
                .fixedSize()
                .disabled(!dataset.cases.allSatisfy(\.reviewed))
            }
            Divider()
            Text("Cases").font(.headline)
            ForEach(dataset.cases) { item in
                HStack {
                    Label(item.label, systemImage: item.reviewed ? "checkmark.circle" : "circle.dotted")
                    Spacer()
                    Text(item.reviewed ? "Reviewed" : "Needs review").foregroundStyle(.secondary)
                    Button(canEdit(dataset, in: datasets) ? "Edit" : "View") { editor = .example(dataset, item) }
                }
            }
            Divider()
            HStack {
                Text("Output Versions").font(.headline)
                Spacer()
                Button("Add Outputs", systemImage: "plus") {
                    editor = .candidate(dataset, .init(name: "", configuration: "", dataset: dataset.id,
                                                        datasetVersion: dataset.version, outputs: []))
                }
            }
            .disabled(dataset.cases.isEmpty)
            ForEach(candidates, id: \.revisionKey) { candidate in
                HStack {
                    revisionLabel(candidate.name, version: candidate.version, subtitle: candidate.configuration)
                    Spacer()
                    Button(canEdit(candidate, in: library?.candidates ?? []) ? "Edit" : "View") {
                        editor = .candidate(dataset, candidate)
                    }
                }
            }
            Divider()
            EvaluationComparisonPicker(graders: graders.filter { $0.modelJudge == nil }, candidates: candidates,
                disabled: busy || dataset.cases.isEmpty || !dataset.cases.allSatisfy(\.reviewed)) { grader, baseline, candidate in
                perform {
                    let result = try await operations.compareEvaluation(dataset: dataset, grader: grader,
                                                                        baseline: baseline, candidate: candidate)
                    try await refresh()
                    comparisonID = result.id
                }
            }
            .id(dataset.revisionKey)
            ForEach(comparisons) { comparison in
                HStack {
                    Label(comparison.passed ? "Passed" : "Failed",
                          systemImage: comparison.passed ? "checkmark.circle" : "xmark.circle")
                    Text(comparison.candidate.name + " v" + String(comparison.candidate.version))
                    Spacer()
                    Text(comparison.time, format: .dateTime.month().day().hour().minute().second())
                    Button("View Result") {
                        comparisonID = comparison.id
                    }
                    .accessibilityLabel("View \(comparison.candidate.name) version \(comparison.candidate.version) result")
                }
            }
        }
        .disabled(busy)
    }

    private func promotion(_ item: EvaluationDataset.Example) -> some View {
        EvaluationExampleEditor(title: "Add Failure to Dataset", item: item, readOnly: false,
                                cancel: clearPromotion) { value in
            var dataset = latestDatasets.first { $0.revisionKey == targetKey }
                ?? EvaluationDataset(name: "Bad Cases", kind: .failures)
            dataset.cases.append(value)
            save(dataset, clearsPromotion: true)
        } header: {
            Picker("Dataset", selection: $targetKey) {
                Text("New Bad Cases dataset").tag(nil as EvaluationRevisionKey?)
                ForEach(latestDatasets, id: \.revisionKey) { dataset in
                    Text(dataset.name + " · v" + String(dataset.version)).tag(Optional(dataset.revisionKey))
                }
            }
        }
        .disabled(busy)
    }

    private func comparisonDetail(_ comparison: EvaluationComparison) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Button("Back to Dataset", systemImage: "chevron.left") { comparisonID = nil }
            Label(comparison.passed ? "Comparison Passed" : "Comparison Failed",
                  systemImage: comparison.passed ? "checkmark.circle" : "xmark.circle")
                .font(.title2.bold())
                .foregroundStyle(comparison.passed ? Color.green : Color.red)
            LabeledContent("Dataset", value: comparison.dataset.name + " · v" + String(comparison.dataset.version))
            LabeledContent("Grader", value: comparison.grader.name + " · v" + String(comparison.grader.version))
            ForEach(comparison.rows) { item in
                GroupBox(item.example.label) {
                    VStack(alignment: .leading, spacing: 12) {
                        response("Original Response", item.example.original)
                        response("Expected", item.example.expected)
                        Divider()
                        HStack(alignment: .top, spacing: 18) {
                            output("Baseline", comparison.baseline, item.baseline, item.baselineOutput)
                            Divider()
                            output("Candidate", comparison.candidate, item.candidate, item.candidateOutput)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(7)
                }
            }
        }
    }

    private func output(_ label: String, _ version: EvaluationCandidate,
                        _ verdict: EvaluationComparison.Verdict, _ text: String?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.headline)
            Text(version.name + " · v" + String(version.version))
            Text(version.configuration).foregroundStyle(.secondary)
            Text(verdict.rawValue).foregroundStyle(verdict == .passed ? Color.green : Color.red)
            if let text { Text(text).textSelection(.enabled) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func response(_ label: String, _ content: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.headline)
            Text(content).textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func edit(_ editor: Editor) -> some View {
        switch editor {
        case .dataset(let draft):
            EvaluationDatasetEditor(draft: draft, cancel: closeEditor) { save($0) }
        case .example(let dataset, let draft):
            EvaluationExampleEditor(title: draft.label.isEmpty ? "New Case" : draft.label, item: draft,
                                    readOnly: !canEdit(dataset, in: datasets), cancel: closeEditor) { value in
                var updated = dataset
                if let index = updated.cases.firstIndex(where: { $0.id == value.id }) {
                    updated.cases[index] = value
                } else {
                    updated.cases.append(value)
                }
                save(updated)
            } header: { EmptyView() }
            .id(draft.id)
        case .grader(let draft):
            EvaluationGraderEditor(draft: draft, cancel: closeEditor) { value in
                perform {
                    let saved = try await operations.saveEvaluationGrader(value)
                    try await refresh()
                    self.editor = nil
                    graderKey = saved.revisionKey
                }
            }
        case .candidate(let dataset, let draft):
            EvaluationCandidateEditor(dataset: dataset, draft: draft,
                readOnly: !canEdit(draft, in: library?.candidates ?? []), cancel: closeEditor) { value in
                perform {
                    _ = try await operations.saveEvaluationCandidate(value)
                    try await refresh()
                    self.editor = nil
                }
            }
        }
    }

    private func canEdit<T: EvaluationRevision>(_ value: T, in revisions: [T]) -> Bool {
        !revisions.contains { $0.id == value.id && $0.version > value.version }
    }

    private func closeEditor() { editor = nil }

    private func clearPromotion() {
        promotedCase = nil
        targetKey = nil
    }

    private func save(_ draft: EvaluationDataset, clearsPromotion: Bool = false) {
        perform {
            let saved = try await operations.saveEvaluationDataset(draft)
            try await refresh()
            if clearsPromotion { clearPromotion() }
            editor = nil
            datasetKey = saved.revisionKey
        }
    }

    private func refresh() async throws {
        library = try await operations.evaluationLibrary()
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            await run(action)
        }
    }

    private func run(_ action: @MainActor () async throws -> Void) async {
        do { try await action() }
        catch { self.error = error.localizedDescription }
    }
}

extension EvaluationRevision {
    var revisionKey: EvaluationRevisionKey { EvaluationRevisionKey(self) }
}

struct EvaluationDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .commaSeparatedText] }
    let data: Data
    let contentType: UTType

    init(data: Data, contentType: UTType) {
        self.data = data
        self.contentType = contentType
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
        contentType = configuration.contentType
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private extension EvaluationPackage.FileFormat {
    var contentType: UTType { self == .csv ? .commaSeparatedText : .json }
}

private struct EvaluationDatasetEditor: View {
    @State var draft: EvaluationDataset
    let cancel: () -> Void
    let save: (EvaluationDataset) -> Void

    var body: some View {
        EvaluationEditorForm(title: draft.version == 0 ? "New Dataset" : "Edit Dataset",
                             disabled: draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                             cancel: cancel, save: { save(draft) }) {
            TextField("Name", text: $draft.name)
            Picker("Type", selection: $draft.kind) {
                ForEach(EvaluationDataset.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
        }
    }
}

private struct EvaluationGraderEditor: View {
    @State var draft: EvaluationGrader
    let cancel: () -> Void
    let save: (EvaluationGrader) -> Void

    private enum Method: String, CaseIterable { case text = "Text Check", model = "Model Judge" }

    private var method: Binding<Method> {
        Binding(get: { draft.modelJudge == nil ? .text : .model }, set: {
            switch $0 {
            case .text:
                draft.modelJudge = nil
            case .model:
                draft.overrideCheck = nil
                draft.modelJudge = .init(provider: "", model: "", rubric: "")
            }
        })
    }

    private var invalid: Bool {
        var proposed = draft
        proposed.version = max(draft.version, 1)
        return (try? proposed.validate()) == nil
    }

    var body: some View {
        EvaluationEditorForm(title: draft.version == 0 ? "New Grader" : "Edit Grader",
                             disabled: invalid,
                             cancel: cancel, save: { save(draft) }) {
            TextField("Name", text: $draft.name)
            Picker("Method", selection: method) {
                ForEach(Method.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if draft.modelJudge != nil {
                TextField("Provider", text: judgeField(\.provider))
                TextField("Model", text: judgeField(\.model))
                TextField("Rubric", text: judgeField(\.rubric), axis: .vertical).lineLimit(3...8)
            } else {
                Picker("Check", selection: $draft.overrideCheck) {
                    Text("Use each case’s check").tag(nil as EvalTextCheck?)
                    ForEach(EvalTextCheck.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }
            }
        }
    }

    private func judgeField(_ field: WritableKeyPath<EvaluationModelJudge, String>) -> Binding<String> {
        Binding(get: { draft.modelJudge?[keyPath: field] ?? "" },
                set: { draft.modelJudge?[keyPath: field] = $0 })
    }
}

private struct EvaluationExampleEditor<Header: View>: View {
    let title: String
    @State var item: EvaluationDataset.Example
    let readOnly: Bool
    let cancel: () -> Void
    let save: (EvaluationDataset.Example) -> Void
    @ViewBuilder let header: () -> Header

    var body: some View {
        EvaluationEditorForm(title: title, readOnly: readOnly,
                             disabled: item.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || item.expected.isEmpty,
                             cancel: cancel, save: { save(item) }) {
            header()
            TextField("Case Name", text: $item.label)
            TextField("Input", text: $item.input, axis: .vertical).lineLimit(2...6)
            TextField("Original Response", text: $item.original, axis: .vertical).lineLimit(2...6)
            TextField("Expected Text", text: $item.expected, axis: .vertical).lineLimit(2...6)
            Picker("Check", selection: $item.check) {
                ForEach(EvalTextCheck.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            LabeledContent("Case Review") {
                Button {
                    item.reviewed.toggle()
                } label: {
                    Label(item.reviewed ? "Reviewed" : "Mark Reviewed",
                          systemImage: item.reviewed ? "checkmark.circle.fill" : "circle")
                }
                .help(item.reviewed ? "Clear the case review" : "Confirm the expected behavior and check for sensitive content")
            }
        }
        .onChange(of: item.label) { item.reviewed = false }
        .onChange(of: item.input) { item.reviewed = false }
        .onChange(of: item.original) { item.reviewed = false }
        .onChange(of: item.expected) { item.reviewed = false }
        .onChange(of: item.check) { item.reviewed = false }
    }
}

private struct EvaluationCandidateEditor: View {
    let dataset: EvaluationDataset
    @State var draft: EvaluationCandidate
    let readOnly: Bool
    let cancel: () -> Void
    let save: (EvaluationCandidate) -> Void

    var body: some View {
        EvaluationEditorForm(title: draft.version == 0 ? "Add Outputs" : "Output Version \(draft.version)",
                             readOnly: readOnly,
                             disabled: draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                 draft.configuration.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                             cancel: cancel, save: { save(draft) }) {
            TextField("Name", text: $draft.name)
            TextField("Configuration Revision", text: $draft.configuration)
            ForEach(dataset.cases) { item in
                let output = draft.outputs.first { $0.example == item.id }
                Toggle(item.label, isOn: Binding(get: { output != nil }, set: { included in
                    update(item.id, text: included ? "" : nil)
                }))
                if output != nil {
                    TextField("Output", text: Binding(get: { output?.text ?? "" }, set: { update(item.id, text: $0) }),
                              axis: .vertical)
                        .lineLimit(2...6)
                }
            }
        }
    }

    private func update(_ example: UUID, text: String?) {
        if let index = draft.outputs.firstIndex(where: { $0.example == example }) {
            if let text {
                draft.outputs[index] = .init(example: example, text: text)
            } else {
                draft.outputs.remove(at: index)
            }
        } else if let text {
            draft.outputs.append(.init(example: example, text: text))
        }
    }
}

private struct EvaluationEditorForm<Fields: View>: View {
    let title: String
    var readOnly = false
    let disabled: Bool
    let cancel: () -> Void
    let save: () -> Void
    @ViewBuilder let fields: () -> Fields

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title).font(.title2.bold())
            Form(content: fields)
                .formStyle(.columns)
                .disabled(readOnly)
                .frame(maxWidth: 650)
            HStack {
                Button(readOnly ? "Back" : "Cancel", action: cancel)
                if !readOnly {
                    Button("Save", action: save)
                        .buttonStyle(.borderedProminent)
                        .disabled(disabled)
                }
            }
        }
    }
}

private struct EvaluationComparisonPicker: View {
    let graders: [EvaluationGrader]
    let candidates: [EvaluationCandidate]
    let disabled: Bool
    let compare: (EvaluationGrader, EvaluationCandidate, EvaluationCandidate) -> Void

    @State private var graderKey: EvaluationRevisionKey?
    @State private var baselineKey: EvaluationRevisionKey?
    @State private var candidateKey: EvaluationRevisionKey?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Compare Outputs").font(.headline)
            Form {
                picker("Grader", selection: $graderKey, revisions: graders, name: \.name)
                picker("Baseline", selection: $baselineKey, revisions: candidates, name: \.name)
                picker("Candidate", selection: $candidateKey, revisions: candidates, name: \.name)
            }
            .formStyle(.columns)
            .frame(maxWidth: 470)
            Button("Compare", systemImage: "arrow.left.arrow.right") {
                guard let grader = graders.first(where: { $0.revisionKey == graderKey }),
                      let baseline = candidates.first(where: { $0.revisionKey == baselineKey }),
                      let candidate = candidates.first(where: { $0.revisionKey == candidateKey }) else { return }
                compare(grader, baseline, candidate)
            }
            .buttonStyle(.borderedProminent)
            .disabled(disabled || graderKey == nil || baselineKey == nil || candidateKey == nil || baselineKey == candidateKey)
        }
    }

    private func picker<T: EvaluationRevision>(_ title: String, selection: Binding<EvaluationRevisionKey?>,
                                              revisions: [T], name: KeyPath<T, String>) -> some View {
        Picker(title, selection: selection) {
            Text("Select").tag(nil as EvaluationRevisionKey?)
            ForEach(revisions, id: \.revisionKey) { value in
                Text(value[keyPath: name] + " · v" + String(value.version)).tag(Optional(value.revisionKey))
            }
        }
    }
}
