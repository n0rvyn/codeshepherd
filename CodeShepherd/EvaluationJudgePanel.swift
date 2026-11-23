import SwiftUI
import UniformTypeIdentifiers

struct EvaluationJudgePanel: View {
    let grader: EvaluationGrader
    let library: EvaluationLibrary
    let operations: OperationsCoordinator

    @State private var datasetKey: EvaluationRevisionKey?
    @State private var exampleID: UUID?
    @State private var candidateKey: EvaluationRevisionKey?
    @State private var reports: [EvaluationJudgeReport] = []
    @State private var selectedReport: UUID?
    @State private var document: EvaluationDocument?
    @State private var importing = false
    @State private var exporting = false
    @State private var busy = false
    @State private var error: String?
    @State private var pendingRun: PendingRun?

    private struct PendingRun: Identifiable {
        let id = UUID()
        let input: EvaluationJudgeInput
        let target: EvaluationJudgeTarget
    }

    private var datasets: [EvaluationDataset] {
        library.datasets.filter { !eligibleExamples(in: $0).isEmpty }
    }

    private var dataset: EvaluationDataset? { datasets.first { $0.revisionKey == datasetKey } }

    private var examples: [EvaluationDataset.Example] {
        guard let dataset else { return [] }
        return eligibleExamples(in: dataset)
    }

    private func eligibleExamples(in dataset: EvaluationDataset) -> [EvaluationDataset.Example] {
        let supplied = Set(library.candidates.lazy.filter {
            $0.dataset == dataset.id && $0.datasetVersion == dataset.version
        }.flatMap { $0.outputs.map(\.example) })
        return dataset.cases.filter { $0.reviewed && supplied.contains($0.id) }
    }

    private var candidates: [EvaluationCandidate] {
        guard let dataset, let exampleID else { return [] }
        return library.candidates.filter {
            $0.dataset == dataset.id && $0.datasetVersion == dataset.version && $0.outputs.contains { $0.example == exampleID }
        }
    }

