import Foundation

enum LatencyMetric: String, CaseIterable, Identifiable, Sendable {
    case turn = "codex.turn.e2e_duration_ms"
    case firstToken = "codex.turn.ttft.duration_ms"
    case firstItem = "codex.turn.ttfm.duration_ms"
    case firstChunk = "gen_ai.client.inference.time_to_first_chunk"
    case perToken = "gen_ai.server.time_per_output_token"
    case inference = "gen_ai.client.inference.duration"
    case tool = "codex.tool.call.duration_ms"
    case mcp = "codex.mcp.call.duration_ms"
    case retrieval = "gen_ai.retrieval.duration"

    var id: Self { self }

    var title: String {
        switch self {
        case .turn: "Turn duration"
        case .firstToken: "Turn time to first token"
        case .firstItem: "Turn time to first model item"
        case .firstChunk: "Inference time to first chunk"
        case .perToken: "Server time per output token"
        case .inference: "Client inference duration"
        case .tool: "Tool duration"
        case .mcp: "MCP tool duration"
        case .retrieval: "Retrieval duration"
        }
    }

    var wireUnit: String { rawValue.hasPrefix("codex.") ? "ms" : "s" }
    var displayScale: Double { wireUnit == "s" ? 1000 : 1 }
}

struct OutputTokenRate {
    let lowerInclusive: Double?
    let upperExclusive: Double?

    init?(secondsPerToken interval: MetricHistogram.Interval) {
        if let upper = interval.upperInclusive, upper <= 0 { return nil }
        lowerInclusive = interval.upperInclusive.flatMap { Self.inverse($0) }
        upperExclusive = interval.lowerExclusive.flatMap { Self.inverse($0) }
        guard lowerInclusive != nil || upperExclusive != nil else { return nil }
    }

    private static func inverse(_ seconds: Double) -> Double? {
        guard seconds > 0 else { return nil }
        let value = 1 / seconds
        return value.isFinite ? value : nil
    }
}

struct MetricWindow: Codable, Equatable, Sendable {
    struct Stream: Codable, Equatable, Hashable, Sendable {
        let instance: String
        let scope: String
        let version: String?
        var schemaIdentity: String? = nil
    }

    let stream: Stream?
    let start: UInt64?
    let end: UInt64
    let temporality: Temporality?

    enum Temporality: Int, Codable, Hashable, Sendable {
        case delta = 1, cumulative = 2
    }

    struct Sample<Value: Equatable> {
        struct Window: Hashable {
            let begin: UInt64
            let end: UInt64
        }

        let begin: UInt64
        let end: UInt64
        let temporality: MetricWindow.Temporality
        let value: Value
        let reported: Date

        var window: Window { Window(begin: begin, end: end) }
    }

    static func independentWindows<Value>(_ samples: [Sample<Value>],
                                           progresses: (Value, Value) -> Bool) -> [Sample<Value>]? {
        guard let temporality = samples.first?.temporality,
              samples.allSatisfy({ $0.temporality == temporality }) else { return nil }

        var byWindow: [Sample<Value>.Window: Sample<Value>] = [:]
        for sample in samples {
            if let previous = byWindow[sample.window], previous.value != sample.value { return nil }
            byWindow[sample.window] = sample
        }
        let latest: [Sample<Value>]
        if temporality == .cumulative {
            var snapshots: [Sample<Value>] = []
            for group in Dictionary(grouping: byWindow.values, by: \.begin).values {
                let ordered = group.sorted { $0.end < $1.end }
                guard zip(ordered, ordered.dropFirst()).allSatisfy({ previous, current in
                    progresses(previous.value, current.value)
                }), let last = ordered.last else { return nil }
                snapshots.append(last)
            }
            latest = snapshots
        } else {
            latest = Array(byWindow.values)
        }
        let ordered = latest.sorted { ($0.begin, $0.end) < ($1.begin, $1.end) }
        guard zip(ordered, ordered.dropFirst()).allSatisfy({ $0.end <= $1.begin }) else { return nil }
        return ordered
    }
}

struct LatencyDistribution: Identifiable {
    struct Series: Hashable {
        let stream: MetricWindow.Stream
        let attributes: [String: String]
    }

    enum ID: Hashable {
        case stream(Series)
        case point(UUID)
    }

    let id: ID
    let histogram: MetricHistogram
    let attributes: [String: String]
    let newest: Date
    let windows: Int

    var title: String {
        attributes["gen_ai.response.model"] ?? attributes["gen_ai.request.model"] ?? attributes["model"]
            ?? attributes["server_name"] ?? attributes["tool"] ?? attributes["service.name"] ?? "Reported histogram"
    }

