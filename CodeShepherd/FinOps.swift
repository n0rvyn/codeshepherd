import Foundation

struct InferenceTokenUsage {
    enum Category: String, CaseIterable {
        case input = "gen_ai.client.inference.usage.input_tokens"
        case output = "gen_ai.client.inference.usage.output_tokens"
        case cacheRead = "gen_ai.client.inference.usage.cache_read.input_tokens"
        case cacheWrite = "gen_ai.client.inference.usage.cache_write.input_tokens"
        case reasoning = "gen_ai.client.inference.usage.reasoning.output_tokens"

        var reportToken: FinOpsUsage.Token {
            switch self {
            case .input: .input
            case .output: .output
            case .cacheRead: .cached
            case .cacheWrite: .cacheWrite
            case .reasoning: .reasoning
            }
        }
    }

    struct Counter: Codable, Sendable {
        let window: MetricWindow
        let tokens: UInt64
    }

    struct Scope: Hashable {
        let category: Category
        let stream: MetricWindow.Stream
        let dimensions: [String: String]
    }

    struct Total: Identifiable {
        let id: Scope
        let tokens: UInt64
        let windows: Int
        let newest: Date
    }

    let totals: [Total]
    let unavailableSamples: Int
    let incompatibleSeries: Int
    let reportWindows: [FinOpsUsage]

    init(records: [TelemetryRecord]) {
        var samples: [Scope: [MetricWindow.Sample<UInt64>]] = [:]
        var unavailable = 0
        for record in records where record.kind == .metric {
            guard let category = Category(rawValue: record.name) else { continue }
            let modality = record.attributes["gen_ai.token.modality"]
            guard record.unit == "{token}", let counter = record.inferenceTokenCounter,
                  let stream = counter.window.stream, let begin = counter.window.start,
                  begin < counter.window.end, let temporality = counter.window.temporality,
                  category == .reasoning ? modality == nil : modality?.isEmpty == false else {
                unavailable += 1
                continue
            }
            let scope = Scope(category: category, stream: stream, dimensions: record.attributes)
            samples[scope, default: []].append(.init(begin: begin, end: counter.window.end, temporality: temporality,
                                                      value: counter.tokens, reported: record.at))
        }
        var rejected = 0
        var totals: [Total] = []
        var reportWindows: [FinOpsUsage.ID: [FinOpsUsage.Token: UInt64]] = [:]
        for (scope, points) in samples {
            guard let selected = MetricWindow.independentWindows(points, progresses: <=),
                  let last = selected.last else {
                rejected += 1
                continue
            }
            var tokens: UInt64 = 0
            var overflow = false
            for point in selected {
                (tokens, overflow) = tokens.addingReportingOverflow(point.value)
                if overflow { break }
            }
            if overflow {
                rejected += 1
                continue
            }
            totals.append(.init(id: scope, tokens: tokens, windows: selected.count, newest: last.reported))
            let reportingScope = FinOpsUsage.Scope(session: nil, dimensions: scope.dimensions, source: .openTelemetry)
            for point in selected {
                let id = FinOpsUsage.ID(scope: reportingScope, start: String(point.begin), end: point.reported,
                                       cumulative: point.temporality == .cumulative,
                                       stream: scope.stream, exactEnd: point.end)
                reportWindows[id, default: [:]][scope.category.reportToken] = point.value
            }
        }
        self.totals = totals.sorted { $0.newest > $1.newest }
        self.reportWindows = reportWindows.map { FinOpsUsage(id: $0.key, counts: $0.value) }
            .sorted { $0.end > $1.end }
        unavailableSamples = unavailable
        incompatibleSeries = rejected
    }
}

struct FinOpsUsage: Identifiable, Sendable {
    static let metric = "codex.turn.token_usage"

    enum Source: String, CaseIterable, Identifiable, Sendable {
        case codex = "Codex"
        case openTelemetry = "OpenTelemetry"

        var id: Self { self }
    }

    enum Token: String, Sendable {
        case input, output, cached = "cached_input", cacheWrite = "cache_write_input", reasoning = "reasoning_output"
    }

