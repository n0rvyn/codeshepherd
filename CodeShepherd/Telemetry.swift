import Foundation
import AppKit
import Combine
import CoreFoundation
import CryptoKit

struct TelemetryRecord: Codable, Identifiable {
    enum Kind: String, Codable { case metric, event, span }
    var id = UUID()
    var kind: Kind
    var name: String
    var at: Date
    var session: String?
    var attributes: [String: String]
    var count: Double?
    var sum: Double?
    var unit: String?
    var seriesStart: String?
    var cumulative: Bool?
    var trace: TraceContext?
    var histogram: MetricHistogram?
    var histogramWindow: MetricWindow?
    var inferenceTokenCounter: InferenceTokenUsage.Counter?
    var evaluation: EvaluationSignal?
    var completionID: String?
    var traceOutputLink: TraceOutputLink?
    var traceActivityLink: TraceActivityLink?
    var exchange: TraceExchange?

    var spanFocus: TraceFocus? {
        guard kind == .span, let trace, let spanID = trace.spanID else { return nil }
        return TraceFocus(traceID: trace.traceID, spanID: spanID)
    }

    var isRetrieval: Bool { kind == .span && attributes["gen_ai.operation.name"] == "retrieval" }

    var isTimedRootInvocation: Bool {
        kind == .span && trace?.parentID == nil && trace?.startedAt != nil && trace?.endedAt != nil &&
            attributes["gen_ai.operation.name"] == "invoke_agent" && unit == "ms" &&
            (sum.map { $0.isFinite && $0 >= 0 } ?? false)
    }

    var spanFailed: Bool {
        guard kind == .span, trace?.status != .ok else { return false }
        return trace?.status == .error || attributes["error.type"]?.isEmpty == false
    }

    var seriesKey: String {
        let dimensions = attributes.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        return ([name, seriesStart ?? ""] + dimensions).joined(separator: "|")
    }
}
struct EvaluationSignal: Codable, Equatable {
    static let eventName = "gen_ai.evaluation.result"
    private static let responseKey = "gen_ai.response.id"
    let name: String
    let value: Double?
    let label: String?
    let explanation: String?
    let responseID: String?
    let error: String?

    init?(_ items: [JSONObject]) {
        let values = Self.values(items)
        guard let name = Self.text(values["gen_ai.evaluation.name"]) else { return nil }
        self.name = name
        label = Self.text(values["gen_ai.evaluation.score.label"])
        explanation = Self.text(values["gen_ai.evaluation.explanation"])
        responseID = Self.identifier(values[Self.responseKey])
        error = Self.text(values["error.type"])
        let number = values["gen_ai.evaluation.score.value"]?["doubleValue"] as? NSNumber
        if let number, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite {
            value = number.doubleValue
        } else {
            value = nil
        }
    }

    static func completionID(in items: [JSONObject]) -> String? {
        let matches = items.filter { $0.string("key") == responseKey }
        guard matches.count == 1 else { return nil }
        return identifier(matches.first?.object("value"))
    }

    private static func values(_ items: [JSONObject]) -> [String: JSONObject] {
        var seen: Set<String> = []
        var result: [String: JSONObject] = [:]
        for item in items {
            guard let key = item.string("key") else { continue }
            if seen.insert(key).inserted {
                result[key] = item.object("value")
            } else {
                result[key] = nil
            }
        }
        return result
    }

    private static func text(_ object: JSONObject?) -> String? {
        guard let raw = object?.string("stringValue"), !raw.allSatisfy(\.isWhitespace) else { return nil }
        return EvaluationPrivacy.redact(raw)
    }

    fileprivate static func identifier(_ object: JSONObject?) -> String? {
        guard let raw = object?.string("stringValue"), !raw.isEmpty,
              !raw.contains(where: \.isWhitespace), EvaluationPrivacy.passesRedactionCheck(raw) else { return nil }
        return raw
    }
}

private struct TraceItemClaim {
    let itemID: String?

    init?(_ fields: [JSONObject], key: String) {
        let reported = fields.filter { $0.string("key") == key }
        guard !reported.isEmpty else { return nil }
        let values = reported.compactMap { EvaluationSignal.identifier($0.object("value")) }
        itemID = values.count == reported.count && Set(values).count == 1 ? values.first : nil
    }
}

struct TraceOutputLink: Codable, Equatable, Sendable {
    let itemID: String?

    init?(_ fields: [JSONObject]) {
        guard let claim = TraceItemClaim(fields, key: "agenttracter.response.item_id") else { return nil }
        itemID = claim.itemID
    }

    static func exactItem(in reported: [TelemetryRecord], for span: TelemetryRecord,
                          completions: Set<String>) -> String? {
        guard let response = completions.first, completions.count == 1, !reported.isEmpty else { return nil }
        let scope = span.attributes.filter { OTLP.identityDimensions.contains($0.key) }
        var items = Set<String>()
        for witness in reported {
            guard witness.completionID == response, let item = witness.traceOutputLink?.itemID,
                  witness.attributes.filter({ OTLP.identityDimensions.contains($0.key) }) == scope else { return nil }
            items.insert(item)
        }
        return items.count == 1 ? items.first : nil
    }
}

struct TraceActivityLink: Codable, Sendable {
    let itemID: String?

    init?(_ fields: [JSONObject]) {
        guard let claim = TraceItemClaim(fields, key: "agenttracter.activity.item_id") else { return nil }
        itemID = claim.itemID
    }

    struct Target {
        let span: TelemetryRecord
        let itemID: String
        let requiresFinalResponse: Bool
    }

    static func target(for span: TelemetryRecord, claims: [TelemetryRecord],
                       completions: Set<String>) -> Target? {
        let output = claims.filter { $0.traceOutputLink != nil }
        let activity = claims.filter { $0.traceActivityLink != nil }
        let scope = span.attributes.filter { OTLP.identityDimensions.contains($0.key) }
        var items: Set<String> = []
        for record in activity {
            guard let item = record.traceActivityLink?.itemID,
                  record.attributes.filter({ OTLP.identityDimensions.contains($0.key) }) == scope else { return nil }
            items.insert(item)
        }
        if !output.isEmpty {
            guard let item = TraceOutputLink.exactItem(in: output, for: span, completions: completions) else { return nil }
            items.insert(item)
        }
        guard items.count == 1, let item = items.first else { return nil }
        return Target(span: span, itemID: item, requiresFinalResponse: !output.isEmpty)
    }
}

