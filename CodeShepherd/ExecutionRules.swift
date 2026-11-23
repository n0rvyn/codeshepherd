import CryptoKit
import CoreFoundation
import Foundation

struct ExecutionRule: Codable, Equatable, Identifiable, Sendable {
    enum Scope: Codable, Equatable, Sendable {
        case all
        case thread(String)
        case template(UUID)

        func matches(thread: String, template: UUID?) -> Bool {
            switch self {
            case .all: true
            case .thread(let selected): thread == selected
            case .template(let selected): template == selected
            }
        }
    }

    enum Metric: String, CaseIterable, Codable, Identifiable, Sendable {
        case tokens, tokenVelocity, repeatedTool, inferenceStall

        var id: Self { self }
        var measuresTokens: Bool { self == .tokens || self == .tokenVelocity }
        var title: String {
            switch self {
            case .tokens: "Tokens used in a turn"
            case .tokenVelocity: "Observed tokens in the last 60 seconds"
            case .repeatedTool: "Consecutive identical tool calls"
            case .inferenceStall: "Model responses without tool progress"
            }
        }
    }

    enum Action: Codable, Equatable, Sendable {
        case alert
        case stop
        case changeModel(String)
    }

    var id = UUID()
    var revision = UUID()
    var name: String
    var enabled: Bool
    var scope: Scope
    var metric: Metric
    var threshold: Int64
    var action: Action = .alert

    var isValid: Bool {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              threshold > 0, metric != .repeatedTool || threshold >= 2 else { return false }
        if case .thread(let thread) = scope, thread.isEmpty { return false }
        if case .changeModel(let model) = action, model.isEmpty { return false }
        return true
    }
}

struct ExecutionRuleHit: Codable, Equatable, Identifiable, Sendable {
    enum Outcome: String, Codable, Sendable {
        case alert, dispatching, accepted, skipped, failed, unconfirmed

        var title: String {
            switch self {
            case .alert: "Alert"
            case .dispatching: "Waiting for Codex"
            case .unconfirmed: "Unconfirmed"
            case .accepted: "Request accepted"
            case .skipped: "Skipped"
            case .failed: "Rejected"
            }
        }
    }

    var id = UUID()
    let rule: ExecutionRule
    let thread: String
    let turn: String
    let at: Date
    let measured: Int64
    let lowerBound: Bool
    var outcome: Outcome
    var detail: String?
}

struct ExecutionRuleTurn {
    let id: String
    let fresh: Bool
    private var baseline: Int64?
    private var total: Int64?
    private var recentDeltas: [(observed: Date, tokens: Int64)] = []
    private var tools: Set<String> = []
    private var lastTool: SHA256.Digest?
    private var repeats: Int64 = 0
    private var responseIDs: Set<String> = []
    private var responsesSinceTool: Int64 = 0
    var triggered: Set<UUID> = []

    init(id: String, fresh: Bool) {
        self.id = id
        self.fresh = fresh
        baseline = fresh ? 0 : nil
    }

    mutating func observeTokens(_ usage: JSONObject, at date: Date) -> (total: Int64, recent: Int64)? {
        guard let count = Self.tokenCount(usage.object("total")?["totalTokens"]) else { return nil }
        if let total, count <= total { return nil }
        let previous = total ?? (fresh ? 0 : count)
        total = count
        if baseline == nil {
            let last = Self.tokenCount(usage.object("last")?["totalTokens"])
            baseline = count - (last.flatMap { $0 <= count ? $0 : nil } ?? 0)
        }
        guard let baseline else { return nil }
        if let last = recentDeltas.last, date < last.observed { recentDeltas.removeAll() }
        let cutoff = date.addingTimeInterval(-60)
        recentDeltas.removeAll { $0.observed <= cutoff }
        if count > previous { recentDeltas.append((date, count - previous)) }
        return (count - baseline, recentDeltas.reduce(0) { $0 + $1.tokens })
    }

    mutating func observeTool(_ item: JSONObject) -> Int64? {
        guard let kind = item.string("type"), let itemID = item.string("id"),
              Self.toolKinds.contains(kind), tools.insert(itemID).inserted else { return nil }
        responsesSinceTool = 0
        guard let signature = Self.signature(item, kind: kind) else {
            lastTool = nil
            repeats = 0
            return nil
        }
        repeats = signature == lastTool ? repeats + 1 : 1
        lastTool = signature
        return repeats
    }

    mutating func observeResponse(_ id: String) -> Int64? {
        guard !id.isEmpty, responseIDs.insert(id).inserted else { return nil }
        responsesSinceTool += 1
        return responsesSinceTool
    }

    private static func tokenCount(_ raw: Any?) -> Int64? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let count = Int64(number.stringValue), count >= 0 else { return nil }
        return count
    }

    private static let toolKinds: Set<String> = [
        "commandExecution", "mcpToolCall", "dynamicToolCall", "collabAgentToolCall", "collabToolCall",
        "webSearch", "fileChange", "imageView", "imageGeneration"
    ]

    private static func signature(_ item: JSONObject, kind: String) -> SHA256.Digest? {
        let fields: [Any]
        switch kind {
        case "commandExecution":
            guard let command = item.string("command"), let cwd = item.string("cwd") else { return nil }
            fields = [kind, cwd, command]
        case "mcpToolCall", "dynamicToolCall":
            guard let tool = item.string("tool"), let arguments = item["arguments"] else { return nil }
            fields = [kind, item.string("server") ?? item.string("namespace") ?? "", tool, arguments]
        case "webSearch":
            guard let action = item["action"] ?? item["query"] else { return nil }
            fields = [kind, action]
        default: return nil
        }
        guard let data = try? JSONSerialization.data(withJSONObject: fields, options: .sortedKeys) else { return nil }
        return SHA256.hash(data: data)
    }
}

enum ExecutionRuleError: LocalizedError {
    case invalid, changed, inactiveTurn, modelSwitchUnavailable, unknownModelSwitchOutcome

    var errorDescription: String? {
        switch self {
        case .invalid: "Enter a rule name, scope, valid threshold and any required model."
        case .changed: "This rule changed. Open it again before saving."
        case .inactiveTurn: "The matching Codex turn has ended or disconnected."
        case .modelSwitchUnavailable: "Model switching for running turns is disabled on this Codex server."
        case .unknownModelSwitchOutcome: "Codex did not report whether it published the model change."
        }
    }
}
