import XCTest
@testable import CodeShepherd

final class SessionEvaluationTests: XCTestCase {
    func testOpenAIResponsesRequestsStreamingWhileCustomEndpointsKeepTheirRequestBody() throws {
        let body = Data(#"{"model":"fixture","store":false,"stream":false}"#.utf8)
        let target = try openAIResponsesTarget()
        let request = try EvaluationJudgeExecutor.makeRequest(body, target: target, credential: nil)
        XCTAssertEqual(request.timeoutInterval, 120)
        let sent = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertEqual(sent["stream"] as? Bool, true)
        XCTAssertEqual(sent["store"] as? Bool, false)
        XCTAssertEqual(sent["model"] as? String, "fixture")

        let gateway = EvaluationJudgeTarget(runtime: .api, provider: "openai",
            endpoint: try XCTUnwrap(URL(string: "https://gateway.example/v1/responses")))
        let gatewayRequest = try EvaluationJudgeExecutor.makeRequest(body, target: gateway, credential: nil)
        XCTAssertEqual(gatewayRequest.timeoutInterval, 120)
        XCTAssertNil(gatewayRequest.value(forHTTPHeaderField: "Accept"))
        XCTAssertEqual(gatewayRequest.httpBody, body)
        XCTAssertEqual(try EvaluationJudgeExecutor.makeRequest(body, target: gateway, credential: nil,
                                                                idleTimeout: 300).timeoutInterval, 300)
    }

    func testGeneratorTimeoutsDoNotUseTheRequestAllowance() throws {
        var task = try makeTask()
        let inFlight = SessionEvaluation.Invocation(role: .generator, profileVersion: 1, promptVersion: 1,
            provider: "fixture", route: "fixture", model: "fixture", version: 1, attempt: nil, input: "fixture", started: .now)
        var legacyTimeout = inFlight
        legacyTimeout.ended = .now
        legacyTimeout.issue = "The request timed out. Request idle limit: 120 s."
        var timeout = inFlight
        timeout.ended = .now
        timeout.timedOut = true
        var otherFailure = inFlight
        otherFailure.ended = .now
        otherFailure.issue = "The grader’s endpoint returned HTTP 500."
        otherFailure.timedOut = false
        task.invocations = [legacyTimeout, timeout, otherFailure, inFlight]

        let restored = try JSONDecoder().decode(SessionEvaluation.self, from: JSONEncoder().encode(task))
        XCTAssertEqual(restored.invocations.count, 4)
        XCTAssertEqual(restored.usedRequestCount, 2)
        XCTAssertEqual(restored.remainingRequests, task.requestAllowance - 2)
    }

    @MainActor
    func testRetrySpecificationReplaysTimedOutClarificationWithoutChargingForTimeout() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        var task = try makeTask()
        task.specifications[0].question = "Which check?"
        task.reviewedVersion = nil
        let target = task.generatorTarget
        var requests = 0
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: store,
            resolveTarget: { _, _ in target }, request: { _, model, _ in
                requests += 1
                if requests == 1 { throw EvaluationJudgeExecutionError.timedOut(idleLimit: 300) }
                let sourceID = self.source.id
                return .init(id: "retry-receipt", model: model, text: """
                    {"goal":"Run the named check","requirements":[],"assumptions":[],"criteria":[
                      {"id":"test","assertion":"The target check passes.","required":true,"method":"commandExit",
                       "evidence":"Recorded exit status","judgment":"Zero is a pass.","sources":["\(sourceID)"],
                       "command":"check-target","evidenceRequirements":["Exit status"],
                       "passCondition":"Exit zero","failCondition":"Nonzero exit"}],"question":null}
                    """, inputTokens: 6, outputTokens: 5)
            })
        _ = try await store.createSessionEvaluation(task, replacing: nil)
        try await coordinator.reload(task.session)

        try await coordinator.generateAgain(task.session, clarification: "Use check-target.")
        let timedOut = try XCTUnwrap(coordinator.active(task.session))
        let failed = try XCTUnwrap(timedOut.specificationRetry?.request)
        XCTAssertEqual(timedOut.remainingRequests, task.requestAllowance)
        XCTAssertEqual(timedOut.specifications.count, 1)

