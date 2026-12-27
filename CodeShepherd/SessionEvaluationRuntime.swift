import Foundation

enum SessionEvaluationRoute: String, Codable, Sendable {
    case api, codex, claude
}

struct SessionEvaluationCandidate: Identifiable {
    let route: SessionEvaluationRoute
    let provider: String
    let name: String

    var id: String { route.rawValue + ":" + provider }
}

struct SessionEvaluationRuntimeInput {
    let instructions: String
    let context: String
    let codexContent: [JSONObject]
    let claudeContent: [JSONObject]?
    let schema: JSONObject
    let effort: String?

    init(_ body: Data) throws {
        guard let request = try JSONSerialization.jsonObject(with: body) as? JSONObject,
              let instructions = request.objects("input").first?.string("content"),
              let user = request.objects("input").last,
              let context = user.string("content") ?? user.objects("content").first?.string("text"),
              let schema = request.object("text")?.object("format")?.object("schema") else {
            throw SessionEvaluationError.invalidSpecification
        }
        self.instructions = instructions
        self.context = context
        var codex: [JSONObject] = []
        var claude: [JSONObject] = []
        for part in user.objects("content") {
            switch part.string("type") {
            case "input_text":
                guard let text = part.string("text") else { throw SessionEvaluationError.invalidSpecification }
                codex.append(["type": "text", "text": text, "text_elements": []])
                claude.append(["type": "text", "text": text])
            case "input_image":
                let prefix = "data:image/png;base64,"
                guard let url = part.string("image_url"), url.hasPrefix(prefix) else {
                    throw SessionEvaluationError.invalidSpecification
                }
                codex.append(["type": "image", "url": url])
                claude.append(["type": "image", "source": ["type": "base64", "media_type": "image/png",
                                                           "data": String(url.dropFirst(prefix.count))]])
            default:
                throw SessionEvaluationError.invalidSpecification
            }
        }
        codexContent = codex.isEmpty ? [["type": "text", "text": context, "text_elements": []]] : codex
        claudeContent = claude.isEmpty ? nil : claude
        self.schema = schema
        effort = request.object("reasoning")?.string("effort")
    }
}

extension Workspace {
    var managedEvaluationAPIs: [SessionEvaluationCandidate] {
        configuredLLMAPIs.map { .init(route: .api, provider: $0.id, name: $0.name) }
    }

    func legacyEvaluationAPIs() async throws -> [(name: String, target: EvaluationJudgeTarget)] {
        try await configuredProviders(allowOffline: true).compactMap { provider in
            guard let target = inheritedEvaluationAPI(provider) else { return nil }
            return (provider.name, target)
        }
    }

    private func inheritedEvaluationAPI(_ provider: AgentProviderChoice) -> EvaluationJudgeTarget? {
        guard !configuredLLMAPIs.contains(where: { $0.id == provider.id }),
              let target = try? EvaluationJudgeTarget(provider: provider),
              !(target.provider == ConfiguredLLMAPI.legacyOpenAIID && target.endpoint == ConfiguredLLMAPI.openAIEndpoint)
        else { return nil }
        return target
    }

    func sessionEvaluationCandidates() async throws -> [SessionEvaluationCandidate] {
        var candidates = managedEvaluationAPIs
        var loadError: Error?
        do {
            for provider in try await configuredProviders(allowOffline: true) {
                candidates.append(.init(route: .codex, provider: provider.id, name: "Codex · " + provider.name))
                if inheritedEvaluationAPI(provider) != nil {
                    candidates.append(.init(route: .api, provider: provider.id, name: provider.name))
                }
            }
        } catch { loadError = error }
        do {
            let catalog = try await ClaudeRuntimeStore.read()
            for runtime in catalog.runtimes where runtime.id != ClaudeRuntime.subscriptionID || claudeSubscriptionEnabled {
                candidates.append(.init(route: .claude, provider: runtime.id, name: "Claude Code · " + runtime.name))
            }
        } catch { if loadError == nil { loadError = error } }
        if candidates.isEmpty, let loadError { throw loadError }
        return candidates
    }

    func evaluationAPIModels(_ provider: String) async throws -> [AgentModelChoice] {
        if let api = configuredLLMAPIs.first(where: { $0.id == provider }) { return api.modelChoices }
        if provider.hasPrefix(ConfiguredLLMAPI.idPrefix) { return [] }
        return try await configuredModels(provider: provider, allowOffline: true)
    }