    struct Scope: Hashable, Sendable {
        let session: String?
        let dimensions: [String: String]
        var source: Source = .codex
        var model: String? {
            switch source {
            case .codex: dimensions["model"]
            case .openTelemetry: dimensions["gen_ai.response.model"] ?? dimensions["gen_ai.request.model"]
            }
        }
        var authentication: String? { dimensions["auth_mode"] }
        var modality: String? { dimensions["gen_ai.token.modality"] }
        var priceScope: FinOpsRate.ModalityScope? {
            guard source == .openTelemetry,
                  let provider = dimensions["gen_ai.provider.name"], !provider.isEmpty,
                  let modality, !modality.isEmpty else { return nil }
            return .init(provider: provider, modality: modality)
        }
    }

    struct ID: Hashable, Sendable {
        let scope: Scope
        let start: String?
        let end: Date
        let cumulative: Bool
        var stream: MetricWindow.Stream? = nil
        var exactEnd: UInt64? = nil

        fileprivate var startDate: Date? {
            guard let start, let nanos = Double(start), nanos.isFinite, nanos > 0 else { return nil }
            let timestamp = Date(timeIntervalSince1970: nanos / 1_000_000_000)
            return timestamp <= end ? timestamp : nil
        }
    }

    let id: ID
    let counts: [Token: UInt64]
    var scope: Scope { id.scope }
    var end: Date { id.end }

    var start: Date? { id.startDate }

    static func windows(_ records: [TelemetryRecord]) -> [FinOpsUsage] {
        struct StreamingSeries: Hashable {
            let scope: Scope
            let start: String
        }

        var windows: [ID: [Token: UInt64]] = [:]
        var conflictingCategories: [ID: Set<Token>] = [:]
        var latest: [StreamingSeries: Date] = [:]
        for point in records where point.kind == .metric && point.name == metric {
            var dimensions = point.attributes
            guard let name = dimensions.removeValue(forKey: "token_type"), let token = Token(rawValue: name),
                  let sum = point.sum, let count = UInt64(exactly: sum) else { continue }
            let scope = Scope(session: point.session, dimensions: dimensions)
            let id = ID(scope: scope, start: point.seriesStart, end: point.at, cumulative: point.cumulative == true)
            if let previous = windows[id]?[token], previous != count {
                conflictingCategories[id, default: []].insert(token)
            }
            windows[id, default: [:]][token] = count
            if id.cumulative, let start = id.start {
                let series = StreamingSeries(scope: scope, start: start)
                latest[series] = max(latest[series] ?? .distantPast, id.end)
            }
        }
        let selected = windows.filter { id, _ in
            guard id.cumulative else { return true }
            guard let start = id.start else { return false }
            return latest[StreamingSeries(scope: id.scope, start: start)] == id.end
        }
        let overlaps = overlappingWindows(Array(selected.keys))
        return selected.map { id, counts in
            let conflicts = conflictingCategories[id] ?? []
            return FinOpsUsage(id: id, counts: overlaps.contains(id) ? [:] : counts.filter { !conflicts.contains($0.key) })
        }.sorted { $0.end > $1.end }
    }

    private static func overlappingWindows(_ windows: [ID]) -> Set<ID> {
        let intervals = windows.compactMap { id -> (id: ID, start: Date)? in
            guard let start = id.startDate, start < id.end else { return nil }
            return (id, start)
        }
        let streams = Dictionary(grouping: intervals) { $0.id.scope }
        var overlaps: Set<ID> = []
        for stream in streams.values {
            var furthest: ID?
            for interval in stream.sorted(by: { $0.start < $1.start }) {
                if let furthest, interval.start < furthest.end {
                    overlaps.insert(furthest)
                    overlaps.insert(interval.id)
                }
                if furthest.map({ $0.end < interval.id.end }) ?? true {
                    furthest = interval.id
                }
            }
        }
        return overlaps
    }
}

struct FinOpsRate: Codable, Equatable, Sendable, Identifiable {
    struct ModalityScope: Codable, Equatable, Sendable {
        let provider: String
        let modality: String
    }

    var id = UUID()
    let model: String
    let authentication: String
    let currency: String
    let effectiveAt: Date
    let source: String
    var officialSource: URL?
    var priceProfile: String?
    var retrievedAt: Date?
    var modalityScope: ModalityScope?
    let input: Decimal?
    let cachedInput: Decimal?
    let output: Decimal?
    let cacheWrite: Decimal?