    private var input: EvaluationJudgeInput? {
        guard let dataset, let exampleID, let candidate = candidates.first(where: { $0.revisionKey == candidateKey }) else {
            return nil
        }
        return try? EvaluationJudgeInput(dataset: dataset, grader: grader, candidate: candidate, example: exampleID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Repeatability").font(.headline)
            if datasets.isEmpty {
                Text("Save a reviewed case and an output version to prepare a judge request.")
                    .foregroundStyle(.secondary)
            } else {
                choices
                HStack {
                    Button("Run Twice…") { prepareRun() }
                    Button("Export Judge Input…") { exportInput() }
                    Button("Import Measurements…") { importing = true }
                    if busy { ProgressView().controlSize(.small) }
                }
                .disabled(input == nil || busy)
            }
            if !reports.isEmpty {
                Divider()
                Picker("Saved Measurement", selection: $selectedReport) {
                    Text("Select").tag(nil as UUID?)
                    ForEach(reports) { report in
                        Text(report.savedAt, format: .dateTime.year().month().day().hour().minute().second())
                            .tag(Optional(report.id))
                    }
                }
                .fixedSize()
                if let report = reports.first(where: { $0.id == selectedReport }) {
                    reportDetail(report)
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .task { await loadReports() }
        .onChange(of: datasetKey) { exampleID = nil; candidateKey = nil; error = nil }
        .onChange(of: exampleID) { candidateKey = nil; error = nil }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                      defaultFilename: "Judge Input") { result in
            if case let .failure(failure) = result { error = failure.localizedDescription }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            guard let input else { return }
            importMeasurements(result, for: input)
        }
        .sheet(item: $pendingRun) { run in
            confirmation(run)
        }
    }

    private var choices: some View {
        Form {
            Picker("Dataset", selection: $datasetKey) {
                Text("Select").tag(nil as EvaluationRevisionKey?)
                ForEach(datasets, id: \.revisionKey) { dataset in
                    Text(dataset.name + " · v" + String(dataset.version)).tag(Optional(dataset.revisionKey))
                }
            }
            Picker("Case", selection: $exampleID) {
                Text("Select").tag(nil as UUID?)
                ForEach(examples) { example in
                    Text(example.label).tag(Optional(example.id))
                }
            }.disabled(dataset == nil)
            Picker("Output", selection: $candidateKey) {
                Text("Select").tag(nil as EvaluationRevisionKey?)
                ForEach(candidates, id: \.revisionKey) { candidate in
                    Text(candidate.name + " · v" + String(candidate.version)).tag(Optional(candidate.revisionKey))
                }
            }.disabled(exampleID == nil)
        }
        .formStyle(.columns)
        .frame(maxWidth: 540)
        .disabled(busy)
    }

    private func reportDetail(_ report: EvaluationJudgeReport) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                LabeledContent("Configuration", value: report.input.configuration)
                LabeledContent("Dataset Revision", value: report.input.dataset.version.formatted())
                LabeledContent("Output Revision", value: report.input.candidate.version.formatted())
                LabeledContent("Score Difference", value: report.scoreDifference?.formatted() ?? "Out of range")
                LabeledContent("Label Agreement", value: report.labelsAgree ? "Same" : "Different")
                Divider()
                HStack(alignment: .top, spacing: 18) {
                    measurement("First Attempt", report.first)
                    Divider()
                    measurement("Second Attempt", report.second)
                }
            }
            .padding(6)
            .textSelection(.enabled)
        }
    }

    private func measurement(_ title: String, _ measurement: EvaluationJudgeMeasurement) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline)
            LabeledContent("Score", value: measurement.score.formatted())
            LabeledContent("Label", value: measurement.label)
            if let model = measurement.servedModel { LabeledContent("Served Model", value: model) }
            if let response = measurement.providerResponseID { LabeledContent("Provider Response", value: response) }
            if let explanation = measurement.explanation { Text(explanation) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func loadReports(select id: UUID? = nil) async {
        do {
            let saved = try await operations.judgeReports(grader: grader)
            guard !Task.isCancelled else { return }
            reports = saved
            selectedReport = id ?? selectedReport ?? reports.first?.id
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func exportInput() {
        guard let input else { return }
        do {
            document = try EvaluationDocument(data: input.data(), contentType: .json)
            exporting = true
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func prepareRun() {
        guard let input, !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let target = try await operations.prepareJudgeExecution(input)
                pendingRun = PendingRun(input: input, target: target)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func confirmation(_ run: PendingRun) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Run Model Judge Twice").font(.title2.bold()).padding(18)
            Divider()
            Form {
                Section("Destination") {
                    LabeledContent("Provider", value: run.target.provider)
                    LabeledContent("Model", value: run.input.definition.model)
                    LabeledContent("Endpoint", value: run.target.endpoint.absoluteString)
                }
                Section("Content Sent on Each Request") {
                    if !run.input.input.isEmpty { LabeledContent("Case Input", value: run.input.input) }
                    LabeledContent("Expected", value: run.input.expected)
                    LabeledContent("Candidate Output", value: run.input.output)
                    LabeledContent("Rubric", value: run.input.definition.rubric)
                    Text("The provider can charge for both requests.").foregroundStyle(.secondary)
                }
            }.formStyle(.grouped).textSelection(.enabled)
            Divider()
            HStack {
                Button("Cancel") { pendingRun = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Send Two Requests") {
                    pendingRun = nil
                    execute(run)
                }
            }.padding(16)
        }.frame(width: 620, height: 520)
    }

    private func execute(_ run: PendingRun) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let report = try await operations.runJudge(run.input, confirmedTarget: run.target)
                await loadReports(select: report.id)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func importMeasurements(_ result: Result<URL, Error>, for input: EvaluationJudgeInput) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let measurements = try JSONDecoder().decode([EvaluationJudgeMeasurement].self, from: Data(contentsOf: url))
                guard measurements.count == 2 else { throw EvaluationDatasetError.judgeDuplicate }
                let report = try await operations.recordJudgeReport(input: input, first: measurements[0], second: measurements[1])
                error = nil
                await loadReports(select: report.id)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