    func evaluationAPITarget(provider: String, model: String) async throws -> EvaluationJudgeTarget {
        if let api = configuredLLMAPIs.first(where: { $0.id == provider }) {
            guard api.supportsModel(model) else {
                throw EvaluationJudgeExecutionError.unsupportedProvider
            }
            return api.target
        }
        if provider.hasPrefix(ConfiguredLLMAPI.idPrefix) { throw EvaluationJudgeExecutionError.unsupportedProvider }
        let providers = try await legacyEvaluationAPIs()
        guard let choice = providers.first(where: { $0.target.provider == provider }),
              try await evaluationAPIModels(provider).contains(where: { $0.id == model }) else {
            throw EvaluationJudgeExecutionError.unsupportedProvider
        }
        return choice.target
    }

    func sessionEvaluationModels(_ candidate: SessionEvaluationCandidate) async throws -> [AgentModelChoice] {
        switch candidate.route {
        case .api:
            return try await evaluationAPIModels(candidate.provider)
        case .codex:
            return try await configuredModels(provider: candidate.provider, allowOffline: true)
        case .claude:
            return try await sessionLaunchModels(cwd: FileManager.default.temporaryDirectory.path,
                                                 platform: .claudeCode, claudeRuntimeID: candidate.provider)
        }
    }

    func appliedEvaluationProfile(_ draft: SessionEvaluationProfile,
                                  target: EvaluationJudgeTarget) async throws -> SessionEvaluationProfile {
        try draft.validate()
        var profile = draft
        profile.name = draft.displayName
        profile.description = draft.displayDescription
        profile.systemInstructions = draft.systemInstructions ?? SessionEvaluationDecision.instructions(for: draft.role)
        profile.userPromptTemplate = draft.userPromptTemplate ?? SessionEvaluationDecision.template(for: draft.role)
        if target.runtime == .codex {
            let efforts = try await configuredModels(provider: target.provider, allowOffline: true)
                .first(where: { $0.id == profile.model })?.efforts ?? []
            if let effort = profile.reasoningEffort, !efforts.contains(effort) {
                throw SessionEvaluationError.invalidProfile
            }
            profile.reasoningEffort = profile.reasoningEffort ?? (efforts.contains("medium") ? "medium" : nil)
        } else {
            profile.reasoningEffort = nil
        }
        if target.runtime != .codex, target.runtime != .claude, target.endpoint.host == "api.openai.com" {
            profile.maxOutputTokens = profile.maxOutputTokens ?? 8192
            guard let limit = profile.maxOutputTokens, limit >= 16 else { throw SessionEvaluationError.invalidProfile }
            let model = profile.model
            if Self.evaluationSupportsTemperature(model) {
                profile.temperature = profile.temperature ?? (profile.role == .generator ? 0.2 : 0)
            } else { profile.temperature = nil }
        } else {
            profile.maxOutputTokens = nil
            profile.temperature = nil
        }
        return profile
    }

    nonisolated static func evaluationSupportsTemperature(_ model: String) -> Bool {
        model.range(of: #"^gpt-4o(?:-mini)?(?:-[0-9]{4}-[0-9]{2}-[0-9]{2})?$"#, options: .regularExpression) != nil
    }

    func sessionEvaluationTarget(_ profile: SessionEvaluationProfile) async throws -> EvaluationJudgeTarget {
        switch profile.route ?? .api {
        case .api:
            return try await evaluationAPITarget(provider: profile.provider, model: profile.model)
        case .codex:
            let providers = try await configuredProviders(allowOffline: true)
            guard let provider = providers.first(where: { $0.id == profile.provider }),
                  let model = try await configuredModels(provider: profile.provider, allowOffline: true).first(where: { $0.id == profile.model }) else {
                throw EvaluationJudgeExecutionError.unsupportedProvider
            }
            let endpoint: URL
            switch provider.endpoint {
            case .url(let raw):
                guard let url = URL(string: raw) else { throw EvaluationJudgeExecutionError.unsupportedProvider }
                endpoint = url
            default:
                endpoint = URL(string: "codeshepherd-runtime://codex")!
            }
            return .init(runtime: .codex, provider: profile.provider, endpoint: endpoint,
                         connectionIdentity: evaluationConnectionIdentity, acceptsImages: model.acceptsImages)
        case .claude:
            guard profile.provider != ClaudeRuntime.subscriptionID || claudeSubscriptionEnabled,
                  let runtime = try await ClaudeRuntimeStore.resolve(profile.provider),
                  runtime.models.isEmpty || runtime.models.contains(profile.model) else {
                throw EvaluationJudgeExecutionError.unsupportedProvider
            }
            let endpoint = runtime.connection.flatMap { URL(string: $0.baseURL) }
                ?? URL(string: "codeshepherd-runtime://claude-code")!
            return .init(runtime: .claude, provider: profile.provider, endpoint: endpoint,
                         connectionIdentity: runtime.endpointFingerprint)
        }
    }

    func requestSessionEvaluation(_ body: Data, model: String, target: EvaluationJudgeTarget, role: SessionEvaluationRole,
                                  maySend: () -> Bool) async throws -> EvaluationJudgeExecutor.Receipt {
        guard maySend() else { throw SessionEvaluationError.busy }
        switch target.runtime {
        case .codex:
            return try await evaluateWithCodex(SessionEvaluationRuntimeInput(body), model: model, target: target, maySend: maySend)
        case .claude:
            guard let runtime = try await ClaudeRuntimeStore.resolve(target.provider, expectedEndpoint: target.connectionIdentity) else {
                throw EvaluationJudgeExecutionError.routeChanged
            }
            guard maySend() else { throw SessionEvaluationError.busy }
            return try await evaluateWithClaude(SessionEvaluationRuntimeInput(body), model: model, runtime: runtime)
        case .api, nil:
            if role == .generator {
                return try await EvaluationJudgeExecutor.requestDecision(body: body, model: model, target: target,
                                                                         idleTimeout: 300)
            }
            return try await EvaluationJudgeExecutor.requestDecision(body: body, model: model, target: target)
        }
    }
}

@MainActor
final class CodexEvaluationSession {
    let wire = RPC()
    private(set) var usage: [String: JSONObject] = [:]
    private var thread: String?
    private var responses: [String: [String: String]] = [:]
    private var completed: [String: String] = [:]
    private var unsafeTurnIDs: Set<String> = []
    private var disconnected = false

