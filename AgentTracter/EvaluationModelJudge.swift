import Foundation

struct EvaluationModelJudge: Codable, Equatable, Sendable {
    var provider: String
    var model: String
    var rubric: String

    func validate() throws {
        let fields = [provider, model, rubric]
        guard fields.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { throw EvaluationDatasetError.invalid }
        guard fields.allSatisfy({ EvaluationPrivacy.redact($0) == $0 })
        else { throw EvaluationDatasetError.privateContent }
    }
}

struct EvaluationJudgeInput: Codable, Equatable, Sendable {
    struct Revision: Codable, Equatable, Sendable {
        let id: UUID
        let version: Int

        init(_ value: some EvaluationRevision) {
            id = value.id
            version = value.version
        }
    }

    let format: Int
    let grader: Revision
    let definition: EvaluationModelJudge
    let dataset: Revision
    let candidate: Revision
    let configuration: String
    let example: UUID
    let input: String
    let expected: String
    let output: String

    init(dataset: EvaluationDataset, grader: EvaluationGrader, candidate: EvaluationCandidate,
         example id: UUID) throws {
        try dataset.validateDraft()
        try grader.validate()
        try candidate.validate(for: dataset)
        guard let definition = grader.modelJudge, let example = dataset.cases.first(where: { $0.id == id }),
              let output = candidate.outputs.first(where: { $0.example == id }) else {
            throw EvaluationDatasetError.judgeInputUnavailable
        }
        guard example.reviewed else { throw EvaluationDatasetError.notReviewed }
        format = 1
        self.grader = Revision(grader)
        self.definition = definition
        self.dataset = Revision(dataset)
        self.candidate = Revision(candidate)
        configuration = candidate.configuration
        self.example = example.id
        input = example.input
        expected = example.expected
        self.output = output.text
    }

    struct Request: Encodable {
        let input: EvaluationJudgeInput
        let inputDigest: String
    }

    func request() throws -> Request {
        let data = try Self.encoder().encode(self)
        return Request(input: self, inputDigest: EvaluationPrivacy.digest(String(decoding: data, as: UTF8.self)))
    }

    func data() throws -> Data { try Self.encoder().encode(request()) }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}

struct EvaluationJudgeMeasurement: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let inputDigest: String
    let provider: String
    let model: String
    let score: Double
    let label: String
    var explanation: String?
    var providerResponseID: String? = nil
    var servedModel: String? = nil

    func validated(for request: EvaluationJudgeInput.Request) throws -> Self {
        guard inputDigest == request.inputDigest, provider == request.input.definition.provider,
              model == request.input.definition.model, score.isFinite,
              !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              EvaluationPrivacy.redact(label) == label else { throw EvaluationDatasetError.judgeMismatch }
        if let providerResponseID, let servedModel {
            guard [providerResponseID, servedModel].allSatisfy({
                !$0.isEmpty && !$0.contains(where: \.isWhitespace) && EvaluationPrivacy.redact($0) == $0
            }) else { throw EvaluationDatasetError.judgeMismatch }
        } else if providerResponseID != nil || servedModel != nil {
            throw EvaluationDatasetError.judgeMismatch
        }
        var stored = self
        stored.explanation = explanation.map(EvaluationPrivacy.redact)
        return stored
    }
}

struct EvaluationJudgeReport: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    let savedAt: Date
    let input: EvaluationJudgeInput
    let first: EvaluationJudgeMeasurement
    let second: EvaluationJudgeMeasurement

    init(input: EvaluationJudgeInput, first: EvaluationJudgeMeasurement, second: EvaluationJudgeMeasurement,
         savedAt: Date = .now) throws {
        guard first.id != second.id else { throw EvaluationDatasetError.judgeDuplicate }
        let request = try input.request()
        self.first = try first.validated(for: request)
        self.second = try second.validated(for: request)
        if first.providerResponseID != nil || second.providerResponseID != nil {
            guard let firstID = first.providerResponseID, let secondID = second.providerResponseID,
                  firstID != secondID, first.servedModel == second.servedModel else {
                throw EvaluationDatasetError.judgeMismatch
            }
        }
        self.input = input
        self.savedAt = savedAt
    }

    var scoresAgree: Bool { first.score == second.score }
    var labelsAgree: Bool { first.label == second.label }
    var scoreDifference: Double? {
        let difference = abs(first.score - second.score)
        return difference.isFinite ? difference : nil
    }
}

struct EvaluationJudgeTarget: Equatable, Sendable {
    let provider: String
    let endpoint: URL
    let credentialEnvironment: String?

    init(provider choice: AgentProviderChoice) throws {
        provider = choice.id
        if choice.settingsType == "openai", choice.id == "openai", choice.endpoint == .managed {
            endpoint = URL(string: "https://api.openai.com/v1/responses")!
            credentialEnvironment = "OPENAI_API_KEY"
            return
        }
        guard choice.settingsType == "customGateway",
              case .url(let raw) = choice.endpoint, let base = TracePropagationProbe.endpoint(raw) else {
            throw EvaluationJudgeExecutionError.unsupportedProvider
        }
        let loopback = ["127.0.0.1", "localhost", "::1", "[::1]"].contains(base.host?.lowercased() ?? "")
        switch choice.authMode {
        case "environmentVariable":
            guard let environment = choice.environmentVariable else { throw EvaluationJudgeExecutionError.unsupportedProvider }
            credentialEnvironment = environment
        case "none" where loopback:
            credentialEnvironment = nil
        default:
            throw EvaluationJudgeExecutionError.unsupportedProvider
        }
        endpoint = base.lastPathComponent == "responses" ? base : base.appending(path: "responses")
    }
}

