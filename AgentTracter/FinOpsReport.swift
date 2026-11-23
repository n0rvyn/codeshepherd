import Foundation

struct FinOpsAttribution: Codable, Equatable, Identifiable, Sendable {
    let session: String
    var agent: String
    var project: String
    var team: String

    var id: String { session }

    func value(for attribute: FinOpsReport.Dimension) -> String? {
        switch attribute {
        case .agent: agent.isEmpty ? nil : agent
        case .project: project.isEmpty ? nil : project
        case .team: team.isEmpty ? nil : team
        default: nil
        }
    }

    var trimmed: Self {
        Self(session: session, agent: agent.trimmingCharacters(in: .whitespacesAndNewlines),
             project: project.trimmingCharacters(in: .whitespacesAndNewlines),
             team: team.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

struct FinOpsSessionIndex: Sendable {
    private let threads: Set<String>
    private let aliases: [String: Set<String>]

    init(threads: Set<String>, conversationIDs: [String: String]) {
        self.threads = threads
        var aliases: [String: Set<String>] = [:]
        for (thread, conversation) in conversationIDs where !conversation.isEmpty {
            aliases[conversation, default: []].insert(thread)
        }
        self.aliases = aliases
    }

    func exactThread(_ scope: FinOpsUsage.Scope) -> String? {
        let thread = Self.uniqueValues(["thread.id", "thread_id", "codex.thread_id"], in: scope)
        var conversationKeys = ["conversation.id", "conversation_id", "codex.conversation.id", "codex.conversation_id"]
        if scope.source == .openTelemetry { conversationKeys.append("gen_ai.conversation.id") }
        let conversation = Self.uniqueValues(conversationKeys, in: scope)
        guard thread.count <= 1, conversation.count <= 1 else { return nil }
        if let id = thread.first {
            if let owners = conversation.first.flatMap({ aliases[$0] }), !owners.contains(id) { return nil }
            return id
        }
        if let id = conversation.first {
            guard let owners = aliases[id], owners.count == 1 else { return nil }
            return owners.first
        }
        if let legacy = scope.session {
            if let owners = aliases[legacy] {
                let candidates = threads.contains(legacy) ? owners.union([legacy]) : owners
                return candidates.count == 1 ? candidates.first : nil
            }
            if threads.contains(legacy) { return legacy }
        }
        return nil
    }

    private static func uniqueValues(_ keys: [String], in scope: FinOpsUsage.Scope) -> Set<String> {
        Set(keys.compactMap { scope.dimensions[$0] }.filter { !$0.isEmpty })
    }
}

struct FinOpsReport {
    enum Dimension: String, CaseIterable, Identifiable {
        case model = "Model", modality = "Modality", agent = "Agent", project = "Project", team = "Team", day = "Export date"
        var id: Self { self }
    }

    enum Ownership: Hashable {
        case all, unassigned, label(String)
    }

    struct Filter {
        var since: Date?
        var before: Date?
        var dimension: Dimension = .model
        var ownership: Ownership = .all

        func includes(_ end: Date) -> Bool {
            (since.map { $0 <= end } ?? true) && (before.map { end < $0 } ?? true)
        }
    }

    struct Line: Identifiable {
        let id: String?
        var tokens: [FinOpsUsage.Token: Decimal] = [:]
        var incomplete = 0
        var estimates: [String: Decimal] = [:]
        var cacheSavings: [String: Decimal] = [:]
        var costComponents: [String: [FinOpsEstimate.Component: Decimal]] = [:]

        mutating func add(_ row: Row) {
            for (token, count) in row.usage.counts { tokens[token, default: 0] += Decimal(count) }
            if let estimate = row.estimate {
                estimates[estimate.currency, default: 0] += estimate.amount
                cacheSavings[estimate.currency, default: 0] += estimate.cacheSavings
                for (component, cost) in estimate.components {
                    costComponents[estimate.currency, default: [:]][component, default: 0] += cost
                }
            } else if row.usage.scope.source == .codex || row.usage.counts.count != 1 || row.usage.counts[.reasoning] == nil {
                incomplete += 1
            }
        }
    }

    struct Row {
        let usage: FinOpsUsage
        let thread: String?
        let owner: FinOpsAttribution?
        let estimate: FinOpsEstimate?
    }

    let rows: [Row]
    let total: Line
    let groups: [Line]
    let availableLabels: [String]
    let hasUnassigned: Bool

    init(usage: [FinOpsUsage], rates: [FinOpsRate], attribution: [FinOpsAttribution],
         sessions: FinOpsSessionIndex, filter: Filter, calendar: Calendar = .current) {
        let owners = Dictionary(attribution.map { ($0.session, $0) }, uniquingKeysWith: { _, newest in newest })
        let dayStyle = Date.FormatStyle(date: .numeric, time: .omitted, calendar: calendar, timeZone: calendar.timeZone)
        var rows: [Row] = []
        var groups: [String?: Line] = [:]
        var total = Line(id: nil)
        var available: Set<String> = []
        var unassigned = false
        for window in usage where filter.includes(window.end) {
            let thread = sessions.exactThread(window.scope)
            let owner = thread.flatMap { owners[$0] }
            let key: String?
            switch filter.dimension {
            case .model: key = window.scope.model
            case .modality: key = window.scope.modality?.capitalized
            case .day: key = dayStyle.format(window.end)
            default: key = owner?.value(for: filter.dimension)
            }
            if let key { available.insert(key) } else { unassigned = true }
            switch filter.ownership {
            case .all: break
            case .unassigned: guard key == nil else { continue }
            case .label(let label): guard key == label else { continue }
            }
            let row = Row(usage: window, thread: thread, owner: owner, estimate: FinOpsEstimate(usage: window, rates: rates))
            rows.append(row)
            total.add(row)
            groups[key, default: Line(id: key)].add(row)
        }
        self.rows = rows
        self.total = total
        availableLabels = available.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        hasUnassigned = unassigned
        if filter.dimension == .day {
            var orderedDays: [Line] = []
            for row in rows.sorted(by: { $0.usage.end > $1.usage.end }) {
                if let line = groups.removeValue(forKey: dayStyle.format(row.usage.end)) {
                    orderedDays.append(line)
                }
            }
            self.groups = orderedDays
        } else {
            self.groups = groups.values.sorted {
                guard let first = $0.id else { return false }
                guard let second = $1.id else { return true }
                return first.localizedStandardCompare(second) == .orderedAscending
            }
        }
    }

    func csv() -> String {
        var columns = ["window_start_utc", "window_end_utc", "cumulative", "source_session_id", "thread_id",
                       "agent", "project", "team", "service", "originator", "environment", "model", "account_type",
                       "input_tokens", "output_tokens", "cached_input_tokens", "cache_write_input_tokens", "reasoning_output_tokens",
                       "estimated_cost", "estimated_cache_savings", "currency", "rate_version"]
        let includesStandardMetadata = rows.contains { $0.usage.scope.source == .openTelemetry }
        if includesStandardMetadata {
            columns += ["usage_source", "provider", "producer_instance", "instrumentation_scope", "token_modality"]
        }
        let dates = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let locale = Locale(identifier: "en_US_POSIX")
        func decimal(_ value: Decimal?) -> String {
            guard let value else { return "" }
            return value.formatted(.number.locale(locale).grouping(.never).precision(.significantDigits(1...38)))
        }
        let lines = rows.map { row in
            let start = row.usage.start.map(dates.format) ?? ""
            let scope = row.usage.scope
            let data = [scope.session, row.thread, row.owner?.agent, row.owner?.project, row.owner?.team,
                        scope.dimensions["service.name"], scope.dimensions["originator"],
                        scope.dimensions["deployment.environment"], scope.model, scope.authentication]
            let tokens: [FinOpsUsage.Token] = [.input, .output, .cached, .cacheWrite, .reasoning]
            let counts = tokens.map { row.usage.counts[$0].map(String.init) ?? "" }
            let pricing = [decimal(row.estimate?.amount), decimal(row.estimate?.cacheSavings),
                           row.estimate?.currency ?? "", row.estimate?.rateID.uuidString ?? ""]
            let metadata = [start, dates.format(row.usage.end), String(row.usage.id.cumulative)] + data.map(Self.safeText)
            let standardMetadata = includesStandardMetadata ? [
                scope.source.rawValue, scope.dimensions["gen_ai.provider.name"], row.usage.id.stream?.instance,
                row.usage.id.stream?.scope, scope.dimensions["gen_ai.token.modality"]
            ].map(Self.safeText) : []
            return (metadata + counts + pricing + standardMetadata).map(Self.quote).joined(separator: ",")
        }
        return ([columns.joined(separator: ",")] + lines).joined(separator: "\r\n") + "\r\n"
    }

    private static func safeText(_ text: String?) -> String {
        guard let text else { return "" }
        let prefix = text.drop(while: { $0.isWhitespace }).first
        if let prefix, "=+-@＝＋－＠".contains(prefix) { return "'" + text }
        if let first = text.first, first == "\r" || first == "\n" || first == "\t" { return "'" + text }
        return text
    }

    private static func quote(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