    init() {
        wire.onMessage = { [weak self] in self?.consume($0) }
        wire.onDisconnect = { [weak self] _ in self?.disconnected = true }
    }

    func reply(thread: String, request: JSONObject, maySend: () -> Bool) async throws -> (String, String) {
        self.thread = thread
        let result: Result<(String, String), Error>
        do {
            guard maySend() else { throw SessionEvaluationError.busy }
            let started = try await wire.request("turn/start", request)
            guard let turn = started.object("turn")?.string("id") else { throw EvaluationJudgeExecutionError.invalidEnvelope }
            let deadline = ContinuousClock.now.advanced(by: .seconds(120))
            while completed[turn] == nil, !disconnected, ContinuousClock.now < deadline {
                if unsafeTurnIDs.contains(turn) { break }
                if Task.isCancelled || !maySend() { break }
                try? await Task.sleep(for: .milliseconds(75))
            }
            guard completed[turn] == "completed", !unsafeTurnIDs.contains(turn),
                  let replies = responses[turn], replies.count == 1, let text = replies.values.first else {
                _ = try? await wire.request("turn/interrupt", ["threadId": thread, "turnId": turn], timeout: .seconds(2))
                if unsafeTurnIDs.contains(turn) {
                    throw RPCError.rejected("The Codex runtime exposed an execution tool during evaluation.")
                }
                throw RPCError.rejected("Codex did not complete a structured evaluation. Status: " +
                                        (completed[turn] ?? (disconnected ? "Disconnected" : "Timed out")))
            }
            result = .success((turn, text))
        } catch {
            result = .failure(error)
        }
        _ = try? await wire.request("thread/unsubscribe", ["threadId": thread], timeout: .seconds(2))
        return try result.get()
    }

    private func consume(_ event: JSONObject) {
        guard let method = event.string("method"), let params = event.object("params"),
              let thread, params.string("threadId") == thread else { return }
        if let request = event["id"] {
            if let turn = params.string("turnId") { unsafeTurnIDs.insert(turn) }
            wire.reject(id: request, message: "Evaluation does not authorize tools or approvals.")
            return
        }
        if method == "turn/completed", let turn = params.object("turn"), let id = turn.string("id") {
            completed[id] = turn.string("status") ?? "unknown"
        }
        if method == "thread/tokenUsage/updated", let id = params.string("turnId") {
            usage[id] = params.object("tokenUsage")?.object("total")
        }
        if let id = params.string("turnId"), let item = params.object("item") {
            let kind = item.string("type") ?? ""
            if method == "item/completed", kind == "agentMessage",
               ["final_answer", nil].contains(item.string("phase")), let key = item.string("id"),
               let message = item.string("text") {
                responses[id, default: [:]][key] = message
            }
            if ["commandExecution", "fileChange", "mcpToolCall", "dynamicToolCall", "webSearch",
                "imageGeneration", "collabToolCall", "collabAgentToolCall"].contains(kind) {
                unsafeTurnIDs.insert(id)
            }
        }
    }
}
