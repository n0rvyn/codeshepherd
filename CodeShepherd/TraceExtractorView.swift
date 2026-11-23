import SwiftUI

struct TraceExtractorView: View {
    @ObservedObject var telemetry: TelemetryStore
    let operations: OperationsCoordinator
    let openTrace: (TraceFocus) -> Void
    let onSaved: (EvaluationDataset) -> Void

    @State private var filterDates = false
    @State private var since = Date.now
    @State private var through = Date.now
    @State private var minimumDuration = ""
    @State private var evaluator: String?
    @State private var lowScore = ""
    @State private var highScore = ""
    @State private var evaluators: [String] = []
    @State private var candidates: [TraceCandidate]?
    @State private var selection: String?
    @State private var promotion: Promotion?
    @State private var searching = false
    @State private var error: String?

    private struct Promotion: Identifiable {
        let id = UUID()
        let evidence: TraceCandidate.Evidence
    }

    var body: some View {
        VStack(spacing: 0) {
            filters
            Divider()
            HSplitView {
                List(selection: $selection) {
                    ForEach(candidates ?? []) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.id).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                            let reasons = Set(entry.evidence.map { $0.reason.title }).sorted()
                            Text(reasons.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(entry.id)
                        .accessibilityLabel("Trace \(entry.id)")
                    }
                }
                .frame(minWidth: 218, idealWidth: 270, maxWidth: 340, maxHeight: .infinity)

                Group {
                    if let candidate = candidates?.first(where: { $0.id == selection }) {
                        details(candidate)
                    } else if searching {
                        ProgressView()
                    } else {
                        let title = candidates.map { $0.isEmpty ? "No matching traces" : "Select a trace" }
                        ContentUnavailableView(title ?? "Find traces to review", systemImage: "point.3.connected.trianglepath.dotted")
                    }
                }
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: telemetry.evaluationRevision) {
            do {
                let records = try await telemetry.evaluationRecords()
                guard !Task.isCancelled else { return }
                evaluators = Set(records.compactMap { record -> String? in
                    guard let score = record.evaluation, score.error == nil, score.value != nil else { return nil }
                    return score.name
                }).sorted()
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        .sheet(item: $promotion) { selection in
            TracePromotionEditor(evidence: selection.evidence, operations: operations) { saved in
                promotion = nil
                onSaved(saved)
            }
        }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Toggle("Filter dates", isOn: $filterDates)
                if filterDates {
                    DatePicker("From", selection: $since, displayedComponents: .date)
                    DatePicker("Through", selection: $through, displayedComponents: .date)
                }
                Spacer()
                Button("Find Traces", systemImage: "magnifyingglass", action: search)
                    .disabled(criteria == nil || searching)
            }
            HStack(spacing: 14) {
                field("Slow at (ms)", text: $minimumDuration)
                Picker("Evaluator", selection: $evaluator) {
                    Text("None").tag(nil as String?)
                    ForEach(evaluators, id: \.self) { Text($0).tag(Optional($0)) }
                }.fixedSize()
                field("Low below", text: $lowScore).disabled(evaluator == nil)
                field("Success at or above", text: $highScore).disabled(evaluator == nil)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        LabeledContent(title) {
            TextField(title, text: text).labelsHidden().frame(width: 72)
        }.fixedSize()
    }

    private var criteria: TraceCandidateCriteria? {
        func number(_ text: String) -> Double? {
            guard let value = Double(text.trimmingCharacters(in: .whitespaces)), value.isFinite else { return nil }
            return value
        }

        let latency = number(minimumDuration)
        guard minimumDuration.isEmpty || latency.map({ $0 >= 0 }) == true else { return nil }
        var thresholds: [String: TraceCandidateCriteria.ScoreThresholds] = [:]
        if let evaluator {
            let low = number(lowScore)
            let high = number(highScore)
            guard lowScore.isEmpty || low != nil, highScore.isEmpty || high != nil else { return nil }
            if let low, let high, low > high { return nil }
            if low != nil || high != nil { thresholds[evaluator] = .init(below: low, atLeast: high) }
        }

        let calendar = Calendar.current
        let start = filterDates ? calendar.startOfDay(for: since) : .distantPast
        let end = filterDates ? calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: through)) : .distantFuture
        guard let end, start < end else { return nil }
        return .init(interval: DateInterval(start: start, end: end), invocationMilliseconds: latency, scores: thresholds)
    }