enum TelemetrySpanFilter: Hashable {
    case retrieval, failed

    func matches(_ record: TelemetryRecord) -> Bool {
        switch self {
        case .retrieval: record.isRetrieval
        case .failed: record.spanFailed
        }
    }
}

struct TraceFocus: Hashable {
    let traceID: String
    var spanID: String? = nil
}

struct TelemetryTurnScope: Hashable, Sendable {
    let id: String
    let thread: String
    let conversations: Set<String>

    var searchIDs: Set<String> { conversations.union([thread]) }

    func matches(_ record: TelemetryRecord) -> Bool {
        let turn = Set(OTLP.turnDimensions.compactMap { record.attributes[$0] })
        guard turn == [id] else { return false }
        let threads = Set(OTLP.threadDimensions.compactMap { record.attributes[$0] })
        let aliases = Set(OTLP.conversationDimensions.compactMap { record.attributes[$0] })
        if threads.isEmpty, aliases.isEmpty {
            // Older metric records carried only the projected session identity.
            guard record.kind == .metric, let session = record.session else { return false }
            return conversations.contains(session)
        }
        return threads.isSubset(of: [thread]) && aliases.isSubset(of: conversations)
    }
}

enum EvaluationTarget: Equatable {
    case span(TraceFocus), awaitingSpan(TraceFocus), response(String), ambiguous(String), conflict, unavailable

    static func resolve(_ record: TelemetryRecord, hasSpan: (TraceFocus) throws -> Bool,
                        spansForResponse: (String) throws -> Set<TraceFocus>,
                        responsesForSpan: (TraceFocus) throws -> Set<String>) throws -> Self {
        guard let evaluation = record.evaluation else { return .unavailable }
        if let trace = record.trace, let spanID = trace.spanID {
            let focus = TraceFocus(traceID: trace.traceID, spanID: spanID)
            guard try hasSpan(focus) else { return .awaitingSpan(focus) }
            if let response = evaluation.responseID {
                let reported = try responsesForSpan(focus)
                if !reported.isEmpty, reported != [response] { return .conflict }
            }
            return .span(focus)
        }
        guard let id = evaluation.responseID else { return .unavailable }
        let matches = try spansForResponse(id)
        if matches.count > 1 { return .ambiguous(id) }
        guard let match = matches.first else { return .response(id) }
        return try responsesForSpan(match) == [id] ? .span(match) : .conflict
    }
}

struct TraceCandidateCriteria {
    struct ScoreThresholds {
        let below: Double?
        let atLeast: Double?
    }

    let interval: DateInterval
    let invocationMilliseconds: Double?
    let scores: [String: ScoreThresholds]

    func contains(_ time: Date) -> Bool { interval.start <= time && time < interval.end }
}

struct TraceCandidate: Identifiable {
    struct Evidence: Identifiable {
        typealias Reason = EvaluationTraceReason
        struct ID: Hashable {
            let reason: Reason
            let record: UUID
        }

        let reason: Reason
        let focus: TraceFocus
        let record: TelemetryRecord
        var id: ID { ID(reason: reason, record: record.id) }

        var traceSource: EvaluationDataset.Example.TraceSource? {
            guard let spanID = focus.spanID else { return nil }
            return .init(traceID: focus.traceID, spanID: spanID, reason: reason,
                         evaluationEventID: reason.requiresScore ? record.id : nil)
        }

        func matchesCurrent(span: TelemetryRecord?, score: () throws -> TelemetryRecord?,
                            resolve: (TelemetryRecord) throws -> EvaluationTarget) throws -> Bool {
            guard let span, span.spanFocus == focus else { return false }
            if reason.requiresScore {
                guard let current = try score(), current.id == record.id,
                      let signal = current.evaluation, signal.error == nil, signal.value?.isFinite == true,
                      try resolve(current) == .span(focus) else { return false }
                return reason == .lowScore || (span.isTimedRootInvocation && span.trace?.status == .ok)
            }
            guard span.id == record.id else { return false }
            return reason == .failedSpan ? span.spanFailed : span.isTimedRootInvocation
        }
    }

    let id: String
    let evidence: [Evidence]

    static func collect(spans: [TelemetryRecord], scores: [TelemetryRecord], criteria: TraceCandidateCriteria,
                        resolve: (TelemetryRecord) throws -> EvaluationTarget) throws -> [Self] {
        var byTrace: [String: [Evidence]] = [:]
        var successfulInvocations = Set<TraceFocus>()
        var positiveEvidence: [Evidence] = []
        for span in spans {
            try Task.checkCancellation()
            guard let focus = span.spanFocus else { continue }
            if span.spanFailed {
                byTrace[focus.traceID, default: []].append(.init(reason: .failedSpan, focus: focus, record: span))
            }
            guard span.isTimedRootInvocation else { continue }
            if span.trace?.status == .ok { successfulInvocations.insert(focus) }
            if let minimum = criteria.invocationMilliseconds, minimum.isFinite, minimum >= 0,
               let duration = span.sum, duration >= minimum {
                byTrace[focus.traceID, default: []].append(.init(reason: .slowInvocation, focus: focus, record: span))
            }
        }
        for record in scores {
            try Task.checkCancellation()
            guard let score = record.evaluation, score.error == nil, let value = score.value,
                  let bounds = criteria.scores[score.name] else { continue }
            let low = bounds.below.map { $0.isFinite && value < $0 } ?? false
            let high = bounds.atLeast.map { $0.isFinite && value >= $0 } ?? false
            guard low || high, case .span(let focus) = try resolve(record) else { continue }
            if low {
                byTrace[focus.traceID, default: []].append(.init(reason: .lowScore, focus: focus, record: record))
            } else if successfulInvocations.contains(focus) {
                positiveEvidence.append(.init(reason: .successfulInvocation, focus: focus, record: record))
            }
        }
        let adverse = Set(byTrace.keys)
        for evidence in positiveEvidence where !adverse.contains(evidence.focus.traceID) {
            byTrace[evidence.focus.traceID, default: []].append(evidence)
        }
        return byTrace.map { Self(id: $0.key, evidence: $0.value) }.sorted { lhs, rhs in
            let left = lhs.evidence.map { $0.record.at }.max() ?? .distantPast
            let right = rhs.evidence.map { $0.record.at }.max() ?? .distantPast
            return (left, lhs.id) > (right, rhs.id)
        }
    }
}