    var source: String {
        switch id {
        case .point: "Single export · series identity unavailable"
        case .stream(let series):
            [series.stream.scope, series.stream.version, series.stream.instance].compactMap { $0 }.joined(separator: " · ")
        }
    }

    var detail: String {
        [attributes["gen_ai.provider.name"], attributes["gen_ai.operation.name"], attributes["server_name"],
         attributes["tool"] ?? attributes["gen_ai.tool.name"], attributes["error.type"] ?? attributes["status"]]
            .compactMap { $0 }.filter { $0 != title }.joined(separator: " · ")
    }
}

struct LatencyReport {
    let metric: LatencyMetric
    let distributions: [LatencyDistribution]
    let incompatibleSeries: Int

    init(metric: LatencyMetric, records: [TelemetryRecord]) {
        self.metric = metric
        var grouped: [LatencyDistribution.Series: [MetricWindow.Sample<MetricHistogram>]] = [:]
        var isolated: [LatencyDistribution] = []
        var rejected: Set<LatencyDistribution.ID> = []

        for record in records where record.name == metric.rawValue {
            guard let histogram = record.histogram, !histogram.bounds.isEmpty else { continue }
            let series = record.histogramWindow?.stream.map { LatencyDistribution.Series(stream: $0, attributes: record.attributes) }
            guard record.unit == nil || record.unit == metric.wireUnit else {
                rejected.insert(series.map(LatencyDistribution.ID.stream) ?? .point(record.id))
                continue
            }
            if let window = record.histogramWindow, let series,
               let begin = window.start, begin < window.end, let temporality = window.temporality {
                grouped[series, default: []].append(.init(begin: begin, end: window.end, temporality: temporality,
                                                          value: histogram, reported: record.at))
            } else {
                isolated.append(.init(id: .point(record.id), histogram: histogram, attributes: record.attributes,
                                      newest: record.at, windows: 1))
            }
        }

        for (series, samples) in grouped {
            guard !rejected.contains(.stream(series)) else { continue }
            guard let selected = MetricWindow.independentWindows(samples, progresses: { earlier, later in
                earlier.bounds == later.bounds && zip(earlier.counts, later.counts).allSatisfy { $0 <= $1 }
            }), let combined = MetricHistogram.combine(selected.map(\.value)) else {
                rejected.insert(.stream(series))
                continue
            }
            if let last = selected.last {
                isolated.append(.init(id: .stream(series), histogram: combined, attributes: series.attributes,
                                      newest: last.reported, windows: selected.count))
            }
        }
        distributions = isolated.sorted { $0.newest > $1.newest }
        incompatibleSeries = rejected.count
    }
}

struct LatencyHeatmap {
    struct Group: Identifiable {
        let bounds: [Double]
        let rows: [Row]

        var id: [Double] { bounds }

        var intervals: [MetricHistogram.Interval] {
            (0...bounds.count).map { index in
                .init(lowerExclusive: index > 0 ? bounds[index - 1] : nil,
                      upperInclusive: index < bounds.count ? bounds[index] : nil)
            }
        }
    }

    struct Row: Identifiable {
        let distribution: LatencyDistribution
        let title: String
        var id: LatencyDistribution.ID { distribution.id }

        func share(in index: Int) -> Double? {
            let histogram = distribution.histogram
            guard histogram.counts.indices.contains(index), histogram.observations != 0 else { return nil }
            return Double(histogram.counts[index]) / Double(histogram.observations)
        }
    }

    let groups: [Group]

    init(report: LatencyReport) {
        let groupByBounds = Dictionary(grouping: report.distributions) { $0.histogram.bounds }
        groups = groupByBounds.keys.sorted { $0.lexicographicallyPrecedes($1) }.map { bounds in
            let rows = (groupByBounds[bounds] ?? []).map { distribution in
                Row(distribution: distribution, title: Self.title(distribution, metric: report.metric))
            }.sorted { left, right in
                let order = left.title.localizedStandardCompare(right.title)
                return order == .orderedSame ? left.distribution.source < right.distribution.source : order == .orderedAscending
            }
            return Group(bounds: bounds, rows: rows)
        }
    }

    private static func title(_ value: LatencyDistribution, metric: LatencyMetric) -> String {
        guard metric == .tool || metric == .mcp else { return value.title }
        let tool = value.attributes["gen_ai.tool.name"] ?? value.attributes["tool"]
        let names = [value.attributes["server_name"], tool].compactMap { $0 }
        return names.isEmpty ? value.title : names.joined(separator: " / ")
    }
}
