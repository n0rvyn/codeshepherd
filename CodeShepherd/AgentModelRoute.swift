import Foundation

enum AgentProviderEndpoint: Codable, Equatable, Sendable {
    case managed
    case url(String)

    var label: String {
        switch self {
        case .managed: "Codex-managed endpoint"
        case .url(let url): url
        }
    }

    static func reviewedURL(_ value: String) -> Self? {
        guard EvaluationPrivacy.redact(value) == value,
              let url = TracePropagationProbe.endpoint(value),
              URLComponents(url: url, resolvingAgainstBaseURL: false)?.query == nil else { return nil }
        return .url(url.absoluteString)
    }

    var canStore: Bool {
        switch self {
        case .managed: true
        case .url(let value): Self.reviewedURL(value) == self
        }
    }
}

struct AgentModelRoute: Codable, Equatable, Sendable {
    let provider: String
    let model: String
    let endpoint: AgentProviderEndpoint

    var label: String { "\(model) · \(provider) · \(endpoint.label)" }
    var canStore: Bool {
        [provider, model].allSatisfy { !$0.isEmpty && EvaluationPrivacy.redact($0) == $0 } && endpoint.canStore
    }
}

struct AgentProviderChoice: Identifiable {
    let id: String
    let name: String
    let endpoint: AgentProviderEndpoint?
    let environmentVariable: String?
    let settingsType: String?
    let authMode: String?

    init?(_ row: JSONObject) {
        guard let id = row.string("id"), !id.isEmpty, EvaluationPrivacy.redact(id) == id else { return nil }
        self.id = id
        name = EvaluationPrivacy.redact(row.string("name") ?? id)
        let settings = row.object("settings")
        settingsType = settings?.string("type")
        if let base = row.string("baseUrl") {
            endpoint = AgentProviderEndpoint.reviewedURL(base)
        } else if ["openai", "bedrock", "gcp"].contains(settings?.string("type") ?? "") {
            endpoint = .managed
        } else {
            endpoint = nil
        }
        let auth = settings?.object("auth")
        authMode = auth?.string("mode")
        environmentVariable = auth?.string("envKey").flatMap {
            $0.range(of: #"\A[A-Za-z_][A-Za-z0-9_]*\z"#, options: .regularExpression) == nil ? nil : $0
        }
    }
}

struct AgentModelChoice: Identifiable {
    let id: String
    let name: String
    let efforts: [String]
    let isDefault: Bool

    init(id: String, name: String, efforts: [String], isDefault: Bool) {
        self.id = id
        self.name = name
        self.efforts = efforts
        self.isDefault = isDefault
    }

    init?(_ row: JSONObject) {
        guard let model = row.string("model"), !model.isEmpty, EvaluationPrivacy.redact(model) == model else { return nil }
        id = model
        name = EvaluationPrivacy.redact(row.string("displayName") ?? model)
        efforts = row.objects("supportedReasoningEfforts").compactMap { $0.string("reasoningEffort") }
            .filter { AgentLaunchProfile.efforts.contains($0) }
        isDefault = row["isDefault"] as? Bool == true
    }
}

struct ConfiguredLLMAPI: Codable, Identifiable, Equatable {
    static let idPrefix = "codeshepherd-api:"
    static let preferenceKey = "llm-api.connections"

    let id: String
    let name: String
    let endpoint: URL
    let models: [String]

    init(id: String, name: String, endpoint: String, models: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let models = models.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !name.isEmpty, !models.isEmpty, Set(models).count == models.count,
              ([name, endpoint] + models).allSatisfy({ EvaluationPrivacy.redact($0) == $0 }),
              let base = TracePropagationProbe.endpoint(endpoint),
              URLComponents(url: base, resolvingAgainstBaseURL: false)?.query == nil else {
            throw ConfiguredLLMAPIError.invalid
        }
        self.id = id
        self.name = name
        self.endpoint = base.lastPathComponent == "responses" ? base : base.appending(path: "responses")
        self.models = models
    }

    var target: EvaluationJudgeTarget {
        .init(runtime: .api, provider: id, endpoint: endpoint, managedAPI: true)
    }

    var modelChoices: [AgentModelChoice] {
        models.map { .init(id: $0, name: $0, efforts: [], isDefault: $0 == models.first) }
    }
}

enum ConfiguredLLMAPIError: LocalizedError {
    case invalid, keyRequired

    var errorDescription: String? {
        switch self {
        case .invalid: "Enter a name, a valid Responses URL, and unique model IDs."
        case .keyRequired: "Enter an API key for this endpoint."
        }
    }
}

enum AgentModelRouteError: LocalizedError {
    case providerMissing(String), endpointChanged(String), modelMissing(AgentModelRoute), unsupportedEffort(AgentModelRoute, String)
    case providerListUnavailable, modelListUnavailable(String)

    var permitsFallback: Bool {
        switch self {
        case .providerMissing, .endpointChanged, .modelMissing, .unsupportedEffort: true
        case .providerListUnavailable, .modelListUnavailable: false
        }
    }

    var errorDescription: String? {
        switch self {
        case .providerMissing(let provider): "Provider \(provider) is missing from Codex."
        case .endpointChanged(let provider): "Provider \(provider) no longer reports the reviewed endpoint."
        case .modelMissing(let route): "Codex does not list \(route.model) for \(route.provider)."
        case .unsupportedEffort(let route, let effort): "Codex does not list \(effort) effort for \(route.model) on \(route.provider)."
        case .providerListUnavailable: "Codex did not confirm its configured providers."
        case .modelListUnavailable(let provider): "Codex did not confirm the model catalog for \(provider)."
        }
    }
}