struct MetricHistogram: Codable, Equatable {
    struct Interval: Equatable {
        let lowerExclusive: Double?
        let upperInclusive: Double?
    }

    let bounds: [Double]
    let counts: [UInt64]
    let observations: UInt64

    init?(_ point: JSONObject) {
        guard let rawBounds = point["explicitBounds"] as? [Any],
              let rawCounts = point["bucketCounts"] as? [Any],
              rawCounts.count == rawBounds.count + 1,
              let observations = Self.unsigned(point["count"]) else { return nil }
        let bounds = rawBounds.compactMap { ($0 as? NSNumber)?.doubleValue }
        guard bounds.count == rawBounds.count, bounds.allSatisfy(\.isFinite),
              zip(bounds, bounds.dropFirst()).allSatisfy({ $0 < $1 }) else { return nil }
        let counts = rawCounts.compactMap(Self.unsigned)
        guard counts.count == rawCounts.count else { return nil }
        var total: UInt64 = 0
        for count in counts {
            let (sum, overflow) = total.addingReportingOverflow(count)
            guard !overflow else { return nil }
            total = sum
        }
        guard total == observations else { return nil }
        self.bounds = bounds
        self.counts = counts
        self.observations = observations
    }

    private init(bounds: [Double], counts: [UInt64], observations: UInt64) {
        self.bounds = bounds
        self.counts = counts
        self.observations = observations
    }

    static func combine(_ histograms: [Self]) -> Self? {
        guard let first = histograms.first else { return nil }
        var counts = first.counts
        var observations = first.observations
        for histogram in histograms.dropFirst() {
            guard histogram.bounds == first.bounds else { return nil }
            let (total, observationOverflow) = observations.addingReportingOverflow(histogram.observations)
            guard !observationOverflow else { return nil }
            observations = total
            for index in counts.indices {
                let (count, overflow) = counts[index].addingReportingOverflow(histogram.counts[index])
                guard !overflow else { return nil }
                counts[index] = count
            }
        }
        return Self(bounds: first.bounds, counts: counts, observations: observations)
    }

    func interval(forQuantile quantile: Double) -> Interval? {
        guard observations > 0, !bounds.isEmpty, (0...1).contains(quantile) else { return nil }
        let rank = max(1, ceil(quantile * Double(observations)))
        var seen: UInt64 = 0
        for (index, count) in counts.enumerated() {
            seen += count
            if Double(seen) >= rank {
                return Interval(lowerExclusive: index == 0 ? nil : bounds[index - 1],
                                upperInclusive: index == bounds.count ? nil : bounds[index])
            }
        }
        return nil
    }

    private static func unsigned(_ value: Any?) -> UInt64? {
        if let text = value as? String { return UInt64(text) }
        if let number = value as? NSNumber { return UInt64(number.stringValue) }
        return nil
    }
}

struct TraceContext: Codable, Equatable {
    enum Status: Int, Codable { case unset, ok, error }
    struct Link: Codable, Equatable, Hashable {
        let traceID: String
        let spanID: String
    }

    let traceID: String
    let spanID: String?
    let parentID: String?
    let status: Status?
    let startedAt: Date?
    let endedAt: Date?
    let links: [Link]

    init?(_ wire: JSONObject, isSpan: Bool) {
        guard let traceID = Self.identifier(wire.string("traceId"), length: 32) else { return nil }
        let spanID = Self.identifier(wire.string("spanId"), length: 16)
        if isSpan, spanID == nil { return nil }
        self.traceID = traceID
        self.spanID = spanID
        let parentID = Self.identifier(wire.string("parentSpanId"), length: 16)
        self.parentID = isSpan ? parentID : nil
        status = isSpan ? [Status.unset, .ok, .error].first {
            Double($0.rawValue) == wire.object("status")?.number("code")
        } : nil
        let start = OTLP.nanoseconds(wire[isSpan ? "startTimeUnixNano" : "timeUnixNano"])
        let end = isSpan ? OTLP.nanoseconds(wire["endTimeUnixNano"]) : nil
        startedAt = start.map(OTLP.date)
        endedAt = start.flatMap { start in end.flatMap { $0 >= start ? OTLP.date($0) : nil } }
        var seen: Set<Link> = []
        links = isSpan ? wire.objects("links").compactMap { linked in
            guard let traceID = Self.identifier(linked.string("traceId"), length: 32),
                  let spanID = Self.identifier(linked.string("spanId"), length: 16) else { return nil }
            let link = Link(traceID: traceID, spanID: spanID)
            return seen.insert(link).inserted ? link : nil
        } : []
    }

    static func identifier(_ raw: String?, length: Int) -> String? {
        EvaluationPrivacy.hexIdentity(raw, length: length)
    }
}

struct TraceTimeline {
    struct Row: Identifiable {
        enum Relationship { case root, child, missingParent, cycle }
        let record: TelemetryRecord
        let depth: Int
        let relationship: Relationship
        var id: UUID { record.id }
    }

    let id: String
    let rows: [Row]
    let events: [TelemetryRecord]
    let begin: Date?
    let end: Date?

