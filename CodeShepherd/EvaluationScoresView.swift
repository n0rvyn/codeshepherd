import SwiftUI

struct EvaluationScoresView: View {
    @ObservedObject var telemetry: TelemetryStore
    let openTrace: (TraceFocus) -> Void

    @State private var records: [TelemetryRecord] = []
    @State private var selection: UUID?
    @State private var loaded = false
    @State private var error: String?

    var body: some View {
        HSplitView {
            List(selection: $selection) {
                ForEach(records) { record in
                    if let score = record.evaluation {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(score.name).font(.callout.weight(.semibold)).lineLimit(1)
                            Text(record.at, format: .dateTime.month().day().hour().minute().second())
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(record.id)
                    }
                }
            }
            .frame(minWidth: 218, idealWidth: 248, maxWidth: 335, maxHeight: .infinity)

            Group {
                if let record = records.first(where: { $0.id == selection }), let score = record.evaluation {
                    EvaluationScoreInspector(record: record, score: score, telemetry: telemetry, openTrace: openTrace)
                        .id(record.id)
                } else if let error {
                    ContentUnavailableView("Scores unavailable", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if loaded {
                    ContentUnavailableView(records.isEmpty ? "No scores received" : "Select a score", systemImage: "checklist")
                } else {
                    ProgressView()
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: telemetry.evaluationRevision) {
            do {
                let received = try await telemetry.evaluationRecords()
                guard !Task.isCancelled else { return }
                records = received
                error = nil
                loaded = true
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct EvaluationScoreInspector: View {
    let record: TelemetryRecord
    let score: EvaluationSignal
    @ObservedObject var telemetry: TelemetryStore
    let openTrace: (TraceFocus) -> Void
    @State private var target: EvaluationTarget?
    @State private var targetError: String?
    @State private var traceRefresh = 0

    private struct Refresh: Hashable {
        let targetRevision: Int
        let traceRevision: Int
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(score.name).font(.title2.bold())
                LabeledContent("Event Time") {
                    Text(record.at, format: .dateTime.year().month().day().hour().minute().second())
                }
                EvaluationScoreDetails(score: score)
                Divider()
                Text("Evaluated Output").font(.headline)
                if let targetError {
                    Text(targetError).foregroundStyle(.red)
                } else if let target {
                    targetDetail(target)
                } else {
                    ProgressView()
                }
            }
            .textSelection(.enabled)
            .padding(24)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .onReceive(telemetry.traceChanges) { traces in
            if let trace = record.trace, traces.contains(trace.traceID) { traceRefresh &+= 1 }
        }
        .task(id: Refresh(targetRevision: telemetry.evaluationTargetRevision, traceRevision: traceRefresh)) {
            do {
                let match = try await telemetry.evaluationTarget(for: record)
                guard !Task.isCancelled else { return }
                target = match
                targetError = nil
            } catch is CancellationError {
                return
            } catch {
                targetError = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private func targetDetail(_ target: EvaluationTarget) -> some View {
        switch target {
        case .span(let focus):
            LabeledContent("Trace ID", value: focus.traceID)
            if let id = focus.spanID { LabeledContent("Span ID", value: id) }
            Button("Open Evaluated Span", systemImage: "arrow.up.right") { openTrace(focus) }
        case .awaitingSpan(let focus):
            LabeledContent("Trace ID", value: focus.traceID)
            if let id = focus.spanID { LabeledContent("Span ID", value: id) }
            Text("Waiting for this span").foregroundStyle(.secondary)
        case .response:
            Text("No span received for this response ID").foregroundStyle(.secondary)
        case .ambiguous:
            Text("Multiple spans report this response ID").foregroundStyle(.secondary)
        case .conflict:
            Text("The span and response ID disagree").foregroundStyle(.secondary)
        case .unavailable:
            Text("The producer supplied no span or response ID").foregroundStyle(.secondary)
        }
    }
}

struct EvaluationScoreDetails: View {
    let score: EvaluationSignal

    var body: some View {
        if let value = score.value { LabeledContent("Score", value: value.formatted()) }
        if let label = score.label { LabeledContent("Label", value: label) }
        if let error = score.error { LabeledContent("Evaluator Error", value: error) }
        if let response = score.responseID { LabeledContent("Response ID", value: response) }
        if let explanation = score.explanation {
            VStack(alignment: .leading, spacing: 5) {
                Text("Explanation").font(.headline)
                Text(explanation)
            }
        }
    }
}