    var isValid: Bool {
        let prices = [input, output, cachedInput, cacheWrite].compactMap { $0 }
        return (modalityScope.map { !$0.provider.isEmpty && !$0.modality.isEmpty } ?? (input != nil && output != nil)) &&
            (input != nil || output != nil) && (input != nil || (cachedInput == nil && cacheWrite == nil)) &&
            !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !authentication.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            currency.utf8.count == 3 && currency.utf8.allSatisfy { (65...90).contains($0) } &&
            effectiveAt.timeIntervalSinceReferenceDate.isFinite &&
            prices.allSatisfy { !$0.isNaN && $0 >= 0 }
    }
}

struct FinOpsEstimate: Equatable {
    enum Component: String, CaseIterable, Identifiable {
        case input = "Uncached input"
        case cacheRead = "Cache read"
        case cacheWrite = "Cache write"
        case output = "Output"

        var id: Self { self }
    }

    let amount: Decimal
    let components: [Component: Decimal]
    let cacheSavings: Decimal
    let currency: String
    let rateID: UUID

    init?(usage: FinOpsUsage, rates: [FinOpsRate]) {
        let scope = usage.scope.priceScope
        let model = usage.scope.source == .codex ? usage.scope.model : usage.scope.dimensions["gen_ai.response.model"]
        guard let start = usage.start, let model, let authentication = usage.scope.authentication,
              usage.scope.source == .codex || scope != nil else { return nil }

        let matching = rates.filter {
            $0.isValid && $0.model == model && $0.authentication == authentication && $0.modalityScope == scope
        }
        guard let rate = matching.filter({ $0.effectiveAt <= start }).max(by: { $0.effectiveAt < $1.effectiveAt }),
              !matching.contains(where: { start < $0.effectiveAt && $0.effectiveAt < usage.end }),
              let input = Self.quantity(.input, usage: usage, price: rate.input),
              let output = Self.quantity(.output, usage: usage, price: rate.output),
              let cached = usage.counts[.cached] ?? (scope != nil && input == 0 ? 0 : nil),
              let writes = usage.counts[.cacheWrite] ?? (scope != nil && input == 0 ? 0 : nil),
              cached <= input, writes <= input - cached,
              cached == 0 || rate.cachedInput != nil,
              writes == 0 || rate.cacheWrite != nil else { return nil }
        let inputCost = Decimal(input - cached - writes) * (rate.input ?? 0)
        let cacheReadCost = Decimal(cached) * (rate.cachedInput ?? 0)
        let cacheWriteCost = Decimal(writes) * (rate.cacheWrite ?? 0)
        let settledInput = inputCost + cacheReadCost + cacheWriteCost
        let outputCost = Decimal(output) * (rate.output ?? 0)
        let amount = (settledInput + outputCost) / 1_000_000
        let savings = (Decimal(input) * (rate.input ?? 0) - settledInput) / 1_000_000
        guard !amount.isNaN, !savings.isNaN else { return nil }
        self.amount = amount
        components = [.input: inputCost / 1_000_000, .cacheRead: cacheReadCost / 1_000_000,
                      .cacheWrite: cacheWriteCost / 1_000_000, .output: outputCost / 1_000_000]
        cacheSavings = savings
        currency = rate.currency
        rateID = rate.id
    }

    private static func quantity(_ token: FinOpsUsage.Token, usage: FinOpsUsage, price: Decimal?) -> UInt64? {
        if price != nil { return usage.counts[token] }
        return (usage.counts[token] ?? 0) == 0 ? 0 : nil
    }
}

enum FinOpsRateError: LocalizedError {
    case invalid, duplicate, sourceUnavailable, sourceFormat

    var errorDescription: String? {
        switch self {
        case .invalid: "Enter a model, account type, valid currency, source, and nonnegative rates."
        case .duplicate: "A version for this exact price scope and effective time already exists."
        case .sourceUnavailable: "The official pricing page could not be loaded."
        case .sourceFormat: "The official pricing page returned an unrecognized or conflicting price table."
        }
    }
}

struct OfficialPrice: Hashable, Identifiable {
    static let source = URL(string: "https://developers.openai.com/api/docs/pricing.md")!

    let model: String
    let tier: String
    let context: String?
    var modality: String?
    let input: Decimal?
    let cachedInput: Decimal?
    let output: Decimal?
    let writes: [String: Decimal]

    var id: Self { self }
    var label: String { [model, tier, context, modality?.capitalized].compactMap { $0 }.joined(separator: " · ") }
    var modelID: String { String(model.split(separator: " ", maxSplits: 1)[0]) }

