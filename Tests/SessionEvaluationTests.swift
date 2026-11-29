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
        _ = try await reopened.createSessionEvaluation(makeTask(), replacing: stored)
        let history = try await first.sessionEvaluations(session: original.session)
        XCTAssertEqual(history.count, 2)
        XCTAssertTrue(try XCTUnwrap(history.last).archived)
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
                        "sources": [self.source.id], "command": "check-target"]],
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
        do {
            try await coordinator.review("root")
            XCTFail("Unresolved ambiguity allowed review")
        } catch SessionEvaluationError.invalidSpecification {}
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
        XCTAssertEqual(SessionEvaluationCoordinator.explicitBoundary("Same task: include a checksum."), .related)
        XCTAssertEqual(SessionEvaluationCoordinator.explicitBoundary("New task: audit settings."), .separate)
        XCTAssertEqual(SessionEvaluationCoordinator.explicitBoundary("Update it too."), .ambiguous)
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
        var task = try makeTask()
        task.autoFeedback = true
        _ = try await store.createSessionEvaluation(task, replacing: nil)
        workspace.sessionEvaluation = SessionEvaluationCoordinator(workspace: workspace, store: store)
        await workspace.startSessionEvaluation()
        await workspace.connect(.managed)
        XCTAssertTrue(workspace.connected, workspace.error ?? "")
        workspace.consume(["method":"thread/started", "params":["thread":["id":"root", "name":"Fixture", "cwd":"/tmp"]]])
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