    init(id: String, records: [TelemetryRecord]) {
        self.id = id
        let spans = records.filter { $0.kind == .span && $0.trace?.spanID != nil }
        events = records.filter { $0.kind == .event }
        begin = spans.compactMap { $0.trace?.startedAt }.min()
        end = spans.compactMap { $0.trace?.endedAt ?? $0.trace?.startedAt }.max()

        let spanIDs = Set(spans.compactMap { $0.trace?.spanID })
        var children: [String: [TelemetryRecord]] = [:]
        var roots: [Row] = []
        for span in spans {
            if let parent = span.trace?.parentID, spanIDs.contains(parent) {
                children[parent, default: []].append(span)
            } else {
                roots.append(Row(record: span, depth: 0,
                                 relationship: span.trace?.parentID == nil ? .root : .missingParent))
            }
        }
        var visited: Set<String> = []
        var ordered: [Row] = []
        func visit(_ root: Row) {
            var stack = [root]
            while let row = stack.popLast() {
                guard let spanID = row.record.trace?.spanID, visited.insert(spanID).inserted else { continue }
                ordered.append(row)
                for child in (children[spanID] ?? []).reversed() {
                    stack.append(Row(record: child, depth: row.depth + 1, relationship: .child))
                }
            }
        }
        for root in roots { visit(root) }
        for span in spans {
            // A disconnected component after the root pass has a cyclic parent chain.
            visit(Row(record: span, depth: 0, relationship: .cycle))
        }
        rows = ordered
    }
}

@MainActor
final class TelemetryStore: ObservableObject {
    private(set) var records: [TelemetryRecord] = []
    private var metrics: [String: MetricSeries] = [:]

    private struct MetricSeries {
        var individual: [TelemetryRecord] = []
        var cumulative: [String: TelemetryRecord] = [:]
    }
    private struct Batch {
        let records: [TelemetryRecord]
        var receipt: CheckedContinuation<Void, Error>? = nil
    }
    @Published private(set) var error: String?
    @Published private(set) var revision = 0
    @Published private(set) var finOpsRevision = 0
    @Published private(set) var evaluationRevision = 0
    @Published private(set) var evaluationTargetRevision = 0
    @Published private(set) var propagationRevision = 0
    @Published private(set) var latencyRevision = 0
    let traceChanges = PassthroughSubject<Set<String>, Never>()
    private let archive: TelemetryArchive?
    private var summary: TelemetryArchive.Summary?
    private var queue: [Batch] = []
    private var writer: Task<Void, Never>?

    init(persistence: Bool = true, directory: URL = TelemetryArchive.defaultDirectory) {
        archive = persistence ? TelemetryArchive(directory: directory) : nil
    }

    var lastArchivedSignal: Date? { summary?.lastArchivedSignal ?? records.last?.at }
    var hasRecords: Bool { summary?.hasRecords ?? !records.isEmpty }

    func restore() async {
        guard let archive, summary == nil else { return }
        do {
            publish(try await archive.load())
            finOpsRevision &+= 1
            evaluationRevision &+= 1
            evaluationTargetRevision &+= 1
            propagationRevision &+= 1
            latencyRevision &+= 1
        }
        catch { self.error = "Telemetry could not be loaded: \(error.localizedDescription)" }
    }

    func append(_ incoming: [TelemetryRecord]) {
        guard !incoming.isEmpty else { return }
        guard let archive else {
            records.append(contentsOf: incoming)
            indexMetrics(in: incoming)
            revision &+= 1
            notifyFinOpsChanges(in: incoming)
            notifyTraceChanges(in: incoming)
            notifyEvaluationChanges(in: incoming)
            notifyPropagationChanges(in: incoming)
            notifyLatencyChanges(in: incoming)
            return
        }
        enqueue(Batch(records: incoming), archive: archive)
    }

    func acceptExport(_ incoming: [TelemetryRecord]) async throws {
        guard !incoming.isEmpty else { return }
        guard let archive else { append(incoming); return }
        try await withCheckedThrowingContinuation { receipt in
            enqueue(Batch(records: incoming, receipt: receipt), archive: archive)
        }
    }

    private func enqueue(_ batch: Batch, archive: TelemetryArchive) {
        queue.append(batch)
        guard writer == nil else { return }
        writer = Task { [weak self] in
            await self?.saveQueued(to: archive)
        }
    }

    func flush() async {
        await writer?.value
    }

    func runMetrics(in scope: TelemetryTurnScope) async throws -> [TelemetryRecord] {
        if let archive { return try await archive.metrics(in: scope) }
        return records.filter { $0.kind == .metric && scope.matches($0) }
    }

    func finOpsUsage(source: FinOpsUsage.Source = .codex) async throws -> [FinOpsUsage] {
        if source == .openTelemetry { return try await inferenceTokenUsage().reportWindows }
        if let archive { return try await archive.finOpsUsage() }
        return FinOpsUsage.windows(records)
    }

    func inferenceTokenUsage() async throws -> InferenceTokenUsage {
        if let archive { return try await archive.inferenceTokenUsage() }
        return InferenceTokenUsage(records: records)
    }

    func latencyReport(_ metric: LatencyMetric) async throws -> LatencyReport {
        if let archive { return try await archive.latencyReport(metric) }
        return LatencyReport(metric: metric, records: records)
    }

    func traceRecords(_ id: String) async throws -> [TelemetryRecord] {
        let id = id.lowercased()
        if let archive { return try await archive.traceRecords(id) }
        var seen: Set<String> = []
        return records.filter { record in
            guard let trace = record.trace, trace.traceID == id else { return false }
            guard record.kind == .span, let spanID = trace.spanID else { return true }
            return seen.insert(spanID).inserted
        }.sorted { $0.at < $1.at }
    }

    func containsTrace(_ id: String) async throws -> Bool {
        if let archive { return try await archive.containsTrace(id) }
        return records.contains { $0.trace?.traceID == id }
    }

    func traceTimeline(_ id: String) async throws -> TraceTimeline {
        let id = id.lowercased()
        if let archive { return try await archive.traceTimeline(id) }
        return TraceTimeline(id: id, records: try await traceRecords(id))
    }

    func traces(on turns: Set<TelemetryTurnScope>) async throws -> [TelemetryRecord] {
        guard !turns.isEmpty else { return [] }
        if let archive { return try await archive.traces(on: turns) }
        var seen: Set<TraceFocus> = []
        var traces: [String: TelemetryRecord] = [:]
        for record in records {
            guard let focus = record.spanFocus, seen.insert(focus).inserted,
                  turns.contains(where: { $0.matches(record) }) else { continue }
            traces[focus.traceID] = record
        }
        return traces.sorted { ($0.value.at, $0.key) > ($1.value.at, $1.key) }.map(\.value)
    }

    func evaluationRecords() async throws -> [TelemetryRecord] {
        if let archive { return try await archive.evaluationRecords() }
        return records.reversed().filter { $0.evaluation != nil }
    }