    private func search() {
        guard let criteria, !searching else { return }
        searching = true
        error = nil
        Task {
            defer { searching = false }
            do {
                let matches = try await telemetry.traceCandidates(matching: criteria)
                candidates = matches
                if !matches.contains(where: { $0.id == selection }) { selection = nil }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func details(_ candidate: TraceCandidate) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Trace Evidence").font(.title2.bold())
                Text(candidate.id).font(.callout.monospaced()).textSelection(.enabled)
                ForEach(candidate.evidence) { evidenceRow($0) }
            }
            .frame(maxWidth: 740, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func evidenceRow(_ evidence: TraceCandidate.Evidence) -> some View {
        GroupBox(evidence.reason.title) {
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("Time") { Text(evidence.record.at, format: .dateTime.year().month().day().hour().minute()) }
                if let score = evidence.record.evaluation {
                    LabeledContent("Evaluator", value: score.name)
                    if let value = score.value {
                        LabeledContent("Score") { Text(value, format: .number) }
                    }
                } else if evidence.reason == .slowInvocation, let duration = evidence.record.sum {
                    LabeledContent("Duration") { Text("\(duration.formatted()) ms") }
                } else {
                    Text(evidence.record.name)
                    if let error = evidence.record.attributes["error.type"] { Text(error).foregroundStyle(.secondary) }
                }
                HStack {
                    Button("Open Span", systemImage: "arrow.up.right") { openTrace(evidence.focus) }
                    Spacer()
                    Button("Add to Dataset…") { promotion = Promotion(evidence: evidence) }
                }
            }
            .padding(6)
        }
    }
}

private struct TracePromotionEditor: View {
    let evidence: TraceCandidate.Evidence
    let operations: OperationsCoordinator
    let onSaved: (EvaluationDataset) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var datasets: [EvaluationDataset] = []
    @State private var destination: Destination?
    @State private var datasetName = ""
    @State private var kind: EvaluationDataset.Kind?
    @State private var label = ""
    @State private var expected = ""
    @State private var check = EvalTextCheck.exact
    @State private var reviewed = false
    @State private var replies: [TraceReplyChoice]?
    @State private var selection: TraceReplyPreview.Selection?
    @State private var preview: TraceReplyPreview?
    @State private var approved = false
    @State private var busy = false
    @State private var error: String?

    private enum Destination: Hashable {
        case new
        case existing(UUID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Add Trace to Dataset").font(.title2.bold()).padding(18)
            Divider()
            Form {
                Section("Dataset") {
                    Picker("Destination", selection: $destination) {
                        Text("Select Dataset").tag(nil as Destination?)
                        Text("New Dataset…").tag(Optional(Destination.new))
                        ForEach(datasets) { dataset in
                            Text("\(dataset.name) · v\(dataset.version)").tag(Optional(Destination.existing(dataset.id)))
                        }
                    }
                    if destination == .new {
                        TextField("Dataset Name", text: $datasetName)
                        Picker("Dataset Type", selection: $kind) {
                            Text("Select Type").tag(nil as EvaluationDataset.Kind?)
                            ForEach(EvaluationDataset.Kind.allCases, id: \.self) { kind in Text(kind.rawValue).tag(Optional(kind)) }
                        }
                    }
                }
                Section("Case") {
                    LabeledContent("Evidence", value: evidence.reason.title)
                    TextField("Case Name", text: $label)
                    TextField("Expected Text", text: $expected, axis: .vertical)
                    Picker("Check", selection: $check) {
                        Text("Exact match").tag(EvalTextCheck.exact)
                        Text("Contains").tag(EvalTextCheck.contains)
                    }
                    Toggle("Mark Reviewed", isOn: $reviewed)
                }
                Section("Final Reply") {
                    replyControls
                }
                if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
            }.formStyle(.grouped).disabled(busy)
            Divider()
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Save Case", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || target == nil || cleaned(label).isEmpty || cleaned(expected).isEmpty)
            }
            .padding(16)
        }
        .frame(minWidth: 560, idealWidth: 620, minHeight: 570, idealHeight: 680)
        .interactiveDismissDisabled(busy)
        .task {
            do {
                let library = try await operations.evaluationLibrary()
                datasets = Dictionary(grouping: library.datasets, by: \.id).values.compactMap { revisions in
                    revisions.max { $0.version < $1.version }
                }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            } catch {
                self.error = error.localizedDescription
            }
        }
        .onChange(of: selection) { preview = nil; approved = false }
    }

    @ViewBuilder
    private var replyControls: some View {
        if let replies {
            if replies.isEmpty {
                Text("No final reply with verified turn evidence.").foregroundStyle(.secondary)
            } else {
                Picker("Reply", selection: $selection) {
                    Text("Select a reply").tag(nil as TraceReplyPreview.Selection?)
                    ForEach(replies) { reply in
                        let provenance = reply.id == .producerLinked ? "Linked to span" : "From the same turn"
                        Text("\(provenance) · \(reply.itemID)").tag(Optional(reply.id))
                    }
                }
                Button("Preview Redacted Reply", action: readReply).disabled(selection == nil)
            }
        } else {
            Button("Find Final Replies", action: findReplies)
        }
        if let preview {
            Text(preview.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("Redacted final reply: \(preview.text)")
            Toggle("Save this redacted reply", isOn: $approved)
        }
    }

    private var target: EvaluationDataset? {
        switch destination {
        case .new:
            guard let kind, !cleaned(datasetName).isEmpty else { return nil }
            return EvaluationDataset(name: cleaned(datasetName), kind: kind)
        case .existing(let id): return datasets.first { $0.id == id }
        case nil: return nil
        }
    }

    private func cleaned(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func findReplies() {
        run {
            replies = try await operations.traceReplyChoices(from: evidence)
        }
    }

    private func readReply() {
        guard let selection else { return }
        preview = nil
        approved = false
        run {
            guard let reply = try await operations.previewTraceReply(from: evidence, selection: selection) else {
                throw EvaluationDatasetError.traceReplyChanged
            }
            preview = reply
        }
    }

    private func save() {
        guard var dataset = target else { return }
        let approvedReply = approved ? preview : nil
        run {
            var example = try await operations.promotionDraft(from: evidence, label: cleaned(label), check: check)
            example.expected = expected
            example.reviewed = reviewed
            dataset.cases.append(example)
            let saved = try await operations.saveTracePromotion(dataset, exampleID: example.id, evidence: evidence,
                                                               approvedReply: approvedReply)
            onSaved(saved)
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await work() }
            catch { self.error = error.localizedDescription }
        }
    }
}

private extension EvaluationTraceReason {
    var title: String {
        switch self {
        case .failedSpan: "Failed Span"
        case .slowInvocation: "Slow Invocation"
        case .lowScore: "Low Score"
        case .successfulInvocation: "Successful Invocation"
        }
    }
}