    func matches(modelID: String, scope: FinOpsRate.ModalityScope?) -> Bool {
        guard self.modelID == modelID else { return false }
        guard let scope else { return modality == nil }
        // OpenAI's standard token tables price text without a modality column.
        return scope.provider == "openai" && (modality ?? "text") == scope.modality
    }

    static func fetch() async throws -> [Self] {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let request = URLRequest(url: source, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url == source, let markdown = String(data: data, encoding: .utf8) else {
            throw FinOpsRateError.sourceUnavailable
        }
        return try parse(markdown)
    }

    static func parse(_ markdown: String) throws -> [Self] {
        var rows: Set<Self> = []
        let supportedTiers = Set(["Standard", "Batch", "Flex", "Fast", "Ultrafast",
                                  "Ultrafast promotion", "Ultrafast list"])
        var tier: String?
        var groupedSection: String?
        var groupedTier: String?
        var grouped = false
        var columns: [String] = []
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = line.trimmingCharacters(in: .whitespaces)
            switch text {
            case "Images", "Realtime & Audio":
                groupedSection = text
                groupedTier = text == "Realtime & Audio" ? text : nil
            case "Standard", "Batch":
                if groupedSection == "Images" { groupedTier = text }
            case "Audio", "GPT-Live", "Transcription", "Specialized models", "Tools", "Fine-tuning":
                groupedSection = nil
                groupedTier = nil
            default: break
            }
            if text.hasPrefix("#") {
                let heading = text.drop(while: { $0 == "#" || $0 == " " })
                let suffix = " pricing data"
                let candidate = String(heading.dropLast(suffix.count))
                grouped = heading == "Grouped Pricing Table data"
                if grouped {
                    tier = groupedTier
                } else {
                    tier = heading.hasSuffix(suffix) && supportedTiers.contains(candidate) ? candidate : nil
                }
            }
            guard text.hasPrefix("|"), let tier else {
                columns = []
                continue
            }
            let cells = text.split(separator: "|", omittingEmptySubsequences: false)
                .dropFirst().dropLast().map { $0.trimmingCharacters(in: .whitespaces) }
            if cells.first?.lowercased() == "model" && cells.contains(where: { $0.lowercased().hasSuffix("output") }) {
                columns = cells.map { $0.lowercased() }
                continue
            }
            guard cells.count == columns.count, let model = cells.first,
                  model.first?.isLetter == true,
                  Set(columns).count == columns.count else { continue }
            let fields = Dictionary(uniqueKeysWithValues: zip(columns, cells))
            if grouped {
                guard let modality = fields["modality"]?.lowercased(),
                      ["text", "image", "audio", "video"].contains(modality),
                      let inputField = fields["input"], let outputField = fields["output"],
                      let cachedField = fields["cached input"] else { continue }
                let input = dollars(inputField), output = dollars(outputField), cached = dollars(cachedField)
                guard input != nil || inputField == "-", output != nil || outputField == "-",
                      cached != nil || cachedField == "-", input != nil || output != nil else { continue }
                rows.insert(Self(model: model, tier: tier, context: nil, modality: modality,
                                 input: input, cachedInput: cached, output: output, writes: [:]))
                continue
            }
            for prefix in ["", "short context ", "long context "] {
                guard let input = dollars(fields[prefix + "input"]),
                      let output = dollars(fields[prefix + "output"]),
                      let cachedField = fields[prefix + "cached input"] else { continue }
                let cached = dollars(cachedField)
                guard cached != nil || cachedField == "-" else { continue }
                let writes = ["30m", "12h"].reduce(into: [String: Decimal]()) { result, duration in
                    result[duration] = dollars(fields[prefix + duration + " write"])
                }
                rows.insert(Self(model: model, tier: tier,
                                 context: prefix.isEmpty ? nil : prefix.trimmingCharacters(in: .whitespaces),
                                 input: input, cachedInput: cached, output: output, writes: writes))
            }
        }
        let byLabel = Dictionary(grouping: rows, by: \.label)
        guard !rows.isEmpty, byLabel.values.allSatisfy({ $0.count == 1 }) else {
            throw FinOpsRateError.sourceFormat
        }
        return rows.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }

    private static func dollars(_ raw: String?) -> Decimal? {
        guard let raw, raw.hasPrefix("$") else { return nil }
        let value = raw.dropFirst()
        guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }),
              value.filter({ $0 == "." }).count <= 1 else { return nil }
        return Decimal(string: String(value), locale: Locale(identifier: "en_US_POSIX"))
    }
}