    func traceContinuity(for record: TelemetryRecord) async throws -> TraceContinuity? {
        guard let exchange = record.exchange else { return nil }
        let peers: [TelemetryRecord]
        if let archive { peers = try await archive.exchangeParticipants(exchange) }
        else { peers = records.filter { $0.exchange?.id == exchange.id && $0.exchange?.transport == exchange.transport } }
        return TraceContinuity.resolve(record, among: peers)
    }

    func evaluationTarget(for record: TelemetryRecord) async throws -> EvaluationTarget {
        if let archive { return try await archive.evaluationTarget(for: record) }
        return try memoryEvaluationTarget(for: record)
    }

    func traceCandidates(matching criteria: TraceCandidateCriteria) async throws -> [TraceCandidate] {
        if let archive { return try await archive.traceCandidates(matching: criteria) }
        var seen = Set<TraceFocus>()
        let spans = records.filter {
            guard let focus = $0.spanFocus, seen.insert(focus).inserted else { return false }
            return criteria.contains($0.at)
        }
        let scores = records.filter { $0.evaluation != nil && criteria.contains($0.at) }
        return try TraceCandidate.collect(spans: spans, scores: scores, criteria: criteria,
                                          resolve: memoryEvaluationTarget(for:))
    }

    func verifiedTraceSpan(for evidence: TraceCandidate.Evidence) async throws -> TelemetryRecord {
        guard let traceSource = evidence.traceSource, traceSource.isValid else {
            throw EvaluationDatasetError.traceEvidenceUnavailable
        }
        if let archive {
            if let span = try await archive.verifiedSpan(for: evidence) { return span }
        } else {
            if let span = records.first(where: { $0.spanFocus == evidence.focus }),
               try evidence.matchesCurrent(span: span, score: {
                   records.first { $0.kind == .event && $0.id == evidence.record.id }
               }, resolve: memoryEvaluationTarget(for:)) { return span }
        }
        throw EvaluationDatasetError.traceEvidenceUnavailable
    }

    func exactTraceOutput(for evidence: TraceCandidate.Evidence) async throws -> (TelemetryRecord, String)? {
        if let archive { return try await archive.exactTraceOutput(for: evidence) }
        let span = try await verifiedTraceSpan(for: evidence)
        let peers = records.filter { $0.spanFocus == evidence.focus }
        let reported = peers.filter { $0.traceOutputLink != nil }
        let completions = Set(peers.compactMap(\.completionID))
        return TraceOutputLink.exactItem(in: reported, for: span, completions: completions).map { (span, $0) }
    }

    func traceActivity(for focus: TraceFocus) async throws -> TraceActivityLink.Target? {
        if let archive { return try await archive.traceActivity(for: focus) }
        let peers = records.filter { $0.spanFocus == focus }
        guard let span = peers.first else { return nil }
        return TraceActivityLink.target(for: span, claims: peers, completions: Set(peers.compactMap(\.completionID)))
    }

    private func memoryEvaluationTarget(for record: TelemetryRecord) throws -> EvaluationTarget {
        try EvaluationTarget.resolve(record, hasSpan: { focus in
            records.contains { $0.spanFocus == focus }
        }, spansForResponse: { response in
            Set(records.lazy.filter { $0.completionID == response }.compactMap(\.spanFocus))
        }, responsesForSpan: { focus in
            Set(records.lazy.filter { $0.spanFocus == focus }.compactMap(\.completionID))
        })
    }

    private func saveQueued(to archive: TelemetryArchive) async {
        defer { writer = nil }
        while !queue.isEmpty {
            let batches = queue
            queue.removeAll()
            let incoming = batches.flatMap(\.records)
            do {
                publish(try await archive.append(incoming))
                notifyFinOpsChanges(in: incoming)
                notifyTraceChanges(in: incoming)
                notifyEvaluationChanges(in: incoming)
                notifyPropagationChanges(in: incoming)
                notifyLatencyChanges(in: incoming)
                for batch in batches { batch.receipt?.resume() }
            }
            catch {
                let unresolved = batches + queue
                queue = unresolved.filter { $0.receipt == nil }
                for batch in unresolved { batch.receipt?.resume(throwing: error) }
                self.error = "Telemetry could not be saved: \(error.localizedDescription)"
                return
            }
        }
    }

    private func publish(_ summary: TelemetryArchive.Summary) {
        self.summary = summary
        error = nil
        revision &+= 1
    }

    private func notifyTraceChanges(in records: [TelemetryRecord]) {
        let identities = Set(records.compactMap { $0.trace?.traceID })
        if !identities.isEmpty { traceChanges.send(identities) }
    }

    private func notifyFinOpsChanges(in records: [TelemetryRecord]) {
        if records.contains(where: {
            $0.kind == .metric && ($0.name == FinOpsUsage.metric || InferenceTokenUsage.Category(rawValue: $0.name) != nil)
        }) {
            finOpsRevision &+= 1
        }
    }

    private func notifyEvaluationChanges(in records: [TelemetryRecord]) {
        let scoresChanged = records.contains { $0.evaluation != nil }
        if scoresChanged { evaluationRevision &+= 1 }
        if scoresChanged || records.contains(where: { $0.completionID != nil }) { evaluationTargetRevision &+= 1 }
    }

    private func notifyPropagationChanges(in records: [TelemetryRecord]) {
        if records.contains(where: { $0.exchange != nil }) { propagationRevision &+= 1 }
    }

    private func notifyLatencyChanges(in records: [TelemetryRecord]) {
        if records.contains(where: { $0.histogram != nil && LatencyMetric(rawValue: $0.name) != nil }) {
            latencyRevision &+= 1
        }
    }