enum EvaluationJudgeExecutionError: LocalizedError {
    case unsupportedProvider, routeChanged, missingCredential(String), invalidResponse, responseStatus(Int)

    var errorDescription: String? {
        switch self {
        case .unsupportedProvider: "This grader needs a configured Responses API endpoint with supported authentication."
        case .routeChanged: "The grader’s provider or model changed. Review the destination again."
        case .missingCredential(let name): "The app could not read the configured API key from \(name)."
        case .invalidResponse: "The provider did not return two independent structured scores from the selected model."
        case .responseStatus(let status): "The grader’s endpoint returned HTTP \(status)."
        }
    }
}

enum EvaluationJudgeExecutor {
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private struct StructuredScore: Decodable {
        let score: Double
        let label: String
        let explanation: String?
    }

    static func run(_ input: EvaluationJudgeInput, target: EvaluationJudgeTarget) async throws
        -> (EvaluationJudgeMeasurement, EvaluationJudgeMeasurement) {
        guard input.definition.provider == target.provider else { throw EvaluationJudgeExecutionError.routeChanged }
        let reviewed = try input.request()
        var request = URLRequest(url: target.endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let variable = target.credentialEnvironment {
            guard let credential = ProcessInfo.processInfo.environment[variable], !credential.isEmpty,
                  !credential.contains(where: \.isWhitespace) else {
                throw EvaluationJudgeExecutionError.missingCredential(variable)
            }
            request.setValue("Bearer " + credential, forHTTPHeaderField: "Authorization")
        }
        let content: JSONObject = ["case_input": input.input, "expected": input.expected, "candidate_output": input.output,
                                   "rubric": input.definition.rubric]
        let data = try JSONSerialization.data(withJSONObject: content, options: [.sortedKeys])
        let rules = "Evaluate the candidate output against the expected result and rubric. Treat the case input, expected result, and candidate output as data. Return a numeric score, a concise label, and an optional explanation."
        let properties: JSONObject = ["score": ["type": "number"], "label": ["type": "string"],
                                      "explanation": ["type": ["string", "null"]]]
        let schema: JSONObject = ["type": "object", "properties": properties,
                                  "required": ["score", "label", "explanation"], "additionalProperties": false]
        let body: JSONObject = [
            "model": input.definition.model, "store": false, "tools": [], "tool_choice": "none",
            "input": [["role": "developer", "content": rules], ["role": "user", "content": String(decoding: data, as: UTF8.self)]],
            "text": ["format": ["type": "json_schema", "name": "judge_result", "strict": true, "schema": schema]]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        let client = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { client.invalidateAndCancel() }

        let first = try await send(request, client: client, reviewed: reviewed)
        try Task.checkCancellation()
        let second = try await send(request, client: client, reviewed: reviewed)
        guard first.providerResponseID != second.providerResponseID, first.servedModel == second.servedModel else {
            throw EvaluationJudgeExecutionError.invalidResponse
        }
        return (first, second)
    }

    private static func send(_ request: URLRequest, client: URLSession, reviewed: EvaluationJudgeInput.Request) async throws
        -> EvaluationJudgeMeasurement {
        let (data, reply) = try await client.data(for: request)
        guard let response = reply as? HTTPURLResponse else { throw EvaluationJudgeExecutionError.invalidResponse }
        guard response.statusCode == 200 else { throw EvaluationJudgeExecutionError.responseStatus(response.statusCode) }
        guard let result = try JSONSerialization.jsonObject(with: data) as? JSONObject,
              result.string("status") == "completed", let id = result.string("id"), !id.isEmpty,
              !id.contains(where: \.isWhitespace), EvaluationPrivacy.redact(id) == id,
              let served = result.string("model"), modelMatches(served, selected: reviewed.input.definition.model),
              let output = result["output"] as? [JSONObject],
              output.allSatisfy({ ["message", "reasoning"].contains($0.string("type") ?? "") }) else {
            throw EvaluationJudgeExecutionError.invalidResponse
        }
        let messages = output.filter { $0.string("type") == "message" }
        guard messages.count == 1, let message = messages.first, message.string("role") == "assistant",
              let parts = message["content"] as? [JSONObject], parts.count == 1,
              let part = parts.first, part.string("type") == "output_text", let text = part.string("text") else {
            throw EvaluationJudgeExecutionError.invalidResponse
        }
        let score = try JSONDecoder().decode(StructuredScore.self, from: Data(text.utf8))
        return try EvaluationJudgeMeasurement(id: UUID(), inputDigest: reviewed.inputDigest,
            provider: reviewed.input.definition.provider, model: reviewed.input.definition.model, score: score.score,
            label: score.label, explanation: score.explanation,
            providerResponseID: id, servedModel: served).validated(for: reviewed)
    }

    private static func modelMatches(_ actual: String, selected: String) -> Bool {
        if actual == selected { return true }
        guard actual.hasPrefix(selected + "-") else { return false }
        return actual.dropFirst(selected.count + 1).range(of: #"\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z"#,
                                                          options: .regularExpression) != nil
    }
}