        try await coordinator.retrySpecification(task.session, task: task.id, request: failed.id)
        let retried = try XCTUnwrap(coordinator.active(task.session))
        XCTAssertEqual(retried.invocations.map(\.input), [failed.input, failed.input])
        XCTAssertEqual(retried.invocations.last?.responseID, "retry-receipt")
        XCTAssertEqual(retried.specification?.version, 2)
        XCTAssertEqual(retried.specification?.correction, "Use check-target.")
        XCTAssertEqual(retried.clarifications?.count, 1)
        XCTAssertEqual(retried.remainingRequests, task.requestAllowance - 1)
        XCTAssertNil(retried.specificationRetry)
        do {
            try await coordinator.retrySpecification(task.session, task: task.id, request: failed.id)
            XCTFail("An old Retry button sent another request.")
        } catch SessionEvaluationError.stale {}
        XCTAssertEqual(requests, 2)
    }

    func testOpenAIStreamValidatesCompletedResponseAndPreservesUsage() async throws {
        let receipt = try await runOpenAIStreamFixture("completed")
        XCTAssertEqual(receipt.id, "resp_fixture")
        XCTAssertEqual(receipt.model, "fixture")
        XCTAssertEqual(receipt.text, #"{"goal":"验证"}"#)
        XCTAssertEqual(receipt.inputTokens, 10)
        XCTAssertEqual(receipt.outputTokens, 3)
    }

    func testOpenAIStreamReportsWhatStoppedIt() async {
        for (scenario, expected) in [
            ("closed", "stream closed before reporting completion"),
            ("incomplete", "generation was incomplete"),
            ("timeout-before-headers", "no HTTP response headers received"),
            ("timeout-after-event", "stream events 1")
        ] {
            do {
                _ = try await runOpenAIStreamFixture(scenario)
                XCTFail("Unexpected success for \(scenario)")
            } catch {
                let message = error.localizedDescription
                XCTAssertTrue(message.contains(expected), message)
                if scenario.hasPrefix("timeout") {
                    XCTAssertTrue(message.contains("timed out"), message)
                    XCTAssertTrue(message.contains("Request idle limit: 120"), message)
                }
            }
        }
    }

    func testNonStreamingResponsesReportConfiguredIdleLimit() async throws {
        let gateway = EvaluationJudgeTarget(runtime: .api, provider: "gateway",
            endpoint: try XCTUnwrap(URL(string: "https://gateway.example/v1/responses")))
        do {
            _ = try await runOpenAIStreamFixture("timeout-before-headers", target: gateway)
            XCTFail("Expected a request timeout")
        } catch {
            XCTAssertEqual(error.localizedDescription, "The request timed out. Request idle limit: 120 s.")
        }
    }

    private func openAIResponsesTarget() throws -> EvaluationJudgeTarget {
        .init(runtime: .api, provider: "openai", endpoint: try XCTUnwrap(URL(string: "https://api.openai.com/v1/responses")))
    }

    private func runOpenAIStreamFixture(_ scenario: String, target: EvaluationJudgeTarget? = nil) async throws
        -> EvaluationJudgeExecutor.Receipt {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OpenAIStreamFixture.self]
        let client = URLSession(configuration: configuration)
        defer { client.invalidateAndCancel() }
        var request = try EvaluationJudgeExecutor.makeRequest(Data(#"{"model":"fixture"}"#.utf8),
                                                               target: target ?? openAIResponsesTarget(), credential: nil)
        request.setValue(scenario, forHTTPHeaderField: "X-Fixture-Scenario")
        return try await EvaluationJudgeExecutor.response(request, client: client, model: "fixture")
    }

    private final class OpenAIStreamFixture: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            guard let client, let url = request.url else { return }
            let scenario = request.value(forHTTPHeaderField: "X-Fixture-Scenario")
            if scenario == "timeout-before-headers" {
                client.urlProtocol(self, didFailWithError: URLError(.timedOut))
                return
            }
            guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/event-stream; charset=utf-8"]) else { return }
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: Data(": keep-alive\r\n\r\nevent: response.created\r\ndata: {\"type\":\"response.created\"}\r\n\r\n".utf8))
            switch scenario {
            case "completed":
                let final = """
                event: response.completed
                data: {"type":"response.completed",
                data: "response":{"id":"resp_fixture","model":"fixture","status":"completed","usage":{"input_tokens":10,"output_tokens":3},"output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"{\\"goal\\":\\"验证\\"}"}]}]}}
                """ + "\n\n"
                let bytes = Data(final.utf8)
                let split = bytes.firstIndex(of: 0xE9) ?? bytes.startIndex
                client.urlProtocol(self, didLoad: bytes.prefix(through: split))
                client.urlProtocol(self, didLoad: bytes.suffix(from: split + 1))
            case "incomplete":
                client.urlProtocol(self, didLoad: Data("data: {\"type\":\"response.incomplete\"}\n\n".utf8))
            case "timeout-after-event":
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(250)) { [self] in
                    self.client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
                }
                return
            default:
                break
            }
            client.urlProtocolDidFinishLoading(self)
        }
    }

    func testArkCodingPlanRecognizesModelNameAndIDWithoutAcceptingAnotherModel() throws {
        let ark = try XCTUnwrap(URL(string: "https://ark.cn-beijing.volces.com/api/coding/v3/responses"))
        let other = try XCTUnwrap(URL(string: "https://example.com/api/coding/v3/responses"))
        let name = "deepseek-v4.1-flash-economy"
        let returnedName = "deepseek-v4-1-flash-economy"
        let datedID = returnedName + "-261017"
        XCTAssertTrue(EvaluationJudgeExecutor.modelMatches(returnedName, selected: name, endpoint: ark))
        XCTAssertTrue(EvaluationJudgeExecutor.modelMatches(datedID, selected: name, endpoint: ark))
        XCTAssertTrue(EvaluationJudgeExecutor.modelMatches(datedID, selected: datedID, endpoint: ark))
        XCTAssertTrue(EvaluationJudgeExecutor.modelMatches(returnedName, selected: datedID, endpoint: ark))
        XCTAssertFalse(EvaluationJudgeExecutor.modelMatches(returnedName + "-260910", selected: datedID, endpoint: ark))
        XCTAssertFalse(EvaluationJudgeExecutor.modelMatches("deepseek-v4-1-flash", selected: name, endpoint: ark))
        XCTAssertFalse(EvaluationJudgeExecutor.modelMatches(returnedName, selected: name, endpoint: other))
        XCTAssertTrue(EvaluationJudgeExecutor.modelMatches("gpt-example-2026-11-29", selected: "gpt-example", endpoint: other))
    }

    private let source = SessionEvaluation.Source(id: "root/initial/message", turn: "initial",
                                                   text: "Run the targeted check.", redacted: false)

    private var criterion: SessionEvaluation.Criterion {
        .init(id: "test", assertion: "The target check passes.", required: true,
              method: .commandExit, evidence: "Recorded exit status", judgment: "Zero is a pass.",
              sources: [source.id], command: "check-target")
    }

    private func makeTask(session: String = "root", turn: String? = "initial") throws -> SessionEvaluation {
        let provider = try XCTUnwrap(AgentProviderChoice(["id": "openai", "settings": ["type": "openai"]]))
        let target = try EvaluationJudgeTarget(provider: provider)
        var value = SessionEvaluation(id: UUID(), session: session, origin: .local(.codex, id: session), started: .now,
            generator: .init(role: .generator, version: 1, provider: "openai", model: "fixture"),
            evaluator: .init(role: .evaluator, version: 2, provider: "openai", model: "fixture"),
            generatorTarget: target, evaluatorTarget: target, sources: [source], watchedTurn: turn)
        value.specifications = [.init(version: 1, goal: "A passing check", requirements: [], assumptions: [],
            criteria: [criterion], question: nil, sourceIDs: [source.id])]
        value.reviewedVersion = 1
        return value
    }

    func testImmutableRecordVersionsAndOptimisticOwnershipSurviveReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = OperationsStore(directory: directory)
        let second = OperationsStore(directory: directory)
        let original = try makeTask()
        _ = try await first.createSessionEvaluation(original, replacing: nil)
        do {
            _ = try await second.createSessionEvaluation(makeTask(), replacing: nil)
            XCTFail("Expected one active task per session")
        } catch SessionEvaluationError.stale {}
        var edited = original
        var version = try XCTUnwrap(original.specification)
        version.version = 2
        version.correction = "Human correction"
        edited.specifications.append(version)
        edited.reviewedVersion = nil
        edited.requestAllowance = 10
        let saved = try await first.saveSessionEvaluation(edited)
        do {
            _ = try await second.saveSessionEvaluation(original)
            XCTFail("A second connection overwrote a newer version")
        } catch SessionEvaluationError.stale {}
        let reopened = OperationsStore(directory: directory)
        let records = try await reopened.sessionEvaluations(session: original.session)
        let stored = try XCTUnwrap(records.first)
        XCTAssertEqual(stored.specifications.map(\.version), [1, 2])
        XCTAssertEqual(stored.remainingRequests, 10)
        XCTAssertEqual(stored.revision, saved.revision)
        do {
            _ = try await reopened.createSessionEvaluation(makeTask(), replacing: stored)
            XCTFail("A historical task’s source was reassigned")
        } catch SessionEvaluationError.stale {}
        let afterRejectedSwitch = try await reopened.sessionEvaluations(session: original.session)
        XCTAssertFalse(try XCTUnwrap(afterRejectedSwitch.first).archived)
        var next = try makeTask()
        next.sources = [.init(id: "root/next/message", turn: "next", text: "A new task.", redacted: false)]
        next.specifications = []
        next.reviewedVersion = nil
        _ = try await reopened.createSessionEvaluation(next, replacing: stored)
        let history = try await first.sessionEvaluations(session: original.session)
        XCTAssertEqual(history.count, 2)
        XCTAssertTrue(try XCTUnwrap(history.last).archived)
    }

    @MainActor
    func testPreparationExclusionOwnershipAndReferenceContextSurviveRestart() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        let target = EvaluationJudgeTarget(runtime: .api, provider: "fixture",
            endpoint: try XCTUnwrap(URL(string: "http://localhost/v1/responses")))
        var inputs: [JSONObject] = []
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: store,
            resolveTarget: { _, _ in target }, request: { body, model, _ in
                let request = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? JSONObject)
                let content = try XCTUnwrap(request.objects("input").last?.string("content"))
                inputs.append(try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(content.utf8)) as? JSONObject))
                return .init(id: "fixture", model: model, text: """
                    {"goal":"Clarify the work","requirements":[],"assumptions":[],"criteria":[],"question":"Which result?"}
                    """, inputTokens: 3, outputTokens: 2)
            })
        workspace.sessionEvaluation = coordinator
        for role in SessionEvaluationRole.allCases {
            try await coordinator.saveProfile(.init(role: role, provider: "fixture", model: "fixture"))
        }
        await coordinator.start()
        func event(_ method: String, _ params: JSONObject) {
            workspace.consume(["method": method, "params": params])
        }
        func message(_ id: String, _ text: String, turn: String = "first", prefix: String? = nil) {
            var item: JSONObject = ["id": id, "type": "userMessage", "content": [["type": "text", "text": text]]]
            item["clientId"] = prefix.map { $0 + id }
            event("item/completed", ["threadId": "root", "turnId": turn, "item": item])
        }
        event("thread/started", ["thread": ["id": "root", "name": "Fixture", "cwd": "/tmp"]])
        message("a", "Expose the report")
        message("b", "Explicitly exclude this message")
        message("repair", "Repair the report", prefix: SessionEvaluation.feedbackPrefix)
        message("synthetic", "Continue", prefix: SessionEvaluation.syntheticPrefix)
        event("turn/completed", ["threadId": "root", "turn": ["id": "first", "status": "completed"]])
        let candidates = workspace.evaluationSources("root")
        XCTAssertEqual(Set(candidates.map(\.id)), ["root/first/a", "root/first/b"])
        XCTAssertTrue(inputs.isEmpty)
        XCTAssertTrue(coordinator.sourceOwners("root").isEmpty)
        let destinations = try await coordinator.destinations()
        try await coordinator.prepare(session: "root", sourceIDs: ["root/first/a"], approved: destinations)
        let first = try XCTUnwrap(coordinator.active("root"))
        XCTAssertEqual(first.sources.map(\.id), ["root/first/a"])
        XCTAssertEqual(first.excludedSourceIDs, ["root/first/b"])
        XCTAssertEqual(inputs.first?.objects("messages").compactMap { $0.string("id") }, ["root/first/a"])
        XCTAssertTrue(first.pendingSources.isEmpty)

        message("next", "Extend the earlier report with a total.", turn: "next")
        do {
            try await coordinator.prepare(session: "root", sourceIDs: ["root/next/next"], approved: destinations)
            XCTFail("A live task was replaced without switch consent")
        } catch SessionEvaluationError.stale {}
        XCTAssertEqual(inputs.count, 1)
        try await coordinator.prepare(session: "root", sourceIDs: ["root/next/next"], approved: destinations,
                                      replacing: first.id, reviewedReferenceIDs: ["root/first/a"])
        XCTAssertEqual(inputs.last?.objects("messages").compactMap { $0.string("id") }, ["root/next/next"])
        XCTAssertEqual(inputs.last?.objects("referenceContext").compactMap { $0.string("sourceRef") }, ["root/first/a"])
        let persisted = try await OperationsStore(directory: directory).sessionEvaluations(session: "root")
        XCTAssertEqual(persisted.count, 2)
        XCTAssertTrue(try XCTUnwrap(persisted.last).archived)
        XCTAssertEqual(persisted.first?.remainingRequests, 4)
        XCTAssertEqual(persisted.last?.remainingRequests, 4)
        XCTAssertEqual(persisted.last?.sources.map(\.id), ["root/first/a"])
    }

    func testV1ProfileTemplateAndRouteCapabilities() throws {
        var draft = SessionEvaluationProfile(role: .generator, provider: "fixture", model: "gpt-4o")
        draft.userPromptTemplate = "{{unknown_variable}}"
        XCTAssertThrowsError(try draft.validate())
        draft.userPromptTemplate = SessionEvaluationDecision.template(for: .generator)
        try draft.validate()
        let official = EvaluationJudgeTarget(runtime: .api, provider: "fixture",
            endpoint: try XCTUnwrap(URL(string: "https://api.openai.com/v1/responses")))
        let gateway = EvaluationJudgeTarget(runtime: .api, provider: "fixture",
            endpoint: try XCTUnwrap(URL(string: "https://gateway.example/v1/responses")))
        func request(_ target: EvaluationJudgeTarget) throws -> JSONObject {
            let data = try SessionEvaluationDecision.makeRequest(profile: draft, input: "{}", target: target)
            return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? JSONObject)
        }
        XCTAssertEqual(try request(official).number("max_output_tokens"), 8192)
        XCTAssertEqual(try request(official).number("temperature"), 0.2)
        XCTAssertNil(try request(gateway)["temperature"])
        XCTAssertNil(try request(gateway)["max_output_tokens"])
        XCTAssertTrue(try request(official).objects("input").first?.string("content")?
            .contains("one coherent natural-language goal") == true)
    }

    func testCentralProfilesRetainRoleAndRejectStaleEdits() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        let initial = SessionEvaluationProfile(role: .generator, provider: "openai", model: "fixture", prompt: "Preserve scope.")
        var revision = try await store.saveSessionEvaluationProfile(initial)
        revision.prompt = "Cite the original scopes."
        let latest = try await store.saveSessionEvaluationProfile(revision)
        XCTAssertEqual(latest.version, 2)
        do {
            _ = try await store.saveSessionEvaluationProfile(initial)
            XCTFail("A stale editor created a revision")
        } catch SessionEvaluationError.stale {}
        _ = try await store.saveSessionEvaluationProfile(.init(role: .evaluator, provider: "openai", model: "fixture"))
        let saved = try await store.sessionEvaluationProfiles()
        XCTAssertEqual(saved.first { $0.role == .generator }, latest)
        XCTAssertEqual(saved.first { $0.role == .evaluator }?.version, 1)
    }

    func testProfileLinksDistinguishRuntimeFromDirectAPIAndDecodeLegacyProfiles() throws {
        let legacy = Data(#"{"role":"evaluator","version":1,"provider":"openai","model":"example","prompt":""}"#.utf8)
        let api = try JSONDecoder().decode(SessionEvaluationProfile.self, from: legacy)
        XCTAssertEqual(api.candidateID, "api:openai")
        var codex = api
        codex.route = .codex
        let saved = try JSONEncoder().encode(codex)
        XCTAssertEqual(try JSONDecoder().decode(SessionEvaluationProfile.self, from: saved).candidateID, "codex:openai")
    }

    @MainActor
    func testNewCriteriaWithDuplicateIDsKeepTheirSourceAndReceiveDistinctIDs() {
        var first = criterion
        first.id = source.id
        var second = first
        second.assertion = "Another outcome."
        let normalized = SessionEvaluationCoordinator.identifyNewCriteria([first, second, criterion], previous: [criterion])
        XCTAssertEqual(Set(normalized.map(\.id)).count, 3)
        XCTAssertEqual(normalized.map(\.sources), [[source.id], [source.id], [source.id]])
        XCTAssertEqual(normalized.last?.id, criterion.id)
    }

    func testJudgmentSchemaUsesExactCriterionAndEvidenceIDs() throws {
        let observed = SessionEvaluation.Evidence(id: "check-output", turn: source.turn, kind: "commandExecution",
            title: "Check", detail: "Pass", command: nil, exitCode: 0)
        let input = try SessionEvaluationDecision.encode(SessionEvaluationDecision.JudgingInput(
            messages: [source], goal: "Check the result", criteria: [criterion], evidence: [observed]))
        let profile = SessionEvaluationProfile(role: .evaluator, provider: "openai", model: "fixture")
        let request = try SessionEvaluationDecision.makeRequest(profile: profile, input: input)
        let format = try XCTUnwrap((JSONSerialization.jsonObject(with: request) as? JSONObject)?.object("text")?.object("format"))
        let fields = format.object("schema")?.object("properties")?.object("results")?.object("items")?.object("properties")
        XCTAssertEqual(fields?.object("criterion")?["enum"] as? [String], [criterion.id])
        XCTAssertEqual(fields?.object("evidence")?.object("items")?["enum"] as? [String], [observed.id])
    }

    func testUnknownAndManualResultsDoNotTriggerRepair() throws {
        var value = try makeTask()
        value.autoFeedback = true
        var attempt = SessionEvaluation.Attempt(version: 1, turn: "initial", automatic: true,
                                                started: .now, ended: .now, evidence: [])
        attempt.results = [.init(criterion: criterion.id, verdict: .unknown, evidence: [], rationale: "Missing")]
        XCTAssertFalse(value.canRepair(attempt))
        attempt.results = [.init(criterion: criterion.id, verdict: .fail, evidence: ["command"], rationale: "Exited 1")]
        XCTAssertTrue(value.canRepair(attempt))
        let humanCheck = SessionEvaluation.Attempt(version: 1, turn: "initial", automatic: false,
            started: .now, ended: .now, evidence: [], results: attempt.results)
        XCTAssertFalse(value.canRepair(humanCheck))
        value.attempts = [attempt, attempt, attempt, humanCheck]
        XCTAssertEqual(value.automaticAttempts, 3)
        XCTAssertFalse(value.canRepair(attempt))
        value.attempts = []
        value.dispatches = [1, 2].map { _ in .init(attempt: UUID(), version: 1, prompt: "Check again", started: .now) }
        XCTAssertEqual(value.remainingRepairs, 0)
        XCTAssertFalse(value.canRepair(attempt))
    }

    func testRepairReservationIsAtomicAndHoldsTheLastRequestForBothModelMethods() async throws {
        for method in [SessionEvaluation.Criterion.Method.semantic, .hybrid] {
            let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = OperationsStore(directory: directory)
            let anotherProcess = OperationsStore(directory: directory)
            var task = try makeTask()
            task.specifications[0].criteria[0].method = method
            task.autoFeedback = true
            task.requestAllowance = 0
            let fail = SessionEvaluation.Result(criterion: criterion.id, verdict: .fail, evidence: ["check"], rationale: "Fail")
            let attempt = SessionEvaluation.Attempt(version: 1, turn: source.turn, automatic: true, started: .now,
                ended: .now, evidence: [], results: [fail])
            task.attempts = [attempt]
            task = try await store.createSessionEvaluation(task, replacing: nil)
            let repair = SessionEvaluation.Dispatch(attempt: attempt.id, version: 1, prompt: "Retry", started: .now, state: .reserved)
            do {
                _ = try await store.reserveSessionEvaluationRepair(repair, for: task.id, revision: task.revision)
                XCTFail("Reserved a repair with no follow-up model allowance")
            } catch SessionEvaluationError.exhausted {}
            task.requestAllowance = 1
            task = try await store.saveSessionEvaluation(task)
            let otherRepair = SessionEvaluation.Dispatch(attempt: attempt.id, version: 1, prompt: "Retry", started: .now, state: .reserved)
            let taskID = task.id
            let revision = task.revision
            async let first = try? store.reserveSessionEvaluationRepair(repair, for: taskID, revision: revision)
            async let second = try? anotherProcess.reserveSessionEvaluationRepair(otherRepair, for: taskID, revision: revision)
            let (a, b) = await (first, second)
            XCTAssertEqual([a, b].compactMap { $0 }.count, 1)
            let saved = try await anotherProcess.sessionEvaluations(session: task.session)
            var current = try XCTUnwrap(saved.first)
            XCTAssertEqual(current.dispatches.count, 1)
            XCTAssertEqual(current.remainingRepairs, 1)
            XCTAssertEqual(current.remainingRequests, 0)
            current.dispatches[0].state = .confirmed
            current.dispatches[0].turn = "repair"
            XCTAssertEqual(current.requestsAvailable(for: "repair", automatic: true), 1)
            XCTAssertEqual(current.requestsAvailable(for: "other", automatic: true), 0)
            current.dispatches[0].state = .rejected
            XCTAssertEqual(current.remainingRequests, 1)
            XCTAssertEqual(current.remainingRepairs, 2)
        }
    }

    @MainActor
    func testAfterAutomaticLimitRevisedCriteriaCanBeCheckedManually() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: store)
        var task = try makeTask()
        task.automaticStopped = true
        let evidence = SessionEvaluation.Evidence(id: "check", turn: source.turn, kind: "commandExecution",
            title: "Check", detail: nil, command: criterion.command, exitCode: 0)
        task.terminals = [.init(turn: source.turn, status: "completed", ended: .now, evidence: [evidence], deliveryIDs: [])]
        task.attempts = (0..<SessionEvaluation.attemptLimit).map { _ in
            .init(version: 1, turn: source.turn, automatic: true, started: .now, ended: .now, evidence: [])
        }
        _ = try await store.createSessionEvaluation(task, replacing: nil)
        await coordinator.start()
        try await coordinator.edit(task.session, goal: "Revised goal", criteria: [criterion])
        try await coordinator.review(task.session)
        XCTAssertTrue(coordinator.active(task.session)?.canReEvaluate == true)
        try await coordinator.reEvaluate(task.session)
        let saved = try XCTUnwrap(coordinator.active(task.session))
        XCTAssertEqual(saved.latestAttempt?.version, 2)
        XCTAssertEqual(saved.latestAttempt?.automatic, false)
        XCTAssertEqual(saved.latestAttempt?.results.first?.verdict, .pass)
        XCTAssertEqual(saved.automaticAttempts, SessionEvaluation.attemptLimit)
        XCTAssertTrue(saved.automaticStopped)
        XCTAssertTrue(saved.dispatches.isEmpty)
    }

    @MainActor
    func testChangedDestinationRequiresFreshConsentWithoutResettingTheTask() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        var task = try makeTask()
        task.automaticStopped = true
        task.specifications[0].criteria[0].method = .semantic
        let check = SessionEvaluation.Evidence(id: "check", turn: source.turn, kind: "commandExecution",
            title: "Check", detail: "PASS", command: "check-target", exitCode: 0)
        task.terminals = [.init(turn: source.turn, status: "completed", ended: .now, evidence: [check], deliveryIDs: [])]
        var destination = task.evaluatorTarget
        let replace = EvaluationJudgeTarget(runtime: .api, provider: "openai", endpoint: URL(string: "http://127.0.0.1:1111/v1/responses")!)
        let second = EvaluationJudgeTarget(runtime: .api, provider: "openai", endpoint: URL(string: "http://127.0.0.1:2222/v1/responses")!)
        var requests: [EvaluationJudgeTarget] = []
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: store,
            resolveTarget: { _, _ in destination }, request: { _, model, target in
                requests.append(target)
                return .init(id: "response", model: model,
                    text: #"{"specificationIssues":[],"results":[{"criterion":"test","verdict":"pass","evidence":["check"],"rationale":"The check passed.","missingEvidence":[],"correctiveFeedback":null}]}"#,
                    inputTokens: nil, outputTokens: nil)
            })
        for role in SessionEvaluationRole.allCases {
            _ = try await store.saveSessionEvaluationProfile(.init(role: role, provider: "openai", model: "fixture"))
        }
        _ = try await store.createSessionEvaluation(task, replacing: nil)
        await coordinator.start()
        destination = replace
        try await coordinator.reEvaluate(task.session)
        XCTAssertTrue(requests.isEmpty)
        XCTAssertTrue(coordinator.active(task.session)?.destinationReviewRequired == true)
        XCTAssertEqual(coordinator.active(task.session)?.invocations.count, 0)
        let obsolete = try await coordinator.destinationReview(for: task.id)
        destination = second
        do {
            try await coordinator.approveDestinations(obsolete, session: task.session)
            XCTFail("An outdated destination review was accepted")
        } catch SessionEvaluationError.stale {}
        let current = try await coordinator.destinationReview(for: task.id)
        try await coordinator.approveDestinations(current, session: task.session)
        try await coordinator.reEvaluate(task.session)
        let saved = try XCTUnwrap(coordinator.active(task.session))
        XCTAssertEqual(requests, [second])
        XCTAssertEqual(saved.id, task.id)
        XCTAssertEqual(saved.specifications, task.specifications)
        XCTAssertEqual(saved.requestAllowance, task.requestAllowance)
        XCTAssertEqual(saved.invocations.count, 1)
        XCTAssertTrue(saved.automaticStopped)
    }

    @MainActor
    func testArchivedEvaluationRemainsManualAfterAutomaticLimit() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: store)
        workspace.sessionEvaluation = coordinator

        var old = try makeTask()
        old.autoFeedback = true
        old.automaticStopped = true
        old.paused = true
        let evidence = SessionEvaluation.Evidence(id: "exit", turn: source.turn, kind: "commandExecution",
            title: "Check", detail: nil, command: "check-target", exitCode: 0)
        old.terminals = [.init(turn: source.turn, status: "completed", ended: .now, evidence: [evidence], deliveryIDs: [])]
        old.attempts = (0..<SessionEvaluation.attemptLimit).map { _ in
            .init(version: 1, turn: source.turn, automatic: true, started: .now, ended: .now, evidence: [])
        }
        XCTAssertFalse(old.canResume)
        old = try await store.createSessionEvaluation(old, replacing: nil)
        var next = try makeTask(turn: "new")
        next.sources = [.init(id: "root/new/next", turn: "new", text: "Check the next result.", redacted: false)]
        next.specifications = []
        next.reviewedVersion = nil
        let saved = try await store.createSessionEvaluation(next, replacing: old)
        await coordinator.start()
        try await coordinator.reEvaluate("root", task: old.id)
        let tasks = try await store.sessionEvaluations(session: "root")
        let archived = try XCTUnwrap(tasks.first { $0.id == old.id })
        XCTAssertEqual(coordinator.active("root")?.id, saved.id)
        XCTAssertEqual(tasks.first { $0.id == saved.id }?.revision, saved.revision)
        XCTAssertTrue(archived.archived)
        XCTAssertTrue(archived.automaticStopped)
        XCTAssertFalse(archived.completed)
        XCTAssertEqual(archived.automaticAttempts, SessionEvaluation.attemptLimit)
        XCTAssertEqual(archived.latestAttempt?.automatic, false)
        XCTAssertEqual(archived.latestAttempt?.results.first?.verdict, .pass)
        XCTAssertTrue(archived.dispatches.isEmpty)
    }

    func testClaimsAndSpoofedEvidenceCannotPass() throws {
        let narration = SessionEvaluation.Evidence(id: "reply", turn: "initial", kind: "agentMessage",
            title: "Agent reply", detail: "Everything passed", command: nil, exitCode: nil)
        let observed = SessionEvaluation.Evidence(id: "command", turn: "initial", kind: "commandExecution",
            title: "Actual test", detail: "PASS", command: "check-target", exitCode: 0)
        func data(_ ids: [String], verdict: String = "pass") throws -> Data {
            try JSONSerialization.data(withJSONObject: ["results": [
                ["criterion": "test", "verdict": verdict, "evidence": ids, "rationale": "Observed condition"]
            ]])
        }
        for invalid in [[], ["missing"], ["reply"]] {
            XCTAssertThrowsError(try SessionEvaluationDecision.validateJudgment(data(invalid),
                criteria: [criterion], evidence: [narration, observed]))
        }
        XCTAssertEqual(try SessionEvaluationDecision.validateJudgment(data(["command"]),
            criteria: [criterion], evidence: [narration, observed]).first?.verdict, .pass)
        XCTAssertEqual(try SessionEvaluationDecision.validateJudgment(data([], verdict: "unknown"),
            criteria: [criterion], evidence: []).first?.verdict, .unknown)
    }

    func testMissingAndConflictingEvidenceCannotPass() throws {
        let green = SessionEvaluation.Evidence(id: "green", turn: "initial", kind: "commandExecution",
            title: "Check", detail: "Passed", command: "check-target", exitCode: 0)
        let red = SessionEvaluation.Evidence(id: "red", turn: "initial", kind: "commandExecution",
            title: "Check", detail: "Failed", command: "check-target", exitCode: 1)
        XCTAssertEqual(SessionEvaluation.deterministic(criterion, evidence: [red, green])?.verdict, .unknown)
        XCTAssertEqual(SessionEvaluation.deterministic(criterion, evidence: [green])?.verdict, .pass)

        for (missing, issues) in [(["No build receipt"], []), ([], ["Conflicting requirements"]), ([], [])] {
            let row: JSONObject = ["criterion": criterion.id, "verdict": "pass", "evidence": [green.id],
                "rationale": "The build succeeded.", "missingEvidence": missing, "correctiveFeedback": NSNull()]
            let data = try JSONSerialization.data(withJSONObject: ["results": [row], "specificationIssues": issues])
            let result = try SessionEvaluationDecision.validateJudgmentEnvelope(data, criteria: [criterion],
                evidence: [green], requireV1Fields: true)
            XCTAssertEqual(result.results.first?.verdict, missing.isEmpty && issues.isEmpty ? .pass : .unknown)
        }
    }

    @MainActor
    func testPausedEvaluationLeavesLaterUserMessageAvailableForAnotherEvaluation() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: nil)
        var task = try makeTask()
        task.autoFeedback = true
        task.paused = true
        let target = task.generatorTarget
        _ = try await store.createSessionEvaluation(task, replacing: nil)
        var calls = 0
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: store,
            resolveTarget: { _, _ in target }, request: { _, _, _ in
                calls += 1
                throw RPCError.rejected("Unexpected evaluator request")
            })
        workspace.sessionEvaluation = coordinator
        await workspace.startSessionEvaluation()
        workspace.consume(["method": "thread/started", "params": ["thread": ["id": "root", "cwd": directory.path]]])
        workspace.consume(["method": "item/completed", "params": ["threadId": "root", "turnId": "follow-up",
            "item": ["id": "follow-up", "type": "userMessage",
                     "content": [["type": "text", "text": "Same task: report duration."]]]]])
        workspace.consume(["method": "turn/completed", "params": ["threadId": "root",
            "turn": ["id": "follow-up", "status": "completed"]]])
        await coordinator.reconcile("root")
        let savedTasks = try await store.sessionEvaluations(session: "root")
        let saved = try XCTUnwrap(savedTasks.first)
        XCTAssertTrue(saved.paused)
        XCTAssertTrue(saved.pendingSources.isEmpty)
        XCTAssertTrue(saved.terminals.isEmpty)
        let later = try XCTUnwrap(workspace.evaluationSources("root").first)
        XCTAssertEqual(later.turn, "follow-up")
        XCTAssertNil(coordinator.sourceOwners("root")[later.id])
        XCTAssertEqual(saved.remainingRequests, SessionEvaluation.initialRequestAllowance)
        XCTAssertEqual(calls, 0)
    }

    @MainActor
    func testConfirmValidCriteriaChecksOriginalTurnDespiteLaterMessagesAndAQuestion() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: nil)
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: store)
        var task = try makeTask()
        task.reviewedVersion = nil
        task.specifications[0].question = "Do you need additional output?"
        task.pendingSources = [.init(id: "root/later/message", turn: "later", text: "Separate request.", redacted: false)]
        let check = SessionEvaluation.Evidence(id: "check", turn: source.turn, kind: "commandExecution",
            title: "Check", detail: nil, command: criterion.command, exitCode: 0)
        task.terminals = [.init(turn: source.turn, status: "completed", ended: .now, evidence: [check], deliveryIDs: [])]
        _ = try await store.createSessionEvaluation(task, replacing: nil)
        await coordinator.start()

        XCTAssertTrue(task.needsSpecificationConfirmation)
        var draftWithoutCriteria = task
        draftWithoutCriteria.specifications[0].criteria = []
        XCTAssertFalse(draftWithoutCriteria.needsSpecificationConfirmation)
        try await coordinator.review(task.session, task: task.id, version: 1)

        let saved = try XCTUnwrap(coordinator.active(task.session))
        XCTAssertEqual(saved.reviewedVersion, 1)
        XCTAssertEqual(saved.latestAttempt?.turn, source.turn)
        XCTAssertEqual(saved.latestAttempt?.results.first?.verdict, .pass)
        XCTAssertEqual(saved.sources, [source])
        XCTAssertEqual(saved.specification?.question, task.specification?.question)
        XCTAssertEqual(saved.pendingSources, task.pendingSources)
        XCTAssertTrue(saved.invocations.isEmpty)
        XCTAssertTrue(saved.dispatches.isEmpty)
        XCTAssertFalse(saved.needsSpecificationConfirmation)
    }

    @MainActor
    func testLateToolCompletionUpdatesRetainedEvidenceWithoutRewritingTheAttempt() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: nil)
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: store)
        workspace.sessionEvaluation = coordinator
        let task = try makeTask()
        _ = try await store.createSessionEvaluation(task, replacing: nil)
        await workspace.startSessionEvaluation()
        workspace.consume(["method": "thread/started", "params": ["thread": ["id": "root", "cwd": directory.path]]])
        workspace.consume(["method": "turn/completed", "params": ["threadId": "root",
            "turn": ["id": "initial", "status": "completed"]]])
        await coordinator.reconcile("root")
        let initial = try XCTUnwrap(coordinator.active("root")?.latestAttempt)
        XCTAssertEqual(initial.results.first?.verdict, .unknown)
        workspace.consume(["method": "item/completed", "params": ["threadId": "root", "turnId": "initial",
            "item": ["id": "check", "type": "commandExecution", "command": "check-target", "status": "completed", "exitCode": 0]]])
        await coordinator.reconcile("root")
        XCTAssertEqual(coordinator.active("root")?.attempts.count, 1)
        XCTAssertTrue(coordinator.active("root")?.latestAttempt?.evidence.isEmpty == true)
        XCTAssertEqual(coordinator.active("root")?.terminals.first?.evidence.first?.exitCode, 0)
        try await coordinator.reEvaluate("root")
        let checked = try XCTUnwrap(coordinator.active("root"))
        XCTAssertEqual(checked.attempts.map { $0.results.first?.verdict }, [.unknown, .pass])
        XCTAssertEqual(checked.automaticAttempts, 1)
    }

    @MainActor
    func testClaudeRecoveryUsesCachedForegroundReceiptAndTheExactRepairTurn() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let nativeID = UUID().uuidString.lowercased()
        let session = ClaudeCode.prefix + nativeID
        let origin = SessionOrigin.local(.claudeCode, id: nativeID)
        var task = try makeTask(session: session)
        task = SessionEvaluation(id: task.id, session: session, origin: origin, started: task.started,
            generator: task.generator, evaluator: task.evaluator, generatorTarget: task.generatorTarget, evaluatorTarget: task.evaluatorTarget,
            sources: task.sources, specifications: task.specifications, reviewedVersion: 1, autoFeedback: true, watchedTurn: source.turn)
        let attempt = SessionEvaluation.Attempt(version: 1, turn: source.turn, automatic: true,
            started: .now, ended: .now, evidence: [])
        let dispatch = SessionEvaluation.Dispatch(attempt: attempt.id, version: 1, prompt: "Repair", started: .now)
        task.attempts = [attempt]
        task.dispatches = [dispatch]
        let store = OperationsStore(directory: directory)
        _ = try await store.createSessionEvaluation(task, replacing: nil)
        let cache = SessionCache(directory: directory.appending(path: "Sessions"))
        let repair = "cached-repair"
        var savedSession = Session(id: session, title: "Claude", cwd: directory.path)
        savedSession.origin = origin
        let command = try XCTUnwrap(Activity(item: ["id": "check", "type": "commandExecution", "command": "check-target",
            "status": "completed", "exitCode": 0], thread: session, turn: repair, started: .now, finished: .now))
        let confirmed = TurnSpan(id: repair, thread: session, started: .now, finished: .now, status: "completed",
            claudeForegroundResult: true, evaluationDeliveryID: dispatch.id)
        let unrelated = TurnSpan(id: "unrelated", thread: session, started: .now, finished: .now,
            status: "completed", claudeForegroundResult: true)
        try await cache.save(index: .init(sessions: [savedSession], selected: session, lastRefreshed: nil),
            histories: [session: .init(activities: [try .init(command)], turns: [confirmed, unrelated], requests: [],
                diffs: [:], usage: nil, reviewTurns: [], version: nil, complete: false, includesPrompts: false)], removing: [])
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: store)
        workspace.sessionEvaluation = coordinator
        await workspace.restoreSavedData()
        await workspace.startSessionEvaluation()
        await coordinator.reconcile(session)
        let recovered = try XCTUnwrap(coordinator.active(session))
        XCTAssertEqual(recovered.dispatches.first?.state, .confirmed)
        XCTAssertEqual(recovered.dispatches.first?.turn, repair)
        XCTAssertEqual(recovered.latestAttempt?.repairDispatchID, dispatch.id)
        XCTAssertEqual(recovered.latestAttempt?.results.first?.verdict, .pass)
        XCTAssertEqual(recovered.terminals.map(\.turn), [repair])
    }

    @MainActor
    func testEvaluationKeepsTurnBoundGitEvidenceAcrossLaterWorktreeChanges() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func git(_ args: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", directory.path] + args
            process.standardOutput = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
        }
        let file = directory.appending(path: "tracked.txt")
        let unrelated = directory.appending(path: "unrelated.txt")
        try Data("old\n".utf8).write(to: file)
        try Data("old\n".utf8).write(to: unrelated)
        try git(["init", "-q"])
        try git(["add", "."])
        try git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "-c", "commit.gpgsign=false", "commit", "-qm", "baseline"])
        let store = OperationsStore(directory: directory.appending(path: "store"))
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: nil)
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: store)
        workspace.sessionEvaluation = coordinator
        var task = try makeTask()
        task.paused = true
        _ = try await store.createSessionEvaluation(task, replacing: nil)
        await workspace.startSessionEvaluation()
        func emit(_ method: String, _ params: JSONObject) { workspace.consume(["method": method, "params": params]) }
        emit("thread/started", ["thread": ["id": "root", "cwd": directory.path]])
        emit("turn/started", ["threadId": "root", "turn": ["id": "initial", "status": "inProgress"]])
        try Data("from-this-turn\n".utf8).write(to: file)
        try git(["add", "tracked.txt"])
        try git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "-c", "commit.gpgsign=false", "commit", "-qm", "turn"])
        try Data("outside-evidence\n".utf8).write(to: unrelated)
        emit("item/completed", ["threadId": "root", "turnId": "initial", "item": [
            "type": "fileChange", "id": "edit", "status": "completed", "changes": [["path": "tracked.txt", "diff": ""]]]])
        emit("turn/completed", ["threadId": "root", "turn": ["id": "initial", "status": "completed"]])
        try Data("after-this-turn\n".utf8).write(to: file)
        await coordinator.reconcile("root")
        let savedTasks = try await store.sessionEvaluations(session: "root")
        let terminal = try XCTUnwrap(savedTasks.first?.terminals.first)
        let gitEvidence = try XCTUnwrap(terminal.gitEvidence)
        XCTAssertEqual(gitEvidence.map(\.title), ["tracked.txt"])
        XCTAssertEqual(gitEvidence.map(\.turn), ["initial"])
        XCTAssertTrue(gitEvidence.first?.detail?.contains("+from-this-turn") == true)
        XCTAssertFalse(gitEvidence.first?.detail?.contains("after-this-turn") == true)
    }

    @MainActor
    func testTerminalBeforeSpecReusesTurnAndClarificationConsumesBudget() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        let provider = try XCTUnwrap(AgentProviderChoice(["id": "fixture", "baseUrl": "http://127.0.0.1:8765/v1",
            "settings": ["type": "customGateway", "auth": ["mode": "none"]]]))
        let target = try EvaluationJudgeTarget(provider: provider)
        var calls = 0
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: store,
            resolveTarget: { _, _ in target }, request: { _, model, _ in
                calls += 1
                if calls > 2 { throw RPCError.rejected("Fixture invocation failed.") }
                let draft: JSONObject = ["goal": "Run the check", "requirements": [], "assumptions": [],
                    "criteria": [["id": "test", "assertion": "The target check passes.", "required": true,
                        "method": "commandExit", "evidence": "Exit status", "judgment": "Zero passes.",
                        "sources": [self.source.id], "command": "check-target",
                        "evidenceRequirements": ["Exit status"], "passCondition": "Exit zero",
                        "failCondition": "Nonzero exit status"]],
                    "question": calls == 1 ? "Which check?" as Any : NSNull()]
                let data = try JSONSerialization.data(withJSONObject: draft)
                return .init(id: String(calls), model: model, text: String(decoding: data, as: UTF8.self),
                             inputTokens: 6, outputTokens: 5)
            })
        workspace.sessionEvaluation = coordinator
        for role in SessionEvaluationRole.allCases {
            try await coordinator.saveProfile(.init(role: role, provider: "fixture", model: "fixture"))
        }
        await workspace.startSessionEvaluation()
        func emit(_ method: String, _ fields: JSONObject) {
            workspace.consume(["method": method, "params": fields])
        }
        emit("thread/started", ["thread": ["id": "root", "name": "Fixture", "cwd": "/tmp"]])
        emit("item/completed", ["threadId": "root", "turnId": "initial",
            "item": ["type": "userMessage", "id": "message", "content": [["type": "text", "text": source.text]]]])
        emit("item/completed", ["threadId": "root", "turnId": "initial",
            "item": ["type": "commandExecution", "id": "check", "command": "check-target", "status": "failed", "exitCode": 1]])
        emit("turn/completed", ["threadId": "root", "turn": ["id": "initial", "status": "completed"]])
        try await coordinator.prepare(session: "root", sourceIDs: [source.id], approved: try await coordinator.destinations())
        XCTAssertEqual(coordinator.active("root")?.specification?.question, "Which check?")
        XCTAssertEqual(coordinator.active("root")?.attempts.count, 0)
        try await coordinator.generateAgain("root", clarification: "Run check-target.")
        try await coordinator.review("root")
        XCTAssertEqual(coordinator.active("root")?.attempts.first?.turn, "initial")
        XCTAssertEqual(coordinator.active("root")?.attempts.first?.results.first?.verdict, .fail)
        XCTAssertEqual(coordinator.active("root")?.autoFeedback, false)
        XCTAssertEqual(coordinator.active("root")?.remainingRequests, 3)

        for _ in 0..<4 { try await coordinator.generateAgain("root", clarification: nil) }
        XCTAssertEqual(calls, 5)
        XCTAssertEqual(coordinator.active("root")?.remainingRequests, 0)
        XCTAssertEqual(coordinator.active("root")?.invocations.filter { $0.issue != nil }.count, 3)
        try await coordinator.renew("root")
        XCTAssertEqual(coordinator.active("root")?.remainingRequests, 5)
        let saved = try await OperationsStore(directory: directory).sessionEvaluations(session: "root")
        XCTAssertEqual(saved.first?.specifications.map(\.version), [1, 2])
        XCTAssertEqual(saved.first?.specifications.last?.correction, "Run check-target.")
    }

    @MainActor
    func testOnlyCurrentToolEvidenceCanSupportAnAttempt() throws {
        let pass = SessionEvaluation.Evidence(id: "before", turn: "first", kind: "commandExecution",
            title: "Check", detail: "Previously green", command: "check-target", exitCode: 0)
        let failure = SessionEvaluation.Evidence(id: "after", turn: "second", kind: "commandExecution",
            title: "Check", detail: "Regression", command: "check-target", exitCode: 1)
        let fresh = SessionEvaluationCoordinator.currentEvidence([pass, failure], currentTurn: "second")
        let result = try XCTUnwrap(SessionEvaluation.deterministic(criterion, evidence: fresh))
        XCTAssertEqual(result.verdict, .fail)
        XCTAssertEqual(result.evidence, ["after"])
    }

    @MainActor
    func testRestartKeepsUnacknowledgedFeedbackAndDoesNotSendItAgain() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        workspace.consume(["method": "thread/started", "params": ["thread": ["id": "root", "name": "Fixture"]]])
        var original = try makeTask()
        original.autoFeedback = true
        original.terminals = [.init(turn: "initial", status: "completed", ended: .now, evidence: [], deliveryIDs: [])]
        let failure = SessionEvaluation.Result(criterion: criterion.id, verdict: .fail, evidence: ["check"], rationale: "Exited one")
        let attempt = SessionEvaluation.Attempt(version: 1, turn: "initial", automatic: true, started: .now,
            ended: .now, evidence: [], results: [failure])
        original.attempts = [attempt]
        let dispatch = SessionEvaluation.Dispatch(attempt: attempt.id, version: 1, prompt: "Repair the check.", started: .now)
        original.dispatches = [dispatch]
        _ = try await store.createSessionEvaluation(original, replacing: nil)
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: OperationsStore(directory: directory))
        await coordinator.start()
        await coordinator.reconcile("root")
        await coordinator.reconcile("root")
        let after = try XCTUnwrap(coordinator.active("root"))
        XCTAssertEqual(after.dispatches.map(\.id), [dispatch.id])
        XCTAssertEqual(after.dispatches.first?.state, .uncertain)
        XCTAssertNil(after.dispatches.first?.receipt)
        XCTAssertEqual(after.automaticAttempts, 1)
        XCTAssertFalse(after.canRepair(attempt))
    }

    @MainActor
    func testCodexTerminalDrivesTwoSameSessionRepairsAndStopsAfterPass() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appending(path: "app-server")
        try #"""
        #!/usr/bin/python3
        import json, sys
        sends = 0
        def emit(method, params):
            print(json.dumps({"method":method,"params":params}), flush=True)
        for line in sys.stdin:
            query = json.loads(line)
            if "id" not in query:
                continue
            method, params = query["method"], query.get("params", {})
            value = {"data": []}
            if method in ("thread/list", "thread/loaded/list"):
                value = {"data": []}
            elif method in ("thread/resume", "thread/read"):
                value = {"thread":{"id":"root","name":"Fixture","cwd":"/tmp","status":{"type":"idle"},"turns":[]}}
            elif method == "turn/start":
                assert params["threadId"] == "root"
                assert params["clientUserMessageId"].startswith("codeshepherd-evaluation:")
                sends += 1
                turn = "repair-" + str(sends)
                value = {"turn":{"id":turn,"status":"inProgress"}}
                emit("turn/started", {"threadId":"root","turn":value["turn"]})
                emit("item/completed", {"threadId":"root","turnId":turn,"item":{"id":"message","type":"userMessage","clientId":params["clientUserMessageId"],"content":params["input"]}})
                emit("item/completed", {"threadId":"root","turnId":turn,"item":{"id":"test","type":"commandExecution","command":"check-target","status":"completed","exitCode":0 if sends == 2 else 1}})
                emit("turn/completed", {"threadId":"root","turn":{"id":turn,"status":"completed"}})
            print(json.dumps({"id":query["id"],"result":value}), flush=True)
        """#.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let rpc = RPC()
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc, cache: SessionCache(directory: directory))
        let previous = UserDefaults.standard.object(forKey: "codexExecutable")
        defer { rpc.close(); UserDefaults.standard.set(previous, forKey: "codexExecutable") }
        workspace.executable = executable.path
        let store = OperationsStore(directory: directory)
        let task = try makeTask()
        _ = try await store.createSessionEvaluation(task, replacing: nil)
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: store,
            resolveTarget: { _, _ in task.evaluatorTarget })
        workspace.sessionEvaluation = coordinator
        await workspace.startSessionEvaluation()

        func expectActivationBlocked(_ message: String) async {
            do {
                try await coordinator.enable(task.session, confirmedTarget: task.evaluatorTarget)
                XCTFail("Automatic feedback was enabled while blocked.")
            } catch {
                XCTAssertEqual(error.localizedDescription, message)
            }
            XCTAssertEqual(coordinator.active(task.session)?.autoFeedback, false)
        }

        let threadStarted: JSONObject = ["method":"thread/started", "params":["thread":["id":"root", "name":"Fixture", "cwd":"/tmp"]]]
        workspace.consume(threadStarted)
        await expectActivationBlocked("Reconnect to Codex to enable automatic feedback.")
        await workspace.connect(.managed)
        XCTAssertTrue(workspace.connected, workspace.error ?? "")
        workspace.consume(threadStarted)
        workspace.consume(["method":"turn/started", "params":["threadId":"root", "turn":["id":"preflight", "status":"inProgress"]]])
        await expectActivationBlocked("This conversation is still running. Try again when the current turn finishes.")
        workspace.consume(["id":"question", "method":"item/tool/requestUserInput", "params":[
            "threadId":"root", "turnId":"preflight", "itemId":"choice",
            "questions":[["id":"option", "question":"Continue?", "options":[["label":"Yes"]]]]]])
        await expectActivationBlocked("This conversation needs your input. Check Needs You, then try again.")
        workspace.consume(["method":"serverRequest/resolved", "params":["threadId":"root", "requestId":"question"]])
        workspace.consume(["method":"turn/completed", "params":["threadId":"root", "turn":["id":"preflight", "status":"completed"]]])
        await coordinator.reconcile(task.session)
        try await coordinator.enable(task.session, confirmedTarget: task.evaluatorTarget)
        XCTAssertEqual(coordinator.active(task.session)?.autoFeedback, true)

        workspace.consume(["method":"turn/started", "params":["threadId":"root", "turn":["id":"initial", "status":"inProgress"]]])
        workspace.consume(["method":"item/completed", "params":["threadId":"root", "turnId":"initial",
            "item":["id":"message", "type":"userMessage", "content":[["type":"text", "text":source.text]]]]])
        workspace.consume(["method":"item/completed", "params":["threadId":"root", "turnId":"initial",
            "item":["id":"test", "type":"commandExecution", "command":"check-target", "status":"completed", "exitCode":1]]])
        let completed: JSONObject = ["method":"turn/completed", "params":["threadId":"root", "turn":["id":"initial","status":"completed"]]]
        workspace.consume(completed)
        workspace.consume(completed)
        for _ in 0..<250 {
            if workspace.sessionEvaluation.active("root")?.completed == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let actual = try XCTUnwrap(workspace.sessionEvaluation.active("root"))
        XCTAssertTrue(actual.completed, actual.issue ?? workspace.sessionEvaluation.error ?? actual.status)
        XCTAssertEqual(actual.attempts.map { $0.results.first?.verdict }, [.fail, .fail, .pass])
        XCTAssertEqual(actual.dispatches.map(\.turn), ["repair-1", "repair-2"])
        XCTAssertTrue(actual.dispatches.allSatisfy { $0.state == .confirmed && $0.receipt != nil })
        XCTAssertEqual(actual.invocations.count, 0)
        let attempt = try XCTUnwrap(actual.latestAttempt)
        try await workspace.sessionEvaluation.humanFeedback("root", task: actual.id, attempt: attempt.id, resolved: false)
        let reopened = try await OperationsStore(directory: directory).sessionEvaluations(session: "root")
        XCTAssertEqual(reopened.first?.outcomes.last?.resolved, false)
        XCTAssertTrue(reopened.first?.completed == true)
    }
}