    func page(kind: TelemetryRecord.Kind?, query: String, before: Int64?, after: Int64? = nil,
              spanFilter: TelemetrySpanFilter? = nil) async throws -> TelemetryPage {
        let size = 100
        if let archive {
            return try await archive.page(kind: kind, query: query, before: before, after: after, size: size,
                                          spanFilter: spanFilter)
        }
        var canonicalSpans: Set<Int> = []
        if spanFilter != nil {
            var seen: Set<TraceFocus> = []
            for (index, record) in records.enumerated() {
                if let focus = record.spanFocus, seen.insert(focus).inserted { canonicalSpans.insert(index) }
            }
        }
        let end = min(records.count, before.map { Int($0) - 1 } ?? records.count)
        let matches = records.indices.prefix(max(0, end)).reversed().lazy.filter { index in
            let record = self.records[index]
            if let spanFilter, !canonicalSpans.contains(index) || !spanFilter.matches(record) { return false }
            return Int64(index + 1) > (after ?? 0) && (kind == nil || kind == record.kind) &&
                (query.isEmpty || ([record.name, record.session ?? ""] + record.attributes.values)
                    .contains { $0.localizedCaseInsensitiveContains(query) })
        }.prefix(size + 1)
        let indices = Array(matches)
        return TelemetryPage(records: indices.prefix(size).map { records[$0] },
                             next: indices.count > size ? Int64(indices[size - 1] + 1) : nil,
                             newest: indices.first.map { Int64($0 + 1) })
    }

    private func indexMetrics(in incoming: [TelemetryRecord]) {
        for sample in incoming where sample.kind == .metric {
            if sample.cumulative == true {
                let key = sample.seriesKey
                if metrics[sample.name]?.cumulative[key].map({ $0.at <= sample.at }) ?? true {
                    metrics[sample.name, default: MetricSeries()].cumulative[key] = sample
                }
            } else {
                metrics[sample.name, default: MetricSeries()].individual.append(sample)
            }
        }
    }

    func samples(_ prefix: String) -> [TelemetryRecord] {
        guard let series = metrics["codex." + prefix] else { return [] }
        return series.individual + Array(series.cumulative.values)
    }

    func total(_ name: String, tokenType: String? = nil) -> Double? {
        if let summary {
            let rows = summary.rollups.filter {
                $0.name == "codex." + name && $0.values > 0 && (tokenType == nil || tokenType == $0.tokenType)
            }
            return rows.isEmpty ? nil : rows.map(\.sum).reduce(0, +)
        }
        let values = samples(name).filter { tokenType == nil || $0.attributes["token_type"] == tokenType }.compactMap(\.sum)
        return values.isEmpty ? nil : values.reduce(0, +)
    }

    func mean(_ name: String) -> Double? {
        if let summary {
            let rows = summary.rollups.filter { $0.name == "codex." + name }
            let count = rows.map(\.meanCount).reduce(0, +)
            return count > 0 ? rows.map(\.meanSum).reduce(0, +) / count : nil
        }
        let samples = samples(name).filter { $0.sum != nil && $0.count != nil }
        let count = samples.compactMap(\.count).reduce(0, +)
        return count > 0 ? samples.compactMap(\.sum).reduce(0, +) / count : nil
    }

    func outcomes(_ name: String) -> MetricOutcomes {
        let rows: [(String, Double)]
        if let summary {
            rows = summary.rollups.filter { $0.name == "codex." + name && $0.values > 0 }.map { ($0.outcome, $0.sum) }
        } else {
            rows = samples(name).compactMap { sample in
                guard let total = sample.sum else { return nil }
                let outcome = sample.attributes["success"] ?? sample.attributes["status"] ?? sample.attributes["result"]
                return (outcome?.lowercased() ?? "", total)
            }
        }
        return MetricOutcomes(rows: rows, usesHTTPStatus: name == "api_request")
    }
}

struct MetricOutcomes {
    private(set) var failed: Double = 0
    private(set) var succeeded: Double = 0
    private(set) var other: Double = 0
    private(set) var hasClassifiedSamples = false

    var classified: Double { succeeded + failed }
    var failureRate: Double? { classified > 0 ? failed / classified : nil }

    init(rows: [(String, Double)], usesHTTPStatus: Bool) {
        for (state, count) in rows where count.isFinite && count >= 0 {
            if usesHTTPStatus, let status = Int(state), (200...599).contains(status) {
                hasClassifiedSamples = true
                if status >= 400 { failed += count } else { succeeded += count }
                continue
            }
            switch state {
            case "false", "error", "failure", "failed", "errored", "timeout":
                hasClassifiedSamples = true
                failed += count
            case "true", "ok", "success", "succeeded", "completed", "passed":
                hasClassifiedSamples = true
                succeeded += count
            default:
                other += count
            }
        }
    }
}

enum OTLP {
    static let finishReasonsAttribute = "gen_ai.response.finish_reasons"
    private static let retrievalLimit = "gen_ai.retrieval.top_k"
    private static let retrievalSource = "gen_ai.data_source.id"
    private static let embeddingDimensions = "gen_ai.embeddings.dimension.count"
    static let typedSpanAttributes: Set<String> = [finishReasonsAttribute, retrievalLimit, retrievalSource, embeddingDimensions]
    private static let knownFinishReasons: Set<String> = [
        "stop", "length", "content_filter", "tool_calls", "function_call", "interrupted", "error"
    ]
    static let threadDimensions = ["thread.id", "thread_id", "codex.thread_id"]
    static let sessionDimensions = ["thread.id", "thread_id", "conversation.id", "conversation_id",
                                    "codex.conversation.id", "codex.conversation_id", "codex.thread_id",
                                    "gen_ai.conversation.id"]
    static let conversationDimensions = sessionDimensions.filter { !threadDimensions.contains($0) }
    static let turnDimensions = ["turn.id", "turn_id"]
    static let identityDimensions = Set(sessionDimensions + turnDimensions)
    private static let conflictingIdentity = "[conflicting identifiers]"
    private static let latencyDimensions: Set<String> = [
        "service.instance.id", "service.namespace", "service.version",
        "gen_ai.provider.name", "gen_ai.operation.name", "gen_ai.request.model",
        "gen_ai.response.model", "gen_ai.tool.name", "error.type", "gen_ai.conversation.id",
        "gen_ai.token.modality", "gen_ai.token.type"
    ]

    private static let safeDimensions: Set<String> = [
        "auth_mode", "originator", "session_source", "model", "app.version", "status", "success",
        "kind", "tool", "token_type", "approved", "hook_name", "source", "server_name",
        "server", "result", "error_type", "attempt", "duration_ms", "http.status_code",
        "service.name", "deployment.environment", "event.name", "codex.event.name",
        "thread.id", "thread_id", "conversation.id", "conversation_id", "codex.conversation.id",
        "codex.conversation_id", "codex.thread_id", "turn_id", "turn.id", "process.pid"
    ]

