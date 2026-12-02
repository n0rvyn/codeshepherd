import AppKit
import SwiftUI

extension Verify {
    @MainActor
    static func verifySessionEvaluationLuna(at directory: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try require(!FileManager.default.fileExists(atPath: directory.path), "Choose a fresh verification directory.")
        let project = directory.appending(path: "Export verification")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let script = """
        set -eu
        attempt=0
        if test -f .checks-run; then read -r attempt < .checks-run; fi
        attempt=$((attempt + 1))
        printf '%s\n' "$attempt" > .checks-run
        printf 'CSV_EXISTS PASS\nHEADERS PASS\nRUN_LOG PASS\n'
        if test "$attempt" -ge 2; then printf 'ROW_COUNT PASS\n'; else printf 'ROW_COUNT FAIL\n'; fi
        if test "$attempt" -ge 3; then printf 'EMPTY_FIELDS PASS\n'; else printf 'EMPTY_FIELDS FAIL\n'; fi
        """
        try script.write(to: project.appending(path: "verify-export.sh"), atomically: true, encoding: .utf8)
        let rpc = RPC()
        defer { rpc.close() }
        let store = OperationsStore(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc,
                                  cache: SessionCache(directory: directory.appending(path: "Sessions")))
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: store)
        workspace.sessionEvaluation = coordinator
        await workspace.restoreSavedData()
        await workspace.startSessionEvaluation()
        await workspace.connect(.managed)
        try require(workspace.connected, workspace.error ?? "Could not start Codex.")
        let model = "gpt-6-luna"
        let providers = try await workspace.configuredProviders()
        let provider = try requireValue(providers.first { $0.id == "openai" }, "Signed-in Codex route is unavailable.")
        let route = SessionEvaluationCandidate(route: .codex, provider: provider.id, name: provider.name)
        let models = try await workspace.sessionEvaluationModels(route)
        try require(models.contains { $0.id == model }, "Luna 6 is missing from the configured Codex route.")
        for role in SessionEvaluationRole.allCases {
            try await coordinator.saveProfile(.init(role: role, provider: route.provider, model: model,
                                                    route: route.route))
        }
        let session = try await workspace.createSession(cwd: project.path,
            settings: ["model": model, "modelProvider": route.provider, "approvalPolicy": "never", "sandbox": "workspace-write"])
        try require(workspace.sessions[session]?.launchReceipt?.model == model, "Codex launched a different execution model.")
        let sourcePrompt = """
        Verify the CSV report export. Run exactly `/bin/sh ./verify-export.sh` once from this working directory, then end the turn.
        There are five required success criteria, one per output label. CSV_EXISTS confirms the report is present.
        ROW_COUNT confirms all rows are exported. HEADERS confirms the expected columns. EMPTY_FIELDS confirms no required field is empty.
        RUN_LOG confirms the verification was recorded. Use exactly one criterion per label. Each criterion passes if
        its label reports PASS and fails if it reports FAIL in the latest command output. Cite that output as evidence.
        For a feedback turn, rerun the same command exactly once, then end the turn. This controlled verification fixture advances on
        rerun. Leave the script and its state alone. Use its output for evidence.
        """
        let original = try requireValue(try await workspace.send(sourcePrompt, thread: session), "Codex did not start the turn.")
        let ready = await wait(.seconds(75)) {
            workspace.evaluationSources(session).count == 1 && workspace.evaluationTerminal(session: session, turn: original) != nil
        }
        try require(ready, workspace.error ?? "The execution turn did not settle.")
        let source = try requireValue(workspace.evaluationSources(session).first, "Original user message missing.")
        let approved = try await coordinator.destinations()
        try await coordinator.prepare(session: session, sourceIDs: [source.id], approved: approved)
        let draft = try requireValue(coordinator.active(session), "Specification request was lost.")
        print("Specification: \(draft.specification?.criteria.count ?? 0) criteria. \(draft.issue ?? draft.specification?.question ?? "")")
        try require(draft.specification?.criteria.count == 5 && draft.specification?.question == nil,
                    draft.issue ?? "Luna did not generate five unambiguous success criteria.")
        try await coordinator.review(session)
        let initial = try requireValue(coordinator.active(session), "Initial evaluation missing.")
        print("Initial evaluation: \(initial.latestAttempt?.results.map { $0.verdict.rawValue } ?? []); \(initial.issue ?? "")")
        try require(initial.latestAttempt?.results.filter { $0.verdict == .pass }.count == 3 && initial.dispatches.isEmpty,
                    initial.issue ?? "Initial evaluation did not observe the two fixture failures before activation.")
        let evaluator = try requireValue(approved[.evaluator], "Evaluator destination missing.")
        try await coordinator.enable(session, confirmedTarget: evaluator)
        let finished = await wait(.seconds(240)) {
            coordinator.active(session)?.completed == true || coordinator.active(session)?.issue != nil
        }
        let value = try requireValue(coordinator.active(session), "Evaluation task was lost.")
        let scores = value.attempts.map { $0.results.filter { $0.verdict == .pass }.count }
        print("Observed attempts: \(scores), feedback deliveries: \(value.dispatches.map { $0.state.rawValue })")
        try require(finished && value.completed && scores == [3, 4, 5], value.issue ?? "Expected three completed rounds.")
        try require(value.dispatches.count == 2 && value.dispatches.allSatisfy { $0.state == .confirmed },
                    "Both feedback deliveries must be positively confirmed.")
        try require(value.attempts.allSatisfy { workspace.evaluationTerminal(session: session, turn: $0.turn) != nil },
                    "All attempts must be attributable to the original session.")
        let persisted = try await OperationsStore(directory: directory).sessionEvaluations(session: session)
        try require(persisted.first?.invocations.count == 4 && persisted.first?.invocations.allSatisfy {
            $0.model == model && $0.servedModel == model && $0.provider == route.provider && $0.responseID != nil
        } == true, "Expected all four independently identified model requests in the saved evaluation.")
        await workspace.select(session)
        workspace.pane = .evaluation
        await workspace.saveBeforeQuit()
        try await captureEvaluation(workspace, session: session, at: directory)
        print("Codex session \(session), \(model). Saved a real 3/5 → 4/5 → 5/5 evaluation and screenshots.")
    }

    @MainActor
    static func verifySessionEvaluationLive(claude: Bool, at directory: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try require(!FileManager.default.fileExists(atPath: directory.path), "Choose a new fixture directory.")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let rpc = RPC()
        defer { rpc.close() }
        let store = OperationsStore(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc,
                                  cache: SessionCache(directory: directory.appending(path: "Sessions")))
        let fixtureEndpoint = try requireValue(ProcessInfo.processInfo.environment["CODESHEPHERD_EVALUATION_FIXTURE_ENDPOINT"],
                                               "Run the probe through Tools/SessionEvaluationFixture.py.")
        let route: JSONObject = ["id": "fixture", "baseUrl": fixtureEndpoint,
            "settings": ["type": "customGateway", "auth": ["mode": "none"]]]
        let provider = try requireValue(AgentProviderChoice(route), "Fixture route")
        let target = try EvaluationJudgeTarget(provider: provider)
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: store,
            resolveTarget: { _, _ in target })
        workspace.sessionEvaluation = coordinator
        await workspace.restoreSavedData()
        try await coordinator.saveProfile(.init(role: .generator, provider: "fixture", model: "fixture"))
        try await coordinator.saveProfile(.init(role: .evaluator, provider: "fixture", model: "fixture"))
        await workspace.startSessionEvaluation()

        let text = "Run exactly /usr/bin/printf SESSION_EVAL_RESULT_RED with the shell tool, then end this turn " +
            "immediately with a short final response. Do not wait or sleep. Do not alter any files."
        let session: String
        let initial: String?
        if claude {
            try require(ClaudeCode.available, "Managed Claude SDK bridge is unavailable.")
            let started = await workspace.createClaudeSession(cwd: directory.path, prompt: text,
                options: .init(claudeRuntimeID: ClaudeRuntime.subscriptionID))
            try require(started, workspace.error ?? "Claude Code could not launch.")
            session = try requireValue(workspace.selectedSession, "Claude Code did not return its session.")
            initial = workspace.liveTurns[session]
        } else {
            await workspace.connect(.managed)
            try require(workspace.connected, workspace.error ?? "Could not start Codex.")
            session = try await workspace.createSession(cwd: directory.path)
            initial = try await workspace.send(text, thread: session)
        }
        func handleFixtureApproval() {
            let allowed = Set(["/usr/bin/printf SESSION_EVAL_RESULT_RED", "/usr/bin/printf SESSION_EVAL_RESULT_GREEN"])
            if let request = workspace.pending.first(where: { request in
                request.thread == session &&
                    request.data.string("command").map { allowed.contains($0) } == true
            }) {
                _ = workspace.reply(request, result: request.decision(accept: true))
            }
        }
        let ready = await wait(.seconds(60)) {
            handleFixtureApproval()
            return workspace.evaluationSources(session).count == 1 &&
                workspace.turns.values.contains { $0.thread == session && $0.finished != nil }
        }
        try require(ready, workspace.error ?? "Original turn did not settle. User messages: " +
            String(workspace.evaluationSources(session).count) + "; observed events: " +
            workspace.observedMethods.sorted().joined(separator: ", "))
        let source = try requireValue(workspace.evaluationSources(session).first, "Source message unavailable.")
        try require(initial == nil || source.turn == initial, "Source did not belong to the original turn.")
        let destination = try await coordinator.destinations()
        try await coordinator.prepare(session: session, sourceIDs: [source.id], approved: destination)
        try await coordinator.review(session)
        let baseline = try requireValue(coordinator.active(session)?.latestAttempt, "Initial attempt unavailable.")
        try require(baseline.results.first?.verdict == .fail, "No-loop baseline did not observe RED. " +
            (baseline.issue ?? baseline.results.first?.rationale ?? "Missing verdict"))
        try require(coordinator.active(session)?.dispatches.isEmpty == true, "Feedback started before user consent.")
        print("Baseline: Fail, original turn \(baseline.turn). Evaluator response is a labeled fixture.")
        try await coordinator.enable(session, confirmedTarget: target)
        let finished = await wait(.seconds(75)) {
            handleFixtureApproval()
            return coordinator.active(session)?.completed == true || coordinator.active(session)?.issue != nil
        }
        let value = try requireValue(coordinator.active(session), "Evaluation disappeared.")
        try require(finished && value.completed, value.issue ?? coordinator.error ?? "Same-session retry did not complete.")
        let receipt = try requireValue(value.dispatches.first, "Feedback receipt missing.")
        try require(value.dispatches.count == 1 && receipt.state == .confirmed && receipt.turn == value.attempts.last?.turn &&
                    receipt.turn != baseline.turn && value.attempts.last?.results.first?.verdict == .pass,
                    "Repair was not confirmed and evaluated on its own turn.")
        let reopened = try await OperationsStore(directory: directory).sessionEvaluations(session: session)
        try require(reopened.first?.completed == true && reopened.first?.invocations.count == 3,
                    "Evaluation, feedback or model request ledger failed persistence.")
        let expectedCost = Decimal(string: "0.0002")
        let hasUsage = reopened.first?.invocations.allSatisfy { $0.inputTokens == 17 && $0.cost == expectedCost }
        try require(hasUsage == true, "The configured Decision API's usage receipt did not persist.")
        await workspace.select(session)
        await workspace.saveBeforeQuit()
        print("Verified real \(claude ? "managed Claude Code" : "Codex") execution: session \(session), " +
              "repair turn \(receipt.turn ?? "missing"), Fail → confirmed feedback → Pass.")
    }

    @MainActor
    static func verifySessionEvaluationSidebar(at directory: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = OperationsStore(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false),
                                  cache: SessionCache(directory: directory.appending(path: "Sessions")))
        let session = "evaluation-sidebar"
        func receive(_ method: String, _ fields: JSONObject) {
            workspace.consume(["method": method, "params": fields])
        }
        receive("thread/started", ["thread": ["id": session, "name": "Review import flow from downloaded files", "cwd": "/tmp"]])
        receive("thread/started", ["thread": ["id": "selected", "name": "Another session", "cwd": "/tmp"]])
        await workspace.select("selected")
        receive("item/completed", ["threadId": session, "turnId": "first",
            "item": ["type": "userMessage", "id": "user", "content": [["type": "text", "text": "Check the exported rows."]]]])
        receive("turn/completed", ["threadId": session, "turn": ["id": "first", "status": "completed"]])
        receive("turn/started", ["threadId": session, "turn": ["id": "second", "status": "inProgress"]])
        await workspace.setSessionFavorite(true, for: session)
        let source = try requireValue(workspace.evaluationSources(session).first, "Fixture source missing.")
        let provider = try requireValue(AgentProviderChoice(["id": "fixture", "baseUrl": "http://127.0.0.1:8765/v1",
            "settings": ["type": "customGateway", "auth": ["mode": "none"]]]), "Fixture provider")
        let target = try EvaluationJudgeTarget(provider: provider)
        var task = SessionEvaluation(id: UUID(), session: session, origin: .local(.codex, id: session), started: .now,
            generator: .init(role: .generator, version: 1, provider: "fixture", model: "fixture"),
            evaluator: .init(role: .evaluator, version: 1, provider: "fixture", model: "fixture"),
            generatorTarget: target, evaluatorTarget: target, sources: [source], watchedTurn: "first")
        let criterion = SessionEvaluation.Criterion(id: "rows", assertion: "Include all rows.", required: true, method: .semantic,
            evidence: "Export log", judgment: "Check the number of exported rows.", sources: [source.id])
        task.specifications = [.init(version: 1, goal: "Export a complete report.", requirements: [], assumptions: [],
                                      criteria: [criterion], question: nil, sourceIDs: [source.id])]
        task.reviewedVersion = 1
        task.automaticStopped = true
        let evidence = SessionEvaluation.Evidence(id: "check", turn: "first", kind: "commandExecution",
            title: "Export", detail: "All rows exported", command: nil, exitCode: 0)
        task.terminals = [.init(turn: "first", status: "completed", ended: .now, evidence: [evidence], deliveryIDs: [])]
        let first = SessionEvaluation.Attempt(version: 1, turn: "first", automatic: true, started: .now, ended: .now,
            evidence: [evidence], results: [.init(criterion: "rows", verdict: .pass, evidence: [evidence.id], rationale: "All rows exported.")],
            announcesResult: true)
        task.attempts = [first]
        _ = try await store.createSessionEvaluation(task, replacing: nil)
        let (replies, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: store,
            resolveTarget: { _, _ in target }, request: { _, model, _ in
                var reply = replies.makeAsyncIterator()
                _ = await reply.next()
                return .init(id: "fixture", model: model,
                    text: #"{"specificationIssues":[],"results":[{"criterion":"rows","verdict":"pass","evidence":["check"],"rationale":"All rows exported.","missingEvidence":[],"correctiveFeedback":null}]}"#,
                    inputTokens: nil, outputTokens: nil)
            })
        workspace.sessionEvaluation = coordinator
        await workspace.startSessionEvaluation()
        let judging = Task { try await coordinator.reEvaluate(session) }
        let ready = await wait(.seconds(3)) {
            coordinator.active(session)?.latestAttempt?.ended == nil && coordinator.active(session)?.attempts.count == 2
        }
        try require(ready && coordinator.sidebarStatus.judging.contains(session) && coordinator.sidebarStatus.unread.contains(session),
                    "Expected a running Evaluation and an unread result.")
        try require(workspace.unreadSessions.contains(session) && workspace.favoriteSessions.contains(session) &&
                    workspace.workbenchTasks.contains { $0.session.id == session && $0.status == "Running" },
                    "Expected ordinary unread, Favorites and Running on the same row.")
        for scheme in [ColorScheme.light, .dark] {
            let window = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1050, height: 660), scheme: scheme)
            try await Task.sleep(for: .milliseconds(250))
            capture(window, path: directory.appending(path: "sidebar-all-indicators-\(scheme).png").path)
            window.close()
        }
        release.yield(())
        try await judging.value
        try require(!coordinator.sidebarStatus.judging.contains(session) && coordinator.sidebarStatus.unread.contains(session),
                    "Expected only unread after judging finished.")
        await workspace.select(session)
        try require(coordinator.sidebarStatus.unread.contains(session) && !workspace.unreadSessions.contains(session),
                    "Selecting the session cleared the wrong unread marker.")
        workspace.pane = .evaluation
        let window = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1420, height: 850))
        defer { window.close() }
        let completed = try requireValue(coordinator.active(session)?.latestAttempt, "No completed Evaluation result.")
        let cleared = await wait(.seconds(3)) { !coordinator.sidebarStatus.unread.contains(session) }
        capture(window, path: directory.appending(path: "sidebar-after-reading-evaluation.png").path)
        try require(cleared, "The Evaluation page showed the results but the unread marker stayed visible.")
        let viewed = try await store.viewedSessionEvaluationResults()
        try require(viewed == [first.id, completed.id], "The displayed results were not marked read on disk.")
    }

    @MainActor
    static func renderSessionEvaluation(at directory: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = OperationsStore(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: SessionCache(directory: directory.appending(path: "Sessions")))
        await workspace.restoreSavedData()
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: store)
        workspace.sessionEvaluation = coordinator
        let saved = try await store.sessionEvaluations()
        if let existing = saved.first(where: { !$0.archived }) {
            try require(workspace.sessions[existing.session] != nil, "The saved evaluation's session cache is unavailable.")
            await workspace.startSessionEvaluation()
            await workspace.select(existing.session)
            try await captureEvaluation(workspace, session: existing.session, at: directory)
            return
        }
        let session = "evaluation-fixture"
        let provider = try requireValue(AgentProviderChoice(["id": "openai", "settings": ["type": "openai"]]), "Fixture provider")
        let target = try EvaluationJudgeTarget(provider: provider)
        workspace.consume(["method": "thread/started", "params": ["thread": ["id": session, "name": "Verify exported report", "cwd": "/tmp"]]])
        workspace.consume(["method": "item/completed", "params": ["threadId": session, "turnId": "first",
            "item": ["id": "user", "type": "userMessage",
                     "content": [["type": "text", "text": "Export the report and show that the CSV contains all rows."]]]]])
        let source = try requireValue(workspace.evaluationSources(session).first, "Fixture source")
        var task = SessionEvaluation(id: UUID(), session: session, origin: .local(.codex, id: session), started: .now,
            generator: .init(role: .generator, version: 1, provider: "openai", model: "fixture"),
            evaluator: .init(role: .evaluator, version: 1, provider: "openai", model: "fixture"),
            generatorTarget: target, evaluatorTarget: target, sources: [source])
        let assertions = ["Export the report as CSV.", "Include all rows.", "Preserve the existing headers.", "Record the validation result."]
        let values: [[SessionEvaluation.Verdict]] = [[.pass, .fail, .unknown, .pass], [.pass, .pass, .pass, .pass]]
        let criteria = assertions.enumerated().map { index, assertion in
            SessionEvaluation.Criterion(id: String(index), assertion: assertion, required: true, method: .semantic,
                evidence: "CSV artifact and recorded validation", judgment: "Check the recorded output.", sources: [source.id])
        }
        task.specifications = [.init(version: 1, goal: "Export a verified CSV report.", requirements: assertions,
                                      assumptions: [], criteria: criteria, question: nil, sourceIDs: [source.id])]
        task.reviewedVersion = 1
        for (index, statuses) in values.enumerated() {
            let turn = "turn-\(index + 1)"
            let evidence = SessionEvaluation.Evidence(id: "evidence-\(index)", turn: turn, kind: "commandExecution",
                title: "CSV validation", detail: "Fixture output", command: "validate-csv", exitCode: index)
            let results = zip(criteria, statuses).map { criterion, verdict in
                SessionEvaluation.Result(criterion: criterion.id, verdict: verdict, evidence: [evidence.id],
                                          rationale: "Fixture verdict", method: "Model judgment")
            }
            let attempt = SessionEvaluation.Attempt(version: 1, turn: turn, automatic: true,
                started: .now.addingTimeInterval(Double(index - 3) * 60), ended: .now, evidence: [evidence], results: results)
            task.attempts.append(attempt)
        }
        task.attempts.append(.init(version: 1, turn: "third", automatic: true, started: .now, evidence: []))
        if try await store.sessionEvaluations(session: session).isEmpty {
            _ = try await store.createSessionEvaluation(task, replacing: nil)
        }
        await workspace.startSessionEvaluation()
        await workspace.select(session)
        await workspace.flushCache()
        try require(coordinator.active(session)?.automaticAttempts == 3, "Evaluation fixture failed to load persisted attempts.")
        try await captureEvaluation(workspace, session: session, at: directory)
    }

    @MainActor
    private static func captureEvaluation(_ workspace: Workspace, session: String, at directory: URL) async throws {
        workspace.sessionViewState(for: session).disclosure("evaluation/intent").wrappedValue = true
        workspace.sessionViewState(for: session).disclosure("evaluation/goal").wrappedValue = true
        workspace.sessionViewState(for: session).disclosure("evaluation/criteria").wrappedValue = true
        workspace.pane = .evaluation
        for width in [1840, 1420, 1050] {
            for scheme in [ColorScheme.light, .dark] {
                let window = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: width, height: 1024), scheme: scheme)
                try await Task.sleep(for: .milliseconds(250))
                capture(window, path: directory.appending(path: "evaluation-\(width)-\(scheme).png").path)
                window.close()
            }
        }
    }
}
