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
        guard EvaluationPrivacy.passesRedactionCheck(value),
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
        [provider, model].allSatisfy { !$0.isEmpty && EvaluationPrivacy.passesRedactionCheck($0) } && endpoint.canStore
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
        guard let id = row.string("id"), !id.isEmpty, EvaluationPrivacy.passesRedactionCheck(id) else { return nil }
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
    let acceptsImages: Bool?

    init(id: String, name: String, efforts: [String], isDefault: Bool, acceptsImages: Bool? = nil) {
        self.id = id
        self.name = name
        self.efforts = efforts
        self.isDefault = isDefault
        self.acceptsImages = acceptsImages
    }

    init?(_ row: JSONObject) {
        guard let model = row.string("model"), !model.isEmpty, EvaluationPrivacy.passesRedactionCheck(model) else { return nil }
        id = model
        name = EvaluationPrivacy.redact(row.string("displayName") ?? model)
        efforts = row.objects("supportedReasoningEfforts").compactMap { $0.string("reasoningEffort") }
            .filter { AgentLaunchProfile.efforts.contains($0) }
        isDefault = row["isDefault"] as? Bool == true
        acceptsImages = (row["inputModalities"] as? [String]).map { $0.contains("image") }
    }
}

enum LLMAPIVendor: String, Codable, CaseIterable, Identifiable {
    case openAI, xAI, custom

    var id: Self { self }
    var name: String {
        switch self {
        case .openAI: "OpenAI"
        case .xAI: "xAI"
        case .custom: "Custom"
        }
    }

    var baseURL: String {
        switch self {
        case .openAI: "https://api.openai.com/v1"
        case .xAI: "https://api.x.ai/v1"
        case .custom: ""
        }
    }

    var defaultModel: String? {
        switch self {
        case .openAI: "gpt-5-mini"
        case .xAI: "grok-4.7"
        case .custom: nil
        }
    }
}

struct ConfiguredLLMAPI: Codable, Identifiable, Equatable {
    static let idPrefix = "codeshepherd-api:"
    static let preferenceKey = "llm-api.connections"
    static let legacyOpenAIID = "openai"
    static let legacyOpenAIEnvironment = "OPENAI_API_KEY"
    static let openAIEndpoint = URL(string: LLMAPIVendor.openAI.baseURL)!.appending(path: "responses")
    static let openAIMigrationKey = "llm-api.openai-migrated"

    let id: String
    let name: String
    let endpoint: URL
    let models: [String]
    private let preset: LLMAPIVendor?
    private let usesLegacyEnvironment: Bool?

    var vendor: LLMAPIVendor { preset ?? .custom }

    init(id: String, name: String, endpoint: String, models: String, vendor: LLMAPIVendor = .custom,
         usesLegacyEnvironment: Bool = false) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var models = models.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if models.isEmpty, let model = vendor.defaultModel { models = [model] }
        let endpoint = vendor == .custom ? endpoint : vendor.baseURL
        guard !name.isEmpty, EvaluationPrivacy.passesRedactionCheck(name) else { throw ConfiguredLLMAPIError.invalidName }
        guard !models.isEmpty, Set(models).count == models.count,
              models.allSatisfy(EvaluationPrivacy.passesRedactionCheck) else { throw ConfiguredLLMAPIError.invalidModels }
        guard EvaluationPrivacy.passesRedactionCheck(endpoint), let base = TracePropagationProbe.endpoint(endpoint),
              URLComponents(url: base, resolvingAgainstBaseURL: false)?.query == nil else {
            throw ConfiguredLLMAPIError.invalidEndpoint
        }
        self.id = id
        self.name = name
        self.endpoint = base.lastPathComponent == "responses" ? base : base.appending(path: "responses")
        self.models = models
        preset = vendor
        self.usesLegacyEnvironment = usesLegacyEnvironment ? true : nil
    }

    var target: EvaluationJudgeTarget {
        .init(runtime: .api, provider: id, endpoint: endpoint, managedAPI: true,
              credentialEnvironment: usesLegacyEnvironment == true && endpoint == Self.openAIEndpoint
                ? Self.legacyOpenAIEnvironment : nil)
    }

    func supportsModel(_ model: String) -> Bool {
        if models.contains(model) { return true }
        // Existing OpenAI profiles can reference models previously listed by Codex.
        return id == Self.legacyOpenAIID && endpoint == Self.openAIEndpoint
            && AgentModelRoute(provider: id, model: model, endpoint: .url(endpoint.absoluteString)).canStore
    }

    var modelChoices: [AgentModelChoice] {
        models.map { .init(id: $0, name: $0, efforts: [], isDefault: $0 == models.first) }
    }

    static func load(from defaults: UserDefaults, hasOpenAIKey: (EvaluationJudgeTarget) -> Bool,
                     hasOpenAIEnvironment: Bool) -> [Self] {
        var records: [Self] = []
        if let stored = defaults.data(forKey: preferenceKey) {
            guard let decoded = try? JSONDecoder().decode([Self].self, from: stored) else { return [] }
            records = decoded
        }
        guard !defaults.bool(forKey: openAIMigrationKey), !records.contains(where: { $0.id == legacyOpenAIID }),
              let openAI = try? Self(id: legacyOpenAIID, name: LLMAPIVendor.openAI.name, endpoint: "", models: "",
                                     vendor: .openAI, usesLegacyEnvironment: hasOpenAIEnvironment),
              hasOpenAIEnvironment || hasOpenAIKey(openAI.target) else { return records }
        records.append(openAI)
        records.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if let encoded = try? JSONEncoder().encode(records) {
            defaults.set(encoded, forKey: preferenceKey)
            defaults.set(true, forKey: openAIMigrationKey)
        }
        return records
    }
}

enum ConfiguredLLMAPIError: LocalizedError {
    case invalidName, invalidModels, invalidEndpoint, keyRequired

    var errorDescription: String? {
        switch self {
        case .invalidName: "Enter a connection name without credentials."
        case .invalidModels: "Enter valid, unique model IDs."
        case .invalidEndpoint: "Enter a valid Responses URL."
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