    static func dimensions(_ items: [JSONObject]) -> [String: String] {
        var result: [String: String] = [:]
        for item in items {
            guard let key = item.string("key"), safeDimensions.contains(key) || latencyDimensions.contains(key) else { continue }
            let value = item.object("value")
            if identityDimensions.contains(key) {
                let identity = value?.string("stringValue").map(EvaluationPrivacy.redact) ?? conflictingIdentity
                if let previous = result[key], previous != identity {
                    result[key] = conflictingIdentity
                } else {
                    result[key] = identity
                }
                continue
            }
            guard let value else { continue }
            if let text = value.string("stringValue") {
                result[key] = EvaluationPrivacy.redact(text)
            }
            if let number = value.number("intValue") ?? value.number("doubleValue") { result[key] = String(number) }
            if let boolean = value["boolValue"] as? Bool { result[key] = String(boolean) }
        }
        return result
    }

    private static func session(_ attributes: [String: String]) -> String? {
        sessionDimensions.lazy.compactMap { attributes[$0] }.first
    }

    private static func attributedDimensions(resource: [String: String], signal: [String: String]) -> [String: String] {
        var attributes = resource.merging(signal) { _, new in new }
        for (group, directKeys) in [(sessionDimensions, threadDimensions), (turnDimensions, turnDimensions)] {
            let containsConflict = group.contains { key in
                let enclosing = resource[key]
                let reported = signal[key]
                return enclosing.map(unattributable) == true || reported.map(unattributable) == true ||
                    (enclosing != nil && reported != nil && enclosing != reported)
            }
            if containsConflict || Set(directKeys.compactMap { attributes[$0] }).count > 1 {
                for key in group { attributes.removeValue(forKey: key) }
            }
        }
        return attributes
    }

    private static func unattributable(_ value: String) -> Bool {
        value == conflictingIdentity || value.contains("[redacted]")
    }

    static func nanoseconds(_ value: Any?) -> UInt64? {
        let integer: UInt64?
        if let text = value as? String {
            integer = UInt64(text)
        } else if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            integer = UInt64(number.stringValue) ?? UInt64(exactly: number.doubleValue)
        } else {
            integer = nil
        }
        return integer.flatMap { $0 > 0 ? $0 : nil }
    }

    static func date(_ nanoseconds: UInt64) -> Date {
        Date(timeIntervalSince1970: Double(nanoseconds) / 1_000_000_000)
    }

    static func decode(_ root: JSONObject, path: String) -> [TelemetryRecord]? {
        switch path {
        case "/v1/metrics":
            guard root["resourceMetrics"] != nil else { return root.isEmpty ? [] : nil }
            return root.objects("resourceMetrics").flatMap { resource in
                let resourceDimensions = dimensions(resource.object("resource")?.objects("attributes") ?? [])
                return resource.objects("scopeMetrics").flatMap { scope in
                    let identity = scope.object("scope")
                    let stream = metricStream(resource: resourceDimensions, scope: identity?.string("name"),
                                                 version: identity?.string("version"),
                                                 hasScopeAttributes: !(identity?.objects("attributes") ?? []).isEmpty,
                                                 schemas: [resource.string("schemaUrl"), scope.string("schemaUrl")])
                    return scope.objects("metrics").flatMap { metric -> [TelemetryRecord] in
                        guard let name = metric.string("name"),
                              let bucket = ["gauge", "sum", "histogram", "exponentialHistogram", "summary"].first(where: { metric[$0] != nil }),
                              let values = metric.object(bucket) else { return [] }
                        let temporal = temporality(values)
                        return values.objects("dataPoints").compactMap { point in
                            metricRecord(point, name: name, unit: metric.string("unit"), resource: resourceDimensions,
                                         cumulative: temporal == .cumulative, histogram: bucket == "histogram",
                                         stream: stream, temporality: temporal,
                                         monotonic: bucket == "sum" && values["isMonotonic"] as? Bool == true)
                        }
                    }
                }
            }
        case "/v1/logs", "/v1/traces":
            let isLog = path == "/v1/logs"
            let key = isLog ? "resourceLogs" : "resourceSpans"
            guard root[key] != nil else { return root.isEmpty ? [] : nil }
            return root.objects(key).flatMap { resource in
                let base = dimensions(resource.object("resource")?.objects("attributes") ?? [])
                return resource.objects(isLog ? "scopeLogs" : "scopeSpans").flatMap { scope in
                    scope.objects(isLog ? "logRecords" : "spans").map { entry in
                        signalRecord(entry, resource: base, isLog: isLog)
                    }
                }
            }
        default: return nil
        }
    }

    private static func temporality(_ wire: JSONObject) -> MetricWindow.Temporality? {
        switch wire.string("aggregationTemporality") {
        case "AGGREGATION_TEMPORALITY_DELTA": return .delta
        case "AGGREGATION_TEMPORALITY_CUMULATIVE": return .cumulative
        default:
            return wire.number("aggregationTemporality").flatMap(Int.init(exactly:))
                .flatMap(MetricWindow.Temporality.init(rawValue:))
        }
    }

    static func metricStream(resource: [String: String], scope: String?, version: String?,
                                hasScopeAttributes: Bool, schemas: [String?] = []) -> MetricWindow.Stream? {
        guard let service = resource["service.name"], !service.isEmpty,
              let instance = resource["service.instance.id"], !instance.isEmpty,
              !resource.values.contains(where: unattributable),
              let scope, !scope.isEmpty, EvaluationPrivacy.passesRedactionCheck(scope),
              version.map(EvaluationPrivacy.passesRedactionCheck) ?? true, !hasScopeAttributes else { return nil }
        let schemaValues = schemas.map { $0 ?? "" }
        let schemaIdentity = schemaValues.contains(where: { !$0.isEmpty })
            ? (try? JSONEncoder().encode(schemaValues)).map { SHA256.hash(data: $0).description }
            : nil
        return .init(instance: instance, scope: scope, version: version.flatMap { $0.isEmpty ? nil : $0 },
                     schemaIdentity: schemaIdentity)
    }

    static func metricRecord(_ point: JSONObject, name: String, unit: String?, resource: [String: String],
                             cumulative: Bool, histogram: Bool = false, stream: MetricWindow.Stream? = nil,
                             temporality: MetricWindow.Temporality? = nil, attributeCount: Int? = nil,
                             monotonic: Bool = false) -> TelemetryRecord? {
        if let flags = point.number("flags").flatMap(UInt32.init(exactly:)), flags & 1 != 0 { return nil }
        let fields = point.objects("attributes")
        let dimensions = dimensions(fields)
        let attributes = attributedDimensions(resource: resource, signal: dimensions)
        let sum = point.number("sum") ?? point.number("asInt") ?? point.number("asDouble")
        let end = nanoseconds(point["timeUnixNano"])
        let distribution = histogram ? MetricHistogram(point) : nil
        let isInferenceCounter = monotonic && InferenceTokenUsage.Category(rawValue: name) != nil
        let startTime = nanoseconds(point["startTimeUnixNano"])
        let window: MetricWindow? = distribution != nil || isInferenceCounter ?
            end.map {
                let complete = dimensions.count == (attributeCount ?? fields.count) &&
                    !dimensions.values.contains(where: unattributable) &&
                    attributes.count == Set(resource.keys).union(dimensions.keys).count
                return MetricWindow(stream: complete ? stream : nil, start: startTime,
                                       end: $0, temporality: temporality)
            } : nil
        let counter = isInferenceCounter ? window.flatMap { window in
            exactTokenCount(point).map { InferenceTokenUsage.Counter(window: window, tokens: $0) }
        } : nil
        let start = point.string("startTimeUnixNano").flatMap { UInt64($0) != nil ? $0 : nil }
            ?? point.number("startTimeUnixNano").flatMap { UInt64(exactly: $0) }.map(String.init)
        return TelemetryRecord(kind: .metric, name: EvaluationPrivacy.redact(name), at: end.map(date) ?? .now,
            session: session(attributes), attributes: attributes, count: point.number("count"),
            sum: sum.flatMap { $0.isFinite ? $0 : nil }, unit: unit.map(EvaluationPrivacy.redact),
            seriesStart: start,
            cumulative: cumulative, histogram: distribution, histogramWindow: distribution == nil ? nil : window,
            inferenceTokenCounter: counter)
    }

    private static func exactTokenCount(_ point: JSONObject) -> UInt64? {
        if let text = point.string("asInt") { return UInt64(text) }
        if let number = point["asInt"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            return UInt64(number.stringValue)
        }
        guard let number = point["asDouble"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return UInt64(exactly: number.doubleValue)
    }

    private static func spanAttribute(_ key: String, in fields: [JSONObject]) -> JSONObject? {
        let matches = fields.filter { $0.string("key") == key }
        guard matches.count == 1, let value = matches.first?.object("value"), value.count == 1 else { return nil }
        return value
    }

    private static func spanInteger(_ key: String, in fields: [JSONObject]) -> Int64? {
        let raw = spanAttribute(key, in: fields)?["intValue"]
        if let text = raw as? String { return Int64(text) }
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int64(number.stringValue)
    }

    private static func finishReasons(_ fields: [JSONObject]) -> String? {
        guard let list = spanAttribute(finishReasonsAttribute, in: fields)?
            .object("arrayValue")?.objects("values"), !list.isEmpty else { return nil }
        var reasons: [String] = []
        for item in list {
            guard item.count == 1, let reason = item.string("stringValue"), !reason.isEmpty else { return nil }
            reasons.append(knownFinishReasons.contains(reason) ? reason : "[unrecognized]")
        }
        return reasons.joined(separator: ", ")
    }

    static func signalRecord(_ entry: JSONObject, resource: [String: String], isLog: Bool) -> TelemetryRecord {
        let fields = entry.objects("attributes")
        var attributes = attributedDimensions(resource: resource, signal: dimensions(fields))
        if !isLog {
            attributes[finishReasonsAttribute] = finishReasons(fields)
            let operation = attributes["gen_ai.operation.name"]
            if operation == "retrieval" {
                attributes[retrievalSource] = EvaluationSignal.identifier(spanAttribute(retrievalSource, in: fields))
                if let count = spanInteger(retrievalLimit, in: fields), count >= 0 {
                    attributes[retrievalLimit] = String(count)
                }
            }
            if operation == "retrieval" || operation == "embeddings",
               let count = spanInteger(embeddingDimensions, in: fields), count > 0 {
                attributes[embeddingDimensions] = String(count)
            }
        }
        let body = entry.object("body")?.string("stringValue")
        let eventName = entry.string("eventName") ?? attributes["event.name"] ?? attributes["codex.event.name"]
        let codexBody = body.flatMap { text in
            text.range(of: #"^codex\.[A-Za-z0-9_.-]+"#, options: .regularExpression).map { String(text[$0]) }
        }
        let name = isLog ? (eventName ?? codexBody ?? entry.string("severityText") ?? "Codex event")
            : (entry.string("name") ?? "Codex span")
        let start = nanoseconds(entry["startTimeUnixNano"])
        let duration = start.flatMap { start in
            nanoseconds(entry["endTimeUnixNano"]).flatMap { end in
                end >= start ? Double(end - start) / 1_000_000 : nil
            }
        }
        return TelemetryRecord(kind: isLog ? .event : .span, name: EvaluationPrivacy.redact(name),
            at: (nanoseconds(entry["timeUnixNano"]) ?? start).map(date) ?? .now, session: session(attributes),
            attributes: attributes, count: nil, sum: duration, unit: duration == nil ? nil : "ms",
            seriesStart: nil, cumulative: nil, trace: TraceContext(entry, isSpan: !isLog),
            evaluation: isLog && name == EvaluationSignal.eventName ? EvaluationSignal(fields) : nil,
            completionID: isLog ? nil : EvaluationSignal.completionID(in: fields),
            traceOutputLink: isLog ? nil : TraceOutputLink(fields),
            traceActivityLink: isLog ? nil : TraceActivityLink(fields),
            exchange: isLog ? nil : TraceExchange(fields))
    }
}
