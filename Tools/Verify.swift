import AppKit
import SwiftUI

@main
struct Verify {
    @MainActor
    static func main() async {
        setlinebuf(stdout)
        let args = Array(CommandLine.arguments.dropFirst())
        do { try await run(args) }
        catch { print(error.localizedDescription); exit(1) }
    }

    @MainActor
    private static func run(_ args: [String]) async throws {
        switch args.first {
        case "open-session-tabs":
            guard args.count == 2 else { exit(2) }
            try await verifyOpenSessionTabs(in: URL(fileURLWithPath: args[1], isDirectory: true))
        case "render":
            guard args.count == 2 else { exit(2) }
            await render(path: args[1])
        case "approvals-render":
            guard args.count == 3 else { exit(2) }
            try await renderApprovals(at: URL(fileURLWithPath: args[1], isDirectory: true),
                                      server: URL(fileURLWithPath: args[2]).standardizedFileURL)
        case "decision-profile-render":
            guard args.count == 3 else { exit(2) }
            try await renderDecisionProfile(at: URL(fileURLWithPath: args[1], isDirectory: true),
                                            server: URL(fileURLWithPath: args[2]).standardizedFileURL)
        case "existing":
            await attachment()
        case "live":
            await live()
        case "sessions":
            guard args.count == 2 else { exit(2) }
            await verifySessions(at: URL(fileURLWithPath: args[1], isDirectory: true))
        case "guardian-review":
            guard args.count == 4 else { exit(2) }
            try await verifyGuardianReview(parent: args[1], review: args[2],
                                           at: URL(fileURLWithPath: args[3], isDirectory: true))
        case "repair-history":
            guard args.count == 4 else { exit(2) }
            try await verifyHistoryRepair(thread: args[1], turn: args[2],
                                          at: URL(fileURLWithPath: args[3], isDirectory: true))
        case "goal":
            try await verifyGoal()
        case "operations":
            guard args.count == 2 || (args.count == 3 && args[2] == "recover") else { exit(2) }
            await verifyOperations(at: URL(fileURLWithPath: args[1], isDirectory: true), recover: args.count == 3)
        case "runs-render":
            guard args.count == 2 else { exit(2) }
            await renderRuns(at: URL(fileURLWithPath: args[1], isDirectory: true))
        case "trace":
            guard args.count == 2 else { exit(2) }
            await verifyTrace(at: URL(fileURLWithPath: args[1], isDirectory: true))
        case "platform-render":
            guard args.count == 2 else { exit(2) }
            await renderPlatform(at: URL(fileURLWithPath: args[1], isDirectory: true))
        case "session-evaluation-live":
            guard args.count == 3, ["codex", "claude"].contains(args[1]) else { exit(2) }
            try await verifySessionEvaluationLive(claude: args[1] == "claude",
                                                  at: URL(fileURLWithPath: args[2], isDirectory: true))
        case "session-automation-header":
            guard args.count == 2 else { exit(2) }
            try await renderSessionEvaluation(at: URL(fileURLWithPath: args[1], isDirectory: true), header: true)
        case "session-evaluation-render":
            guard args.count == 2 else { exit(2) }
            try await renderSessionEvaluation(at: URL(fileURLWithPath: args[1], isDirectory: true))
        case "session-evaluation-attachments":
            guard args.count == 3 else { exit(2) }
            try await verifySessionEvaluationAttachments(at: URL(fileURLWithPath: args[1], isDirectory: true),
                                                           destination: args[2])
        case "session-evaluation-opening-goal":
            guard args.count == 3 else { exit(2) }
            try await verifySessionEvaluationOpeningGoal(at: URL(fileURLWithPath: args[1], isDirectory: true),
                                                           destination: args[2])
        case "session-evaluation-sidebar":
            guard args.count == 2 else { exit(2) }
            try await verifySessionEvaluationSidebar(at: URL(fileURLWithPath: args[1], isDirectory: true))
        case "session-evaluation-luna":
            guard args.count == 2 else { exit(2) }
            try await verifySessionEvaluationLuna(at: URL(fileURLWithPath: args[1], isDirectory: true))
        case "workbench-render":
            guard args.count == 2 else { exit(2) }
            await renderWorkbench(at: URL(fileURLWithPath: args[1], isDirectory: true))
        case "inspector-media":
            guard args.count == 3 else { exit(2) }
            try await verifyInspectorMedia(at: URL(fileURLWithPath: args[1], isDirectory: true),
                                           image: URL(fileURLWithPath: args[2]))
        case "workflow-reading":
            guard args.count == 2 else { exit(2) }
            _ = NSApplication.shared.setActivationPolicy(.prohibited)
            let directory = URL(fileURLWithPath: args[1], isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            try await verifyChatScrolling(directory: directory)
        case "workflow-message-images":
            guard args.count == 3 else { exit(2) }
            try await verifyWorkflowMessageImages(at: URL(fileURLWithPath: args[1], isDirectory: true),
                                                  image: URL(fileURLWithPath: args[2]))
        case "waterfall-render":
            guard args.count == 2 || args.count == 3 else { exit(2) }
            try await renderWaterfall(at: URL(fileURLWithPath: args[1], isDirectory: true),
                                      hookEvents: args.count == 3 ? URL(fileURLWithPath: args[2]) : nil)
        case "repeated-activity":
            guard args.count == 2 else { exit(2) }
            try await verifyRepeatedActivity(at: URL(fileURLWithPath: args[1], isDirectory: true))
        case "session-timing":
            guard args.count == 2 else { exit(2) }
            try await verifySessionTiming(at: URL(fileURLWithPath: args[1], isDirectory: true))
        case "session-insight-profile":
            guard args.count == 3 else { exit(2) }
            try await profileSessionInsight(cache: URL(fileURLWithPath: args[1], isDirectory: true),
                                            output: URL(fileURLWithPath: args[2], isDirectory: true))
        case "waterfall-navigation":
            guard args.count == 2 else { exit(2) }
            try await verifyWaterfallNavigation(at: URL(fileURLWithPath: args[1], isDirectory: true))
        case "workflow-event-refresh":
            guard args.count == 2 || (args.count == 3 && args[2] == "horizontal") else { exit(2) }
            try await verifyWorkflowEventRefresh(at: URL(fileURLWithPath: args[1], isDirectory: true))
        case "workflow-stability":
            guard args.count == 2 else { exit(2) }
            try await verifyWorkflowStability(at: URL(fileURLWithPath: args[1], isDirectory: true))
        case "session-chat", "live-activity", "compact-activity":
            guard args.count == 2 else { exit(2) }
            try await verifySessionChat(directory: URL(fileURLWithPath: args[1], isDirectory: true), live: args[0] != "session-chat")
        case "new-session-recall":
            guard args.count == 2 else { exit(2) }
            try await verifyNewSessionRecall(directory: URL(fileURLWithPath: args[1], isDirectory: true))
        case "composer-path-completion":
            guard args.count == 2 else { exit(2) }
            try await verifyComposerPathCompletion(directory: URL(fileURLWithPath: args[1], isDirectory: true))
        case "composer-history":
            guard args.count == 2 else { exit(2) }
            try await verifySessionChat(directory: URL(fileURLWithPath: args[1], isDirectory: true), historyOnly: true)
        case "connection-recovery":
            guard args.count == 3 else { exit(2) }
            try await verifyConnectionRecovery(phase: args[1], transport: args[2])
        case "subprocess-disconnect":
            guard args.count == 3 else { exit(2) }
            try await verifySubprocessDisconnect(directory: URL(fileURLWithPath: args[1], isDirectory: true),
                                                 fixture: URL(fileURLWithPath: args[2]).standardizedFileURL)
        case "conversation-cache-render":
            guard args.count == 3 else { exit(2) }
            try await renderCachedConversation(directory: URL(fileURLWithPath: args[1], isDirectory: true),
                                                output: args[2])
        case "workflow-delivery-render":
            guard args.count == 3 else { exit(2) }
            try await renderCachedConversation(directory: URL(fileURLWithPath: args[1], isDirectory: true),
                output: args[2] + "/before.png", deliveryDirectory: URL(fileURLWithPath: args[2], isDirectory: true))
        case "session-delivery-live":
            guard args.count == 2 || (args.count == 3 && args[2] == "goal") else { exit(2) }
            try await verifySessionDeliveryLive(at: URL(fileURLWithPath: args[1], isDirectory: true), goalOnly: args.count == 3)
        case "session-judge":
            guard args.count == 2 || args.count == 3 else { exit(2) }
            try await withJudgeFixture { workspace, route, target in
                try await verifySessionJudge(in: workspace, route: route, target: target, path: args[1],
                                             chartPath: args.count == 3 ? args[2] : nil)
            }
        case "event-explain":
            guard args.count == 2 else { exit(2) }
            try await withJudgeFixture { workspace, _, _ in
                try await verifyWorkflowExplanation(in: workspace, at: URL(fileURLWithPath: args[1], isDirectory: true))
            }
        case "insights-cache-render", "hook-cache-render":
            guard args.count == 3 || (args.count == 4 && args[0] == "hook-cache-render") else { exit(2) }
            try await renderCachedInsights(directory: URL(fileURLWithPath: args[1], isDirectory: true), path: args[2],
                                            hookItem: args.count == 4 ? args[3] : nil)
        case "turn-cache-render":
            guard args.count == 4 else { exit(2) }
            try await renderCachedInsights(directory: URL(fileURLWithPath: args[1], isDirectory: true),
                                            path: args[2], turnID: args[3])
        case "workbench-live":
            guard args.count == 3 else { exit(2) }
            await verifyWorkbenchLive(at: URL(fileURLWithPath: args[1], isDirectory: true), executable: args[2])
        case "experiments":
            guard args.count == 5 else { exit(2) }
            await verifyExperiments(directory: URL(fileURLWithPath: args[1], isDirectory: true),
                                    codexEndpoint: args[2], claudeEndpoint: args[3],
                                    hookRevisions: URL(fileURLWithPath: args[4], isDirectory: true))
        case "parallel":
            try await parallel()
        case "prompt":
            guard args.count >= 2, ["approval", "option"].contains(args[1]) else { exit(2) }
            try await prompt(approval: args[1] == "approval")
        case "history", "setup":
            guard args.count == 2 else { exit(2) }
            try await history(id: args[1], forkSession: args[0] == "history")
        default:
            print("Usage: verify render <png> | runs-render <fixture-directory> | trace <fixture-directory> | platform-render <fixture-directory> | workbench-render <fixture-directory> | inspector-media <output-directory> <image> | workflow-reading <output-directory> | workflow-message-images <output-directory> <png> | waterfall-render <fixture-directory> | waterfall-navigation <output-directory> | workflow-stability <output-directory> | workflow-event-refresh <output-directory> | compact-activity <fixture-directory> | live-activity <fixture-directory> | session-chat <fixture-directory> | session-judge <png> | insights-cache-render <cache-copy-directory> <png> | hook-cache-render <cache-copy-directory> <png> <activity-id> | turn-cache-render <cache-copy-directory> <png> <turn-id> | workbench-live <fixture-directory> <codex-executable> | existing | live | sessions <fixture-directory> | guardian-review <parent-id> <review-id> <output-directory> | repair-history <thread-id> <turn-id> <cache-directory> | goal | operations <fixture-directory> | parallel | prompt <approval|option> | history <test-thread-id>")
            exit(2)
        }
    }

    @MainActor
    private static func withJudgeFixture(
        _ verify: @MainActor (Workspace, SessionTurnJudgeRoute, EvaluationJudgeTarget) async throws -> Void
    ) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let route = SessionTurnJudgeRoute(provider: "fixture-provider", model: "fixture-model")
        let defaults = UserDefaults.standard
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(arguments.merging([
            "codexExecutable": RPC.executable,
            SessionTurnJudgeRoute.providerKey: route.provider, SessionTurnJudgeRoute.modelKey: route.model
        ]) { _, new in new }, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }
        let rpc = RPC()
        defer { rpc.close() }
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc)
        await workspace.connect(.managed)
        try require(workspace.connected, workspace.error ?? "The isolated judge catalog could not connect.")
        let target = try await route.target(in: workspace)
        try require(target.endpoint.host == "127.0.0.1" && target.credentialEnvironment == nil,
                    "The judge fixture must be a credential-free loopback endpoint.")
        try await verify(workspace, route, target)
    }

    @MainActor
    private static func verifyWorkflowExplanation(in workspace: Workspace, at directory: URL) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let thread = "explain-fixture"
        let clock = Date.now.addingTimeInterval(-60)
        workspace.consume(["method": "thread/started", "params": ["thread": ["id": thread, "name": "Check export",
            "cwd": "/Projects/Exports", "status": ["type": "idle"]]]])
        func command(_ id: String, turn: String, exit: Int, offset: Double, output: String) throws -> Activity {
            workspace.consume(["method": "item/completed", "params": ["threadId": thread, "turnId": turn, "item": [
                "id": id, "type": "commandExecution", "command": "swift test --filter ExportTests", "exitCode": exit,
                "durationMs": 1000, "status": exit == 0 ? "completed" : "failed", "aggregatedOutput": output
            ]]], received: clock.addingTimeInterval(offset))
            return try requireValue(workspace.activities(in: thread).first { $0.item == id }, "Missing tool result.")
        }
        let failed = try command("first", turn: "recovery", exit: 1, offset: 2, output: "password=fixture-event-secret")
        let success = try command("retry", turn: "recovery", exit: 0, offset: 5, output: "Tests passed")
        let blocked = try command("blocked", turn: "blocked-turn", exit: 1, offset: 10,
                                  output: "Export failed; release validation is blocked")
        workspace.consume(["method": "turn/completed", "params": ["threadId": thread,
            "turn": ["id": blocked.turn, "status": "failed"]]], received: clock.addingTimeInterval(11))
        let recovered = try requireValue(WorkflowEventExplanation(workspace: workspace, selection: .activity(failed.id)),
                                         "Missing recovery explanation.")
        let recoveredResult = try await recovered.explain(in: workspace)
        try require(recoveredResult.attention == nil && recovered.evidence.last?.selection == .activity(success.id),
                    "A recovered failure should have factual evidence and no alert.")
        let badAlert = Data(#"{"summary":"The command retried successfully","evidence":["e1","e2"],"attention":{"message":"Investigate","evidence":"e1"}}"#.utf8)
        try require((try? recovered.validate(badAlert)) == nil, "A recovered failure must reject an alert on the original attempt.")
        let unresolved = try requireValue(WorkflowEventExplanation(workspace: workspace, selection: .activity(blocked.id)),
                                          "Missing blocked explanation.")
        let result = try await unresolved.explain(in: workspace)
        try require(result.attention?.evidence == "e1", "A recorded blocker should show its cited alert.")
        var ordinary: CGPoint?
        WorkView.sessionInsightTarget = ("event-explain-result", { ordinary = $0 })
        let ordinaryWindow = makeRenderWindow(WorkflowEventExplanationSheet(workspace: workspace, request: recovered) { _ in },
            size: CGSize(width: 520, height: 230), scheme: .dark)
        defer { ordinaryWindow.close() }
        let ordinaryReady = await wait(.seconds(3)) { ordinary != nil }
        try require(ordinaryReady, "The normal Explain result did not render.")
        capture(ordinaryWindow, path: directory.appending(path: "Explain-Recovered.png").path)
        ordinaryWindow.orderOut(nil)

        workspace.revealWorkflowActivity(blocked)
        var button: CGPoint?
        WorkView.sessionInsightTarget = ("event-explain", { button = $0 })
        defer { WorkView.sessionInsightTarget = nil }
        let window = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1350, height: 900), scheme: .dark)
        defer { window.close() }
        window.setFrameOrigin(CGPoint(x: -1500, y: -1500))
        window.orderFront(nil)
        let buttonReady = await wait(.seconds(3)) { button != nil }
        try require(buttonReady, "The Inspector Explain button did not render.")
        capture(window, path: directory.appending(path: "Explain-Inspector.png").path)
        var answer: CGPoint?
        WorkView.sessionInsightTarget = ("event-explain-result", { answer = $0 })
        let point = try requireValue(button, "Missing Inspector Explain control.")
        let host = try requireValue(window.contentView, "Missing Inspector window host.")
        if let native = host.hitTest(CGPoint(x: point.x, y: window.frame.height - point.y)) as? NSButton {
            native.performClick(nil)
        } else {
            try pressSessionRow(point, in: window)
        }
        let answerReady = await wait(.seconds(3)) { answer != nil && window.attachedSheet != nil }
        try require(answerReady, "The Inspector did not show the explanation response.")
        let sheet = try requireValue(window.attachedSheet, "Missing activity Explain sheet.")
        capture(sheet, path: directory.appending(path: "Explain-Attention.png").path)
        print("Verified redacted connected evidence, no alert for recovery, cited critical alert, and native Inspector Explain.")
    }

    @MainActor
    private static func verifySessionJudge(in workspace: Workspace, route: SessionTurnJudgeRoute,
                                           target: EvaluationJudgeTarget, path: String, chartPath: String?) async throws {
        let thread = "judge-fixture"
        let turn = "fixture-turn"
        for (offset, item) in ([
            ["id": "prompt", "type": "userMessage", "content": [["type": "text", "text": "Fix CSV export and verify the specific regression."]]],
            ["id": "csv-failure", "type": "commandExecution", "command": "swift test --filter CSVRegression",
             "status": "failed", "exitCode": 1, "aggregatedOutput": "CSV regression failed before the patch."],
            ["id": "older-reply", "type": "agentMessage", "phase": "final_answer", "text": "The CSV regression is still failing."],
            ["id": "patch", "type": "fileChange", "status": "completed", "changes": [["path": "CSV.swift"]]],
            ["id": "general-test", "type": "commandExecution", "command": "swift test",
             "status": "completed", "exitCode": 0, "aggregatedOutput": "General tests passed. password=fixture-secret"],
            ["id": "reply", "type": "agentMessage", "phase": "final_answer",
             "text": "The general suite passed. The CSV regression test passed."]
        ] as [JSONObject]).enumerated() {
            workspace.consume(["method": "item/completed", "params": ["threadId": thread, "turnId": turn, "item": item]],
                              received: Date(timeIntervalSince1970: Double(offset + 1)))
        }
        let events = workspace.activities(in: thread)
        let reply = try requireValue(events.first { $0.item == "reply" }, "The final reply was not recorded.")
        let key = SessionInsightTurn(reply)
        let input = try SessionTurnJudgeRequest(turn: key, events: events, includeEarlier: false, turnStart: nil)
        let state = SessionTurnJudgments()
        await state.judge(input, body: try input.body(model: route.model), route: route, target: target, workspace: workspace)
        let report = try requireValue(state.reports[key], state.errors[key] ?? "The judge report was not recorded.")
        try require(report.result.verdict == .insufficientEvidence &&
                    report.result.claim == "The CSV regression test passed." &&
                    report.activityIDs[report.result.claimEvent] == reply.id &&
                    report.result.nextCheck == "Run the CSV regression test" &&
                    report.result.evidence.compactMap({ report.activityIDs[$0] }) ==
                        ["csv-failure", "patch", "general-test"].map { thread + "/" + turn + "/" + $0 },
                    "The judgment did not preserve the exact claim and evidence event.")
        let panel = SessionTurnJudgePanel(workspace: workspace, judgments: state, event: reply, title: "Turn 4",
                                         open: workspace.revealWorkflowActivity)
        let window = makeRenderWindow(panel.padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .textBackgroundColor)), size: CGSize(width: 840, height: 375), scheme: .dark)
        defer { window.close() }
        capture(window, path: path)
        print("Verified a real loopback Responses request, redaction, verdict and exact event citation.")
        let judgeAnswer = try await report.chat.ask("What would settle this?", exchanges: [], in: workspace)
        try require(judgeAnswer.answer.hasPrefix("**Run the CSV regression test**"),
                    "Judge follow-up did not preserve Markdown.")
        if let chartPath {
            let thread = "chart-fixture"
            for (index, status) in ["completed", "failed"].enumerated() {
                workspace.consume(["method": "hook/completed", "params": [
                    "threadId": thread, "turnId": turn, "run": [
                        "id": status, "eventName": "preToolUse", "sourcePath": "/private-fixture/hook.json",
                        "status": status
                    ]
                ]], received: Date(timeIntervalSince1970: Double(index * 60 + 120)))
            }
            let statistics = SessionInsightStatistics(hooks: workspace.activities(in: thread), commands: [],
                                                       skillEvents: [], changes: [], generated: [], directories: [:])
            let request = SessionChartExplanationRequest(panel: .hooks, statistics: statistics)
            let explained = try await request.explain(in: workspace)
            let explanation = explained.result
            let source = try requireValue(request.example(for: explanation), "No example for the explained chart.")
            try require(explanation.assessment == .investigate && explanation.nextCheck?.contains("later runs") == true
                        && source.item == "hook:failed",
                        "The model explanation did not resolve to the expected chart metric and source.")
            let first = try await explained.chat.ask("What should I inspect? password=fixture-chat-secret",
                                                    exchanges: [], in: workspace)
            let second = try await explained.chat.ask("What would disprove recurrence?", exchanges: [first], in: workspace)
            try require(first.answer.contains("## Evidence to compare") && second.answer.contains("same hook"),
                        "Chart follow-ups did not retain the evidence and conversation.")
            let content = VStack(alignment: .leading, spacing: 14) {
                Label(request.title, systemImage: "sparkles").font(.title2.weight(.semibold))
                SessionInsightChartTakeaway(result: explanation, example: source,
                                             open: workspace.revealWorkflowActivity)
                Divider()
                SessionInsightMarkdown(source: first.answer)
                SessionInsightConversation(workspace: workspace, context: explained.chat)
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .textBackgroundColor))
            let chartWindow = makeRenderWindow(content, size: CGSize(width: 520, height: 355), scheme: .dark)
            defer { chartWindow.close() }
            capture(chartWindow, path: chartPath)
            print("Verified actionable chart explanation, exact evidence, and Markdown follow-ups for Judge and Explain.")
        }
    }

    @MainActor
    static func verifyWorkbenchLive(at directory: URL, executable: String) async {
        guard !FileManager.default.fileExists(atPath: directory.path) else { exit(2) }
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let rpc = RPC()
        defer { rpc.close() }
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc,
                                  cache: SessionCache(directory: directory.appending(path: "Sessions")))
        workspace.executable = executable
        workspace.operations = OperationsCoordinator(workspace: workspace, store: OperationsStore(directory: directory))
        do {
            let fixture = directory.appending(path: "Project")
            try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
            await workspace.connect(.managed)
            try require(workspace.connected, workspace.error ?? "Could not connect to the isolated Codex App Server.")
            let model = "gpt-6-luna"
            let available = try await workspace.configuredModels(provider: "openai")
            try require(available.contains(where: { $0.id == model }), "The OpenAI account did not list " + model + ".")
            func thread(_ name: String, provider: String, policy: String) async throws -> String {
                let id = try await workspace.createSession(cwd: fixture.path, settings: [
                    "model": model, "modelProvider": provider, "approvalPolicy": policy, "sandbox": "read-only"
                ])
                _ = try await workspace.renameConfiguredSession(id, name: name)
                return id
            }
            let approval = try await thread("Luna · Waiting for approval", provider: "openai", policy: "on-request")
            let failure = try await thread("Luna · Controlled provider failure", provider: "workbench-failure", policy: "never")
            let running = try await thread("Luna · Running", provider: "openai", policy: "never")
            print("Model \(model), approval \(approval), failure \(failure), running \(running)")
            let approvalTurn = try await workspace.send("""
                In this isolated test session, use the shell tool to run exactly /usr/bin/printf WORKBENCH_APPROVED.
                Explicitly request sandbox_permissions require_escalated for the command so a human approval appears.
                After it runs, reply only WORKBENCH_APPROVED. Do not read or change any files.
                """, thread: approval, effort: "low")
            func original() -> HumanRequest? {
                workspace.pending.first { $0.thread == approval && $0.turn == approvalTurn }
            }
            let approvalReady = await wait(.seconds(45)) { original() != nil }
            try require(approvalReady, "Luna did not return the requested approval.")
            let request = try requireValue(original(), "Missing original approval.")
            let failedTurn = try await workspace.send("Reply only WORKBENCH_FAILURE_TEST.", thread: failure, effort: "low")
            _ = try await workspace.send("""
                Use the shell tool to run exactly /bin/sleep 15, then reply only WORKBENCH_RUNNING_OK.
                This is a harmless isolated timing test. Do not read or write files.
                """, thread: running, effort: "low")
            let visible = await wait(.seconds(18)) {
                let rows = Dictionary(uniqueKeysWithValues: workspace.workbenchTasks.map { ($0.session.id, $0.status) })
                return rows[approval] == "Needs you" && rows[failure] == "Failed" && rows[running] == "Running"
            }
            try require(visible, "The three expected states did not coexist.")
            var failedRow: CGPoint?
            WorkView.sessionRowTarget = (failure, { failedRow = $0 })
            defer { WorkView.sessionRowTarget = nil }
            let window = makeRenderWindow(WorkView(workspace: workspace))
            capture(window, path: directory.appending(path: "Live-Sessions.png").path)
            let turn = try requireValue(failedTurn.flatMap { workspace.turns[$0] }, "The server did not record the failed turn.")
            try pressSessionRow(failedRow, in: window)
            let failureOpened = await wait(.seconds(5)) { workspace.selectedTurn == turn.id }
            try require(failureOpened && workspace.selectedSession == failure, "The failure did not open its exact turn.")
            capture(window, path: directory.appending(path: "Live-Failure.png").path)
            try press(window, fromTopLeft: NSPoint(x: 98, y: 110))
            let requestOpened = await wait(.seconds(5)) { workspace.request?.receipt == request.receipt }
            try require(requestOpened, "The inspector did not open the exact receipt.")
            capture(window, path: directory.appending(path: "Live-Approval.png").path)
            try require(workspace.reply(request, result: request.decision(accept: true)), "The app could not send the original reply.")
            let approved = await wait(.seconds(45)) {
                workspace.request?.resolvedByServer == true &&
                    approvalTurn.flatMap { workspace.turnStatus($0, thread: approval) } == "Completed"
            }
            try require(approved, "App Server did not resolve the original request and complete its turn.")
            capture(window, path: directory.appending(path: "Live-Resolved.png").path)
            print("App Server resolved receipt \(request.receipt) on \(approvalTurn ?? "unknown") and completed the original turn.")
        } catch { print(error.localizedDescription); exit(1) }
    }

    @MainActor
    static func renderClaudeCheck(_ workspace: Workspace, directory: URL) async throws {
        let coordinator = workspace.sessionEvaluation
        workspace.sessionEvaluation = SessionEvaluationCoordinator(workspace: workspace, store: OperationsStore(directory: directory))
        let before = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1420, height: 822), scheme: .dark)
        defer { before.close() }
        try await Task.sleep(for: .milliseconds(500))
        capture(before, path: directory.appending(path: "before.png").path)
        workspace.sessionEvaluation = coordinator
        try await renderDeliveryCheck(workspace, deliveryDirectory: directory)
    }

    @MainActor
    private static func renderCachedConversation(directory: URL, output: String, deliveryDirectory: URL? = nil) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: SessionCache(directory: directory))
        await workspace.restoreSavedData()
        let thread = try requireValue(workspace.selectedSession, "No selected session in the copied cache.")
        let records = workspace.activities(in: thread).filter {
            ($0.kind == "userMessage" || $0.kind == "agentMessage") &&
                $0.detail?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }
        try require(!records.isEmpty, "The copied session had no conversation messages.")
        let checkOpening = ProcessInfo.processInfo.environment["CODESHEPHERD_VERIFY_FEED_OPEN"] == "1"
        let defaults = checkOpening ? UserDefaults(suiteName: "WorkflowScroll." + UUID().uuidString)! : .standard
        if checkOpening {
            defaults.setVolatileDomain(["workflow.waterfallHeight": 28.0], forName: UserDefaults.argumentDomain)
        }
        let size = checkOpening ? CGSize(width: 1920, height: 1013) : CGSize(width: 1420, height: 822)
        let window = makeRenderWindow(WorkView(workspace: workspace).defaultAppStorage(defaults), size: size, scheme: .dark)
        defer { window.close() }
        let host = try requireValue(window.contentView, "The workspace has no native host.")
        let ready = await wait(.seconds(3)) { activityViewport(in: host) != nil }
        try require(ready && messageEditor(in: host) != nil, "Live activity did not render its feed and composer.")
        if checkOpening {
            let scroll = try requireValue(activityViewport(in: host), "Missing activity viewport.")
            func hasMessage(_ view: NSView) -> Bool {
                if let text = view as? NSTextView, !text.isEditable, !text.string.isEmpty,
                   !text.visibleRect.isEmpty { return true }
                return view.subviews.contains(where: hasMessage)
            }
            // An estimated document can report bottom while every message is offscreen.
            try await Task.sleep(for: .milliseconds(500))
            let visible = hasMessage(scroll)
            capture(window, path: output)
            try require(visible, "No visible conversation text before the first scroll.")
            let start = scroll.contentView.bounds.minY
            try scrollConversationTowardHistory(scroll, pixels: 520)
            try await Task.sleep(for: .milliseconds(250))
            try require(hasMessage(scroll), "Scrolling left the conversation blank.")
            capture(window, path: output + ".history.png")
            try require(scroll.contentView.bounds.minY < start, "Opening did not leave scrollable history above the latest message.")
            return
        }
        capture(window, path: output)
        if let deliveryDirectory {
            let original = try requireValue(records.last { $0.messagePhase == "final_answer" },
                                            "The cached conversation must include a final answer.")
            let store = OperationsStore(directory: deliveryDirectory)
            let coordinator = workspace.sessionEvaluation
            // Attach the verification store before opening the comparison window.
            // The original window is captured above before any check exists.
            let fixture = SessionEvaluationCoordinator(workspace: workspace, store: store)
            let check = SessionEvaluation.DeliveryCheck(id: UUID(), session: thread,
                origin: workspace.evaluationOrigin(thread), originalTurn: original.turn, enabledSince: .distantPast,
                status: .awaitingApproval, answer: "Waiting for your approval to start implementation.")
            if try await !store.reserveSessionDeliveryCheck(check) { try await store.saveSessionDeliveryCheck(check) }
            workspace.sessionEvaluation = fixture
            defer { workspace.sessionEvaluation = coordinator }
            await fixture.start()
            try await renderDeliveryCheck(workspace, deliveryDirectory: deliveryDirectory)
        }
    }

    @MainActor
    private static func renderDeliveryCheck(_ workspace: Workspace, deliveryDirectory: URL) async throws {
        var frame: CGRect?
        var expanded = false
        WorkflowView.deliveryCheckTarget = { value, isExpanded in
            if !value.isEmpty { frame = value }
            expanded = isExpanded
        }
        defer { WorkflowView.deliveryCheckTarget = nil }
        let after = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1420, height: 822), scheme: .dark)
        defer { after.close() }
        let visible = await wait(.seconds(3)) { frame != nil }
        try require(visible, "The Workflow did not render the delivery check.")
        capture(after, path: deliveryDirectory.appending(path: "collapsed.png").path)
        let header = try requireValue(frame, "The delivery check has no disclosure control.")
        try pressWorkflowControl(CGPoint(x: header.midX, y: header.midY), in: after)
        let opened = await wait(.seconds(3)) { expanded }
        try require(opened, "The Workflow delivery check did not expand.")
        capture(after, path: deliveryDirectory.appending(path: "expanded.png").path)
    }

    @MainActor
    private static func messageEditor(in host: NSView) -> NSTextView? {
        if let editor = host as? NSTextView, editor.isEditable,
           let scroll = editor.enclosingScrollView, scroll.bounds.width > 320 { return editor }
        return host.subviews.lazy.compactMap(messageEditor).first
    }

    @MainActor
    private static func activityViewport(in host: NSView) -> NSScrollView? {
        guard let editor = messageEditor(in: host), let editorScroll = editor.enclosingScrollView else { return nil }
        let editorFrame = editorScroll.convert(editorScroll.bounds, to: nil)
        func scrollers(_ view: NSView) -> [NSScrollView] {
            let nested = view.subviews.flatMap(scrollers)
            return (view as? NSScrollView).map { [$0] + nested } ?? nested
        }
        return scrollers(host).filter { scroll in
            let frame = scroll.convert(scroll.bounds, to: nil)
            return scroll !== editorScroll && frame.width >= editorFrame.width - 12 &&
                frame.minX <= editorFrame.minX && frame.maxX >= editorFrame.maxX && frame.minY >= editorFrame.maxY
        }.min { $0.convert($0.bounds, to: nil).minY < $1.convert($1.bounds, to: nil).minY }
    }

    @MainActor
    private static func scrollConversationTowardHistory(_ scroll: NSScrollView, pixels: Int32) throws {
        let wheel = try requireValue(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                             wheel1: pixels, wheel2: 0, wheel3: 0), "Could not create a conversation wheel event.")
        scroll.scrollWheel(with: try requireValue(NSEvent(cgEvent: wheel), "Could not route the conversation wheel event."))
    }

    @MainActor
    private static func pressComposerReturn(in target: NSWindow) throws {
        let editor = try requireValue(target.contentView.flatMap(messageEditor), "The composer editor was missing.")
        try require(target.makeFirstResponder(editor), "The composer did not take focus.")
        let event = try requireValue(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36),
            "Could not construct a Return key event.")
        if !target.performKeyEquivalent(with: event) { target.sendEvent(event) }
    }

    @MainActor
    private static func verifyWaterfallNavigation(at directory: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let search = ProcessInfo.processInfo.environment["CODESHEPHERD_VERIFY_SEARCH"]
        if let search {
            #if DEBUG
            try require(["waterfall", "history"].contains(search),
                        "Use the composer-only fixture with waterfall or history.")
            #else
            throw RPCError.rejected("Search verification requires a Debug build.")
            #endif
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        UserDefaults.standard.setVolatileDomain([
            "workflow.orientation": "vertical", CommandPaletteShortcutSettings.enterSendsChatKey: true,
            WorkflowSettingsView.followLiveKey: false,
            "codexExecutable": RPC.executable
        ], forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain) }
        let rpc = RPC()
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc, cache: nil)
        let thread = "chat-fixture"
        try require(workspace.executable.hasSuffix("/SessionChatFixture.py"), "Use the isolated SessionChatFixture.py server.")
        await workspace.connect(.managed)
        try require(workspace.connected && workspace.sessions[thread] != nil, "The chat fixture did not connect.")
        defer { rpc.close() }
        await workspace.select(thread)
        await workspace.subscribe(thread)
        #if DEBUG
        if let search { WorkflowView.setVerificationSearch(search, in: workspace.sessionViewState(for: thread)) }
        #endif

        let turn = "waterfall-history"
        let base = Date.now.addingTimeInterval(-500)
        func item(_ id: String, _ type: String, at offset: TimeInterval, _ fields: JSONObject, in turnID: String? = nil) {
            let value = fields.merging(["id": id, "type": type]) { _, new in new }
            workspace.consume(["method": "item/completed",
                               "params": ["threadId": thread, "turnId": turnID ?? turn, "item": value]],
                              received: base.addingTimeInterval(offset))
        }
        for index in 0..<26 {
            let offset = search == nil ? 260 + Double(index) * 9 : 440 + Double(index) * 2
            item("context-\(index)", "agentMessage", at: offset,
                 ["phase": "commentary", "text": "Waterfall history \(index)"])
            item("command-\(index)", "commandExecution", at: offset + 1,
                 ["status": "completed", "command": "printf waterfall-history-\(index)"])
        }
        item("newest-message", "agentMessage", at: 492, ["text": "Latest waterfall history message before the Hook."])
        workspace.consume(["method": "hook/completed", "params": ["threadId": thread, "turnId": turn,
            "run": ["id": "tail", "eventName": "preToolUse", "status": "completed", "durationMs": 20]]],
            received: base.addingTimeInterval(495))
        let draft = SessionChatDraft.saved(in: workspace, thread: thread)
        draft.edit(String(repeating: "Line wrapping before sending the message. ", count: 21))
        var frames: [String: CGRect] = [:]
        let window = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1420, height: 850), scheme: .dark)
        defer { window.close() }
        WorkflowView.pendingFrameTarget = { frames[$0] = $1 }
        defer { WorkflowView.pendingFrameTarget = nil }
        func snapshot(_ name: String) {
            capture(window, path: directory.appending(path: name + ".png").path)
        }
        try await Task.sleep(for: .milliseconds(500))
        let scroll = try requireValue(window.contentView.flatMap(activityViewport), "Missing Live activity list.")
        var viewport: CGRect { scroll.contentView.bounds }
        func goUp() async throws {
            try scrollConversationTowardHistory(scroll, pixels: 450)
            try await Task.sleep(for: .milliseconds(300))
            try require(viewport.maxY < scroll.contentView.documentRect.maxY - 100, "Could not reach older rows.")
        }
        func fullyVisible(_ id: String) -> Bool {
            guard let frame = frames[id] else { return false }
            let clip = scroll.contentView
            let bounds = clip.convert(clip.bounds, to: nil)
            return CGRect(x: bounds.minX, y: window.frame.height - bounds.maxY, width: bounds.width,
                          height: bounds.height).insetBy(dx: -1, dy: -1).contains(frame)
        }
        try await goUp()
        let accepted = "Verify the pending waterfall message"
        var requests: [JSONObject] = []
        var submissions: Int { requests.count }
        var originalID: UUID?
        do {
            rpc.onRequest = { method, params in
                if ["turn/start", "turn/steer"].contains(method) { requests.append(params) }
            }
        }
        let editor = try requireValue(window.contentView.flatMap(messageEditor), "The composer editor was missing.")
        let originalPosition = viewport.minY
        let followState = workspace.sessionViewState(for: thread).value("/workflow.follow", initial: Optional<Bool>.none)
        let wasFollowing = followState.current ?? false
        try require(window.makeFirstResponder(editor), "The composer did not take keyboard focus.")
        editor.setSelectedRange(NSRange(location: 0, length: editor.string.utf16.count))
        let typingStarted = ContinuousClock.now
        for character in accepted {
            let key = String(character)
            let event = try requireValue(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0),
                "Could not construct a typing event.")
            editor.keyDown(with: event)
        }
        let typed = await wait(.seconds(2)) { draft.text == accepted }
        try require(typed && !wasFollowing && abs(viewport.minY - originalPosition) < 2,
                    "Native typing did not preserve the paused reading position.")
        print("Native typing echoed \(accepted.count) characters in \(typingStarted.duration(to: .now)) without moving the viewport.")
        snapshot("Draft-Before-Return")
        let started = ContinuousClock.now
        try pressComposerReturn(in: window)
        try require(draft.text.isEmpty, "Return did not clear the draft in the submission action.")
        try pressComposerReturn(in: window)
        func visiblePending() -> Bool {
            workspace.workflowActivities(in: thread).contains { $0.detail == accepted && $0.result == "pending" && fullyVisible($0.id) }
        }
        if search == "history" {
            var sawPending = false
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while ContinuousClock.now < deadline {
                try require(abs(viewport.minY - originalPosition) < 2 && !visiblePending(),
                            "An excluded pending message interrupted reading.")
                sawPending = sawPending || workspace.workflowActivities(in: thread).contains {
                    $0.detail == accepted && $0.result == "pending"
                }
                if !draft.isSending { break }
                try await Task.sleep(for: .milliseconds(16))
            }
            try require(sawPending && !draft.isSending && abs(viewport.minY - originalPosition) < 2
                        && workspace.activities(in: thread).contains { $0.detail == accepted && !fullyVisible($0.id) },
                        "An excluded message moved the viewport or failed to send.")
            snapshot("Excluded-Message")
            return
        }
        let renderingDeadline = started.advanced(by: .seconds(1))
        while !visiblePending(), ContinuousClock.now < renderingDeadline {
            try await Task.sleep(for: .milliseconds(16))
        }
        if !visiblePending() { snapshot("Pending-Out-Of-View") }
        try require(visiblePending() && editor.string.isEmpty && !workspace.activities(in: thread).contains { $0.detail == accepted },
                    "Before acknowledgement, the pending message must be visible and the native editor must be empty. Error: \(draft.error ?? "none").")
        try require((followState.current ?? false) == wasFollowing, "Return changed Follow Live.")
        print("Return to visible pending card: \(started.duration(to: .now)); Follow Live before and after: \(wasFollowing).")
        snapshot("Return-Before-Acknowledgement")
        do {
            let dispatched = await wait(.seconds(1)) { submissions > 0 }
            try require(dispatched && submissions == 1 && draft.text.isEmpty,
                        "The same-window Return pair did not leave exactly one submission in flight: \(submissions). \(draft.error ?? "")")
            let pending = workspace.workflowActivities(in: thread).filter { $0.result == "pending" && $0.kind == "userMessage" }
            originalID = try requireValue(pending.first?.workflowMessageID, "Missing pending message ID.")
            try require(pending.count == 1 && requests[0].string("clientUserMessageId") == originalID?.uuidString,
                        "Expected one pending card matching the outbound request.")
            let secondWindow = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1420, height: 850),
                                                scheme: .dark)
            defer { secondWindow.close() }
            let emptyEditor = await wait(.seconds(1)) {
                secondWindow.contentView.flatMap(messageEditor)?.string.isEmpty == true
            }
            try require(emptyEditor, "The second workspace window did not clear the shared draft.")
            try pressComposerReturn(in: secondWindow)
            _ = await wait(.milliseconds(450)) { submissions > 1 }
            snapshot(submissions > 1 ? "Duplicate-Submission" : "After-Second-Window-Return")
            print("Before acknowledgement, Return in two windows sent \(submissions) requests for the same draft.")
            try require(submissions == 1, "A second workspace window resubmitted the in-flight draft.")
        }
        let confirmed = await wait(.seconds(3)) {
            draft.text.isEmpty && workspace.activities(in: thread).contains { $0.detail == accepted }
                && workspace.workflowActivities(in: thread).filter { $0.detail == accepted }.count == 1
        }
        if !confirmed { snapshot("Acknowledgement-Failure") }
        try require(confirmed, "The runtime acknowledgement did not replace the pending card exactly once.")
        snapshot("Acknowledged-Once")
        do {
            try pressComposerReturn(in: window)
            try await Task.sleep(for: .milliseconds(100))
            let confirmedCards = workspace.workflowActivities(in: thread).filter { $0.detail == accepted }
            let cards = confirmedCards.count
            try require(confirmedCards.first?.workflowMessageID == originalID, "Acknowledgement changed the message ID.")
            print("Repeated Return: \(submissions) outbound submissions, \(cards) cards, editor empty: \(editor.string.isEmpty).")
            try require(submissions == 1 && cards == 1 && editor.string.isEmpty,
                        "Repeated Return must submit the draft once and clear the native editor.")
        }


        let rejected = "Reject this waterfall message"
        draft.edit(rejected)
        let editorReady = await wait(.seconds(2)) {
            !draft.isSending && window.contentView.flatMap(messageEditor)?.string == rejected
        }
        try require(editorReady, "The rejected case must reach the native editor before Return.")
        try pressComposerReturn(in: window)
        try require(draft.text.isEmpty, "A draft must clear immediately even if the runtime will reject it.")
        let failure = await wait(.seconds(3)) {
            draft.error != nil && draft.text == rejected && !workspace.workflowActivities(in: thread).contains { $0.detail == rejected }
        }
        try require(failure, "Rejecting the message did not preserve the original draft and remove the pending card.")
        do {
            snapshot("Rejected-Draft-Retained")
            if search != nil { try await goUp() }
            draft.edit(accepted)
            try pressComposerReturn(in: window)
            try require(draft.text.isEmpty, "The newly submitted identical draft did not clear immediately.")
            let nextDraft = "Write another message while the previous one is sending"
            draft.edit(nextDraft)
            if search != nil {
                let visible = await wait(.seconds(1)) { visiblePending() }
                try require(visible, "A matching mid-turn submission was not brought into view.")
                snapshot("Steer-Before-Acknowledgement")
            }
            let resent = await wait(.seconds(3)) {
                !draft.isSending && workspace.activities(in: thread).filter { $0.detail == accepted }.count == 2
            }
            let ids = requests.compactMap { $0.string("clientUserMessageId") }
            let confirmedIDs = workspace.workflowActivities(in: thread).filter { $0.detail == accepted }.compactMap(\.clientMessageID)
            try require(requests.map { $0.objects("input").first?.string("text") } == [accepted, rejected, accepted]
                        && Set(ids).count == 3 && confirmedIDs.count == 2 && Set(confirmedIDs) == [ids[0], ids[2]],
                        "Expected distinct sends and exactly two confirmed messages after rejection. Requests: \(submissions)")
            try require(resent && draft.text == nextDraft && editor.string == nextDraft,
                        "A new submission must send once and its acknowledgement must preserve the next draft.")
            draft.edit(rejected)
            try pressComposerReturn(in: window)
            try require(draft.isSending && draft.text.isEmpty, "The rejection probe did not submit.")
            draft.edit(nextDraft)
            let rejectedAgain = await wait(.seconds(3)) { !draft.isSending && draft.error != nil }
            try require(rejectedAgain && submissions == 4 && requests.last?.objects("input").first?.string("text") == rejected
                        && draft.text == nextDraft && editor.string == nextDraft
                        && !workspace.workflowActivities(in: thread).contains { $0.detail == rejected },
                        "A failed send must preserve newer input and remove its pending card.")
            print("Return cleared the editor before acknowledgement, rejection restored the draft, and a new draft survived acknowledgement.")
        }
    }

    @MainActor
    static func verifySubprocessDisconnect(directory: URL, fixture: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try require(FileManager.default.isExecutableFile(atPath: fixture.path), "The subprocess fixture must be executable.")
        let manager = FileManager.default
        try require(!manager.fileExists(atPath: directory.path), "Choose a new subprocess fixture directory.")
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        setenv("AGENTTRACTER_CODEX", fixture.path, 1)
        setenv("AGENTTRACTER_CLAUDE_NODE", fixture.path, 1)
        setenv("AGENTTRACTER_CLAUDE_BRIDGE", fixture.path, 1)
        setenv("AGENTTRACTER_CLAUDE", fixture.path, 1)
        UserDefaults.standard.setVolatileDomain(["codexExecutable": fixture.path],
                                                forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain) }
        let prompt = "Verify a manual retry after the subprocess disconnects"

        for isClaude in [true, false] {
            let runtime = isClaude ? "Claude Code" : "managed Codex"
            let root = directory.appending(path: isClaude ? "claude" : "codex")
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
            setenv("CODESHEPHERD_DISCONNECT_FIXTURE", root.path, 1)
            let exitOnLaunch = root.appending(path: "exit-on-launch")
            let breakPipe = root.appending(path: "break-pipe")
            let closedReader = root.appending(path: "closed-reader")
            let accepted = root.appending(path: "accepted")
            let rpc = RPC()
            let cache = SessionCache(directory: root.appending(path: "cache"))
            var session = Session(id: isClaude ? "claude:pipe-fixture" : "pipe-fixture", title: "Pipe fixture", cwd: root.path)
            if isClaude {
                session.claudeManaged = true
                session.claudeLaunchOptions = .init(claudeRuntimeID: ClaudeRuntime.subscriptionID)
            }
            try await cache.save(index: .init(sessions: [session], selected: nil, lastRefreshed: nil), histories: [:], removing: [])
            let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc, cache: cache)
            await workspace.restoreSavedData()
            defer { rpc.close() }
            try Data().write(to: exitOnLaunch)
            if isClaude {
                let startup = ClaudeCode()
                let disconnected: Bool
                do {
                    _ = try await startup.call("fixture/startup")
                    disconnected = false
                } catch {
                    disconnected = true
                }
                startup.close()
                try require(disconnected && !manager.fileExists(atPath: exitOnLaunch.path),
                            "The immediate Claude exit did not return a disconnect error.")
            } else {
                await workspace.connect(.managed)
                try require(!workspace.connected && !manager.fileExists(atPath: exitOnLaunch.path),
                            "The immediate Codex exit did not leave the transport disconnected.")
                await workspace.connect(.managed)
                try require(workspace.connected, "The healthy Codex replacement did not connect.")
            }

            if isClaude {
                workspace.selectedSession = session.id
            } else {
                await workspace.select(session.id)
            }
            let draft = SessionChatDraft.saved(in: workspace, thread: session.id)
            func send(presses: Int = 1, waitingFor condition: () -> Bool) async throws -> Bool {
                let window = makeRenderWindow(WorkView(workspace: workspace))
                defer { window.close() }
                let editor = try requireValue(window.contentView.flatMap(messageEditor), "The \(runtime) composer was missing.")
                try require(window.makeFirstResponder(editor), "Could not focus the \(runtime) composer.")
                for _ in 0..<presses {
                    let event = try requireValue(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                        characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36),
                        "Could not construct the send shortcut.")
                    if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
                }
                return await wait(.seconds(5), for: condition)
            }
            draft.edit(prompt)
            let healthy = try await send(presses: 2) {
                !draft.isSending && draft.text.isEmpty && workspace.liveTurns[session.id] == nil
            }
            try require(healthy, draft.error ?? "\(runtime) did not accept the healthy control.")
            let received = try String(contentsOf: accepted, encoding: .utf8)
            try require(received == prompt, "The healthy runtime must receive the exact draft once after two send shortcuts.")
            try manager.removeItem(at: accepted)
            for midWrite in [false, true] {
                // A request larger than the pipe must still be in flight when the reader stops.
                let message = midWrite ? "mid-write-" + String(repeating: "x", count: 512 * 1024) : prompt
                var completed: [String] = []
                if midWrite {
                    try manager.removeItem(at: accepted)
                    try manager.removeItem(at: closedReader)
                    // Hold two real history requests on the same transport as the composer.
                    let held = root.appending(path: "held")
                    for id in ["hold-1", "hold-2"] {
                        let other = Session(id: isClaude ? ClaudeCode.prefix + id : id, title: id, cwd: root.path)
                        Task { @MainActor in
                            if await workspace.openingPrompt(for: other) == nil { completed.append(id) }
                        }
                    }
                    let pending = await wait(.seconds(3)) {
                        (try? String(contentsOf: held, encoding: .utf8).split(separator: "\n").sorted()) == ["hold-1", "hold-2"]
                    }
                    try require(pending && completed.isEmpty, "\(runtime) did not hold both history requests.")
                } else {
                    try Data().write(to: breakPipe)
                    let readerClosed = await wait(.seconds(3)) { manager.fileExists(atPath: closedReader.path) }
                    try require(readerClosed, "The \(runtime) fixture did not close its reader.")
                    let pidText = try String(contentsOf: closedReader, encoding: .utf8)
                    let pid = try requireValue(Int32(pidText), "The fixture did not record its PID.")
                    try require(kill(pid, 0) == 0, "The fixture must still be alive when the send starts.")
                }
                draft.edit(message)
                let failed = try await send { draft.error != nil && !draft.isSending }
                try require(failed && draft.text == message && !manager.fileExists(atPath: accepted.path),
                            "The \(runtime) pipe failure did not preserve the unsent draft. Error: \(draft.error ?? "none")")
                if midWrite {
                    let prefix = try Data(contentsOf: root.appending(path: "partial"))
                    try require(prefix.contains(Data("mid-write-".utf8)) && !prefix.contains(10) && prefix.count < message.utf8.count,
                                "Expected a partial \(runtime) request.")
                    let settled = await wait(.seconds(3)) { completed.sorted() == ["hold-1", "hold-2"] }
                    try require(settled, "Pending \(runtime) requests did not settle after disconnect.")
                }
                let pidText = try String(contentsOf: closedReader, encoding: .utf8)
                let pid = try requireValue(Int32(pidText), "The fixture did not record its PID.")
                let exited = await wait(.seconds(3)) { kill(pid, 0) == -1 && errno == ESRCH }
                try require(exited, "\(runtime) still owns a running subprocess after its input pipe closed (PID \(pid)).")
                if !isClaude { await workspace.connect(.managed) }
                let retried = try await send {
                    !draft.isSending && draft.text.isEmpty && workspace.liveTurns[session.id] == nil
                }
                try require(retried, draft.error ?? "The \(runtime) manual retry did not finish.")
                let retriedText = try String(contentsOf: accepted, encoding: .utf8)
                try require(retriedText == message, "The replacement runtime received the wrong draft.")
                print("\(runtime): \(midWrite ? "mid-write disconnect with two pending requests" : "closed reader"), child cleanup, draft preservation and exactly one manual retry passed.")
            }
        }
    }

    @MainActor
    static func verifySessionChat(directory: URL, historyOnly: Bool = false, live: Bool = false) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let executable = try requireValue(ProcessInfo.processInfo.environment["AGENTTRACTER_CODEX"],
                                          "The isolated chat test requires the fixture executable.")
        UserDefaults.standard.setVolatileDomain(["codexExecutable": executable],
                                                forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain) }
        let rpc = RPC()
        let cache = SessionCache(directory: directory.appending(path: "cache"))
        let claude = Session(id: "claude:chat-shell", title: "Claude Code shell fixture", cwd: directory.path)
        let claudeOlder = "Review the Claude export settings."
        let claudeNewer = "Verify those settings after reopening."
        var histories: [String: SessionCache.History] = [:]
        if historyOnly {
            let messages = try [claudeOlder, claudeNewer].enumerated().map { index, text in
                let sent = Date.now.addingTimeInterval(Double(index) - 10)
                var content: [JSONObject] = [["type": "text", "text": text]]
                if index == 1 { content.append(["type": "image", "name": "export-settings.png"]) }
                let item: JSONObject = ["id": "claude-prompt-\(index)", "type": "userMessage", "content": content]
                let activity = try requireValue(Activity(item: item, thread: claude.id, turn: "history",
                                                         started: sent, finished: sent), "Invalid Claude fixture message.")
                return try SessionCache.History.Item(activity)
            }
            histories[claude.id] = .init(activities: messages, turns: [], requests: [], diffs: [:], usage: nil,
                                         reviewTurns: [], version: nil, complete: true, includesPrompts: true)
        }
        try await cache.save(index: .init(sessions: [claude], selected: nil, lastRefreshed: nil),
                             histories: histories, removing: [])
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc, cache: cache)
        await workspace.restoreSavedData()
        guard workspace.executable == executable else {
            throw RPCError.rejected("The isolated chat test requires the fixture executable.")
        }
        defer { rpc.close() }
        await workspace.connect(.managed)
        let thread = "chat-fixture"
        try require(workspace.connected && workspace.sessions[thread] != nil, "The isolated transport did not connect.")
        await workspace.select(thread)
        func observed(_ text: String) -> Bool {
            workspace.activities(in: thread).contains { $0.kind == "userMessage" && $0.detail == text }
        }
        let draft = "Start the isolated verification"
        func sendFromWorkflow(_ text: String) async throws {
            if historyOnly || live {
                try await workspace.sendSessionChat(text, thread: thread, action: workspace.sessionChatAction(for: thread))
                return
            }
            let draft = SessionChatDraft.saved(in: workspace, thread: thread)
            // The message event can precede the RPC response that releases the send button.
            let ready = await wait(.seconds(3)) { draft.canSubmit }
            try require(ready, "The previous submission did not release the Workflow composer.")
            draft.edit(text)
            let window = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1200, height: 780), scheme: .dark)
            defer { window.close() }
            let editor = try requireValue(window.contentView.flatMap(messageEditor), "The idle or live composer was missing.")
            try require(window.makeFirstResponder(editor), "The Workflow composer could not receive focus.")
            let event = try requireValue(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36),
                "Could not construct Workflow send shortcut.")
            if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
            let sent = await wait(.seconds(3)) { draft.text.isEmpty && observed(text) && draft.canSubmit }
            try require(sent, draft.error ?? "The visible composer did not deliver the message.")
        }
        try require(workspace.sessionChatAction(for: thread) == .send, "The idle session should start a turn.")
        try await sendFromWorkflow(draft)
        let started = await wait(.seconds(3)) {
            observed(draft) && workspace.sessionChatAction(for: thread) == .steer("chat-live")
        }
        try require(started, "Codex did not confirm the new turn and its user message.")
        if live {
            func complete(_ item: JSONObject) {
                workspace.consume(["method": "item/completed", "params": [
                    "threadId": thread, "turnId": "chat-live", "item": item]])
            }
            complete(["type": "commandExecution", "id": "build", "command": "swift test --filter ExportTests",
                      "aggregatedOutput": "Test Suite 'ExportTests' passed.\nExecuted 8 tests, with 0 failures.",
                      "status": "completed", "exitCode": 0, "durationMs": 1840])
            complete(["type": "agentMessage", "id": "result",
                      "text": "All eight export tests passed. The export settings now survive a restart."])
            complete(["id": "live-question", "type": "agentMessage", "delivery": "async", "text": "Which build?",
                      "questions": [["title": "Which build?", "options": ["Debug", "Release"]]]])
            let request = try requireValue(workspace.pending.first { $0.item == "live-question" }, "Missing question.")
            var controls: [String: CGRect] = [:]
            WorkflowView.feedControlTarget = { controls[$0] = $1 }
            RequestDetails.sendAnswerTarget = { if $0 == request.id { controls["send"] = $1 } }
            defer {
                WorkflowView.feedControlTarget = nil
                RequestDetails.sendAnswerTarget = nil
            }
            WorkflowView.questionTarget = { id, frame in
                if id == request.id { controls["needs"] = frame }
            }
            WorkflowView.filterTarget = { controls["types"] = CGRect(origin: $0, size: .zero) }
            WorkflowView.typeTarget = { controls[$0.title] = $1 }
            WorkflowView.latestActivityTarget = { controls["latest"] = $0 }
            defer {
                WorkflowView.questionTarget = nil
                WorkflowView.latestActivityTarget = nil
                WorkflowView.filterTarget = nil
                WorkflowView.typeTarget = nil
            }
            let narrow = ProcessInfo.processInfo.environment["CODESHEPHERD_VERIFY_NARROW"] == "1"
            let defaults = UserDefaults(suiteName: "WorkflowProbe." + UUID().uuidString)!
            defaults.setVolatileDomain(["workflow.waterfallHeight": 150.0], forName: UserDefaults.argumentDomain)
            let window = makeRenderWindow(WorkView(workspace: workspace).defaultAppStorage(defaults),
                                          size: narrow ? CGSize(width: 1080, height: 730) : CGSize(width: 1420, height: 900),
                                          scheme: narrow ? .light : .dark)
            defer { window.close() }
            func click(_ key: String) async throws {
                let ready = await wait(.seconds(2)) { controls[key] != nil }
                try require(ready, "Missing control " + key)
                guard let frame = controls[key] else { return }
                try pressWorkflowControl(CGPoint(x: frame.midX, y: frame.midY), in: window)
                try await Task.sleep(for: .milliseconds(250))
            }
            try await Task.sleep(for: .milliseconds(500))
            let initialEditor = try requireValue(window.contentView.flatMap(messageEditor), "Missing composer.")
            try require(window.firstResponder === initialEditor, "Opening the session did not focus its composer.")
            try require(initialEditor.font?.pointSize == Theme.LiveActivity.readingSize, "Unexpected input font.")
            capture(window, path: directory.appending(path: "activity.png").path)
            try await click("types")
            try await click("Requests")
            try await click("Agent output")
            capture(window, path: directory.appending(path: "types.png").path)
            try await click("types")
            try require(controls["needs"] != nil, "Filtering hid the sidebar request entry.")
            capture(window, path: directory.appending(path: "tools.png").path)
            controls["Debug"] = nil
            try await click("needs")
            try require(workspace.selectedRequest == request.id, "Needs you selected another request.")
            try await click("Debug")
            capture(window, path: directory.appending(path: "inline.png").path)
            try await click("send")
            let resolved = await wait(.seconds(3)) {
                workspace.requests[request.id]?.resolvedByServer == true && !workspace.awaitingAcknowledgement.contains(request.id)
            }
            try require(resolved, workspace.error ?? "The filtered request was not acknowledged.")
            try await click("types")
            try await click("Requests")
            try await click("Agent output")
            try await click("types")
            try await click("build")
            try require(workspace.activity?.item == "build", "The command opened the wrong record.")
            capture(window, path: directory.appending(path: "output.png").path)
            workspace.clearInspectorSelection()
            complete(["type": "commandExecution", "id": "group-command", "command": "swift test",
                      "status": "completed", "exitCode": 0])
            complete(["type": "mcpToolCall", "id": "group-tool", "server": "fixture", "tool": "read",
                      "status": "completed"])
            let batch = "batch/" + thread + "/chat-live/group-command"
            try await click("latest")
            capture(window, path: directory.appending(path: "collapsed.png").path)
            func hook(_ index: Int, _ status: String) {
                let method = status == "running" ? "hook/started" : "hook/completed"
                let run: JSONObject = ["id": "burst-\(index)", "eventName": "preToolUse",
                                       "sourcePath": "/fixture/hooks.json", "status": status]
                workspace.consume(["method": method, "params": ["threadId": thread, "turnId": "chat-live", "run": run]])
            }
            for index in 0..<10 { hook(index, "running") }
            try await Task.sleep(for: .milliseconds(350))
            capture(window, path: directory.appending(path: "running-hooks.png").path)
            try require(!controls.keys.contains { $0.hasPrefix("hook:burst-") }, "Running hooks escaped the collapsed group.")
            try await click(batch)
            capture(window, path: directory.appending(path: "running-expanded.png").path)
            let expandedHook = await wait(.seconds(2)) { controls["hook:burst-0"] != nil }
            try require(expandedHook, "Expanding did not reveal the running hook. Batch: \(String(describing: controls[batch])), rendered: \(controls.keys.filter { $0.hasPrefix("hook:") })")
            try await click(batch)
            controls["hook:burst-5"] = nil
            for index in 0..<10 { hook(index, index == 5 ? "blocked" : "completed") }
            let failedVisible = await wait(.seconds(2)) { controls["hook:burst-5"] != nil }
            try require(failedVisible, "The failed hook stayed inside the collapsed group.")
            capture(window, path: directory.appending(path: "failed-hook.png").path)
            try await click(batch)
            capture(window, path: directory.appending(path: "expanded.png").path)
            try await click("group-tool")
            try require(workspace.activity?.item == "group-tool", "The grouped tool did not open its own record.")
            capture(window, path: directory.appending(path: "group.png").path)
            workspace.clearInspectorSelection()
            for n in 1...24 { complete(["type": "agentMessage", "id": "line-\(n)", "text": "Previous result \(n)"]) }
            complete(["id": "anchor", "type": "agentMessage", "delivery": "async", "text": "Which version?",
                      "questions": [["title": "Which version?", "options": ["Local", "Remote"]]]])
            complete(["type": "commandExecution", "id": "first", "command": "pwd", "exitCode": 0, "status": "completed"])
            complete(["type": "commandExecution", "id": "second", "command": "pwd", "exitCode": 0, "status": "completed"])
            func startCommand(_ id: String) {
                workspace.consume(["method": "item/started", "params": ["threadId": thread, "turnId": "chat-live",
                    "item": ["type": "commandExecution", "id": id, "command": "echo working", "status": "inProgress"]]])
            }
            startCommand("working")
            try await click("latest")
            try await Task.sleep(for: .milliseconds(300))
            let host = try requireValue(window.contentView, "Missing Workflow host.")
            let scrollState = workspace.sessionViewState(for: thread).value("/scroll/workflow-activity", initial: SessionScrollOffset())
            let clip = try requireValue(scrollState.current.viewport, "Missing activity viewport.")
            try require(clip.bounds.minY > 0, "The activity fixture must overflow.")
            capture(window, path: directory.appending(path: "question.png").path)
            func answerField(_ view: NSView) -> NSTextField? {
                if let field = view as? NSTextField, field.isEditable, field.placeholderString == "Your answer" { return field }
                return view.subviews.lazy.compactMap(answerField).first
            }
            let field = try requireValue(answerField(host), "Missing native answer field.")
            let restingY = field.convert(field.bounds, to: nil).minY
            complete(["type": "commandExecution", "id": "working", "command": "echo working", "exitCode": 0, "status": "completed"])
            try await Task.sleep(for: .milliseconds(300))
            let restingMovement = abs(field.convert(field.bounds, to: nil).minY - restingY)
            print("Movement without focus: \(restingMovement) pt")
            startCommand("typing")
            try await Task.sleep(for: .milliseconds(300))
            try require(window.makeFirstResponder(field), "Could not focus the inline answer.")
            try await Task.sleep(for: .milliseconds(180))
            let answer = try requireValue(window.firstResponder as? NSTextView, "Missing focused answer.")
            try require(answer.isFieldEditor, "The answer field did not receive focus.")
            answer.insertText("Keep this draft", replacementRange: answer.selectedRange())
            try await Task.sleep(for: .milliseconds(200))
            capture(window, path: directory.appending(path: "answer-before.png").path)
            let origin = field.convert(field.bounds, to: nil).minY
            var movement: CGFloat = 0
            for index in 0..<60 {
                if index == 0 || index == 40 {
                    complete(["type": "commandExecution", "id": index == 0 ? "typing" : "again",
                              "command": "echo working", "exitCode": 0, "status": "completed"])
                }
                if index == 20 { startCommand("again") }
                try await Task.sleep(for: .milliseconds(16))
                host.layoutSubtreeIfNeeded()
                let y = field.convert(field.bounds, to: nil).minY
                movement = max(movement, abs(y - origin))
                try require(window.firstResponder === answer && answer.string == "Keep this draft", "Lost answer or focus.")
            }
            capture(window, path: directory.appending(path: "answer-after.png").path)
            print("Peak question movement: \(movement) pt")
            try require(movement <= 0.5, "The question moved by \(movement) pt during command updates.")
            workspace.consume(["method": "thread/started", "params": ["thread": ["id": "focus-check", "name": "Focus check"]]])
            await workspace.select("focus-check")
            let focused = await wait(.seconds(2)) {
                guard let input = messageEditor(in: host) else { return false }
                return window.firstResponder === input
            }
            try require(focused, "Switching sessions did not focus the composer.")
            let input = try requireValue(messageEditor(in: host), "No composer after switch.")
            input.insertText("Keep the hooks collapsed and show me the next update.", replacementRange: input.selectedRange())
            try await Task.sleep(for: .milliseconds(200))
            capture(window, path: directory.appending(path: "typed.png").path)
            try require(input.string.hasPrefix("Keep the hooks"), "The newly focused composer did not accept typing.")
            try require(restingMovement <= 0.5, "The message moved when the unfocused command finished.")
            print("Verified activity types, sidebar reveal, inline acknowledgement and grouped tool selection.")
            return
        }
        let followup = "Keep the verification scoped"
        try await sendFromWorkflow(followup)
        let steered = await wait(.seconds(3)) { observed(followup) }
        try require(steered, "Codex did not confirm the message on the expected turn.")
        let prompts = workspace.activities(in: thread).filter { $0.detail == draft || $0.detail == followup }
        try require(prompts.count == 2 && prompts.allSatisfy { $0.isSteeredUserMessage == ($0.detail == followup) },
                    "Only the server-correlated steer message should receive the badge.")
        if historyOnly {
            try await verifyComposerHistory(workspace, codex: thread, claude: claude.id,
                                            codexMessages: (draft, followup), claudeMessages: (claudeOlder, claudeNewer),
                                            directory: directory)
            return
        }
        try await verifyChatComposer(workspace: workspace, thread: thread, directory: directory)
        var scrollFailure: (any Error)?
        do { try await verifyChatScrolling(directory: directory) }
        catch {
            scrollFailure = error
            print(error.localizedDescription)
        }
        try await verifyWorkbenchTyping(workspace, thread: thread, directory: directory)
        try await verifySessionSwitching(workspace, thread: thread, directory: directory)
        try await verifyConversationShell(workspace, threads: [thread, claude.id], cache: cache, directory: directory)
        await workspace.select(thread)
        func question(_ id: String, options: [String] = ["Debug", "Release"]) throws -> HumanRequest {
            workspace.consume(["method": "item/completed", "params": ["threadId": thread, "turnId": "chat-live",
                "item": ["id": id, "type": "agentMessage", "delivery": "async", "text": "Which build?",
                         "questions": [["title": "Which build?", "options": options]]]]])
            return try requireValue(workspace.pending.first(where: { $0.item == id }), "The async question did not reach Needs you.")
        }
        func confirmAnswer(_ request: HumanRequest) async throws {
            let received = await wait(.seconds(3)) {
                workspace.requests[request.id]?.resolvedByServer == true && !workspace.awaitingAcknowledgement.contains(request.id)
            }
            try require(received, workspace.error ?? "The fixture did not confirm the exact question reply.")
        }
        let runningQuestion = try question("live-question", options: [])
        var questionFrames: [String: CGRect] = [:]
        var sendAnswerFrame: CGRect?
        RequestDetails.sendAnswerTarget = { id, frame in
            if id == runningQuestion.id { sendAnswerFrame = frame }
        }
        WorkflowView.questionTarget = { questionFrames[$0] = $1 }
        defer {
            WorkflowView.questionTarget = nil
            RequestDetails.sendAnswerTarget = nil
        }
        let window = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1500, height: 800), scheme: .dark)
        defer { window.close() }
        let toolbarReady = await wait(.seconds(2)) { questionFrames[runningQuestion.id] != nil }
        try require(toolbarReady, "The pending question did not appear in the sidebar.")
        let frame = try requireValue(questionFrames[runningQuestion.id], "Missing question entry in Live activity.")
        let host = try requireValue(window.contentView, "Missing native host.")
        // Other offscreen windows can still publish global toolbar frames. Measure this window directly.
        let initialWidth = try requireValue(activityViewport(in: host)?.bounds.width, "Missing activity viewport.")
        func fullWidth() -> Bool {
            host.layoutSubtreeIfNeeded()
            return abs((activityViewport(in: host)?.bounds.width ?? 0) - initialWidth) < 2
        }
        let draftState = workspace.sessionViewState(for: thread)
            .value("workflow.draft", initial: SessionChatDraft()).current
        draftState.edit("Draft preserved while answering")
        let draftRendered = await wait(.seconds(2)) {
            host.layoutSubtreeIfNeeded()
            return messageEditor(in: host)?.string == "Draft preserved while answering"
        }
        try require(draftRendered, "The draft was not visible before opening the question.")
        let previousReveal = workspace.workflowReveal
        try pressWorkflowControl(CGPoint(x: frame.midX, y: frame.midY), in: window)
        func answerField(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.placeholderString == "Your answer" { return field }
            return view.subviews.lazy.compactMap { answerField(in: $0) }.first
        }
        let inlineOpened = await wait(.seconds(2)) {
            workspace.page == .work && workspace.selectedRequest == runningQuestion.id &&
                fullWidth() && sendAnswerFrame != nil && answerField(in: host) != nil
        }
        try require(inlineOpened, "Live activity did not reveal the exact inline question at full width.")
        try require(workspace.workflowReveal == previousReveal, "Opening a question unexpectedly moved the timeline.")
        try require(messageEditor(in: host)?.string == "Draft preserved while answering",
                    "Opening the inline question hid the composer or lost its draft.")
        await workspace.select("second-session")
        let switched = await wait(.seconds(2)) {
            host.layoutSubtreeIfNeeded()
            return workspace.selectedSession == "second-session" && activityViewport(in: host) == nil
        }
        try require(switched, "The original answer field remained visible in the second session.")
        await workspace.select(thread)
        let questionRestored = await wait(.seconds(2)) {
            workspace.selectedRequest == runningQuestion.id && fullWidth() && answerField(in: host) != nil
        }
        try require(questionRestored, "Returning to the original session did not restore its inline question.")
        capture(window, path: directory.appending(path: "Async-Question.png").path)
        questionFrames.removeAll()
        let field = try requireValue(answerField(in: host), "Missing the native answer field.")
        try require(window.makeFirstResponder(field), "Could not focus the answer field.")
        for character in "Debug" {
            let key = String(character)
            let event = try requireValue(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0),
                "Could not create keyboard input for the answer field.")
            window.sendEvent(event)
        }
        try require(field.currentEditor()?.string == "Debug", "The answer field did not receive the typed answer.")
        let commandReturn = try requireValue(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36),
            "Could not create the shortcut while answering.")
        if !window.performKeyEquivalent(with: commandReturn) { window.sendEvent(commandReturn) }
        await Task.yield()
        try require(draftState.text == "Draft preserved while answering" && !observed(draftState.text),
                    "Command+Return in the answer field sent the conversation draft.")
        _ = window.makeFirstResponder(nil)
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        capture(window, path: directory.appending(path: "Async-Question-Ready-to-Send.png").path)
        let sendFrame = try requireValue(sendAnswerFrame, "Missing the Send answer button.")
        workspace.error = nil
        let fieldFrame = field.convert(field.bounds, to: nil)
        // The inline action is trailing-aligned below this field. A global frame can
        // come from another session window, so use its size and this field’s local position.
        let location = CGPoint(x: fieldFrame.maxX - sendFrame.width / 2, y: fieldFrame.minY - sendFrame.height / 2 - 5)
        let target = try requireValue(host.hitTest(location), "No view at the Send answer button.")
        try require(!(target is NSTextField), "The answer button overlapped the text field.")
        try pressWorkflowControl(CGPoint(x: location.x, y: window.frame.height - location.y), in: window)
        let submitted = await wait(.seconds(1)) {
            workspace.awaitingAcknowledgement.contains(runningQuestion.id)
                || workspace.requests[runningQuestion.id]?.finished != nil
        }
        try require(submitted, "The offscreen click did not activate Send answer. Field: \(fieldFrame), measured control: \(sendFrame), click: \(location), target: \(type(of: target)).")
        try await confirmAnswer(runningQuestion)
        print("Typed an answer in the native panel, pressed Send answer, and confirmed the same-turn reply.")
        workspace.clearInspectorSelection()
        let inspectorClosed = await wait(.seconds(2)) {
            host.layoutSubtreeIfNeeded()
            return workspace.selectedRequest == nil && fullWidth()
        }
        try require(inspectorClosed, "The completed question did not close before the idle check.")
        let idleQuestion = try question("idle-question")
        workspace.consume(["method": "turn/completed", "params": ["threadId": thread,
                           "turn": ["id": "chat-live", "status": "completed"]]])
        do {
            try await workspace.sendSessionChat("Do not send this", thread: thread, action: .steer("chat-live"))
            throw RPCError.rejected("A stale steer was incorrectly accepted.")
        } catch RPCError.rejected(let detail) {
            try require(detail.contains("session changed"), detail)
        }
        let linkVisible = await wait(.seconds(2)) {
            host.layoutSubtreeIfNeeded()
            return questionFrames[idleQuestion.id] != nil && workspace.liveTurns[thread] == nil
        }
        try require(linkVisible, "The idle session lost the pending question entry.")
        capture(window, path: directory.appending(path: "Idle-Question-Entry.png").path)
        let idleFrame = try requireValue(questionFrames[idleQuestion.id], "Missing idle question entry.")
        try pressWorkflowControl(CGPoint(x: idleFrame.minX + 35, y: idleFrame.midY), in: window)
        let idleOpened = await wait(.seconds(2)) { workspace.selectedRequest == idleQuestion.id }
        try require(idleOpened, "The idle question selected a different request.")
        let idleID = try requireValue(idleQuestion.questions.first?.string("id"), "The question has no reply ID.")
        try require(workspace.reply(idleQuestion, result: idleQuestion.response(answers: [idleID: "Debug"])),
                    "The idle question was not ready to answer.")
        try await confirmAnswer(idleQuestion)
        try await verifySessionFavorite(workspace, second: claude.id, cache: cache, directory: directory)
        if let scrollFailure { throw scrollFailure }
        puts("Verified async question placement, exact turn/steer, and turn/start after the original turn finished.")
        print("Session chat transport verified turn/start, exact turn/steer and stale-turn rejection.")
    }

    @MainActor
    private static func verifyComposerHistory(_ workspace: Workspace, codex: String, claude: String,
                                              codexMessages: (older: String, newer: String),
                                              claudeMessages: (older: String, newer: String), directory: URL) async throws {
        func addUnsent(_ status: String) {
            let content: [JSONObject] = [["type": "text", "text": "Not yet sent: \(status)"]]
            workspace.consume(["method": "item/completed", "params": ["threadId": codex, "turnId": "recall-fixture",
                "item": ["id": status, "type": "userMessage", "status": status, "content": content]]])
        }
        addUnsent("pending")
        addUnsent("queued")

        for (thread, messages) in [(codex, codexMessages), (claude, claudeMessages)] {
            await workspace.select(thread)
            let (older, newer) = messages
            try require(workspace.sentMessageHistory(in: thread).prefix(2).elementsEqual([newer, older]),
                        "The history fixture did not load the expected sent messages for \(thread).")
            let window = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1200, height: 780), scheme: .dark)
            defer { window.close() }
            window.setFrameOrigin(CGPoint(x: -10_000, y: -10_000))
            window.orderBack(nil)
            // SwiftUI installs the editor's AppKit monitor after the offscreen window mounts.
            try await Task.sleep(for: .milliseconds(250))
            let draft = SessionChatDraft.saved(in: workspace, thread: thread)
            let originalCount = workspace.activities(in: thread).count
            let originalTurn = workspace.liveTurns[thread]
            let editor = try requireValue(window.contentView.flatMap(messageEditor), "Missing history composer editor.")
            try require(window.makeFirstResponder(editor), "The history composer did not take focus.")
            try require(window.windowNumber > 0, "The history composer window is not registered with AppKit.")
            func press(_ character: String, code: UInt16) throws {
                let event = try requireValue(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code),
                    "Could not construct a history key event.")
                NSApp.sendEvent(event)
            }
            func arrow(_ up: Bool, expects text: String) async throws {
                try press(up ? "\u{F700}" : "\u{F701}", code: up ? 126 : 125)
                let updated = await wait(.seconds(2)) { draft.text == text && editor.string == text }
                try require(updated, "Expected \(text.debugDescription) after \(up ? "Up" : "Down"); found \(editor.string.debugDescription).")
            }
            try await arrow(false, expects: "")
            if thread == codex { capture(window, path: directory.appending(path: "Message-Empty.png").path) }
            try await arrow(true, expects: newer)
            try await arrow(true, expects: older)
            if thread == codex { capture(window, path: directory.appending(path: "Message-Up.png").path) }
            if thread == claude { try await arrow(true, expects: older) }
            try await arrow(false, expects: newer)
            if thread == codex { capture(window, path: directory.appending(path: "Message-Down.png").path) }
            try await arrow(false, expects: "")
            if thread == claude { capture(window, path: directory.appending(path: "Message-Down-To-Empty.png").path) }
            try await arrow(true, expects: newer)
            let edited = "First line\nEdited second line"
            editor.insertText(edited, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            let editedInDraft = await wait(.seconds(2)) { draft.text == edited }
            try require(editedInDraft, "The recalled message could not be edited.")
            let caret = editor.selectedRange().location
            do {
                // The app is inactive. Route keys that pass the production monitor back to this window.
                let forward = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    guard event.window === window else { return event }
                    window.sendEvent(event)
                    return nil
                }
                defer { if let forward { NSEvent.removeMonitor(forward) } }
                try await arrow(true, expects: edited)
                try require(editor.selectedRange().location < caret, "Up did not move the native caret after editing.")
                try await arrow(false, expects: edited)
                try require(editor.selectedRange().location == caret, "Down did not move the native caret after editing.")
            }

            if thread == codex {
                let skills = try await workspace.codexSlashSkills(cwd: workspace.sessions[thread]?.cwd ?? "")
                try require(skills.map(\.name) == ["verify-export"], "The slash menu probe needs both Goal and a skill.")
                editor.insertText("/", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                let slash = await wait(.seconds(2)) { draft.text == "/" }
                try require(slash, "The slash command did not reach the draft.")
                for up in [true, false] {
                    try await arrow(up, expects: "/")
                    try press("\t", code: 48)
                    let completed = await wait(.seconds(2)) { draft.text == "/verify-export " }
                    try require(completed, "An arrow key did not move the selection in the slash menu.")
                    editor.insertText("/", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                    await Task.yield()
                }
            }
            try require(!draft.isSending && draft.error == nil && workspace.liveTurns[thread] == originalTurn &&
                        workspace.activities(in: thread).count == originalCount,
                        "Recall triggered a send or changed the session history.")
            puts("\(thread): native Up/Down, editable recall, caret movement and zero sends passed.")
        }
    }

    @MainActor
    private static func verifyComposerPathCompletion(directory: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Foundation returns directory entries using the physical path, even when the fixture root is an alias.
        let canonicalRoot = try requireValue(realpath(directory.path, nil), "Could not resolve the fixture directory.")
        let project = URL(fileURLWithPath: String(cString: canonicalRoot), isDirectory: true).appending(path: "fixture-project")
        free(canonicalRoot)
        let folder = project.appending(path: "abc")
        let nested = folder.appending(path: "read me.txt")
        let rootFile = project.appending(path: "archive.txt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: nested)
        try Data().write(to: rootFile)
        let draft = SessionChatDraft("")
        var sends = 0
        let defaults = try requireValue(UserDefaults(suiteName: "CodeShepherd.PathProbe." + UUID().uuidString),
                                        "Could not isolate composer preferences.")
        let enterSends = CommandPaletteShortcutSettings.enterSendsChatKey
        defaults.set(true, forKey: enterSends)
        defer { defaults.removeObject(forKey: enterSends) }
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: nil)
        for newSession in [true, false] {
            let window = if newSession {
                makeRenderWindow(NewSessionSheet(workspace: workspace, directory: .constant(project.path),
                                                 claudeGatewaysOverride: []),
                                 size: CGSize(width: 720, height: 520))
            } else {
                makeRenderWindow(VStack {
                    Spacer()
                    SessionChatComposer(action: .send, draft: draft, shellDirectory: project.path,
                                        slashContext: nil, focusRequest: UUID(), send: { sends += 1 })
                }.padding().defaultAppStorage(defaults), size: CGSize(width: 720, height: 300))
            }
            defer { window.close() }
            window.setFrameOrigin(CGPoint(x: -10_000, y: -10_000))
            window.orderBack(nil)
            let editor = try requireValue(window.contentView.flatMap(messageEditor), "Missing composer editor.")
            try require(window.windowNumber > 0 && window.makeFirstResponder(editor),
                        "The composer did not take native focus.")
            let name = newSession ? "New-Session" : "Message"
            let replacementDisabled = await wait(.seconds(2)) { !editor.isAutomaticTextReplacementEnabled }
            try require(replacementDisabled, "\(name) allows automatic system text replacement.")
            func edit(_ value: String, caret: Int? = nil) async throws {
                editor.insertText(value, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                if let caret { editor.setSelectedRange(NSRange(location: caret, length: 0)) }
                try await Task.sleep(for: .milliseconds(250))
            }
            func press(_ text: String, code: UInt16, expecting expected: String) async throws {
                let event = try requireValue(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code),
                    "Could not construct a composer key event.")
                NSApp.sendEvent(event)
                let inserted = await wait(.seconds(2)) { editor.string == expected }
                try require(inserted, "\(name): expected \(expected.debugDescription), found \(editor.string.debugDescription).")
            }
            try await edit("hold")
            let space = try requireValue(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49),
                "Could not construct a space key event.")
            editor.keyDown(with: space)
            try await Task.sleep(for: .milliseconds(250))
            try require(editor.string == "hold ", "\(name) changed literal input to \(editor.string.debugDescription).")
            try await edit("@a")
            capture(window, path: directory.appending(path: "\(name)-Path-Candidates.png").path)
            try await press("\r", code: 36, expecting: folder.path + " ")
            try await edit("@a")
            try await press("\u{F701}", code: 125, expecting: "@a")
            try await press("\r", code: 36, expecting: rootFile.path + " ")
            try await edit("@a")
            try await press("\t", code: 48, expecting: "@abc/")
            try await Task.sleep(for: .milliseconds(250))
            capture(window, path: directory.appending(path: "\(name)-Nested-Paths.png").path)
            try await press("\t", code: 48, expecting: nested.path + " ")
            try await edit("@abc")
            let viewport = try requireValue(editor.enclosingScrollView, "Missing native editor viewport.")
            let host = try requireValue(window.contentView, "Missing native composer host.")
            let frame = viewport.convert(viewport.bounds, to: nil)
            let menu = Theme.SlashCompletion.self
            let rowCenter = menu.menuInset + menu.rowHeight / 2
            let y = host.bounds.height - frame.maxY + (newSession ? menu.editorLineHeight + rowCenter : -(menu.gap + rowCenter))
            try Self.press(window, fromTopLeft: CGPoint(x: frame.minX + 40, y: y))
            let clicked = await wait(.seconds(2)) { editor.string == folder.path + " " }
            try require(clicked, "\(name): clicking abc/ did not insert the directory path.")
            try await edit("Review @archXYZ please", caret: "Review @arch".utf16.count)
            let expected = "Review \(rootFile.path) please"
            try await press("\r", code: 36, expecting: expected)
            if !newSession {
                try require(draft.text == expected, "The completed path did not reach the editable draft.")
            } else {
                try await edit("/g")
                try await press("\t", code: 48, expecting: "/goal ")
            }
            try require(sends == 0 && !workspace.startingSession && workspace.liveTurns.isEmpty,
                        "Choosing a path sent a message.")
        }
        puts("Verified project paths through both native composers: prefix, directory traversal, file names with spaces and caret-only replacement.")
    }

    @MainActor
    private static func verifyNewSessionRecall(directory: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let cache = SessionCache(directory: directory.appending(path: "cache"))
        let date = Date.now
        let newerPrompt = "Newest opening.\nKeep the whole second line."
        let olderPrompt = "Older opening.\nKeep its second line too."
        var newer = Session(id: "newer", title: "Renamed", cwd: directory.path)
        newer.created = date.addingTimeInterval(-40)
        newer.updated = newer.created
        var older = Session(id: "claude:older", title: "Another title", cwd: directory.path)
        older.created = date.addingTimeInterval(-90)
        older.updated = date
        let child = Session(id: "child", title: "Child", cwd: directory.path, parent: newer.id)
        func history(_ session: Session, opening: String) throws -> SessionCache.History {
            let items = try [opening, "Follow-up that must never be recalled"].enumerated().map { index, text in
                let sent = date.addingTimeInterval(Double(index))
                let item: JSONObject = ["id": "message-\(index)", "type": "userMessage",
                                        "content": [["type": "text", "text": text]]]
                let activity = try requireValue(Activity(item: item, thread: session.id, turn: "turn-\(index)",
                                                         started: sent, finished: sent), "Invalid fixture message.")
                return try SessionCache.History.Item(activity)
            }
            return .init(activities: items, turns: [], requests: [], diffs: [:], usage: nil, reviewTurns: [],
                         version: nil, complete: true, includesPrompts: true)
        }
        try await cache.save(index: .init(sessions: [older, newer, child], selected: nil, lastRefreshed: nil),
                             histories: [newer.id: try history(newer, opening: newerPrompt),
                                         older.id: try history(older, opening: olderPrompt),
                                         child.id: try history(child, opening: "Child prompt")], removing: [])
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        await workspace.restoreSavedData()
        try require(workspace.sessionsForOpeningPromptRecall().map(\.id) == [newer.id, older.id],
                    "The fixture did not sort root sessions by creation.")
        let savedOpening = await workspace.openingPrompt(for: newer)
        try require(savedOpening == newerPrompt, "The saved history did not supply the opening prompt.")
        let window = makeRenderWindow(NewSessionSheet(workspace: workspace, directory: .constant(directory.path),
                                                     claudeGatewaysOverride: []),
                                      size: CGSize(width: 720, height: 520))
        defer { window.close() }
        window.setFrameOrigin(CGPoint(x: -10_000, y: -10_000))
        window.orderBack(nil)
        let editor = try requireValue(window.contentView.flatMap(messageEditor), "Missing New Session editor.")
        try require(window.windowNumber > 0 && window.makeFirstResponder(editor), "The prompt window could not receive keyboard events.")
        try await Task.sleep(for: .milliseconds(250))
        capture(window, path: directory.appending(path: "New-Session-Empty.png").path)
        func arrow(_ up: Bool, expects text: String) async throws {
            let key = up ? "\u{F700}" : "\u{F701}"
            let event = try requireValue(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: up ? 126 : 125),
                "Could not make an arrow event.")
            NSApp.sendEvent(event)
            let updated = await wait(.seconds(3)) { editor.string == text }
            try require(updated, "Expected \(text.debugDescription); found \(editor.string.debugDescription).")
        }
        try await arrow(true, expects: newerPrompt)
        capture(window, path: directory.appending(path: "New-Session-Recalled.png").path)
        try await arrow(true, expects: olderPrompt)
        try await arrow(true, expects: olderPrompt)
        try await arrow(false, expects: newerPrompt)
        try await arrow(false, expects: "")
        try await arrow(true, expects: newerPrompt)
        let edited = "Opening line\nMy edit"
        editor.insertText(edited, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        let caret = editor.selectedRange().location
        let forward = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window === window else { return event }
            window.sendEvent(event)
            return nil
        }
        defer { if let forward { NSEvent.removeMonitor(forward) } }
        try await arrow(true, expects: edited)
        try require(editor.selectedRange().location < caret, "Up did not move the native caret after editing.")
        try await arrow(false, expects: edited)
        try require(editor.selectedRange().location == caret, "Down did not move the native caret after editing.")
        try require(workspace.selectedSession == nil && !workspace.startingSession && workspace.liveTurns.isEmpty,
                    "Recall started a session or turn.")
        print("Verified native New Session arrows, full opening prompts from Codex and Claude cache, editing and zero submissions.")
        if let executable = ProcessInfo.processInfo.environment["AGENTTRACTER_CODEX"] {
            UserDefaults.standard.setVolatileDomain(["codexExecutable": executable], forName: UserDefaults.argumentDomain)
            defer { UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain) }
            let rpc = RPC()
            defer { rpc.close() }
            let connected = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc, cache: nil)
            await connected.connect(.managed)
            let remote = try requireValue(connected.sessions["chat-fixture"], "The App Server fixture did not connect.")
            let prompt = await connected.openingPrompt(for: remote)
            try require(prompt == "Check that export settings are preserved." && connected.activities(in: remote.id).isEmpty,
                        "Opening recall from App Server loaded timeline history or returned the wrong prompt.")
            print("Verified an unopened Codex session through its oldest App Server turn.")
        }
    }

    @MainActor
    private static func verifySessionFavorite(_ workspace: Workspace, second: String,
                                              cache: SessionCache, directory: URL) async throws {
        let originalOrder = workspace.workbenchTasks.map(\.session.id)
        try require(originalOrder.first != second && originalOrder.contains(second), "Missing favorite order control.")
        let selected = workspace.selectedSession
        await workspace.setSessionFavorite(true, for: second)
        try require(workspace.workbenchTasks.first?.session.id == second &&
                    workspace.workbenchTasks.dropFirst().map(\.session.id) == originalOrder.filter { $0 != second } &&
                    workspace.selectedSession == selected, "Favoriting must move only the chosen row to the top.")
        await workspace.flushCache()
        let reopened = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        await reopened.restoreSavedData()
        try require(reopened.favoriteSessions == [second] && reopened.workbenchTasks.first?.session.id == second,
                    "The favorite did not survive reopening.")

        let window = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1300, height: 750), scheme: .dark)
        defer { window.close() }
        await Task.yield()
        capture(window, path: directory.appending(path: "Favorite-Session.png").path)
        await workspace.setSessionFavorite(false, for: second)
        try require(workspace.workbenchTasks.map(\.session.id) == originalOrder,
                    "Removing the favorite did not restore the original order.")
        await workspace.flushCache()
        let saved = try await cache.index()
        try require(saved?.favorites?.isEmpty == true, "The removed favorite remained in the saved index.")
        puts("Favorite sessions moved to the top, persisted across reopening and returned to their prior sort on removal.")
    }

    @MainActor
    private static func verifyConversationShell(_ workspace: Workspace, threads: [String],
                                                cache: SessionCache, directory: URL) async throws {
        for (thread, platform) in zip(threads, [AgentPlatform.codex, .claudeCode]) {
            let session = try requireValue(workspace.sessions[thread], "Missing shell fixture session.")
            try require(session.platform == platform, "The shell fixture used the wrong runtime.")
            let originalTurn = workspace.liveTurns[thread]
            let originalCount = workspace.activities(in: thread).count
            try await workspace.sendSessionChat("!pwd; printf 'shell stdout\\n'; printf 'shell stderr\\n' >&2; exit 7",
                                                thread: thread, action: workspace.sessionChatAction(for: thread))
            let command = try requireValue(workspace.chatShellCommands[thread]?.last, "Missing shell transcript.")
            let result = try requireValue(command.result, command.launchError ?? "Shell did not finish.")
            let expected = URL(fileURLWithPath: session.cwd, isDirectory: true).resolvingSymlinksInPath().path
            try require(result.exitStatus == 7 && result.output == expected + "\nshell stdout\nshell stderr\n",
                        "The shell working folder, output, or exit status did not match. Expected \(expected), got \(result.output.debugDescription) with exit \(result.exitStatus).")
            try require(workspace.liveTurns[thread] == originalTurn && workspace.activities(in: thread).count == originalCount,
                        "Shell output or command text appeared in agent history.")
            let reopened = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
            try await reopened.loadChatShellCommands(for: thread)
            try require(reopened.chatShellCommands[thread]?.last?.result?.output == result.output,
                        "The shell output was absent after reopening.")

            await workspace.select(thread)
            var shellRow: CGPoint?
            var openedShell: SessionShellCommand?
            WorkflowView.liveActivityTarget = (command.id.uuidString, { shellRow = $0 })
            WorkView.shellInspectorTarget = { openedShell = $0 }
            let window = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1200, height: 780), scheme: .dark)
            defer { window.close(); WorkflowView.liveActivityTarget = nil; WorkView.shellInspectorTarget = nil }
            let host = try requireValue(window.contentView, "Missing shell workflow host.")
            let ready = await wait(.seconds(2)) { activityViewport(in: host) != nil }
            try require(ready, "The shell feed was missing.")
            let scroll = try requireValue(activityViewport(in: host), "Missing shell activity viewport.")
            // Restoration can run after the first layout. A cached geometry
            // callback alone does not mean the command is still inside the clip.
            let clip = scroll.contentView
            func rowVisible() -> Bool {
                guard let shellRow else { return false }
                let point = CGPoint(x: shellRow.x, y: window.frame.height - shellRow.y)
                return clip.convert(clip.bounds, to: nil).contains(point)
            }
            try await Task.sleep(for: .milliseconds(200))
            let rendered = await wait(.seconds(3)) {
                host.layoutSubtreeIfNeeded()
                if rowVisible(), let document = scroll.documentView,
                   document.bounds.maxY - clip.bounds.maxY < 4 { return true }
                guard let document = scroll.documentView else { return false }
                clip.scroll(to: CGPoint(x: 0, y: max(0, document.bounds.maxY - clip.bounds.height)))
                scroll.reflectScrolledClipView(clip)
                return false
            }
            capture(window, path: directory.appending(path: "Shell-" + platform.rawValue + ".png").path)
            try require(rendered && rowVisible(), "The saved shell command was not visible after restoration.")
            try pressSessionRow(shellRow, in: window)
            let detailsVisible = await wait(.seconds(2)) {
                openedShell?.id == command.id && openedShell?.result?.output == result.output
            }
            try require(detailsVisible, "The shell row did not open its output.")
            capture(window, path: directory.appending(path: "Shell-Output-" + platform.rawValue + ".png").path)
        }
        puts("Both conversation runtimes ran local shell commands, captured stdout and stderr, and restored results.")
    }

    @MainActor
    private static func verifyOpenSessionTabs(in directory: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        func open(_ id: String, _ title: String) async {
            workspace.consume(["method": "thread/started", "params": [
                "thread": ["id": id, "name": title, "cwd": "/fixture"]
            ]])
            await workspace.select(id)
            workspace.pane = .changes
        }
        await open("a", "API audit")
        await open("b", "Long session")
        await open("c", "Build logs and release verification for macOS")
        await workspace.select("b")
        SessionChatDraft.saved(in: workspace, thread: "b").edit("Unsent")
        var frames: [String: CGRect] = [:]
        WorkView.openTabTarget = { frames[$0] = $1 }
        let size = CGSize(width: 1100, height: 650)
        func verifyTitleBarClicks() async throws {
            // Match WindowGroup: the content view extends behind the title bar. A plain
            // titled window masks clicks swallowed by the tab strip's scroll view.
            let window = ProbeWindow(contentRect: CGRect(origin: .zero, size: size),
                                     styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            let host = NSHostingView(rootView: WorkView(workspace: workspace))
            window.contentView = host
            defer { window.close(); WorkView.openTabTarget = nil }
            window.setFrameOrigin(CGPoint(x: -10_000, y: -10_000))
            window.orderBack(nil)
            let ready = await wait(.seconds(3)) { frames.count == 3 }
            try require(ready, "Session tabs did not mount.")
            try require(host.bounds.height > window.contentLayoutRect.height, "Missing title bar inset.")
            capture(window, path: directory.appending(path: "titlebar.png").path)
            let first = try requireValue(frames["a"], "First tab missing.")
            // Exercise the label, padding and the space above/below the close button.
            let closeCenter = first.maxX - Theme.SessionTabs.inset - Theme.SessionTabs.closeSize / 2
            let targets = [
                CGPoint(x: first.midX, y: first.midY),
                CGPoint(x: first.maxX - 3, y: first.midY),
                CGPoint(x: first.minX + 3, y: first.midY),
                CGPoint(x: closeCenter, y: first.minY + 3),
                CGPoint(x: closeCenter, y: first.maxY - 3)
            ]
            for point in targets {
                workspace.activateSessionTab("b")
                window.contentView?.layoutSubtreeIfNeeded()
                try pressSessionRow(point, in: window)
                let clicked = await wait(.seconds(2)) { workspace.selectedSession == "a" }
                try require(clicked && workspace.openSessionIDs == ["a", "b", "c"],
                            "Tab \(first) did not activate at \(point), selected \(workspace.selectedSession ?? "none").")
                print("Tab activated at", point)
            }
            print("Verified all five title bar hit targets.")
        }
        try await verifyTitleBarClicks()
        frames.removeAll()
        WorkView.openTabTarget = { frames[$0] = $1 }
        let window = makeRenderWindow(WorkView(workspace: workspace), size: size, scheme: .dark)
        defer { window.close(); WorkView.openTabTarget = nil }
        window.setFrameOrigin(CGPoint(x: -10_000, y: -10_000))
        window.orderBack(nil)
        let ready = await wait(.seconds(3)) { frames.count == 3 }
        try require(ready, "Session tabs did not mount.")
        let first = try requireValue(frames["a"], "First tab missing.")
        func key(backward: Bool, expected: String) async throws {
            let event = try requireValue(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: backward ? [.control, .shift] : .control, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t",
                isARepeat: false, keyCode: 48), "Cannot construct Control+Tab.")
            NSApp.sendEvent(event)
            let switched = await wait(.seconds(2)) { workspace.selectedSession == expected }
            try require(switched, "Control+Tab expected \(expected), got \(workspace.selectedSession ?? "none").")
        }
        try await key(backward: true, expected: "c")
        try await key(backward: false, expected: "a")
        try await key(backward: false, expected: "b")
        window.contentView?.layoutSubtreeIfNeeded()
        capture(window, path: directory.appending(path: "tabs.png").path)
        let middle = try requireValue(frames["b"], "Middle tab missing.")
        let closeX = middle.maxX - Theme.SessionTabs.inset - Theme.SessionTabs.closeSize / 2
        try pressSessionRow(CGPoint(x: closeX, y: middle.midY), in: window)
        let closed = await wait(.seconds(2)) { workspace.openSessionIDs == ["a", "c"] }
        try require(closed && workspace.selectedSession == "c", "Close did not select the next tab.")
        await workspace.select("b")
        try require(SessionChatDraft.saved(in: workspace, thread: "b").text == "Unsent", "Lost draft.")
        for i in 1...8 { await open("extra-\(i)", "Additional session \(i)") }
        let visible = await wait(.seconds(3)) {
            guard let frame = frames["extra-8"] else { return false }
            return frame.maxX <= size.width + 1 && frame.minX >= first.minX - 1
        }
        capture(window, path: directory.appending(path: "overflow.png").path)
        try require(visible, "The newest selected tab was outside the viewport.")
        try await key(backward: false, expected: "a")
        let returned = await wait(.seconds(3)) { (frames["a"]?.minX ?? 0) >= first.minX - 1 }
        capture(window, path: directory.appending(path: "wrapped.png").path)
        print("First tab x before and after wrap:", first.minX, frames["a"]?.minX ?? -1)
        try require(returned, "Wrapped selection did not restore the first tab inset.")
        print("Verified opening order, click, both shortcuts, wrap, close, draft recovery and overflow.")
    }

    @MainActor
    private static func verifySessionSwitching(_ workspace: Workspace, thread: String, directory: URL) async throws {
        let other = "second-session"
        workspace.consume(["method": "thread/started", "params": ["thread": ["id": other, "name": "Second session"]]])
        workspace.consume(["method": "turn/completed", "params": [
            "threadId": other, "turn": ["id": "second-completion", "status": "completed"]
        ]])
        // The preceding typing probe deliberately scrolled into history. This probe checks
        // the default before a manual override, then verifies restoration after scrolling.
        let state = workspace.sessionViewState(for: thread)
        state.value("/workflow.follow", initial: Bool?.none).current = nil
        state.value("/workflow.activity.follow", initial: true).current = true
        let defaults = try requireValue(UserDefaults(suiteName: "CodeShepherd.SessionProbe." + UUID().uuidString),
                                        "Could not isolate Workflow preferences.")
        let key = WorkflowSettingsView.followLiveKey
        defer { defaults.removeObject(forKey: key) }
        var row: CGPoint?
        var filters: CGPoint?
        var tabs: [Workspace.Pane: CGRect] = [:]
        WorkView.sessionRowTarget = (other, { row = $0 })
        WorkflowView.filterTarget = { filters = $0 }
        WorkView.sessionTabTarget = { tabs[$0] = $1 }
        defer {
            WorkView.sessionRowTarget = nil
            WorkflowView.filterTarget = nil
            WorkView.sessionTabTarget = nil
        }
        let size = CGSize(width: 1360, height: 800)
        let view = WorkView(workspace: workspace).defaultAppStorage(defaults)
        let window = makeRenderWindow(view, size: size, scheme: .dark)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let ready = await wait(.seconds(3)) { row != nil && filters != nil }
        try require(ready && workspace.unreadSessions.contains(other), "The unread session or running Workflow did not render.")
        capture(window, path: directory.appending(path: "Follow-Live-and-Unread.png").path)

        let host = try requireValue(window.contentView, "Missing Workbench host.")
        let filter = try requireValue(filters, "Missing Workflow toolbar.")
        let inset = window.frame.height - host.bounds.height
        let togglePoint = CGPoint(x: size.width - 29, y: host.bounds.height - filter.y + inset)
        func isFollowing() -> Bool? {
            switch host.hitTest(togglePoint) {
            case let control as NSSwitch: control.state == .on
            case let button as NSButton: button.state == .on
            default: nil
            }
        }
        try require(isFollowing() == true, "Follow Live did not start enabled.")
        defaults.set(false, forKey: key)
        let defaultDisabled = await wait(.seconds(3)) { isFollowing() == false }
        try require(defaultDisabled, "Turning off the Workflow preference did not disable the default.")
        let aState = workspace.sessionViewState(for: thread)
        let chat = try requireValue(activityViewport(in: host), "No Live activity viewport.")
        let draft = aState.value("workflow.draft", initial: SessionChatDraft()).current
        draft.edit("First session draft")
        let offset = chat.contentView.bounds.minY
        try scrollConversationTowardHistory(chat, pixels: Int32(max(1, offset - min(190, offset / 2))))
        let readingHistory = await wait(.seconds(3)) {
            host.layoutSubtreeIfNeeded()
            return !aState.value("/workflow.activity.follow", initial: true).current &&
                aState.value("/scroll/workflow-activity", initial: SessionScrollOffset()).current.point
                    .map { abs($0.y - chat.contentView.bounds.minY) < 1 } == true
        }
        try require(readingHistory, "Scrolling to older messages did not store the reading position.")
        let previousOffset = chat.contentView.bounds.minY
        let beforePausedMessage = chat.documentView?.bounds.height ?? 0
        workspace.consume(["method": "item/completed", "params": [
            "threadId": thread, "turnId": "chat-live",
            "item": ["id": "paused-feed", "type": "agentMessage", "text": "New message while the timeline is paused."]
        ]], received: .now)
        let pausedMessageArrived = await wait(.seconds(2)) {
            host.layoutSubtreeIfNeeded()
            return (chat.documentView?.bounds.height ?? 0) > beforePausedMessage
        }
        try require(pausedMessageArrived && isFollowing() == false
                    && abs(chat.contentView.bounds.minY - previousOffset) < 2,
                    "A paused timeline froze the feed or moved the reading position when a new message arrived.")
        let memoryBeforeSwitch = aState.value("/scroll/workflow-activity", initial: SessionScrollOffset()).current.point

        try pressSessionRow(row, in: window)
        let away = await wait(.seconds(3)) { workspace.selectedSession == other }
        try require(away && !workspace.unreadSessions.contains(other), "Opening the second session did not clear its unread dot.")
        let changes = try requireValue(tabs[.changes], "Missing Changes tab.")
        try pressSessionRow(CGPoint(x: changes.midX, y: changes.midY), in: window)
        let openedChanges = await wait(.seconds(3)) { workspace.pane == .changes }
        try require(openedChanges, "The second session did not open Changes.")

        func switchTo(_ id: String) async throws {
            row = nil
            WorkView.sessionRowTarget = (id, { row = $0 })
            let query = workspace.query
            workspace.query = query
            let ready = await wait(.seconds(3)) { row != nil }
            try require(ready, "The destination session row did not render.")
            try pressSessionRow(row, in: window)
        }
        filters = nil
        try await switchTo(thread)
        let returned = await wait(.seconds(3)) {
            workspace.selectedSession == thread && workspace.pane == .workflow &&
                filters != nil && messageEditor(in: host)?.string == "First session draft" &&
                activityViewport(in: host).map { abs($0.contentView.bounds.minY - previousOffset) < 24 } == true
        }
        if !returned {
            let actual = activityViewport(in: host).map { $0.contentView.bounds.minY }
            let memory = aState.value("/scroll/workflow-activity", initial: SessionScrollOffset()).current.point
            capture(window, path: directory.appending(path: "Conversation-Restoration-Failure.png").path)
            throw RPCError.rejected("Conversation restoration expected \(previousOffset), actual \(String(describing: actual)), saved before \(String(describing: memoryBeforeSwitch)), saved after \(String(describing: memory)), following \(aState.value("/workflow.activity.follow", initial: true).current).")
        }
        capture(window, path: directory.appending(path: "Restored-Workflow-Composer.png").path)
        try await switchTo(other)
        let restoredChanges = await wait(.seconds(3)) { workspace.selectedSession == other && workspace.pane == .changes }
        try require(restoredChanges, "The second session did not restore its Changes tab.")
        try await switchTo(thread)
        let backInWorkflow = await wait(.seconds(3)) { workspace.selectedSession == thread && workspace.pane == .workflow }
        try require(backInWorkflow, "The original session did not restore Workflow.")
        renderView(WorkflowSettingsView(workspace: workspace).defaultAppStorage(defaults),
                   path: directory.appending(path: "Workflow-Settings.png").path)
        puts("Verified independent session tabs and Conversation scroll, plus the Follow Live default and unread dot.")
    }

    @MainActor
    private static func verifyChatScrolling(directory: URL) async throws {
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        let thread = "scroll-fixture"
        workspace.consume(["method": "thread/started", "params": ["thread": ["id": thread, "name": "Scroll fixture"]]])
        workspace.selectedSession = thread
        let now = Date.now
        func append(_ range: ClosedRange<Int>) {
            for n in range {
                workspace.consume(["method": "item/completed", "params": [
                    "threadId": thread, "turnId": "scroll-turn", "item": [
                        "id": String(n), "type": "agentMessage", "text": "Message \(n)"
                    ]
                ]], received: now.addingTimeInterval(Double(n - 200)))
            }
        }
        append(1...80)
        let review = "guardian-scroll-fixture"
        let reviewContent = "Guardian internal transcript\nTool details\nPermission context"
        workspace.consume(["method": "thread/started", "params": ["thread": [
            "id": review, "name": "Guardian review", "parentThreadId": thread,
            "threadSource": "guardian_review"
        ]]])
        var reviewInputFrame: CGRect?
        var reviewResult: CGPoint?
        WorkflowView.liveActivityFrameTarget = (review + "/review-turn/review-input", { reviewInputFrame = $0 })
        WorkflowView.liveActivityTarget = (review + "/review-turn/review-result", { reviewResult = $0 })
        workspace.consume(["method": "item/completed", "params": [
            "threadId": review, "turnId": "review-turn",
            "item": ["id": "review-input", "type": "userMessage", "content": [[
                "type": "text", "text": reviewContent
            ]]]
        ]], received: now.addingTimeInterval(-112))
        workspace.consume(["method": "item/completed", "params": [
            "threadId": review, "turnId": "review-turn",
            "item": ["id": "review-result", "type": "agentMessage", "text": "Guardian review result"]
        ]], received: now.addingTimeInterval(-111))
        var filterFrame: CGRect?
        var jumpFrame: CGRect?
        var typeButton: CGPoint?
        WorkflowView.filterTarget = { typeButton = $0 }
        var hooksFrame: CGRect?
        WorkflowView.typeTarget = {
            if $0 == .user { filterFrame = $1 }
            if $0 == .hooks { hooksFrame = $1 }
        }
        WorkflowView.jumpToLatestTarget = { jumpFrame = $0.isEmpty ? nil : $0 }
        defer {
            WorkflowView.filterTarget = nil
            WorkflowView.typeTarget = nil
            WorkflowView.jumpToLatestTarget = nil
            WorkflowView.liveActivityFrameTarget = nil
            WorkflowView.liveActivityTarget = nil
        }
        let defaults = UserDefaults(suiteName: "WorkflowScroll." + UUID().uuidString)!
        defaults.setVolatileDomain(["workflow.waterfallHeight": 150.0], forName: UserDefaults.argumentDomain)
        let window = makeRenderWindow(WorkView(workspace: workspace).defaultAppStorage(defaults),
                                      size: CGSize(width: 1200, height: 730), scheme: .dark)
        defer {
            _ = window.makeFirstResponder(nil)
            window.close()
        }
        let host = try requireValue(window.contentView, "Missing Live activity host.")
        let ready = await wait(.seconds(2)) { activityViewport(in: host) != nil }
        try require(ready, "The Live activity feed was not ready.")
        let scroll = try requireValue(activityViewport(in: host), "Missing Live activity scroll view.")
        let follow = workspace.sessionViewState(for: thread).value("/workflow.activity.follow", initial: true)
        func atBottom() -> Bool {
            host.layoutSubtreeIfNeeded()
            return (scroll.documentView?.bounds.maxY ?? 0) - scroll.contentView.bounds.maxY <= 4
        }
        let initiallyLatest = await wait(.seconds(3)) {
            atBottom() && (scroll.documentView?.bounds.height ?? 0) > scroll.contentView.bounds.height
                && scroll.contentView.bounds.minY > 0
        }
        try require(initiallyLatest, "Live activity did not initially show its latest row. Viewport: \(scroll.contentView.bounds), document: \(String(describing: scroll.documentView?.bounds)).")
        try scrollConversationTowardHistory(scroll, pixels: Int32(ceil(scroll.contentView.bounds.minY)))
        let reading = await wait(.seconds(2)) {
            host.layoutSubtreeIfNeeded()
            return !follow.current && scroll.contentView.bounds.minY < 2
        }
        try require(reading, "Scrolling up did not pause following. Viewport: \(scroll.contentView.bounds), following: \(follow.current).")
        append(81...85)
        try await Task.sleep(for: .milliseconds(200))
        try require(scroll.contentView.bounds.minY < 2, "New activity moved the historical reading position.")
        let height = try requireValue(scroll.documentView, "Missing activity document.").bounds.height
        let jump = try requireValue(jumpFrame, "The activity list did not show Jump to latest message.")
        try pressWorkflowControl(CGPoint(x: jump.midX, y: jump.midY), in: window)
        let resumed = await wait(.seconds(2)) { atBottom() && follow.current }
        if !resumed {
            capture(window, path: directory.appending(path: "Workflow-Scroll-Failure.png").path)
            throw RPCError.rejected("Jump to latest message did not resume following. Target height \(height), viewport \(scroll.contentView.bounds), document \(String(describing: scroll.documentView?.bounds)), following \(follow.current).")
        }
        // Lazy row estimates can increase document height before the new batch arrives.
        // Wait for the last appended row in the viewport before clicking a moving target.
        var newestRow: CGPoint?
        WorkflowView.liveActivityTarget = (thread + "/scroll-turn/90", { newestRow = $0 })
        append(86...90)
        let followed = await wait(.seconds(2)) {
            guard atBottom(), (scroll.documentView?.bounds.height ?? 0) > height, let newestRow else { return false }
            let clip = scroll.contentView
            return clip.convert(clip.bounds, to: nil).contains(CGPoint(x: newestRow.x, y: window.frame.height - newestRow.y))
        }
        try require(followed, "The feed did not continue following new activity. Viewport \(scroll.contentView.bounds), document \(String(describing: scroll.documentView?.bounds)), old height \(height), follow \(follow.current).")
        let reviewInput = try requireValue(reviewInputFrame, "Live activity did not show Guardian review input.")
        try require(reviewResult != nil && reviewInput.height <= Theme.LiveActivity.rowHeight + 1,
                    "Live activity must show both the Guardian result and a compact review input row.")
        // Only click the live frame after lazy row positions settle.
        let clip = scroll.contentView
        let viewport = clip.convert(clip.bounds, to: nil)
        let advance = min(scroll.contentView.bounds.minY, max(0, window.frame.height - reviewInput.midY - viewport.midY))
        if advance > 0 { try scrollConversationTowardHistory(scroll, pixels: Int32(advance.rounded())) }
        let reviewVisible = await wait(.seconds(3)) {
            host.layoutSubtreeIfNeeded()
            guard let frame = reviewInputFrame else { return false }
            return viewport.contains(CGPoint(x: frame.midX, y: window.frame.height - frame.midY))
        }
        try require(reviewVisible, "Review outside viewport: \(String(describing: reviewInputFrame)), viewport \(viewport), offset \(clip.bounds), advance \(advance)")
        let visibleInput = try requireValue(reviewInputFrame, "Missing visible review input.")
        try pressSessionRow(CGPoint(x: visibleInput.minX + 46, y: visibleInput.midY), in: window)
        try require(workspace.activity?.detail == reviewContent, "The review input row did not open its full text.")
        let openedReview = await wait(.seconds(2)) {
            host.layoutSubtreeIfNeeded()
            return (reviewInputFrame?.height ?? 0) > visibleInput.height
        }
        try require(openedReview, "The inline Guardian review did not expand.")
        capture(window, path: directory.appending(path: "Guardian-Review-Input.png").path)
        workspace.clearInspectorSelection()
        let closedReview = await wait(.seconds(2)) {
            host.layoutSubtreeIfNeeded()
            return reviewInputFrame?.height == visibleInput.height
        }
        try require(closedReview, "The inline Guardian review did not collapse.")
        if let jumpFrame {
            try pressWorkflowControl(CGPoint(x: jumpFrame.midX, y: jumpFrame.midY), in: window)
        }
        let returnedToFeed = await wait(.seconds(2)) { atBottom() && follow.current }
        try require(returnedToFeed, "Closing review input did not return to the latest activity.")
        let userID = thread + "/scroll-turn/mine"
        var userRow: CGRect?
        WorkflowView.liveActivityFrameTarget = (userID, { userRow = $0 })
        let message = "A **full message** with a [link](https://example.com).\n\n"
            + "| Setting | Value |\n| --- | --- |\n| Follow Live | Off |\n\n"
            + "The final line should be visible."
        workspace.consume(["method": "item/completed", "params": [
            "threadId": thread, "turnId": "scroll-turn",
            "item": ["id": "mine", "type": "userMessage", "content": [["type": "text", "text": message]]]
        ]], received: now)
        func wholeMessageVisible() -> Bool {
            guard atBottom(), let row = userRow, row.height > 3 * Theme.LiveActivity.rowHeight else { return false }
            let clip = scroll.contentView
            let viewport = clip.convert(clip.bounds, to: nil)
            let top = window.frame.height - viewport.maxY
            return row.minY >= top - 1 && row.maxY <= top + viewport.height + 1
        }
        let userVisible = await wait(.seconds(2), for: wholeMessageVisible)
        capture(window, path: directory.appending(path: "Workflow-Long-Latest.png").path)
        try require(userVisible, "Live activity clipped the latest message. Row: \(String(describing: userRow)), viewport: \(scroll.contentView.bounds), doc \(String(describing: scroll.documentView?.bounds)), following \(follow.current), clip \(clip.convert(clip.bounds, to: nil)), window \(window.frame.height).")
        func renderedMessage(in view: NSView) -> NSTextView? {
            if let text = view as? NSTextView, !text.isEditable,
               text.string.contains("The final line should be visible.") { return text }
            return view.subviews.lazy.compactMap(renderedMessage).first
        }
        let rendered = try requireValue(renderedMessage(in: host), "The latest message did not render as native text.")
        let storage = try requireValue(rendered.textStorage, "The message has no attributed storage.")
        let linkIndex = (storage.string as NSString).range(of: "link").location
        let boldIndex = (storage.string as NSString).range(of: "full message").location
        let cellIndex = (storage.string as NSString).range(of: "Setting").location
        try require(rendered.isSelectable && linkIndex != NSNotFound
                    && storage.attribute(.link, at: linkIndex, effectiveRange: nil) as? URL == URL(string: "https://example.com")
                    && boldIndex != NSNotFound
                    && (storage.attribute(.font, at: boldIndex, effectiveRange: nil) as? NSFont)
                        .map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == true
                    && cellIndex != NSNotFound
                    && (storage.attribute(.paragraphStyle, at: cellIndex, effectiveRange: nil) as? NSParagraphStyle)?
                        .textBlocks.first is NSTextTableBlock,
                    "Live activity did not preserve selection, emphasis, link, and table formatting.")
        func viewportEvidence(_ name: String) -> String {
            capture(window, path: directory.appending(path: name + ".png").path)
            let actual = renderedMessage(in: host).map { $0.convert($0.bounds, to: nil) }
            return "row=\(String(describing: userRow)) text=\(String(describing: actual)) clip=\(clip.bounds) viewport=\(clip.convert(clip.bounds, to: nil)) document=\(String(describing: scroll.documentView?.bounds)) following=\(follow.current)"
        }
        let initialViewportHeight = scroll.contentView.bounds.height
        let draft = workspace.sessionViewState(for: thread).value("workflow.draft", initial: SessionChatDraft()).current
        draft.edit("A draft that adds\none line to the composer.")
        let stayedVisible = await wait(.seconds(2)) {
            host.layoutSubtreeIfNeeded()
            return scroll.contentView.bounds.height < initialViewportHeight && wholeMessageVisible()
        }
        if !stayedVisible {
            throw RPCError.rejected("Expanding the composer cut off the latest message. " + viewportEvidence("Composer-Failure"))
        }
        draft.edit("")
        let resized = await wait(.seconds(2)) {
            host.layoutSubtreeIfNeeded()
            return scroll.contentView.bounds.height >= initialViewportHeight - 1 && wholeMessageVisible()
        }
        try require(resized, "The latest message moved outside the viewport after clearing the draft.")
        let fullHeight = try requireValue(scroll.documentView, "Missing feed with the user message.").bounds.height
        let menuPoint = try requireValue(typeButton, "Missing Activity types.")
        try pressWorkflowControl(menuPoint, in: window)
        let menuReady = await wait(.seconds(2)) { filterFrame != nil }
        try require(menuReady, "Activity types did not open.")
        let filter = try requireValue(filterFrame, "The Your messages filter did not render.")
        var filterReads = 0
        WorkflowView.liveActivityRead = { filterReads += 1 }
        defer { WorkflowView.liveActivityRead = nil }
        try pressWorkflowControl(CGPoint(x: filter.minX + 6, y: filter.midY), in: window)
        let hiddenTypes = workspace.sessionViewState(for: thread).value("/workflow.hiddenTypes", initial: Set<WorkflowActivityType>())
        let hidden = await wait(.seconds(2)) {
            host.layoutSubtreeIfNeeded()
            return hiddenTypes.current.contains(.user) && (scroll.documentView?.bounds.height ?? fullHeight) <= fullHeight - 12
        }
        try require(hidden, "Your messages did not filter the feed.")
        try require(filterReads > 0, "The message filter did not exercise the feed filter.")
        let readsAfterHiding = filterReads
        for hideHooks in [true, false] {
            let hooks = try requireValue(hooksFrame, "The Hooks filter did not render.")
            try pressWorkflowControl(CGPoint(x: hooks.minX + 6, y: hooks.midY), in: window)
            // The state changes before SwiftUI updates the menu's next action.
            try await Task.sleep(for: .milliseconds(250))
            let toggled = await wait(.seconds(2)) {
                host.layoutSubtreeIfNeeded()
                return hiddenTypes.current.contains(.hooks) == hideHooks && hiddenTypes.current.contains(.user)
            }
            try require(toggled, "Hooks toggle missed. Expected hidden=\(hideHooks), hidden types=\(hiddenTypes.current).")
            try require(filterReads == readsAfterHiding,
                        "Toggling Hooks invalidated the message filter. Reads changed from \(readsAfterHiding) to \(filterReads).")
        }
        let hiddenFilter = try requireValue(filterFrame, "The Your messages filter disappeared.")
        try pressWorkflowControl(CGPoint(x: hiddenFilter.minX + 6, y: hiddenFilter.midY), in: window)
        let shownAgain = await wait(.seconds(2)) {
            host.layoutSubtreeIfNeeded()
            return !hiddenTypes.current.contains(.user) && (scroll.documentView?.bounds.height ?? 0) >= fullHeight - 4
        }
        try require(shownAgain, "The user's message did not return when the filter was enabled.")
        try pressWorkflowControl(try requireValue(typeButton, "Missing Activity types."), in: window)
        // Dismissing the overlay takes a run-loop turn before the feed receives clicks.
        try await Task.sleep(for: .milliseconds(250))
        let restored = await wait(.seconds(2)) {
            host.layoutSubtreeIfNeeded()
            return wholeMessageVisible()
        }
        if !restored {
            throw RPCError.rejected("The restored message did not return to the viewport. " + viewportEvidence("Restore-Failure"))
        }
        capture(window, path: directory.appending(path: "Workflow-Restored.png").path)
        let row = try requireValue(userRow, "Missing message row after enabling Your messages.")
        func clickMessageSource(_ bounds: CGRect) throws {
            try pressSessionRow(CGPoint(x: bounds.minX + Theme.LiveActivity.inset + 30, y: bounds.minY + 18), in: window)
        }
        try clickMessageSource(row)
        try require(workspace.activity?.id == userID && workspace.activity?.detail == message,
                    "Opening a message did not select its full text.")
        func messageViews(in view: NSView) -> Int {
            let isRenderedMessage = (view as? NSTextView)?.string.contains("The final line should be visible.") == true
            return (isRenderedMessage ? 1 : 0) + view.subviews.reduce(0) { $0 + messageViews(in: $1) }
        }
        let expanded = await wait(.seconds(2)) {
            host.layoutSubtreeIfNeeded()
            guard let current = userRow else { return false }
            let added = current.height - row.height
            return added > 0 && added < 60 && messageViews(in: host) == 1
        }
        try require(expanded, "Message details must fit below the original Markdown without repeating it.")
        capture(window, path: directory.appending(path: "Workflow-Latest.png").path)
        let openRow = try requireValue(userRow, "Missing expanded message.")
        try clickMessageSource(openRow)
        let collapsed = await wait(.seconds(2)) {
            host.layoutSubtreeIfNeeded()
            return workspace.selectedActivity == nil && abs((userRow?.height ?? 0) - row.height) < 1
        }
        try require(collapsed, "Clicking the message again did not collapse its details.")
        print("Verified the last message, native Markdown table, and compact message details.")
    }

    @MainActor
    private static func verifyWorkbenchTyping(_ workspace: Workspace, thread: String, directory: URL) async throws {
        let date = Date.now.addingTimeInterval(-3_600)
        for index in 0..<160 {
            workspace.consume(["method": "item/completed", "params": [
                "threadId": thread, "turnId": "typing-history", "item": [
                    "id": "typing-\(index)", "type": "agentMessage", "phase": "commentary",
                    "text": "Message \(index). **Verification** covered the saved settings. "
                        + String(repeating: "Review the displayed evidence and matching activity. ", count: index % 8)
                ]
            ]], received: date.addingTimeInterval(Double(index)))
        }
        let window = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1360, height: 800), scheme: .dark)
        defer { window.close() }
        let host = try requireValue(window.contentView, "Missing workbench host.")
        let mounted = await wait(.seconds(2)) { messageEditor(in: host) != nil && activityViewport(in: host) != nil }
        try require(mounted, "Live activity did not render its feed and composer.")
        let editor = try requireValue(messageEditor(in: host), "Missing message editor.")
        let transcript = try requireValue(activityViewport(in: host), "Missing Live activity viewport.")
        try require(window.makeFirstResponder(editor), "The Conversation editor did not receive focus.")
        try await Task.sleep(for: .milliseconds(200))
        var activityReads = 0
        var workspaceUpdates = 0
        WorkflowView.liveActivityRead = { activityReads += 1 }
        defer { WorkflowView.liveActivityRead = nil }
        let publication = workspace.objectWillChange.sink { workspaceUpdates += 1 }
        defer { publication.cancel() }
        let composerClip = try requireValue(editor.enclosingScrollView, "Missing message editor viewport.")
        try require(workspace.query.isEmpty, "The session search should start empty.")
        func type(_ sample: String, position: String) async throws {
            let existingText = editor.string
            var timings: [Double] = []
            var displacement: CGFloat = 0
            let scrollY = transcript.contentView.bounds.minY
            let composerFrame = composerClip.convert(composerClip.bounds, to: nil)
            for (index, character) in sample.enumerated() {
                let text = String(character)
                let event = try requireValue(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: 0),
                    "Could not construct native typing input.")
                let start = ProcessInfo.processInfo.systemUptime
                window.sendEvent(event)
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                timings.append((ProcessInfo.processInfo.systemUptime - start) * 1_000)
                try await Task.sleep(for: .milliseconds(8))
                let moved = abs(transcript.contentView.bounds.minY - scrollY)
                let frame = composerClip.convert(composerClip.bounds, to: nil)
                displacement = max(displacement, moved, abs(frame.minY - composerFrame.minY),
                                   abs(frame.maxY - composerFrame.maxY))
                try require(editor.string == existingText + String(sample.prefix(index + 1)) &&
                            window.firstResponder === editor && workspace.query.isEmpty,
                            "Native typing lost text, editor focus, or reached the session search.")
            }
            let sorted = timings.sorted()
            let p95 = sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1]
            print(String(format: "Workbench typing (%@): %d keys, p50 %.2f ms, p95 %.2f ms, %.1f pt movement, %d workspace publications.",
                         position, sorted.count, sorted[sorted.count / 2], p95, displacement, workspaceUpdates))
            try require(activityReads == 0 && workspaceUpdates == 0 && displacement <= 1,
                        "Draft typing rebuilt or moved the transcript or composer. Activity reads: \(activityReads).")
        }
        try await type("typing should stay smooth while reading older messages ", position: "latest")
        capture(window, path: directory.appending(path: "Conversation-Typing.png").path)
        try scrollConversationTowardHistory(transcript, pixels: Int32(ceil(transcript.contentView.bounds.minY)))
        try await Task.sleep(for: .milliseconds(200))
        try require(transcript.contentView.bounds.minY < 24,
                    "Could not move to older messages before typing. Offset \(transcript.contentView.bounds), document \(String(describing: transcript.documentView?.bounds)), following \(workspace.sessionViewState(for: thread).value("/workflow.activity.follow", initial: true).current)")
        activityReads = 0
        try await type("without moving the view", position: "history")
        capture(window, path: directory.appending(path: "Conversation-Typing-History.png").path)
    }

    @MainActor
    private static func verifyChatComposer(workspace: Workspace, thread: String,
                                           directory: URL) async throws {
        let defaults = try requireValue(UserDefaults(suiteName: "CodeShepherd.ChatProbe." + UUID().uuidString),
                                        "Could not isolate chat preferences.")
        let key = CommandPaletteShortcutSettings.enterSendsChatKey
        defer { defaults.removeObject(forKey: key) }
        for enterSends in [true, false] {
            defaults.set(enterSends, forKey: key)
            let draft = SessionChatDraft("Draft")
            var sends = 0
            let panel = SessionChatComposer(action: .steer("chat-live"), draft: draft,
                                            shellDirectory: workspace.sessions[thread]?.cwd, slashContext: nil,
                                            focusRequest: UUID(), send: { sends += 1 })
                .defaultAppStorage(defaults)
            let window = makeRenderWindow(panel, size: CGSize(width: 304, height: 440), scheme: .dark)
            defer { window.close() }
            await Task.yield()
            func findEditor(_ view: NSView) -> NSTextView? {
                if let editor = view as? NSTextView, editor.isEditable { return editor }
                return view.subviews.lazy.compactMap(findEditor).first
            }
            let editor = try requireValue(window.contentView.flatMap(findEditor), "Could not find the editable message view.")
            try require(window.makeFirstResponder(editor), "The message editor did not receive focus.")
            capture(window, path: directory.appending(path: enterSends ? "Conversation.png" : "Conversation-Command-Enter.png").path)
            func returnKey(_ modifiers: NSEvent.ModifierFlags = []) throws {
                let event = try requireValue(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36),
                    "Could not construct Return input.")
                if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
            }
            try returnKey()
            if enterSends {
                try require(sends == 1 && draft.text == "Draft", "Enter should submit without inserting a newline. Sends: \(sends).")
                try returnKey(.shift)
                try require(sends == 1 && draft.text.contains("\n"), "Shift+Enter should insert a newline.")
            } else {
                try require(sends == 0 && draft.text.contains("\n"), "Enter should insert a newline by default.")
                try returnKey(.command)
                try require(sends == 1, "Command+Enter should submit.")
                try require(!editor.isAutomaticDashSubstitutionEnabled, "Smart dashes are still enabled in Conversation.")
                for text in ["Keep --oneline in this message", "!git log --oneline -1"] {
                    draft.edit("")
                    editor.string = ""
                    for character in text {
                        let key = String(character)
                        let event = try requireValue(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                            characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: character == "-" ? 27 : 0),
                            "Could not construct the typed dash input.")
                        window.sendEvent(event)
                    }
                    try require(editor.string == text && draft.text == text, "The editor or draft changed the typed hyphens.")
                    capture(window, path: directory.appending(path: text.hasPrefix("!") ? "Literal-Shell-Dashes.png" : "Literal-Message-Dashes.png").path)
                    try await workspace.sendSessionChat(draft.text, thread: thread, action: .steer("chat-live"))
                }
                let viewport = try requireValue(editor.enclosingScrollView?.contentView, "Missing the editor viewport.")
                let visibleHeight = floor(try requireValue(window.contentView, "Missing composer window.").bounds.height / 3)
                // At 15 pt the fourth repetition exceeds the one-third window cap.
                // Check both a fully visible wrapped draft and the scroll transition.
                for repetitions in [3, 4] {
                    let wrappedDraft = String(repeating: "Wrap this draft at the native editor width. ", count: repetitions)
                        + "End of draft."
                    editor.insertText(wrappedDraft, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                    let expanded = await wait(.seconds(2)) {
                        guard let layout = editor.layoutManager, let container = editor.textContainer else { return false }
                        layout.ensureLayout(for: container)
                        let textHeight = layout.usedRect(for: container).maxY + 2 * editor.textContainerInset.height
                        return draft.text == wrappedDraft
                            && textHeight > 3 * Theme.LiveActivity.controlHeight
                            && (repetitions != 3 || textHeight <= visibleHeight)
                            && abs(viewport.bounds.height - min(textHeight, visibleHeight)) <= 1
                            && (textHeight <= visibleHeight || editor.frame.height > viewport.bounds.height)
                    }
                    capture(window, path: directory.appending(path: "Conversation-Wrapped-Draft-\(repetitions).png").path)
                    try require(expanded, "The native editor clipped the wrapped draft. Viewport: \(viewport.bounds).")
                }
                let longDraft = String(repeating: "Keep this long draft editable.\n", count: 2_400) + "Last line."
                editor.insertText(longDraft, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                let capped = await wait(.seconds(2)) {
                    draft.text == longDraft && abs(viewport.bounds.height - visibleHeight) <= 1
                        && editor.frame.height > viewport.bounds.height
                }
                try require(capped, "The editor did not keep a long draft in its scroll viewport.")
                editor.insertText("Short draft.", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                let collapsed = await wait(.seconds(2)) {
                    draft.text == "Short draft." && viewport.bounds.height <= Theme.LiveActivity.controlHeight
                }
                try require(collapsed, "Replacing a long draft with one line did not shrink the editor.")
                let shell = workspace.chatShellCommands[thread]?.last
                try require(shell?.command == "git log --oneline -1" && shell?.result?.exitStatus == 0
                            && shell?.result?.output.isEmpty == false,
                            "The shell did not receive and run the typed Git option.")
                print("Native typing preserved double hyphens in the message sent to Codex and in the Git command.")
            }
        }
    }

    @MainActor
    private static func verifyInspectorMedia(at directory: URL, image: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let sample = directory.appendingPathComponent("Inspector sample").appendingPathExtension(image.pathExtension)
        try FileManager.default.copyItem(at: image, to: sample)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        let thread = "inspector-media"
        workspace.consume(["method": "thread/started", "params": ["thread":
            ["id": thread, "name": "Inspector media verification", "cwd": directory.path, "status": ["type": "idle"]]]])
        workspace.selectedSession = thread

        let size = CGSize(width: 304, height: 570)
        let window = makeRenderWindow(InspectorView(workspace: workspace, close: {})
            .disclosureGroupStyle(Theme.disclosureGroup), size: size, scheme: .dark)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let fixtures: [(String, String, JSONObject)] = [
            ("Image", "imageView", ["path": sample.lastPathComponent]),
            ("Shell", "commandExecution", ["command": "printf ready", "aggregatedOutput": "ready", "exitCode": 0]),
            ("MCP", "mcpToolCall", ["server": "codex_tui", "tool": "list_threads", "arguments": ["limit": 5],
                "result": ["content": [["type": "text", "text": #"{"threads":[]}"#]]]])
        ]
        for (id, kind, fields) in fixtures {
            let item = fields.merging(["id": id, "type": kind, "status": "completed", "durationMs": 40]) { _, value in value }
            workspace.consume(["method": "item/completed", "params":
                ["threadId": thread, "turnId": "media-turn", "item": item]])
            let activity = try requireValue(workspace.activities(in: thread).first { $0.item == id }, "Missing Inspector fixture.")
            workspace.select(activity)
            try await Task.sleep(for: .milliseconds(400))
            capture(window, path: directory.appending(path: id + ".png").path)
        }

        var opened: (file: URL, bundle: String?)?
        let preview = InspectorImagePreview(path: sample.lastPathComponent, directory: directory.path) { url in
            let application = try await InspectorImagePreview.openInPreview(url, activates: false)
            opened = (url, application.bundleIdentifier)
        }
        let previewWindow = makeRenderWindow(preview.padding(16).frame(maxHeight: .infinity, alignment: .top),
                                             size: size, scheme: .dark)
        previewWindow.isReleasedWhenClosed = false
        defer { previewWindow.close() }
        try await Task.sleep(for: .milliseconds(400))
        try press(previewWindow, fromTopLeft: CGPoint(x: size.width / 2, y: 55))
        let clicked = await wait(.seconds(5)) { opened != nil }
        try require(clicked && opened?.file == sample.standardizedFileURL && opened?.bundle == "com.apple.Preview",
                    "The thumbnail click did not open the recorded original in macOS Preview.")
        print("Verified native thumbnail click opened the original in com.apple.Preview.")
    }

    @MainActor
    private static func verifyWorkflowMessageImages(at directory: URL, image: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let sample = directory.appending(path: "Export preview.png")
        try FileManager.default.copyItem(at: image, to: sample)
        let thread = "workflow-image-fixture"
        let turn = "image-turn"
        let item = "assistant-images"
        let id = [thread, turn, item].joined(separator: "/")
        let text = """
        First, check the export preview.

        ![Export preview](<\(sample.path)>)

        The second preview is unavailable.

        ![Missing export preview](<\(directory.appending(path: "Missing.png").path)>)

        [Open the original](<\(sample.path)>).
        """
        func example(_ text: String) -> Workspace {
            let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
            let now = Date.now
            workspace.consume(["method": "thread/started", "params": ["thread": [
                "id": thread, "name": "Review export settings", "cwd": directory.path, "status": ["type": "active"]
            ]]], received: now.addingTimeInterval(-20))
            workspace.consume(["method": "turn/started", "params": [
                "threadId": thread, "turn": ["id": turn, "status": "inProgress"]
            ]], received: now.addingTimeInterval(-20))
            workspace.consume(["method": "item/completed", "params": [
                "threadId": thread, "turnId": turn,
                "item": ["id": item, "type": "agentMessage", "text": text]
            ]], received: now.addingTimeInterval(-10))
            workspace.selectedSession = thread
            return workspace
        }

        let workspace = example(text)
        var mark: CGPoint?
        var messageRow: CGRect?
        var inlineImages: [String: Bool] = [:]
        InspectorImagePreview.renderedInlineImage = { inlineImages[$0.lastPathComponent] = $1 }
        defer {
            WorkflowView.interactionTarget = nil
            WorkflowView.liveActivityFrameTarget = nil
            InspectorImagePreview.renderedInlineImage = nil
        }
        do {
            workspace.clearInspectorSelection()
            WorkflowView.interactionTarget = (item, { mark = $0 })
            WorkflowView.liveActivityFrameTarget = (id, { messageRow = $0 })
            let window = makeRenderWindow(WorkView(workspace: workspace),
                                          size: CGSize(width: 1200, height: 730), scheme: .dark)
            defer { window.close() }
            let host = try requireValue(window.contentView, "Missing the Workflow host.")
            let visible = await wait(.seconds(3)) {
                mark != nil
            }
            try require(visible, "The assistant message did not render in horizontal Workflow.")
            let rendered = await wait(.seconds(3)) {
                host.layoutSubtreeIfNeeded()
                return inlineImages[sample.lastPathComponent] == true && inlineImages["Missing.png"] == false
            }
            try require(rendered, "The feed did not load the image and detect the missing preview before selection.")
            try await Task.sleep(for: .milliseconds(350))
            host.layoutSubtreeIfNeeded()
            let initialHeight = messageRow?.height ?? 0
            capture(window, path: directory.appending(path: "Workflow-horizontal-before.png").path)
            let point = try requireValue(mark, "The assistant message has no timeline mark.")
            try pressWorkflowControl(point, in: window)
            let opened = await wait(.seconds(3)) { workspace.activity?.id == id }
            try require(opened, "Selecting the assistant message in horizontal Workflow failed.")
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(400))
            let added = (messageRow?.height ?? 0) - initialHeight
            try require(added > 0 && added < 60, "The image message should add one action row. Height change: \(added).")
            capture(window, path: directory.appending(path: "Workflow-horizontal-inspector.png").path)
        }
        let rich = """
        ## Checkout results

        **One test failed.** The payment was still pending when the order changed to `submitted`.

        - [x] Reproduce the failure
        - [ ] Verify the payment callback

        > Submit only after confirmation.

        | Payment | Expected | Actual |
        | --- | --- | --- |
        | Pending | Pending | Submitted |
        | Confirmed | Submitted | Submitted |

        ```swift
        guard payment.isConfirmed else { return }
        order.state = .submitted
        ```

        ![Checkout timeline](<Export preview.png>)

        ```sh
        swift test --filter CheckoutTests
        ```
        """
        let size = try requireValue(NSImage(contentsOf: sample)?.size, "Invalid fixture image.")
        for scheme in [ColorScheme.dark, .light] {
            inlineImages.removeAll()
            let workspace = example(rich)
            let width: CGFloat = scheme == .dark ? 1420 : 1024
            let height = max(1480, 1050 + (width - 300) * size.height / max(1, size.width))
            let window = makeRenderWindow(WorkView(workspace: workspace),
                                          size: CGSize(width: width, height: height), scheme: scheme)
            defer { window.close() }
            let host = try requireValue(window.contentView, "Missing the rich message host.")
            func messageText(_ view: NSView) -> NSTextView? {
                if let text = view as? NSTextView, text.string.contains("Checkout results") { return text }
                return view.subviews.lazy.compactMap(messageText).first
            }
            let ready = await wait(.seconds(4)) {
                host.layoutSubtreeIfNeeded()
                return inlineImages[sample.lastPathComponent] == true && messageText(host) != nil
            }
            capture(window, path: directory.appending(path: "Rich-\(scheme).png").path)
            try require(ready, "Project-relative image or formatted text missing.")
            let view = try requireValue(messageText(host), "Missing rich text.")
            let storage = try requireValue(view.textStorage, "Missing native Markdown storage.")
            let heading = storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            try require(heading?.pointSize == Theme.LiveActivity.messageHeading && view.isSelectable
                        && view.string.contains("☑") && view.string.contains("☐")
                        && !view.string.contains("guard payment"),
                        "Heading, checklist, selection or fenced code separation failed.")
        }
        print("Verified horizontal inline image previews.")
    }

    @MainActor
    static func verifySessionTiming(at directory: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        let root = "timing-fixture"
        let worker = "timing-worker"
        let start = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970) - 400)
        func emit(_ method: String, _ params: JSONObject, at offset: Double, request: Int? = nil) {
            var message: JSONObject = ["method": method, "params": params]
            if let request { message["id"] = request }
            workspace.consume(message, received: start.addingTimeInterval(offset))
        }
        emit("thread/started", ["thread": ["id": root, "name": "Review export settings",
             "cwd": "/Projects/Exports", "status": ["type": "idle"]]], at: 0)
        emit("thread/started", ["thread": ["id": worker, "name": "Worker", "parentThreadId": root,
             "cwd": "/Projects/Exports", "status": ["type": "idle"]]], at: 20)
        func turn(_ thread: String, _ id: String, _ from: Double, _ to: Double) {
            emit("turn/completed", ["threadId": thread, "turn": ["id": id, "status": "completed",
                "startedAt": start.timeIntervalSince1970 + from, "completedAt": start.timeIntervalSince1970 + to]], at: to)
        }
        func tool(_ thread: String, _ turn: String, _ id: String, _ from: Double, _ to: Double) {
            emit("item/completed", ["threadId": thread, "turnId": turn, "item": [
                "id": id, "type": "commandExecution", "command": id,
                "durationMs": (to - from) * 1000, "status": "completed", "exitCode": 0]], at: to)
        }
        tool(root, "first", "Review export configuration", 0, 100)
        tool(worker, "parallel", "Read export configuration", 30, 70)
        emit("item/commandExecution/requestApproval", ["threadId": root, "turnId": "first", "itemId": "approval",
            "command": "Apply export changes"], at: 80, request: 91)
        emit("serverRequest/resolved", ["threadId": root, "requestId": 91], at: 130)
        turn(worker, "parallel", 20, 80)
        turn(root, "first", 0, 130)
        tool(root, "second", "Verify export fixture", 190, 200)
        turn(root, "second", 190, 300)

        let activities = workspace.lanes(root).flatMap { workspace.activities(in: $0.session.id) }
        let turns = Array(workspace.turns.values)
        let requests = Array(workspace.requests.values)
        try require(activities.contains { $0.thread == worker }, "The concurrent worker was omitted from the session.")
        let timing = try requireValue(SessionElapsedTiming(turns: turns, activities: activities, requests: requests),
                                      "Expected a measured session.")
        try require(timing.elapsed == 300 && timing.seconds == [.tools: 90, .waits: 30, .overlap: 20,
                    .unattributed: 100, .between: 60], "The time categories must partition elapsed time without duplication.")
        try require(timing.segments(orderedBy: .longestFirst) == [.unattributed, .tools, .between, .waits, .overlap] &&
                    timing.segments(orderedBy: .shortestFirst) == [.overlap, .waits, .between, .tools, .unattributed],
                    "The chart's longest- and shortest-first orders must use the measured durations.")
        try require(timing.help(for: .overlap) == "Tools and human wait · 20 s · " +
                    (20.0 / 300).formatted(.percent.precision(.fractionLength(0...1))),
                    "The tooltip must report the category, measured duration and share.")
        let overlap = timing.evidence(for: .overlap)
        try require(overlap.count == 2 && overlap.allSatisfy { $0.seconds == 20 },
                    "The overlap must link to both original events and their contributing time.")
        let incomplete = TurnSpan(id: "unfinished", thread: root, started: start.addingTimeInterval(140),
                                  finished: nil, status: "inProgress")
        let partial = SessionElapsedTiming(turns: turns + [incomplete], activities: activities, requests: requests)
        try require(partial?.title(for: .between) == "Outside timed turns" &&
                    SessionElapsedTiming(turns: [incomplete], activities: [], requests: []) == nil,
                    "Incomplete turns must preserve the chart's evidence boundaries.")

        workspace.selectedSession = root
        workspace.pane = .insight
        var picker: CGPoint?
        WorkView.sessionInsightTarget = ("session-time-sort", { picker = $0 })
        defer { WorkView.sessionInsightTarget = nil }
        let window = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1360, height: 1000), scheme: .dark)
        defer { window.close() }
        window.setFrameOrigin(CGPoint(x: -1500, y: -1500))
        window.orderFront(nil)
        let rendered = await wait(.seconds(2)) { picker != nil }
        try require(rendered, "Session Insight did not mount the time card.")
        capture(window, path: directory.appending(path: "Session-Time.png").path)
        let sortControl = try requireValue(picker, "Missing duration sort control.")
        var point: CGPoint?
        WorkView.sessionInsightTarget = ("session-time:" + SessionElapsedTiming.Segment.overlap.rawValue, { point = $0 })
        try pressSessionRow(CGPoint(x: sortControl.x + 31, y: sortControl.y), in: window)
        let sorted = await wait(.seconds(2)) { point != nil }
        try require(sorted, "Shortest first did not update the timing chart.")
        capture(window, path: directory.appending(path: "Shortest-First.png").path)
        let source = try requireValue(point, "Missing overlap row.")
        let host = try requireValue(window.contentView, "Missing Insight host.")
        if let button = host.hitTest(CGPoint(x: source.x, y: window.frame.height - source.y)) as? NSButton {
            button.performClick(nil)
        } else {
            try pressSessionRow(source, in: window)
        }
        let attached = await wait(.seconds(2)) { window.attachedSheet != nil }
        try require(attached, "The overlap row did not open its evidence.")
        let sheet = try requireValue(window.attachedSheet, "Missing evidence sheet.")
        capture(sheet, path: directory.appending(path: "Session-Time-Evidence.png").path)
        try press(sheet, fromTopLeft: CGPoint(x: 65, y: 82))
        let opened = await wait(.seconds(2)) {
            workspace.pane == .workflow && workspace.selectedRequest == requests.first?.id
        }
        try require(opened, "The evidence row did not reveal its original approval in Workflow.")

        emit("thread/started", ["thread": ["id": "reviewer", "name": "Guardian review", "parentThreadId": root,
             "cwd": "/Projects/Exports", "status": ["type": "idle"], "threadSource": "guardian_review"]], at: 38)
        turn("reviewer", "review", 38, 74)
        workspace.pane = .insight
        point = nil
        WorkView.sessionInsightTarget = ("tool-calls:MCP", { point = $0 })
        let charts = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1360, height: 1160), scheme: .dark)
        defer { charts.close() }
        charts.setFrameOrigin(CGPoint(x: -1500, y: -1500))
        charts.orderFront(nil)
        let toolRendered = await wait(.seconds(2)) { point != nil }
        try require(toolRendered, "The Tool calls card did not mount.")
        emit("item/completed", ["threadId": root, "turnId": "second", "item": [
            "id": "chart-mcp", "type": "mcpToolCall", "server": "docs", "tool": "search", "status": "completed"
        ]], at: 215)
        await Task.yield()
        capture(charts, path: directory.appending(path: "Session-Charts.png").path)
        let toolPoint = point
        point = nil
        WorkView.sessionInsightTarget = ("insight-mcp:docs / search", { point = $0 })
        try pressSessionRow(toolPoint, in: charts)
        let mcpRendered = await wait(.seconds(2)) { point != nil && charts.attachedSheet != nil }
        try require(mcpRendered, "The mounted Insight did not show the newly recorded MCP server and tool.")
        let mcpSheet = try requireValue(charts.attachedSheet, "Missing MCP sheet.")
        capture(mcpSheet, path: directory.appending(path: "MCP-Tool-Groups.png").path)
        let chartItem = root + "/second/chart-mcp"
        point = nil
        WorkView.sessionInsightTarget = ("repeat-event:" + chartItem, { point = $0 })
        try press(mcpSheet, fromTopLeft: CGPoint(x: 65, y: 63))
        let mcpCallReady = await wait(.seconds(2)) { point != nil }
        try require(mcpCallReady, "The MCP group did not expose its individual calls.")
        capture(mcpSheet, path: directory.appending(path: "MCP-Call.png").path)
        try press(mcpSheet, fromTopLeft: CGPoint(x: 65, y: 110))
        let mcpOpened = await wait(.seconds(2)) { workspace.pane == .workflow && workspace.activity?.id == chartItem }
        try require(mcpOpened, "The MCP call did not open its exact Workflow activity.")

        workspace.pane = .insight
        point = nil
        WorkView.sessionInsightTarget = ("insight-agent:" + worker, { point = $0 })
        let agents = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1360, height: 1160), scheme: .dark)
        defer { agents.close() }
        agents.setFrameOrigin(CGPoint(x: -1500, y: -1500))
        agents.orderFront(nil)
        let agentRendered = await wait(.seconds(2)) { point != nil }
        try require(agentRendered, "The Subagents card did not mount.")
        try pressSessionRow(point, in: agents)
        let agentOpened = await wait(.seconds(2)) { workspace.pane == .workflow && workspace.selectedWorkflowAgent == worker }
        try require(agentOpened, "The subagent card did not open its exact Workflow inspector.")
        try await verifyInsightTurnLink(workspace, in: directory, size: CGSize(width: 1360, height: 1000),
                                        sourceID: root + "/second/Verify export fixture")
        puts("Verified the time partition, live MCP chart refresh, and native navigation from timing, MCP, and subagent rows.")
    }

    @MainActor
    static func profileSessionInsight(cache: URL, output: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: SessionCache(directory: cache))
        await workspace.restoreSavedData()
        let root = try requireValue(workspace.selectedSession, "Missing fixture session.")
        let activityCount = workspace.lanes(root).reduce(0) { $0 + workspace.activities(in: $1.session.id).count }
        try require(activityCount == 3600 && workspace.turns.count == 120, "The profile fixture is incomplete.")
        workspace.pane = .changes
        let window = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1420, height: 850), scheme: .dark)
        defer { window.close(); WorkView.sessionTabTarget = nil }
        window.setFrameOrigin(CGPoint(x: -1500, y: -1500))
        window.orderFront(nil)
        var tabs: [Workspace.Pane: CGRect] = [:]
        WorkView.sessionTabTarget = { tabs[$0] = $1 }
        let host = try requireValue(window.contentView, "Missing profile window host.")
        let bitmap = try requireValue(host.bitmapImageRepForCachingDisplay(in: host.bounds), "Missing bitmap.")
        func render() {
            host.layoutSubtreeIfNeeded()
            host.cacheDisplay(in: host.bounds, to: bitmap)
        }
        func tab(_ pane: Workspace.Pane) throws {
            let rect = try requireValue(tabs[pane], "Missing tab: \(pane).")
            try pressSessionRow(CGPoint(x: rect.midX, y: rect.midY), in: window)
        }
        func ms(_ start: ContinuousClock.Instant) -> Double {
            let elapsed = start.duration(to: .now).components
            return Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
        }
        await Task.yield()
        render()
        puts("Fixed profile: \(activityCount) activities · \(workspace.turns.count) turns")
        for trial in 0..<18 {
            let start = ContinuousClock.now
            try tab(.insight)
            await Task.yield()
            render()
            try require(workspace.pane == .insight, "Insight click did not navigate.")
            puts("open_ms \(ms(start))")
            if trial == 0 {
                let data = try requireValue(bitmap.representation(using: .png, properties: [:]), "Missing render.")
                try data.write(to: output.appending(path: "Insight.png"))
            }
            let refresh = ContinuousClock.now
            workspace.consume(["method": "thread/tokenUsage/updated", "params": [
                "threadId": "unrelated-fixture", "tokenUsage": ["total": ["totalTokens": trial + 1]]
            ]])
            await Task.yield()
            render()
            puts("refresh_ms \(ms(refresh))")
            try tab(.changes)
            await Task.yield()
            render()
            try require(workspace.pane == .changes, "Changes click did not navigate.")
        }
    }

    @MainActor
    static func verifyRepeatedActivity(at directory: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        let root = "repeated-fixture"
        let turn = "session-turn"
        let cwd = "/Projects/Exports"
        let file = cwd + "/ExportSettings.swift"
        let command = "cat ExportSettings.swift"
        workspace.consume(["method": "thread/started", "params": ["thread": [
            "id": root, "name": "Review export settings", "cwd": cwd, "status": ["type": "active"]
        ]]])
        let now = Date.now
        func addCommand(_ id: String, command: String, cwd: String, paths: [String],
                        exit: Int, shift: TimeInterval, durationMilliseconds: Int? = nil) {
            let actions = paths.map { ["type": "read", "path": $0, "command": command,
                                       "name": ($0 as NSString).lastPathComponent] }
            let item: JSONObject = ["id": id, "type": "commandExecution", "status": "inProgress",
                                    "command": command, "cwd": cwd, "commandActions": actions]
            var completed: JSONObject = ["id": id, "type": "commandExecution",
                                         "status": exit == 0 ? "completed" : "failed", "exitCode": exit]
            if let durationMilliseconds { completed["durationMs"] = durationMilliseconds }
            workspace.consume(["method": "item/started", "params": [
                "threadId": root, "turnId": turn, "item": item
            ]], received: now.addingTimeInterval(shift))
            workspace.consume(["method": "item/completed", "params": [
                "threadId": root, "turnId": turn, "item": completed
            ]], received: now.addingTimeInterval(shift + 1))
        }
        addCommand("first", command: command, cwd: cwd, paths: [file, "./ExportSettings.swift"], exit: 0, shift: -12,
                   durationMilliseconds: 250)
        addCommand("failed", command: command, cwd: cwd, paths: [file], exit: 1, shift: -10)
        addCommand("second", command: command, cwd: cwd, paths: [file], exit: 0, shift: -8,
                   durationMilliseconds: 1500)
        addCommand("other-directory", command: command, cwd: cwd + "/Sources",
                   paths: ["ExportSettings.swift"], exit: 0, shift: -6)
        addCommand("third", command: "head ExportSettings.swift", cwd: cwd, paths: [file], exit: 0, shift: -4)
        addCommand("another-head", command: "head ExportSettings.swift", cwd: cwd, paths: [file], exit: 0, shift: -2)
        let activities = workspace.activities(in: root)
        let statistics = SessionRepeatedActivity(commands: activities)
        try require(statistics.commands.map(\.count) == [3, 2] && statistics.fileReads.map(\.count) == [4] &&
                    !statistics.missingReadMetadata, "Repeated activity counted a duplicate, failed read or different directory.")
        let first = try requireValue(activities.first(where: { $0.item == "first" }), "Missing recorded command.")
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let persisted = try encoder.encode(SessionCache.History.Item(first))
        let saved = try decoder.decode(SessionCache.History.Item.self, from: persisted)
        try require(saved.commandWorkingDirectory == cwd && saved.fileReadPaths == [file, "./ExportSettings.swift"],
                    "Recorded file actions were lost during the cache round trip.")
        var legacy = try requireValue(JSONSerialization.jsonObject(with: persisted) as? JSONObject, "Missing cache data.")
        legacy.removeValue(forKey: "commandWorkingDirectory")
        legacy.removeValue(forKey: "fileReadPaths")
        let old = try decoder.decode(SessionCache.History.Item.self, from: JSONSerialization.data(withJSONObject: legacy))
        try require(old.fileReadPaths == nil && old.commandWorkingDirectory == nil, "An older history cache could not be decoded.")

        workspace.selectedSession = root
        workspace.pane = .insight
        var point: CGPoint?
        func target(_ id: String) {
            point = nil
            WorkView.sessionInsightTarget = (id, { point = $0 })
        }
        defer { WorkView.sessionInsightTarget = nil }
        // The lazy Insight dashboard mounts this card below the tool charts.
        target("repeat-picker")
        let window = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1350, height: 2400), scheme: .dark)
        defer { window.close() }
        window.setFrameOrigin(CGPoint(x: -1500, y: -2600))
        window.orderFront(nil)
        let pickerReady = await wait(.seconds(2)) { point != nil }
        try require(pickerReady, "The session Insight did not render the Repeated activity card.")
        capture(window, path: directory.appending(path: "Commands.png").path)
        let picker = try requireValue(point, "Missing activity picker.")
        target("repeat:" + file)
        try pressSessionRow(CGPoint(x: picker.x + 25, y: picker.y), in: window)
        let readReady = await wait(.seconds(2)) { point != nil }
        try require(readReady, "Switching to File reads did not show the repeated file.")
        capture(window, path: directory.appending(path: "File-Reads.png").path)

        let row = point
        let occurrence = root + "/" + turn + "/another-head"
        target("repeat-event:" + occurrence)
        let source = try requireValue(row, "Missing repeated file row.")
        let host = try requireValue(window.contentView, "Missing native Insight host.")
        if let button = host.hitTest(CGPoint(x: source.x, y: window.frame.height - source.y)) as? NSButton {
            button.performClick(nil)
        } else {
            try pressSessionRow(source, in: window)
        }
        let sheetReady = await wait(.seconds(2)) { point != nil && window.attachedSheet != nil }
        try require(sheetReady, "Evidence rendered: \(point != nil). Native sheet attached: \(window.attachedSheet != nil).")
        let sheet = try requireValue(window.attachedSheet, "Missing attached evidence sheet.")
        capture(sheet, path: directory.appending(path: "Occurrences.png").path)
        // The sheet has its own AppKit coordinate space. Click the first visible occurrence.
        try press(sheet, fromTopLeft: CGPoint(x: 65, y: 110))
        let selected = await wait(.seconds(2)) { workspace.pane == .workflow && workspace.activity?.id == occurrence }
        try require(selected, "Clicking an occurrence did not reveal the exact Workflow activity.")
        capture(window, path: directory.appending(path: "Selected-Workflow.png").path)

        // A second window shares this session's picker state. Seed the command
        // fixture before mounting it, or the row still represents file reads.
        workspace.sessionViewState(for: root)
            .value("/insight.repeatedKind", initial: SessionRepeatedActivity.Kind.commands).current = .commands
        workspace.pane = .insight
        target("repeat:" + command)
        let commandWindow = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1350, height: 2400), scheme: .dark)
        defer { commandWindow.close() }
        commandWindow.setFrameOrigin(CGPoint(x: -1500, y: -2600))
        commandWindow.orderFront(nil)
        let commandReady = await wait(.seconds(2)) { point != nil }
        try require(commandReady, "The repeated command row did not render.")
        let commandRow = try requireValue(point, "Missing command")
        let firstRun = root + "/" + turn + "/first"
        target("repeat-event:" + firstRun)
        try pressWorkflowControl(commandRow, in: commandWindow)
        let chartReady = await wait(.seconds(2)) { point != nil && commandWindow.attachedSheet != nil }
        try require(chartReady, "The repeated command duration sheet did not open.")
        let chart = try requireValue(commandWindow.attachedSheet, "Missing command duration sheet.")
        capture(chart, path: directory.appending(path: "Command-Durations.png").path)
        try press(chart, fromTopLeft: CGPoint(x: 65, y: 110))
        let selectedCommand = await wait(.seconds(2)) { workspace.pane == .workflow && workspace.activity?.id == firstRun }
        try require(selectedCommand, "The first duration row did not reveal the earliest command run in Workflow.")
        puts("Verified native duration chart, chronological command navigation, repeated file reads, and compatible cache metadata.")
    }

    @MainActor
    static func renderWaterfall(at directory: URL, hookEvents: URL? = nil) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        UserDefaults.standard.setVolatileDomain(["codexExecutable": RPC.executable], forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain) }
        let rpc = RPC()
        defer { rpc.close() }
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc)
        await workspace.connect(.managed)
        try require(workspace.connected, workspace.error ?? "Could not open the isolated Codex App Server.")

        let start = Date.now.addingTimeInterval(-222)
        let root = "review-export"
        func emit(_ method: String, _ params: JSONObject, at seconds: TimeInterval, request: Int? = nil) {
            var message: JSONObject = ["method": method, "params": params]
            if let request { message["id"] = request }
            workspace.consume(message, received: start.addingTimeInterval(seconds))
        }
        func thread(_ id: String, title: String, at seconds: TimeInterval, child: Bool = false) {
            var data: JSONObject = ["id": id, "name": title, "cwd": "/Projects/Exports",
                                    "status": ["type": "active"]]
            if child {
                data["parentThreadId"] = root
                data["agentNickname"] = title
                if title == "Guardian review" { data["threadSource"] = "guardian_review" }
            }
            emit("thread/started", ["thread": data], at: seconds)
            emit("turn/started", ["threadId": id, "turn": ["id": id + "-turn", "status": "inProgress"]],
                 at: seconds)
        }
        func item(_ id: String, _ kind: String, thread: String, at seconds: TimeInterval,
                  end: TimeInterval?, fields: JSONObject) {
            let item = fields.merging(["id": id, "type": kind]) { _, candidate in candidate }
            let params: JSONObject = ["threadId": thread, "turnId": thread + "-turn", "item": item]
            emit("item/started", params, at: seconds)
            if let end { emit("item/completed", params, at: end) }
        }
        for (id, began, ended) in [("prior-short", -150.0, -130.0), ("prior-long", -120.0, -30.0)] {
            emit("turn/completed", ["threadId": root, "turn": [
                "id": id, "status": "completed", "startedAt": start.timeIntervalSince1970 + began,
                "completedAt": start.timeIntervalSince1970 + ended
            ]], at: ended)
        }
        thread(root, title: "Review export settings", at: 0)
        thread("tester", title: "Tester", at: 64, child: true)
        thread("scout", title: "Scout", at: 72, child: true)
        thread("track-review-1", title: "Guardian review", at: 84, child: true)
        thread("track-review-2", title: "Guardian review", at: 96, child: true)
        for index in 1...16 {
            let id = "worker-\(index)"
            thread(id, title: "Worker \(index)", at: 79, child: true)
            if index <= 14 {
                emit("turn/completed", ["threadId": id, "turn": ["id": id + "-turn",
                      "status": index == 1 ? "failed" : "completed"]], at: 125)
            }
        }
        emit("item/completed", ["threadId": root, "turnId": "previous-turn", "item":
            ["id": "older-read", "type": "commandExecution", "command": "Check export format",
             "status": "completed", "durationMs": 3_000, "exitCode": 0]], at: -600)
        item("initial", "userMessage", thread: root, at: 2, end: 2,
             fields: ["content": [["type": "text", "text": "Review export settings"]]])
        item("read", "commandExecution", thread: root, at: 61, end: 115,
             fields: ["commandActions": [["type": "read", "name": "ExportSettings.swift"]],
                      "command": "sed -n '1,40p' ExportSettings.swift", "exitCode": 0, "status": "completed"])
        item("test", "commandExecution", thread: "tester", at: 117, end: 171,
             fields: ["command": "swift test --filter ExportSettingsTests", "status": "failed", "exitCode": 1,
                      "aggregatedOutput": "12 tests passed, 1 failed", "durationMs": 54_000])
        item("search", "commandExecution", thread: "scout", at: 78, end: 102,
             fields: ["commandActions": [["type": "search"]], "exitCode": 0, "status": "completed"])
        item("parallel-read", "commandExecution", thread: "scout", at: 92, end: 133,
             fields: ["commandActions": [["type": "read", "name": "ExportConfig.swift"]],
                      "command": "cat ExportConfig.swift", "exitCode": 0, "status": "completed"])
        item("review-input-in-range", "userMessage", thread: "track-review-1", at: 106, end: 106,
             fields: ["content": [["type": "text", "text": "Internal review input fixture"]]])
        item("review-request-1", "agentMessage", thread: "track-review-1", at: 84, end: 88,
             fields: ["phase": "commentary", "text": "Checking the export settings."])
        item("review-request-2", "agentMessage", thread: "track-review-2", at: 96, end: 99,
             fields: ["phase": "commentary", "text": "Checking the export tests."])
        item("spawn", "collabAgentToolCall", thread: root, at: 53, end: 58,
             fields: ["tool": "spawnAgent", "receiverThreadIds": ["tester"],
                      "agentsStates": ["tester": ["status": "running"]], "status": "completed"])
        item("wait", "collabAgentToolCall", thread: root, at: 144, end: 174,
             fields: ["tool": "wait", "receiverThreadIds": ["tester"],
                      "agentsStates": ["tester": ["status": "completed"]], "status": "completed"])
        item("close", "collabAgentToolCall", thread: root, at: 205, end: 210,
             fields: ["tool": "closeAgent", "receiverThreadIds": ["tester"],
                      "agentsStates": ["tester": ["status": "completed"]], "status": "completed"])
        item("skill", "commandExecution", thread: root, at: 137, end: 142,
             fields: ["command": "cat /skills/export-check/SKILL.md", "exitCode": 0, "status": "completed",
                      "commandActions": [["type": "read", "name": "SKILL.md", "path": "/skills/export-check/SKILL.md"]]])
        let hook: JSONObject = ["id": "check-hook", "eventName": "preToolUse", "sourcePath": "/Projects/Exports/.codex/hooks.json"]
        emit("hook/started", ["threadId": root, "turnId": root + "-turn",
                              "run": hook.merging(["status": "running"]) { $1 }], at: 121)
        emit("hook/completed", ["threadId": root, "turnId": root + "-turn",
                                "run": hook.merging(["status": "completed", "durationMs": 7_000]) { $1 }], at: 128)
        let shortPreview = "Check the CSV too"
        let longPreview = [shortPreview, "Keep the original column order.", "Use UTF-8.", "Preserve exported timestamps.",
               "Check quoted values.", "Then test the import."].joined(separator: "\n")
        item("steer", "userMessage", thread: root, at: 190, end: 190,
             fields: ["content": [["type": "text", "text": longPreview]]])
        emit("item/commandExecution/requestApproval", [
            "threadId": root, "turnId": root + "-turn", "itemId": "approval",
            "command": "Run the export checker"
        ], at: 168, request: 31)
        emit("hook/completed", ["threadId": "tester", "turnId": "tester-turn", "run":
             ["id": "test-setup", "eventName": "preToolUse", "status": "completed", "durationMs": 25]], at: 118)
        workspace.selectedSession = root

        var failure: CGPoint?
        var blockFrames: [String: CGRect] = [:]
        var stopShowsRunning: Bool?
        var issuePoint: CGPoint?
        WorkView.stopButtonTarget = { stopShowsRunning = $0 }
        WorkView.sessionIssueTarget = { issuePoint = $0 }
        defer {
            WorkView.stopButtonTarget = nil
            WorkView.sessionIssueTarget = nil
        }
        var subagentsExpanded: Bool?
        var subagentsPoint: CGPoint?
        WorkflowView.subagentsTarget = { subagentsExpanded = $0; subagentsPoint = $1 }
        WorkflowView.plotBlockFrames = { blockFrames = $0 }
        WorkflowView.interactionTarget = ("test", { failure = $0 })
        defer {
            WorkflowView.plotBlockFrames = nil
            WorkflowView.subagentsTarget = nil
            WorkflowView.interactionTarget = nil
        }
        let size = CGSize(width: 1600, height: 1112)
        let domain = "CodeShepherd.WaterfallFixture." + UUID().uuidString
        let defaults = try requireValue(UserDefaults(suiteName: domain), "Missing fixture defaults.")
        defaults.set(150.0, forKey: "workflow.waterfallHeight")
        defer { defaults.removePersistentDomain(forName: domain) }
        let window = makeRenderWindow(WorkView(workspace: workspace).defaultAppStorage(defaults),
                                      size: size, scheme: .dark)
        defer { window.close() }
        func snapshot(_ name: String) {
            capture(window, path: directory.appending(path: name + ".png").path)
            fflush(stdout)
        }
        try await Task.sleep(for: .milliseconds(100))
        let compact = await wait(.seconds(2)) { subagentsExpanded == false && blockFrames["test"] != nil }
        if !compact { snapshot("Unexpected-Lanes") }
        try require(compact, "Expected collapsed Subagents. Expanded \(String(describing: subagentsExpanded)), marks \(blockFrames.keys.sorted()).")
        let collapsedTest = blockFrames["test"]
        snapshot("Subagents-Collapsed")
        func toggleSubagents() throws {
            try pressSessionRow(try requireValue(subagentsPoint, "The Subagents title did not render."), in: window)
        }
        try toggleSubagents()
        let expandedSubagents = await wait(.seconds(2)) { subagentsExpanded == true && blockFrames["parallel-read"] != nil && blockFrames["test"] != collapsedTest }
        try require(expandedSubagents, "Clicking the Subagents title did not expose the individual rows.")
        try await Task.sleep(for: .milliseconds(350))
        snapshot("Sessions")
        let searchBlock = try requireValue(blockFrames["search"], "Scout's first activity did not render.")
        let parallelBlock = try requireValue(blockFrames["parallel-read"], "Scout's parallel activity did not render.")
        let testBlock = try requireValue(blockFrames["test"], "Tester's concurrent activity did not render.")
        let reviewBlock = try requireValue(blockFrames["review-request-1"], "The first Guardian activity did not render.")
        let secondReviewBlock = try requireValue(blockFrames["review-request-2"], "The second Guardian activity did not render.")
        try require(searchBlock.maxX > parallelBlock.minX && !searchBlock.intersects(parallelBlock) &&
                    parallelBlock.maxX > testBlock.minX && !parallelBlock.intersects(testBlock) &&
                    testBlock.midY != reviewBlock.midY && reviewBlock.midY != secondReviewBlock.midY,
                    "Concurrent activities or identically named Guardian reviews did not get distinct positions.")
        snapshot("Subagent-Parallel")
        try toggleSubagents()
        let foldedAgain = await wait(.seconds(2)) { subagentsExpanded == false && blockFrames["test"] == collapsedTest }
        try require(foldedAgain, "Clicking Subagents again did not return to the compact row.")
        try toggleSubagents()
        let expandedAgain = await wait(.seconds(2)) { subagentsExpanded == true && blockFrames["parallel-read"] != nil && blockFrames["test"] != collapsedTest }
        try require(expandedAgain, "Subagent rows did not reopen.")
        try await Task.sleep(for: .milliseconds(350))
        guard let host = window.contentView else { throw RPCError.rejected("Missing native host.") }
        let inset = window.frame.height - host.bounds.height
        try await Task.sleep(for: .milliseconds(100))
        let failurePosition = try requireValue(failure, "The failed activity is missing from the waterfall.")
        try pressWorkflowControl(failurePosition, in: window)
        let selected = await wait(.seconds(3)) { workspace.activity?.item == "test" }
        try require(selected && workspace.activity?.exitCode == 1 && workspace.activity?.reportedDuration == 54,
                    "The native waterfall did not open the exact failed command.")
        let nearbyHookID = "tester/tester-turn/hook:test-setup"
        try require(workspace.workflowSelection.contains(.activity(nearbyHookID)),
                    "The nearby hook did not remain in the selection after clicking the tool block.")
        snapshot("Sessions-Live")
        try require(stopShowsRunning == false, "Stop indicated running while an approval was pending.")
        snapshot("Stop-Waiting")
        emit("serverRequest/resolved", ["threadId": root, "requestId": 31], at: 170)
        let runningIndicator = await wait(.seconds(2)) { stopShowsRunning == true }
        try require(runningIndicator, "Stop did not indicate that the session resumed running.")
        snapshot("Stop-Running")
        let items = workspace.activities(in: root)
        let waitItem = try requireValue(items.first { $0.item == "wait" }, "Wait activity missing.")
        workspace.revealWorkflowActivity(waitItem)
        try await Task.sleep(for: .milliseconds(130))
        snapshot("Agent-Handoff")
        let hookItem = try requireValue(items.first { $0.kind == "hookRun" }, "Hook activity missing.")
        try require(hookItem.reportedDuration == 7 && hookItem.turn == root + "-turn", "Hook identity did not survive completion.")
        workspace.revealWorkflowActivity(hookItem)
        try await Task.sleep(for: .milliseconds(130))
        snapshot("Hook")
        let skill = try requireValue(items.first { $0.item == "skill" }, "Skill read missing.")
        try require(skill.skillReadPaths == ["/skills/export-check/SKILL.md"], "Skill file read was not recognized.")
        workspace.revealWorkflowActivity(skill)
        try await Task.sleep(for: .milliseconds(130))
        snapshot("Skill-Read")

        var insightPoint: CGPoint?
        thread("earlier-export", title: "Earlier export test run", at: -86_520)
        emit("item/commandExecution/requestApproval", [
            "threadId": "earlier-export", "turnId": "earlier-export-turn", "itemId": "older-approval"
        ], at: -86_519, request: 42)
        emit("serverRequest/resolved", ["threadId": "earlier-export", "requestId": 42], at: -86_504)
        item("failed-earlier", "commandExecution", thread: "earlier-export", at: -86_500, end: -86_490,
             fields: ["command": "swift test --filter ExportSettingsTests", "status": "failed", "exitCode": 1])
        emit("turn/completed", ["threadId": "earlier-export", "turn": [
            "id": "earlier-export-turn", "status": "completed"
        ]], at: -86_488)
        InsightsView.findingTarget = ("tester/tester-turn/test", { insightPoint = $0 })
        defer { InsightsView.findingTarget = nil }
        let counts = [2, 5, 18, 32, 23, 14, 6]
        let histogram = MetricHistogram(["count": 100, "explicitBounds": [100, 250, 500, 1000, 2000, 5000],
                                         "bucketCounts": counts])
        let captureTime = Date.now
        var records = [
            TelemetryRecord(kind: .metric, name: LatencyMetric.turn.rawValue, at: captureTime,
                            attributes: [:], count: 100, sum: 84_000, unit: "ms", histogram: histogram),
            TelemetryRecord(kind: .metric, name: "codex.turn.ttft.duration_ms", at: captureTime,
                            attributes: [:], count: 100, sum: 74_000, unit: "ms"),
            TelemetryRecord(kind: .metric, name: "codex.api_request", at: captureTime,
                            attributes: ["success": "false"], count: 2, sum: 2),
            TelemetryRecord(kind: .metric, name: "codex.tool.call", at: captureTime,
                            attributes: ["success": "false"], count: 4, sum: 4)
        ]
        for (type, value) in [("input", 128_000.0), ("cached_input", 32_000), ("output", 54_000), ("reasoning_output", 18_000)] {
            records.append(TelemetryRecord(kind: .metric, name: "codex.turn.token_usage", at: captureTime,
                                           attributes: ["token_type": type], count: 1, sum: value))
        }
        workspace.telemetry.append(records)
        workspace.page = .insights
        try await Task.sleep(for: .milliseconds(250))
        snapshot("Insights")
        let point = try requireValue(insightPoint, "The failed-tool finding did not render.")
        try press(window, fromTopLeft: CGPoint(x: point.x, y: point.y - inset))
        let openedEvidence = await wait(.seconds(2)) { workspace.page == .work && workspace.activity?.item == "test" }
        try require(openedEvidence, "The native Insights finding did not open the exact failed tool.")
        var waitPoint: CGPoint?
        var waitRecords: [String] = []
        let waitDay = Calendar.current.startOfDay(for: start.addingTimeInterval(-86_504))
        let middleOfDay = try requireValue(Calendar.current.date(byAdding: .hour, value: 12, to: waitDay),
                                           "The wait fixture has no local date midpoint.")
        InsightsView.waitTarget = (middleOfDay, { waitPoint = $0 })
        InsightsView.evidenceReadback = { waitRecords = $0 }
        defer { InsightsView.waitTarget = nil; InsightsView.evidenceReadback = nil }
        workspace.page = .insights
        let chartReady = await wait(.seconds(2)) { waitPoint != nil }
        try require(chartReady, "The dated wait chart did not render.")
        let waitClick = try requireValue(waitPoint, "Missing wait chart target.")
        try press(window, fromTopLeft: CGPoint(x: waitClick.x, y: waitClick.y - inset))
        let expectedWait = try requireValue(workspace.requests.values.first { $0.item == "older-approval" },
                                            "The recorded approval fixture is missing.")
        let openedWait = await wait(.seconds(2)) { waitRecords == [expectedWait.id] }
        try require(openedWait, "Clicking the dated wait bar did not open the exact approved-day evidence.")
        if let sheet = window.attachedSheet {
            capture(sheet, path: directory.appending(path: "Insights-Wait-Evidence.png").path)
            window.endSheet(sheet)
        }
        workspace.revealWorkflowActivity(try requireValue(workspace.activity, "Missing the failure selected in Insights."))
        workspace.page = .work
        workspace.selectedSession = root
        let now = Date.now.timeIntervalSince(start)
        workspace.clearInspectorSelection()
        emit("turn/completed", ["threadId": root, "turn": ["id": root + "-turn", "status": "failed",
             "error": ["message": "The model provider disconnected."]]], at: now + 1)
        let issueReady = await wait(.seconds(2)) { issuePoint != nil }
        try require(issueReady, "The session warning did not render before the session actions.")
        snapshot("Session-Warning")
        try pressWorkflowControl(try requireValue(issuePoint, "Missing session warning button."), in: window)
        let issueOpened = await wait(.seconds(2)) { workspace.selectedSessionIssue == root }
        try require(issueOpened && workspace.sessionIssue(for: root)?.message == "The model provider disconnected.",
                    "The session warning did not open the exact error.")
        try await Task.sleep(for: .milliseconds(180))
        snapshot("Session-Diagnostic")

        item("result", "agentMessage", thread: root, at: now + 0.2, end: now + 0.3,
             fields: ["phase": "final_answer", "text": "The CSV export settings were reviewed."])
        item("export-change", "fileChange", thread: root, at: now - 3, end: now - 2, fields: [
            "status": "completed", "changes": [["path": "ExportSettings.swift", "kind": ["type": "update"]]]
        ])
        item("export-image", "imageGeneration", thread: root, at: now - 2, end: now - 1,
             fields: ["status": "completed", "savedPath": "/fixture/export.png"])
        emit("item/commandExecution/requestApproval", [
            "threadId": root, "turnId": root + "-turn", "itemId": "recorded-approval",
            "command": "Review the export settings"
        ], at: 94, request: 72)
        emit("serverRequest/resolved", ["threadId": root, "requestId": 72], at: 130)
        let tokenSnapshot: JSONObject = ["total": ["totalTokens": 49_870_633, "inputTokens": 49_782_574,
                                                   "cachedInputTokens": 49_350_272, "outputTokens": 88_059]]
        emit("thread/tokenUsage/updated", ["threadId": root, "tokenUsage": tokenSnapshot], at: 131)
        emit("thread/tokenUsage/updated", ["threadId": "scout", "tokenUsage": ["total": ["totalTokens": 1_200]]],
             at: 132)
        let mainUsage = SessionTokenUsage(workspace.usage[root])
        let scoutUsage = SessionTokenUsage(workspace.usage["scout"])
        try require(mainUsage.total == 49_870_633 &&
                    mainUsage.breakdown == [.cached: 49_350_272, .uncached: 432_302, .output: 88_059] &&
                    abs((mainUsage.cacheHitRate ?? 0) - 0.9913162) < 0.0000001 &&
                    scoutUsage.total == 1_200 && scoutUsage.breakdown == nil && scoutUsage.cacheHitRate == nil &&
                    SessionTokenUsage(nil).total == nil,
                    "Insight did not preserve cumulative usage or calculate the cache hit rate from input tokens.")
        let noInput = SessionTokenUsage(["total": ["totalTokens": 10, "inputTokens": 0,
                                                    "cachedInputTokens": 0, "outputTokens": 10]])
        let cacheMiss = SessionTokenUsage(["total": ["totalTokens": 10, "inputTokens": 10,
                                                     "cachedInputTokens": 0, "outputTokens": 0]])
        try require(noInput.cacheHitRate == nil && cacheMiss.cacheHitRate == 0,
                    "Insight must distinguish no input from a measured zero cache hit rate.")
        try await verifyInsightTurnLink(workspace, in: directory, size: CGSize(width: size.width, height: size.height + 300),
                                        sourceID: root + "/" + root + "-turn/read")
        print("Verified per-thread cumulative token counts and the Turn review link.")

        let missingThread = UUID().uuidString.lowercased()
        emit("thread/started", ["thread": ["id": missingThread, "name": "Missing session",
            "cwd": directory.path, "status": ["type": "notLoaded"]]], at: now + 2)
        try require(workspace.sessions[missingThread] != nil, "The missing-session fixture was not recorded.")
        try require(workspace.connected, workspace.error ?? "The isolated App Server disconnected before the resume check.")
        await workspace.subscribe(missingThread, quiet: true)
        let resumeIssue = try requireValue(workspace.sessionIssue(for: missingThread),
                                           "The real App Server resume error was not scoped to its session.")
        try require(!resumeIssue.message.isEmpty && resumeIssue.turn == nil,
                    "A server rejection of thread/resume should preserve its session-level reason.")
        print("App Server resume error: \(resumeIssue.message)")
        if let hookEvents {
            var renderedStatuses: Set<String> = []
            for line in try String(contentsOf: hookEvents, encoding: .utf8).split(separator: "\n") {
                guard let event = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? JSONObject,
                      let params = event.object("params"), let run = params.object("run"),
                      let thread = params.string("threadId"), let id = run.string("id") else { continue }
                workspace.consume(event)
                guard event.string("method") == "hook/completed", let state = run.string("status"),
                      let message = run.objects("entries").first?.string("text"),
                      let item = workspace.activities(in: thread).first(where: { $0.item == "hook:" + id }) else { continue }
                try require(item.diagnostics?.messages.first?.text == message, "App Server hook text was lost.")
                workspace.revealWorkflowActivity(item)
                try await Task.sleep(for: .milliseconds(160))
                snapshot("App-Server-Hook-" + state)
                renderedStatuses.insert(state)
            }
            try require(renderedStatuses == ["failed", "blocked"], "The App Server trace must exercise both outcomes.")
        }
        print("Verified horizontal marks, inline selection, hooks and Insights navigation.")
    }

    @MainActor
    private static func verifyInsightTurnLink(_ workspace: Workspace, in directory: URL, size: CGSize,
                                              sourceID: String) async throws {
        let source = try requireValue(workspace.workflowActivity(sourceID), "Missing fixture activity \(sourceID).")
        let turn = try requireValue(workspace.turns[source.turn], "Missing fixture turn \(source.turn).")
        let timing = SessionInsightTurnTiming(turn: turn,
            activities: workspace.activities(in: source.thread, turn: source.turn),
            requests: workspace.requests.values.filter { $0.thread == source.thread && $0.turn == source.turn })
        let longest = timing?.longest?.source.id
        try require(longest == sourceID,
                    "Expected \(sourceID) as the longest event in \(turn.id), found \(longest ?? "none").")

        var tab: CGPoint?
        WorkView.sessionInsightTarget = ("tab", { tab = $0 })
        defer { WorkView.sessionInsightTarget = nil }
        let window = makeRenderWindow(WorkView(workspace: workspace), size: size, scheme: .dark)
        defer { window.close() }
        window.setFrameOrigin(CGPoint(x: -size.width - 100, y: -size.height - 100))
        window.orderFront(nil)
        func snapshot(_ name: String) {
            capture(window, path: directory.appending(path: name + ".png").path)
        }
        func check(_ condition: Bool, _ message: String) throws {
            if !condition { snapshot("Session-Insight-Failure") }
            try require(condition, message)
        }
        let tabReady = await wait(.seconds(2)) { tab != nil }
        try check(tabReady, "The session Insight tab did not render.")
        var link: CGPoint?
        WorkView.sessionInsightTarget = ("workflow:" + sourceID, { link = $0 })
        try pressSessionRow(tab, in: window)
        let opened = await wait(.seconds(2)) { workspace.pane == .insight }
        try check(opened, "Clicking Insight left the session on \(workspace.pane.rawValue).")

        let initialLink = await wait(.seconds(2)) { link != nil }
        if !initialLink {
            snapshot("Session-Insight-Before-Scroll")
            let host = try requireValue(window.contentView, "The Insight window has no native host.")
            func viewport(in view: NSView) -> NSScrollView? {
                if let scroll = view as? NSScrollView, scroll.bounds.width > host.bounds.width / 2,
                   scroll.bounds.height > host.bounds.height / 2 { return scroll }
                return view.subviews.lazy.compactMap(viewport).first
            }
            let scroll = try requireValue(viewport(in: host), "The Insight pane has no scrolling viewport.")
            let clip = scroll.contentView
            let visible = await wait(.seconds(2)) {
                host.layoutSubtreeIfNeeded()
                guard link == nil else { return true }
                let offset = clip.isFlipped ? clip.documentRect.height : -clip.documentRect.height
                let bottom = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: offset))
                if bottom.origin != clip.bounds.origin {
                    clip.scroll(to: bottom.origin)
                    scroll.reflectScrolledClipView(clip)
                }
                return false
            }
            try check(visible, "Turn review did not expose the Longest recorded link for \(sourceID) after scrolling Insight.")
        }
        snapshot("Session-Insight")
        // The lazy stack can refine its estimated height when the chart mounts.
        // Allow the geometry probe to report the position in the settled viewport.
        try await Task.sleep(for: .milliseconds(180))
        do {
            try pressWorkflowControl(try requireValue(link, "Missing Longest recorded link."), in: window)
        } catch {
            snapshot("Session-Insight-Failure")
            throw error
        }
        let selected = await wait(.seconds(2)) { workspace.pane == .workflow && workspace.activity?.id == sourceID }
        try check(selected, "Longest recorded should open Workflow activity \(sourceID), found \(workspace.activity?.id ?? "none") in \(workspace.pane.rawValue).")
        print("Verified Turn review → Longest recorded → Workflow activity \(sourceID).")
    }

    @MainActor
    static func renderCachedInsights(directory: URL, path: String, hookItem: String? = nil, turnID: String? = nil) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let telemetry = TelemetryStore(directory: directory)
        let workspace = Workspace(telemetry: telemetry, cache: SessionCache(directory: directory.appending(path: "Sessions")))
        await workspace.restoreSavedData()
        await telemetry.restore()
        let session = try requireValue(workspace.selectedSession ?? workspace.roots.first?.id,
                                       "No cached session was found.")
        await workspace.restoreCachedHistory(session)
        let observed = workspace.workflowTimings(in: session).contains { !$0.turns.isEmpty || !$0.tools.isEmpty }
        try require(observed, "The cached session has no observed turns or tools.")
        if let turnID {
            let turn = try requireValue(workspace.turns[turnID], "Missing archived turn.")
            let detail = workspace.workflowTurnDetail(turn)
            let recorded = try requireValue(detail.recordedToolTime, "Missing recorded tool time.")
            try require(detail.prompt != nil && detail.reply != nil && detail.evidence.count == 2,
                        "The archived turn is missing request, result or original verification output.")
            workspace.revealWorkflowTurn(turn)
            print("Archived turn: \(detail.tools.count) tools, \(detail.hooks.count) hooks, \(recorded) s of recorded tool activity")
        } else if let hookItem {
            let hook = try requireValue(workspace.activities(in: session).first { $0.id == hookItem && $0.kind == "hookRun" },
                                        "Missing archived hook.")
            let start = try requireValue(hook.started, "Missing hook start.")
            let finish = try requireValue(hook.finished, "Missing hook end.")
            let duration = try requireValue(hook.reportedDuration, "Missing hook duration.")
            try require(abs(finish.timeIntervalSince(start) - duration) < 0.000001,
                        "The restored hook interval differs from its reported duration.")
            workspace.revealWorkflowActivity(hook)
            print("Archived hook span: \(duration * 1_000) ms")
        } else {
            workspace.page = .insights
        }
        let window = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1600, height: 900), scheme: .dark)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(250))
        capture(window, path: path)
    }

    @MainActor
    static func renderApprovals(at directory: URL, server: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let domain = "CodeShepherdVerify.Approvals." + UUID().uuidString
        let preferences = try requireValue(UserDefaults(suiteName: domain), "Could not isolate approval preferences.")
        let originalExecutable = UserDefaults.standard.object(forKey: "codexExecutable")
        let rpc = RPC()
        defer {
            rpc.close()
            UserDefaults.standard.set(originalExecutable, forKey: "codexExecutable")
            preferences.removePersistentDomain(forName: domain)
            RequestDetails.computerUseActionTarget = nil
        }
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc, apiPreferences: preferences)
        workspace.operations = OperationsCoordinator(workspace: workspace, store: OperationsStore(directory: directory))
        workspace.operationsObserver = workspace.operations
        workspace.executable = server.path
        let responseLog = server.deletingLastPathComponent().appending(path: "responses.jsonl")
        try require(!FileManager.default.fileExists(atPath: responseLog.path), "Use a fresh fixture directory.")
        let rule = DecisionProfile.Rule(project: "/tmp/docs-audit", kind: .computerUse,
                                        target: "Google Chrome", action: .accept)
        let profile = DecisionProfile(name: "Project Review", rules: [rule])
        try require(workspace.saveDecisionProfile(profile), "Could not save the fixture decision profile.")
        workspace.selectDecisionProfile(profile.id)
        await workspace.connect(.managed)
        try require(workspace.connected, workspace.error ?? "Could not connect to the app-server fixture.")
        let ready = await wait(.seconds(3)) { workspace.pending.count == 7 }
        try require(ready, "Expected five Chrome decisions and two ordinary MCP requests.")

        func pending(_ wireID: Int) throws -> HumanRequest {
            try requireValue(workspace.pending.first { ($0.wireID as? Int) == wireID },
                             "Expected pending wire request \(wireID).")
        }
        let allowRequest = try pending(101)
        let declineRequest = try pending(102)
        let formRequest = try pending(103)
        let urlRequest = try pending(104)
        try require(allowRequest.computerUseApp == "Google Chrome" && declineRequest.computerUseApp == "Google Chrome" &&
                    formRequest.computerUseApp == nil && urlRequest.computerUseApp == nil, "Consent classification changed.")
        try require(profile.recommendation(for: workspace.decisionFacts(for: allowRequest)) == .suggested(.accept, .computerUse),
                    "The profile did not match the live project and consent target.")
        var controls: [UUID: [HumanRequest.ComputerUseChoice: CGRect]] = [:]
        RequestDetails.computerUseActionTarget = { receipt, choice, frame in controls[receipt, default: [:]][choice] = frame }
        workspace.select(allowRequest)
        let window = makeRenderWindow(WorkView(workspace: workspace))
        defer { window.close() }
        let firstShown = await wait(.seconds(3)) { controls[allowRequest.receipt]?.count == 4 }
        try require(firstShown, "The four Computer Use choices did not render.")
        try require(!FileManager.default.fileExists(atPath: responseLog.path), "Showing a suggestion submitted a response.")
        capture(window, path: directory.appending(path: "Pending.png").path)

        func choose(_ choice: HumanRequest.ComputerUseChoice, on request: HumanRequest) async throws {
            workspace.select(request)
            let shown = await wait(.seconds(3)) { controls[request.receipt]?[choice] != nil }
            try require(shown, "The requested native action did not render.")
            let frame = try requireValue(controls[request.receipt]?[choice], "Missing native action geometry.")
            try pressWorkflowControl(CGPoint(x: frame.midX, y: frame.midY), in: window)
            let resolved = await wait(.seconds(3)) { workspace.requests[request.id]?.resolvedByServer == true }
            try require(resolved, "The original request was not resolved after the native click.")
        }
        try await choose(.once, on: allowRequest)
        capture(window, path: directory.appending(path: "Resolved.png").path)
        try await choose(.decline, on: declineRequest)
        let sessionRequest = try pending(106)
        try await choose(.session, on: sessionRequest)
        try require(controls[sessionRequest.receipt]?[.always] == nil, "Unexpected persistent grant.")
        try await choose(.always, on: pending(107))
        let cancelRequest = try pending(108)
        try await choose(.cancel, on: cancelRequest)

        workspace.select(formRequest)
        try await Task.sleep(for: .milliseconds(120))
        capture(window, path: directory.appending(path: "MCP-Form.png").path)
        try require(workspace.reply(formRequest, result: ["action": "accept", "content": ["name": "fixture"]]),
                    "The generic form reply failed.")
        workspace.select(urlRequest)
        try await Task.sleep(for: .milliseconds(120))
        capture(window, path: directory.appending(path: "MCP-URL.png").path)
        try require(workspace.reply(urlRequest, result: ["action": "accept", "content": NSNull()]),
                    "The generic URL reply failed.")
        let finished = await wait(.seconds(3)) {
            workspace.pending.isEmpty && allowRequest.turn.flatMap { workspace.turns[$0]?.status } == "completed"
        }
        try require(finished, "The original fixture turn did not complete.")
        await workspace.operations.flushSecurityAudit()
        let audit = try await workspace.operations.securityAudit()
        try require(audit.contains { $0.receipt == allowRequest.receipt && $0.decision == .approved } &&
                    audit.contains { $0.receipt == declineRequest.receipt && $0.decision == .declined } &&
                    audit.contains { $0.receipt == cancelRequest.receipt && $0.decision == .dismissed },
                    "Approval history did not capture both decisions.")
        workspace.approvalsSection = .history
        let historyWindow = makeRenderWindow(WorkView(workspace: workspace))
        defer { historyWindow.close() }
        try await Task.sleep(for: .milliseconds(250))
        capture(historyWindow, path: directory.appending(path: "History.png").path)
        let settings = DecisionProfilesView(workspace: workspace)
            .background(Color(nsColor: .windowBackgroundColor))
        capture(makeRenderWindow(settings, size: CGSize(width: 800, height: 620)),
                path: directory.appending(path: "Decision-Profiles.png").path)
        print("All four Computer Use choices and legacy Decline clicks reached the original fixture requests, both ordinary MCP replies resolved, and the original turn completed.")
    }

    @MainActor
    static func renderDecisionProfile(at directory: URL, server: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = server.deletingLastPathComponent()
        let domain = "CodeShepherdVerify.DecisionProfile." + UUID().uuidString
        let preferences = try requireValue(UserDefaults(suiteName: domain), "Could not isolate the verification preferences.")
        let originalExecutable = UserDefaults.standard.object(forKey: "codexExecutable")
        let rpc = RPC()
        defer {
            rpc.close()
            UserDefaults.standard.set(originalExecutable, forKey: "codexExecutable")
            preferences.removePersistentDomain(forName: domain)
        }
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc, apiPreferences: preferences)
        workspace.operations = OperationsCoordinator(workspace: workspace, store: OperationsStore(directory: directory))
        workspace.executable = server.path
        await workspace.connect(.managed)
        try require(workspace.connected, workspace.error ?? "Could not connect to the approval fixture.")
        let ready = await wait(.seconds(3)) { workspace.pending.count == 1 }
        try require(ready, "Expected one pending command approval.")
        let request = try requireValue(workspace.pending.first, "The fixture request is unavailable.")
        let port = try String(contentsOf: fixture.appending(path: "model-port"), encoding: .utf8)
        let api = try ConfiguredLLMAPI(id: workspace.newLLMAPIID(for: .custom), name: "Local test connection",
                                       endpoint: "http://127.0.0.1:" + port, models: "approval-test")
        try workspace.saveLLMAPI(api, key: "")
        var llm = DecisionProfile.LLM()
        llm.connectionId = api.id
        llm.modelId = "approval-test"
        let profile = DecisionProfile(name: "Approval Assistant", llm: llm)
        try require(workspace.saveDecisionProfile(profile), "Could not save the model profile.")
        workspace.selectDecisionProfile(profile.id)
        workspace.select(request)
        let approvals = makeRenderWindow(WorkView(workspace: workspace))
        defer { approvals.close() }
        let suggested = await wait(.seconds(6)) { workspace.approvalRecommendation(for: request)?.suggestedAction == .decline }
        try require(suggested, "The configured test API did not produce the expected recommendation.")
        try require(!FileManager.default.fileExists(atPath: fixture.appending(path: "responses.jsonl").path),
                    "The model recommendation sent an approval reply.")
        capture(approvals, path: directory.appending(path: "Approval-Suggestion.png").path)
        var listFrames: [DecisionProfilesView.Target: CGRect] = [:]
        var tabFrames: [DecisionProfileEditor.Page: CGRect] = [:]
        var backFrame: CGRect?
        var saveFrame: CGRect?
        var testFrame: CGRect?
        DecisionProfilesView.buttonTarget = { listFrames[$0] = $1 }
        DecisionProfileEditor.tabTarget = { tabFrames[$0] = $1 }
        DecisionProfileEditor.backTarget = { backFrame = $0 }
        DecisionProfileEditor.saveTarget = { saveFrame = $0 }
        DecisionProfileEditor.testRequestTarget = { testFrame = $0 }
        defer {
            DecisionProfilesView.buttonTarget = nil
            DecisionProfileEditor.tabTarget = nil
            DecisionProfileEditor.backTarget = nil
            DecisionProfileEditor.saveTarget = nil
            DecisionProfileEditor.testRequestTarget = nil
        }
        workspace.settingsSection = .decisionProfiles
        let settings = SettingsCenter(workspace: workspace, shortcut: CommandPaletteShortcut(defaults: preferences),
                                      reminders: ApprovalReminders(defaults: preferences))
        let editor = makeRenderWindow(settings, size: CGSize(width: 900, height: 600), scheme: .dark)
        defer { editor.close() }
        func click(_ frame: CGRect?, _ title: String) throws {
            let frame = try requireValue(frame, "Missing native \(title) button.")
            try pressWorkflowControl(CGPoint(x: frame.midX, y: frame.midY), in: editor)
        }
        let listReady = await wait(.seconds(2)) { listFrames[.newProfile] != nil }
        try require(listReady, "Decision Profiles did not open from Settings.")
        try click(listFrames[.newProfile], "New Profile")
        let newReady = await wait(.seconds(2)) { tabFrames[.profile] != nil && backFrame != nil }
        try require(newReady, "The new profile did not open inside Settings.")
        capture(editor, path: directory.appending(path: "Decision-Profile-New.png").path)
        listFrames.removeAll()
        try click(backFrame, "Decision Profiles")
        let backReady = await wait(.seconds(2)) { listFrames[.edit(profile.id)] != nil }
        try require(backReady, "Back did not return to the profile list.")
        tabFrames.removeAll()
        try click(listFrames[.edit(profile.id)], "Edit Profile")
        let editReady = await wait(.seconds(2)) { tabFrames[.prompts] != nil }
        try require(editReady, "The saved profile did not open.")
        capture(editor, path: directory.appending(path: "Decision-Profile-Editor.png").path)
        try click(tabFrames[.prompts], "Prompts")
        try await Task.sleep(for: .milliseconds(200))
        capture(editor, path: directory.appending(path: "Decision-Profile-Prompts.png").path)
        try click(tabFrames[.test], "Test")
        let testReady = await wait(.seconds(3)) { testFrame != nil }
        try require(testReady, "The Test tab did not expose Test request.")
        try await Task.sleep(for: .milliseconds(200))
        try click(testFrame, "Test request")
        let modelLog = fixture.appending(path: "model-requests.jsonl")
        let previewTested = await wait(.seconds(4)) {
            (try? String(contentsOf: modelLog, encoding: .utf8).split(separator: "\n").count) == 2
        }
        try require(previewTested, "The preview Test request did not send its rendered payload.")
        try require(!FileManager.default.fileExists(atPath: fixture.appending(path: "responses.jsonl").path),
                    "Preview testing sent an approval reply.")
        try await Task.sleep(for: .milliseconds(125))
        capture(editor, path: directory.appending(path: "Decision-Profile-Tested.png").path)
        try require(workspace.reply(request, result: request.decision(accept: true)), "The explicit override could not be sent.")
        let resolved = await wait(.seconds(3)) { workspace.requests[request.id]?.resolvedByServer == true }
        try require(resolved, "The fixture did not acknowledge the explicit override.")
        let version = workspace.decisionProfiles.active?.version
        listFrames.removeAll()
        try click(saveFrame, "Save Profile")
        let saved = await wait(.seconds(2)) {
            listFrames[.newProfile] != nil && workspace.decisionProfiles.active?.version != version
        }
        try require(saved && workspace.decisionProfiles.active?.llm == llm,
                    "Saving after switching tabs did not preserve the model configuration.")
        print("Settings opened New and Edit, switched all three tabs, tested the configured request, and saved the original profile configuration. Only the explicit Approve override resolved the pending request.")
    }

    @MainActor
    static func renderWorkbench(at directory: URL) async {
        guard !FileManager.default.fileExists(atPath: directory.path) else { exit(2) }
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
            workspace.operations = OperationsCoordinator(workspace: workspace, store: OperationsStore(directory: directory))
            let now = Date.now
            func emit(_ method: String, _ params: JSONObject, wireID: Int? = nil, at date: Date = .now) {
                var message: JSONObject = ["method": method, "params": params]
                if let wireID { message["id"] = wireID }
                workspace.consume(message, received: date)
            }
            let failedAt = now.addingTimeInterval(-305)
            for (id, title, date) in [("approval", "Review release notes", now.addingTimeInterval(-3_605)),
                                      ("failed", "Check local build", failedAt),
                                      ("running", "Review Swift changes", now)] {
                emit("thread/started", ["thread": ["id": id, "name": title, "status": ["type": "active"]]])
                emit("turn/started", ["threadId": id, "turn": ["id": id + "-turn", "status": "inProgress"]], at: date)
            }
            emit("item/commandExecution/requestApproval", [
                "threadId": "approval", "turnId": "approval-turn", "itemId": "preview",
                "command": "/usr/bin/printf release-notes"
            ], wireID: 11)
            emit("item/completed", ["threadId": "failed", "turnId": "failed-turn",
                                   "item": ["id": "compile", "type": "commandExecution", "status": "failed",
                                            "command": "/usr/bin/false", "aggregatedOutput": "Build check failed"]], at: failedAt)
            emit("turn/completed", ["threadId": "failed", "turn": ["id": "failed-turn", "status": "failed"]], at: failedAt)
            let activityAt = now.addingTimeInterval(-125)
            emit("item/started", ["threadId": "failed", "turnId": "failed-turn",
                                 "item": ["id": "followup", "type": "agentMessage", "text": "Review the output"]], at: activityAt)
            try require(workspace.sessionLastActivity("failed") == activityAt,
                        "The latest observed activity should take precedence over the earlier turn.")
            let rule = ExecutionRule(name: "Token notice", enabled: true, scope: .all, metric: .tokens, threshold: 10)
            let hit = ExecutionRuleHit(rule: rule, thread: "running", turn: "running-turn", at: .now,
                                       measured: 12, lowerBound: false, outcome: .alert)
            workspace.recordRuleAttention(hit, isNew: true)
            var failedRow: CGPoint?
            WorkView.sessionRowTarget = ("failed", { failedRow = $0 })
            defer { WorkView.sessionRowTarget = nil }
            let window = makeRenderWindow(WorkView(workspace: workspace))
            capture(window, path: directory.appending(path: "Sessions.png").path)
            let request = try requireValue(workspace.pending.first, "Expected the exact fixture approval.")
            try press(window, fromTopLeft: NSPoint(x: 98, y: 110))
            try await Task.sleep(for: .milliseconds(80))
            try require(workspace.request?.receipt == request.receipt, "Needs you did not select the exact fixture receipt.")
            capture(window, path: directory.appending(path: "Approval.png").path)
            emit("serverRequest/resolved", ["requestId": 11, "threadId": "approval"])
            emit("turn/completed", ["threadId": "approval", "turn": ["id": "approval-turn", "status": "completed"]])
            try await Task.sleep(for: .milliseconds(80))
            capture(window, path: directory.appending(path: "Approval-Closed.png").path)
            workspace.page = .work
            try await Task.sleep(for: .milliseconds(80))
            try pressSessionRow(failedRow, in: window)
            try await Task.sleep(for: .milliseconds(80))
            try require(workspace.activity?.id == "failed/failed-turn/compile", "Failed turn opened a different item.")
            capture(window, path: directory.appending(path: "Failed.png").path)
            capture(makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1050, height: 750), scheme: .dark),
                    path: directory.appending(path: "Failed-Compact-Dark.png").path)
            try press(window, fromTopLeft: NSPoint(x: 98, y: 110))
            try await Task.sleep(for: .milliseconds(80))
            try require(workspace.selectedRuleHit?.id == hit.id && workspace.selectedTurn == "running-turn",
                        "Rule alert opened the wrong turn.")
            capture(window, path: directory.appending(path: "Rule.png").path)
            print("Rendered the workbench, original request, resolution, exact failure and exact rule turn using controlled event data.")
        } catch { print(error.localizedDescription); exit(1) }
    }

    @MainActor
    static func render(path: String) async {
        // Offscreen rendering does not create a window or activate the app.
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        await workspace.connect(.managed)
        let t = Date.now.addingTimeInterval(-190)
        func emit(_ method: String, _ params: JSONObject, id: Int? = nil) {
            var message: JSONObject = ["method": method, "params": params]
            if let id { message["id"] = id }
            workspace.consume(message)
        }
        func session(_ id: String, _ name: String, parent: String? = nil) {
            var data: JSONObject = ["id": id, "name": name, "cwd": "/Projects/Shop", "status": ["type": "active"]]
            if let parent { data["parentThreadId"] = parent; data["agentNickname"] = name }
            emit("thread/started", ["thread": data])
            emit("turn/started", ["threadId": id, "turn": ["id": "turn-" + id, "status": "inProgress"]])
        }
        func item(_ thread: String, _ id: String, _ type: String, _ start: Double, end: Double? = nil, data: JSONObject) {
            var item = data
            item["id"] = id
            item["type"] = type
            let base: JSONObject = ["threadId": thread, "turnId": "turn-" + thread, "item": item]
            emit("item/started", base.merging(["startedAtMs": t.addingTimeInterval(start).timeIntervalSince1970 * 1000]) { _, b in b })
            if let end {
                emit("item/completed", base.merging(["completedAtMs": t.addingTimeInterval(end).timeIntervalSince1970 * 1000]) { _, b in b })
            }
        }
        session("checkout", "Checkout bug")
        session("tests", "Tests", parent: "checkout")
        session("deps", "Dependencies", parent: "checkout")
        session("release", "Release notes")
        session("search", "Fix search indexing")
        item("checkout", "plan", "plan", 0, end: 47, data: ["text": "Review the checkout path."])
        item("checkout", "edit", "fileChange", 47, data: ["status": "inProgress", "changes": [["path": "checkout.ts"]]])
        item("tests", "read", "commandExecution", 10, end: 75,
             data: ["commandActions": [["type": "read", "name": "tests"]]])
        item("tests", "run", "commandExecution", 76, data: ["command": "Run tests", "status": "inProgress"])
        item("deps", "check", "commandExecution", 23, end: 148, data: ["command": "Check versions"])
        emit("item/commandExecution/requestApproval", [
            "threadId": "deps", "turnId": "turn-deps", "itemId": "network",
            "startedAtMs": t.addingTimeInterval(148).timeIntervalSince1970 * 1000,
            "networkApprovalContext": ["host": "registry.npmjs.org"],
            "reason": "Check the package version used by the failing test."
        ], id: 1)
        emit("item/tool/requestUserInput", [
            "threadId": "release", "turnId": "turn-release", "itemId": "release-choice",
            "questions": [["id": "release", "header": "Choose a release", "question": "Which release should I cover?"]]
        ], id: 2)
        if let request = workspace.pending.first { workspace.select(request) }
        render(workspace, path: path)
    }

    @MainActor
    static func renderPlatform(at directory: URL) async {
        guard !FileManager.default.fileExists(atPath: directory.path) else { exit(2) }
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
            workspace.operations = OperationsCoordinator(workspace: workspace, store: OperationsStore(directory: directory))
            let window = makeRenderWindow(WorkView(workspace: workspace))
            capture(window, path: directory.appending(path: "Observability.png").path)
            let destinations: [(Workspace.Page, CGFloat, String)] = [
                (.projects, 195, "Projects"), (.insights, 229, "Insights"), (.finops, 264, "FinOps"),
                (.security, 298, "Security"), (.evals, 332, "Evaluation"), (.runs, 367, "Multi-Agent"),
                (.work, 161, "Sessions")
            ]
            for (page, y, name) in destinations {
                try press(window, fromTopLeft: NSPoint(x: 70, y: y))
                try await Task.sleep(for: .milliseconds(80))
                try require(workspace.page == page, "The \(name) navigation did not select its expected page.")
                capture(window, path: directory.appending(path: name + ".png").path)
            }
            let settings = makeRenderWindow(SettingsCenter(workspace: workspace, shortcut: CommandPaletteShortcut(),
                                                           reminders: ApprovalReminders()),
                                            size: CGSize(width: 900, height: 680))
            capture(settings, path: directory.appending(path: "Agent-Configuration.png").path)
            let fixtureRequest: JSONObject = [
                "id": 1, "method": "item/commandExecution/requestApproval", "params": [
                    "threadId": "trace-fixture", "turnId": "pending-turn", "itemId": "pending-item", "command": "/usr/bin/true"
                ]
            ]
            workspace.consume(fixtureRequest)
            try await Task.sleep(for: .milliseconds(80))
            capture(window, path: directory.appending(path: "Needs-you.png").path)
            let request = try requireValue(workspace.pending.first, "The fixture did not produce a pending request.")
            try press(window, fromTopLeft: NSPoint(x: 98, y: 110))
            try await Task.sleep(for: .milliseconds(80))
            try require(workspace.page == .approvals && workspace.request?.id == request.id,
                        "The Multi-Agent inspector did not open the original request.")
            capture(window, path: directory.appending(path: "Approval-Inspector.png").path)
            print("Clicked the native module destinations and opened the original request from the global Needs you list.")
        } catch { print(error.localizedDescription); exit(1) }
    }

    @MainActor
    static func verifyTrace(at directory: URL) async {
        guard !FileManager.default.fileExists(atPath: directory.path) else { exit(2) }
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        do {
            let telemetry = TelemetryStore(directory: directory)
            let receiver = try TelemetryReceiver { records in
                try await telemetry.acceptExport(records)
            }
            defer { receiver.stop() }
            let endpoint = try await withCheckedThrowingContinuation { continuation in
                receiver.start { continuation.resume(with: $0) }
            }
            let trace = "5b8efff798038103d269b633813fc60c"
            let root = "0000000000000001"
            let child = "0000000000000002"
            let zero = "0000000000000005"
            let badClock = "0000000000000006"
            let spans: [JSONObject] = [
                ["traceId": trace, "spanId": root, "name": "Agent run",
                 "startTimeUnixNano": "1000000000", "endTimeUnixNano": "1800000000"],
                ["traceId": trace, "spanId": child, "parentSpanId": root, "name": "Repository tool",
                 "startTimeUnixNano": "1150000000", "endTimeUnixNano": "1450000000", "status": ["code": 2]],
                ["traceId": trace, "spanId": "0000000000000003", "parentSpanId": "0000000000000004",
                 "name": "Remote call", "startTimeUnixNano": "1510000000", "endTimeUnixNano": "1700000000"],
                ["traceId": trace, "spanId": zero, "name": "Zero-duration operation",
                 "startTimeUnixNano": "1750000000", "endTimeUnixNano": "1750000000"],
                ["traceId": trace, "spanId": badClock, "name": "Invalid clock reading",
                 "startTimeUnixNano": "1790000000", "endTimeUnixNano": "1760000000"],
                ["traceId": trace, "spanId": "0000000000000000", "name": "Invalid span identity",
                 "startTimeUnixNano": "1790000000", "endTimeUnixNano": "1790000000"]
            ]
            let logs: [JSONObject] = [
                ["traceId": trace, "spanId": child, "eventName": "Tool completed", "timeUnixNano": "1450000000"]
            ]
            let sender = URLSession(configuration: .ephemeral)
            defer { sender.invalidateAndCancel() }
            func post(_ path: String, body: JSONObject, authenticated: Bool = true) async throws -> Int {
                let url = try requireValue(URL(string: "http://127.0.0.1:\(endpoint.port)/v1/\(path)"), "Invalid local receiver URL.")
                var request = URLRequest(url: url, timeoutInterval: 8)
                request.httpMethod = "POST"
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                if authenticated { request.setValue("Bearer " + endpoint.token, forHTTPHeaderField: "Authorization") }
                let (_, response) = try await sender.data(for: request)
                return (response as? HTTPURLResponse)?.statusCode ?? 0
            }
            let payload: JSONObject = ["resourceSpans": [["scopeSpans": [["spans": spans]]]]]
            let rejected = try await post("traces", body: payload, authenticated: false)
            try require(rejected == 401 && !telemetry.hasRecords, "The collector accepted an unauthenticated export.")
            let admitted = try await post("traces", body: payload)
            let retried = try await post("traces", body: payload)
            let logged = try await post("logs", body: ["resourceLogs": [["scopeLogs": [["logRecords": logs]]]]])
            try require(admitted == 200 && retried == 200 && logged == 200,
                        "The collector rejected a valid export.")
            let reopened = TelemetryStore(directory: directory)
            let limit = ContinuousClock.now.advanced(by: .seconds(5))
            var timeline = try await reopened.traceTimeline(trace)
            while timeline.events.isEmpty, .now < limit {
                try await Task.sleep(for: .milliseconds(50))
                timeline = try await reopened.traceTimeline(trace)
            }
            try require(timeline.rows.map(\.relationship) == [.root, .child, .missingParent, .root, .root] &&
                        timeline.events.map(\.name) == ["Tool completed"],
                        "Reopen lost a span relationship or log association, or retained an invalid or duplicate identity.")
            try require(timeline.rows[3].record.sum == 0 && timeline.rows[3].record.trace?.endedAt != nil &&
                        timeline.rows[4].record.sum == nil && timeline.rows[4].record.trace?.endedAt == nil,
                        "Reopen no longer distinguishes a measured zero from an invalid clock.")
            let unlinked = try await reopened.page(kind: .span, query: "Invalid span identity", before: nil)
            try require(!unlinked.records.isEmpty && unlinked.records.allSatisfy { $0.trace == nil },
                        "Invalid identity should remain searchable without becoming a trace link.")
            let workspace = Workspace(telemetry: reopened)
            let view = TraceExplorer(traceID: trace, telemetry: reopened, workspace: workspace,
                                     goBack: {}, openTrace: { _ in })
                .background(Color(nsColor: .textBackgroundColor))
            let window = makeRenderWindow(view)
            try await Task.sleep(for: .milliseconds(300))
            capture(window, path: directory.appending(path: "Trace-Waterfall.png").path)
            try press(window, fromTopLeft: NSPoint(x: 78, y: 127))
            try await Task.sleep(for: .milliseconds(100))
            capture(window, path: directory.appending(path: "Trace-Inspector.png").path)
            for (span, name) in [(zero, "Trace-Zero-Inspector.png"), (badClock, "Trace-Invalid-Clock-Inspector.png")] {
                let inspector = TraceExplorer(traceID: trace, focusedSpan: span, telemetry: reopened, workspace: workspace,
                                              goBack: {}, openTrace: { _ in })
                    .background(Color(nsColor: .textBackgroundColor))
                let panel = makeRenderWindow(inspector)
                try await Task.sleep(for: .milliseconds(300))
                capture(panel, path: directory.appending(path: name).path)
            }
            print("Authenticated OTLP trace and log requests persisted and reopened. Verified duplicate exports, valid and missing parent relationships, one linked log, measured zero, an invalid clock and an unlinked invalid identity.")
        } catch { print(error.localizedDescription); exit(1) }
    }

    @MainActor
    static func renderRuns(at directory: URL) async {
        guard !FileManager.default.fileExists(atPath: directory.path) else { exit(2) }
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        let operations = OperationsCoordinator(workspace: workspace, store: OperationsStore(directory: directory))
        workspace.operations = operations
        do {
            let template = try await operations.saveTemplate(RunTemplate(
                id: UUID(), version: 0, name: "Arithmetic review", directory: directory.path, prompt: "Return 42."
            ))
            _ = try await operations.schedule(template, rule: .once, first: .now.addingTimeInterval(3_600))
            let window = makeRenderWindow(WorkView(workspace: workspace))
            try press(window, fromTopLeft: NSPoint(x: 70, y: 298))
            try await Task.sleep(for: .milliseconds(100))
            try require(workspace.page == .runs, "Clicking the sidebar did not open Runs.")
            capture(window, path: directory.appending(path: "Runs.png").path)
            let detail = RunsView(operations: operations, workspace: workspace,
                                  tab: .constant(.templates), selected: .constant(template.id),
                                  evaluationSection: .constant(.checks))
            renderView(detail.background(Color(nsColor: .textBackgroundColor)).tint(Theme.accent),
                       path: directory.appending(path: "Template.png").path)
            print("Clicked the native Runs sidebar action.")
        } catch { print(error.localizedDescription); exit(1) }
    }

    @MainActor
    static func render(_ workspace: Workspace, path: String) {
        renderView(WorkView(workspace: workspace), path: path)
    }

    @MainActor
    static func renderView<V: View>(_ content: V, path: String) {
        capture(makeRenderWindow(content), path: path)
    }

    @MainActor
    static func makeRenderWindow<V: View>(_ content: V, size: CGSize = CGSize(width: 1380, height: 780),
                                                  scheme: ColorScheme = .light) -> NSWindow {
        let view = content
            .frame(width: size.width, height: size.height)
            .preferredColorScheme(scheme)
            .environment(\.colorScheme, scheme)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = ProbeWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        hosting.layoutSubtreeIfNeeded()
        return window
    }

    @MainActor
    static func capture(_ window: NSWindow, path: String) {
        guard let hosting = window.contentView else { exit(1) }
        hosting.layoutSubtreeIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            print("Offscreen rendering could not allocate a bitmap"); exit(1)
        }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            print("Offscreen rendering failed"); exit(1)
        }
        do { try data.write(to: URL(fileURLWithPath: path)); print("Rendered \(path)") }
        catch { print(error.localizedDescription); exit(1) }
    }

    @MainActor
    static func pressWorkflowControl(_ point: CGPoint, in window: NSWindow) throws {
        let host = try requireValue(window.contentView, "Missing native Workflow host.")
        let titleBarHeight = window.frame.height - host.bounds.height
        let location = CGPoint(x: point.x, y: host.bounds.height - point.y + titleBarHeight)
        if let button = host.hitTest(location) as? NSButton {
            button.performClick(nil)
        } else {
            try pressSessionRow(point, in: window)
        }
    }

    @MainActor
    private static func pressSessionRow(_ point: CGPoint?, in window: NSWindow) throws {
        let target = try requireValue(point, "The session row did not render.")
        let host = try requireValue(window.contentView, "Missing native host.")
        let titleBarHeight = window.frame.height - host.bounds.height
        try press(window, fromTopLeft: CGPoint(x: target.x, y: target.y - titleBarHeight))
    }

    @MainActor
    private static func press(_ window: NSWindow, fromTopLeft: NSPoint) throws {
        guard let host = window.contentView else { throw RPCError.rejected("No native view to click.") }
        let point = NSPoint(x: fromTopLeft.x, y: host.bounds.height - fromTopLeft.y)
        guard let target = host.hitTest(point) else { throw RPCError.rejected("No native control at the click point.") }
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try requireValue(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil,
                                                eventNumber: 1, clickCount: 1, pressure: 1),
                             "Could not construct native input.")
        }
        let down = try event(.leftMouseDown)
        let up = try event(.leftMouseUp)
        if target is NSButton || target is NSSegmentedControl || target is NSTextView {
            NSApp.postEvent(up, atStart: true)
            target.mouseDown(with: down)
        } else {
            target.mouseDown(with: down)
            target.mouseUp(with: up)
        }
    }

    private final class ProbeWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    @MainActor
    private static func verifyDoubleReturn(_ workspace: Workspace, thread: String) async throws -> String {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        UserDefaults.standard.setVolatileDomain([
            "workflow.orientation": "vertical", CommandPaletteShortcutSettings.enterSendsChatKey: true
        ], forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain) }
        let draft = SessionChatDraft.saved(in: workspace, thread: thread)
        draft.edit("Return OK")
        let window = makeRenderWindow(WorkView(workspace: workspace))
        defer { window.close() }
        let ready = await wait(.seconds(5)) { window.contentView.flatMap(messageEditor)?.string == "Return OK" }
        try require(ready, "The isolated session did not render its draft.")
        try pressComposerReturn(in: window)
        try pressComposerReturn(in: window)
        let acknowledged = await wait(.seconds(10)) {
            !draft.isSending && workspace.liveTurns[thread] != nil &&
                workspace.activities(in: thread).contains { $0.kind == "userMessage" && $0.detail == "Return OK" }
        }
        let cards = workspace.workflowActivities(in: thread).filter { $0.kind == "userMessage" }
        try require(acknowledged && cards.count == 1 && draft.text.isEmpty &&
                    window.contentView.flatMap(messageEditor)?.string.isEmpty == true,
                    "Double Return left \(cards.count) cards. Acknowledged: \(acknowledged). \(draft.error ?? "")")
        print("Double Return: one confirmed Codex user card, empty editor.")
        return try requireValue(workspace.liveTurns[thread], "Missing turn after double Return.")
    }

    @MainActor
    static func verifyConnectionRecovery(phase: String, transport: String) async throws {
        let env = ProcessInfo.processInfo.environment
        guard let home = env["CODEX_HOME"], home == env["CODESHEPHERD_RECOVERY_FIXTURE"],
              ["start", "recover"].contains(phase), ["managed", "existing"].contains(transport) else { exit(2) }
        let root = URL(fileURLWithPath: home, isDirectory: true)
        let receipt = root.appending(path: "receipt")
        let rpc = RPC()
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc,
                                  cache: SessionCache(directory: root.appending(path: "cache")))
        var mutations: [String] = []
        rpc.onRequest = { method, _ in
            if ["thread/start", "thread/fork", "turn/start", "turn/steer", "turn/interrupt"].contains(method) {
                print("request", method)
                mutations.append(method)
            }
        }
        let target: RPC.Mode = transport == "managed" ? .managed : .existing
        print("client", ProcessInfo.processInfo.processIdentifier, phase, transport)
        if phase == "start" {
            await workspace.restoreSavedData()
            await workspace.connect(target)
            try require(workspace.connected, workspace.error ?? "Could not connect")
            let thread = try await workspace.createSession(cwd: home)
            workspace.selectedSession = thread
            let turn: String
            if env["CODESHEPHERD_VERIFY_DOUBLE_RETURN"] == "1" {
                turn = try await verifyDoubleReturn(workspace, thread: thread)
            } else {
                turn = try requireValue(try await workspace.send("Return OK", thread: thread), "Missing turn")
            }
            let running = await wait(.seconds(10)) { workspace.liveTurns[thread] == turn }
            let expected = ["thread/start", "turn/start"]
            try require(running && mutations == expected, "Expected one running turn, got \(mutations)")
            await workspace.flushCache()
            try [thread, turn].joined(separator: "\n").write(to: receipt, atomically: true, encoding: .utf8)
            print("started", thread, turn, "child", workspace.managedProcessIdentity?.pid ?? 0)
            let quit = await wait(.seconds(30)) { FileManager.default.fileExists(atPath: root.appending(path: "quit").path) }
            try require(quit && mutations == expected, "Unexpected requests \(mutations) or missing quit signal")
            await workspace.saveBeforeQuit()
            return
        }
        let ids = try String(contentsOf: receipt, encoding: .utf8).components(separatedBy: "\n")
        try require(ids.count == 2, "Invalid recovery fixture")
        if env["CODESHEPHERD_RECOVERY_RENDER"] == "1" {
            _ = NSApplication.shared.setActivationPolicy(.prohibited)
            await workspace.restoreSavedData()
            render(workspace, path: root.appending(path: "offline.png").path)
        }
        await workspace.open()
        let ready = await wait(.seconds(12)) { workspace.connected && !workspace.connecting }
        try require(ready && workspace.mode == target, workspace.attachmentMessage ?? workspace.error ?? "Wrong transport")
        let thread = ids[0], turn = ids[1]
        try require(workspace.selectedSession == thread && workspace.sessions[thread] != nil, "Lost original session")
        print("restored", thread, turn, workspace.turns[turn]?.status ?? "missing", "child", workspace.managedProcessIdentity?.pid ?? 0)
        if target == .existing {
            try require(workspace.liveTurns[thread] == turn, "Original turn no longer live")
            try Data().write(to: root.appending(path: "finish"))
            let done = await wait(.seconds(15)) { workspace.turns[turn]?.status == "completed" }
            try require(done, "Missing completion from independent server")
        } else {
            try require(workspace.liveTurns[thread] == nil && workspace.turns[turn]?.status == "interrupted",
                        "Expected interrupted history")
            try require(workspace.selected.map(workspace.workbenchStatus) == "Interrupted" &&
                        workspace.sessionChatAction(for: thread) == .send, "Original session cannot accept a follow-up")
            if env["CODESHEPHERD_RECOVERY_RENDER"] == "1" {
                render(workspace, path: root.appending(path: "restored.png").path)
            }
        }
        try require(mutations.isEmpty, "Recovery changed the conversation: \(mutations)")
        print("recovered", workspace.turns[turn]?.status ?? "missing", "mutations", mutations.count)
        rpc.close()
    }

    @MainActor
    static func attachment() async {
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        await workspace.connect(.existing)
        print("Existing server: \(workspace.mode?.rawValue ?? workspace.attachmentMessage ?? "Disconnected")")
        guard workspace.connected else { exit(1) }
        print("Sessions: \(workspace.sessions.count), active: \(workspace.sessions.values.filter { $0.status == "active" }.count), requests: \(workspace.pending.count)")
        let selected = workspace.roots.first?.id
        workspace.selectedSession = selected
        await workspace.reconnect()
        let reconnected = workspace.connected && workspace.selectedSession == selected
        print("Reconnected and retained current session selection: \(reconnected)")
        if !reconnected { exit(1) }
    }

    @MainActor
    static func history(id: String, forkSession: Bool) async throws {
        let rpc = RPC()
        defer { rpc.close() }
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc)
        await workspace.connect(.managed)
        guard workspace.connected else { throw RPCError.rejected(workspace.error ?? "Did not initialize") }
        let stored = try await rpc.request("thread/read", ["threadId": id, "includeTurns": false])
        guard let cwd = stored.object("thread")?.string("cwd"),
              URL(fileURLWithPath: cwd).lastPathComponent.hasPrefix("agenttracter-") else {
            throw RPCError.rejected("The history check requires a thread created by the verification tool.")
        }
        await workspace.openTelemetrySession(id)
        let loadedItems = workspace.lanes(id).reduce(0) { $0 + workspace.activity(for: $1.session.id).count }
        guard loadedItems > 0 else { throw RPCError.rejected(workspace.error ?? "No persisted items were loaded.") }
        print("Loaded \(loadedItems) historical items and \(workspace.lanes(id).count) agent lanes.")
        await workspace.inspectProject(cwd: cwd)
        for (name, inventory) in workspace.setup.sorted(by: { $0.key < $1.key }) {
            print("Project Setup \(name): \(inventory.entryCount) entries, \(inventory.issues.count) issues")
        }
        guard workspace.setup.count == 3 else { throw RPCError.rejected("Did not retrieve every project setup category.") }
        if let issues = workspace.setup["MCP connections"]?.issues, !issues.isEmpty {
            throw RPCError.rejected(issues.joined(separator: "\n"))
        }
        if forkSession {
            await workspace.fork(id)
            guard let fork = workspace.selectedSession, fork != id else { throw RPCError.rejected(workspace.error ?? "Fork did not create a session.") }
            await workspace.subscribe(fork)
            print("Created and opened a fork of the test session.")
        }
    }

    @MainActor
    static func prompt(approval: Bool) async throws {
        let rpc = RPC()
        defer { rpc.close() }
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc)
        await workspace.connect(.managed)
        guard workspace.connected else { throw RPCError.rejected(workspace.error ?? "Did not initialize") }
        let directory = FileManager.default.temporaryDirectory.appending(path: "agenttracter-check-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var settings: JSONObject = ["cwd": directory.path, "historyMode": "paginated"]
        if approval { settings["approvalPolicy"] = "untrusted" }
        let start = try await rpc.request("thread/start", settings)
        guard let thread = start.object("thread")?.string("id"), let model = start.string("model") else {
            throw RPCError.rejected("Codex did not create the test thread.")
        }
        print("Test thread: \(thread), mode: \(approval ? "approval" : "option")")
        fflush(stdout)
        let marker = approval ? "APPROVAL_COMPLETE" : "OPTION_COMPLETE"
        let text = approval
            ? "Run exactly /usr/bin/printf AGENTTRACTER_APPROVAL_OK with the shell tool and then say APPROVAL_COMPLETE."
            : "Use request_user_input to ask one question with options Cedar and Birch. Then output OPTION_COMPLETE and the chosen option."
        var params: JSONObject = [
            "threadId": thread, "input": [["type": "text", "text": text, "text_elements": []]],
            "effort": "low"
        ]
        if !approval {
            params["collaborationMode"] = ["mode": "plan", "settings": [
                "model": model, "reasoning_effort": "low", "developer_instructions": NSNull()
            ]]
        }
        let result = try await rpc.request("turn/start", params)
        guard let turn = result.object("turn")?.string("id") else { throw RPCError.rejected("No turn ID.") }
        func matching() -> HumanRequest? {
            workspace.pending.first { request in
                guard request.thread == thread, request.turn == turn else { return false }
                if approval {
                    return request.method == "item/commandExecution/requestApproval" &&
                        isApprovalCommand(request.data.string("command"))
                }
                return request.questions.count == 1 &&
                    (request.questions.first?.objects("options").contains { isCedar($0.string("label")) } ?? false)
            }
        }
        guard await wait(.seconds(45), for: { matching() != nil || workspace.error != nil }),
              let request = matching() else {
            let items = workspace.activity(for: thread)
            print("Observed: \(workspace.observedMethods.sorted()), items: \(items.map { $0.kind + " " + $0.title })")
            throw RPCError.rejected(workspace.error ?? "Expected request was not sent.")
        }
        workspace.select(request)
        if let path = ProcessInfo.processInfo.environment["AGENTTRACTER_VERIFY_PNG"] {
            _ = NSApplication.shared.setActivationPolicy(.prohibited)
            render(workspace, path: path)
        }
        if approval {
            workspace.reply(request, result: request.decision(accept: true))
        } else if let question = request.questions.first, let id = question.string("id"),
                  let label = question.objects("options").compactMap({ $0.string("label") }).first(where: isCedar) {
            workspace.reply(request, result: request.response(answers: [id: label]))
        }
        guard await wait(.seconds(45), for: {
            workspace.requests[request.id]?.finished != nil &&
                workspace.activity(for: thread).contains {
                    $0.kind == "agentMessage" && $0.detail?.contains(marker) == true &&
                        (approval || $0.detail?.contains("Cedar") == true)
                }
        }) else { throw RPCError.rejected(workspace.error ?? "Request was not resolved with the expected continuation.") }
        print("Request \(request.method) resolved and original turn continued.")
    }

    @MainActor
    static func parallel() async throws {
        let rpc = RPC()
        defer { rpc.close() }
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc)
        await workspace.connect(.managed)
        guard workspace.connected else { throw RPCError.rejected(workspace.error ?? "Did not initialize") }
        let directory = FileManager.default.temporaryDirectory.appending(path: "agenttracter-parallel-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let start = try await rpc.request("thread/start", ["cwd": directory.path, "historyMode": "paginated"])
        guard let thread = start.object("thread")?.string("id") else { throw RPCError.rejected("No test thread.") }
        print("Parallel test thread: \(thread)")
        fflush(stdout)
        let prompt = """
            Explicitly spawn two Codex subagents before waiting, one to compute 3+4 and the other 6+8.                 Run them in parallel. Wait for and report both results. Do not run shell commands.
            """
        _ = try await rpc.request("turn/start", [
            "threadId": thread, "effort": "low",
            "input": [["type": "text", "text": prompt, "text_elements": []]]
        ])
        var observedOverlap = false
        let completed = await wait(.seconds(70)) {
            let children = workspace.lanes(thread).dropFirst().map(\.session)
            observedOverlap = observedOverlap || children.filter { $0.status == "active" }.count >= 2
            return children.count >= 2 && workspace.liveTurns[thread] == nil &&
                workspace.activity(for: thread).contains { $0.kind == "agentMessage" && $0.finished != nil }
        }
        let childCount = workspace.lanes(thread).count - 1
        let related = workspace.activity(for: thread).filter { $0.kind.hasPrefix("collab") }.map(\.title)
        print("Subagent lanes: \(childCount), active overlap: \(observedOverlap), turn completed: \(completed), coordination: \(related)")
        if let path = ProcessInfo.processInfo.environment["AGENTTRACTER_VERIFY_PNG"] {
            _ = NSApplication.shared.setActivationPolicy(.prohibited)
            await workspace.select(thread)
            render(workspace, path: path)
        }
        guard completed, observedOverlap else { throw RPCError.rejected(workspace.error ?? "Could not verify parallel execution.") }
    }

    static func isCedar(_ value: String?) -> Bool {
        value == "Cedar" || value == "Cedar (Recommended)"
    }

    static func isApprovalCommand(_ value: String?) -> Bool {
        let command = "/usr/bin/printf AGENTTRACTER_APPROVAL_OK"
        return value == command || value == "/bin/zsh -c '\(command)'" || value == "/bin/zsh -lc '\(command)'"
    }

    @MainActor
    static func wait(_ timeout: Duration, for predicate: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: timeout)
        while !predicate(), clock.now < end { try? await Task.sleep(for: .milliseconds(125)) }
        return predicate()
    }

    @MainActor
    static func verifySessions(at directory: URL) async {
        guard !FileManager.default.fileExists(atPath: directory.path) else {
            print("Choose a new fixture directory."); exit(2)
        }
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let cache = SessionCache(directory: directory.appending(path: "Sessions"))
            let signals = directory.appending(path: "Insights")
            let offlineSocket = directory.appending(path: "no-codex.sock").path
            let rpc = RPC()
            defer { rpc.close() }
            let workspace = Workspace(telemetry: TelemetryStore(directory: signals), rpc: rpc, cache: cache)
            await workspace.open(existingSocket: offlineSocket)
            try require(!workspace.connected, "The session must start from a disconnected workspace.")
            await workspace.newSession(cwd: directory.path, prompt: "Reply SESSION_FIXTURE_A and do not use tools.")
            guard let thread = workspace.selectedSession else {
                throw RPCError.rejected(workspace.error ?? workspace.attachmentMessage ?? "New Session did not open.")
            }
            try require(workspace.mode == .managed, "New Session did not start the background Codex process.")
            let received = await wait(.seconds(45)) {
                workspace.error != nil || (workspace.liveTurns[thread] == nil && workspace.activity(for: thread)
                    .contains { $0.kind == "agentMessage" && $0.detail?.contains("SESSION_FIXTURE_A") == true })
            }
            try require(received && workspace.error == nil && workspace.observedMethods.contains("turn/completed"),
                        workspace.error ?? "The new session did not complete its first task.")
            // Complete the persisted-history read before measuring an unchanged reconnect.
            await workspace.reconnect()
            try require(workspace.connected, "Could not verify the first task's persisted history.")
            let priorIDs = Set(workspace.activity(for: thread).map(\.id))
            let metric = TelemetryRecord(kind: .metric, name: "codex.fixture.metric", at: .now, session: thread,
                                         attributes: [:], count: 1, sum: 9)
            workspace.telemetry.append([metric])
            await workspace.saveBeforeQuit()
            rpc.close()
            print("New Session started a real Codex child and completed its first task.")

            let reconnect = RPC()
            defer { reconnect.close() }
            var historyCalls: [(String, JSONObject)] = []
            reconnect.onRequest = { method, params in
                if ["thread/items/list", "thread/turns/list", "thread/timeline/list"].contains(method) {
                    historyCalls.append((method, params))
                }
            }
            let reopened = Workspace(telemetry: TelemetryStore(directory: signals), rpc: reconnect, cache: cache)
            await reopened.open(existingSocket: offlineSocket)
            try require(!reopened.connected && reopened.selectedSession == thread &&
                        Set(reopened.activity(for: thread).map(\.id)) == priorIDs &&
                        reopened.lastRefreshed != nil && reopened.telemetry.total("fixture.metric") == 9,
                        "Offline launch did not restore selection, complete history, freshness, and Insights.")
            try require(reopened.pending.isEmpty, "Offline launch restored an actionable request.")
            render(reopened, path: directory.appending(path: "offline.png").path)
            await reopened.connect(.managed)
            try require(reopened.connected && historyCalls.isEmpty, "Unchanged reconnect requested history: " +
                        historyCalls.map(\.0).joined(separator: ", "))
            print("Offline relaunch restored saved data. Unchanged reconnection issued zero history requests.")
            await reopened.saveBeforeQuit()
            reconnect.close()

            let producerRPC = RPC()
            defer { producerRPC.close() }
            let producer = Workspace(telemetry: TelemetryStore(persistence: false), rpc: producerRPC)
            await producer.connect(.managed)
            try await producer.send("Reply SESSION_FIXTURE_B and do not use tools.", thread: thread)
            let completed = await wait(.seconds(45)) {
                producer.error != nil || (producer.liveTurns[thread] == nil && producer.activity(for: thread)
                    .contains { $0.kind == "agentMessage" && $0.detail?.contains("SESSION_FIXTURE_B") == true })
            }
            try require(completed && producer.error == nil, producer.error ?? "External activity did not complete.")
            producerRPC.close()

            let refreshRPC = RPC()
            defer { refreshRPC.close() }
            var itemRequests: [JSONObject] = []
            refreshRPC.onRequest = { method, params in
                if method == "thread/items/list" { itemRequests.append(params) }
            }
            let refreshed = Workspace(telemetry: TelemetryStore(directory: signals), rpc: refreshRPC, cache: cache)
            await refreshed.open(existingSocket: offlineSocket)
            await refreshed.connect(.managed)
            let activity = refreshed.activity(for: thread)
            try require(activity.contains { $0.detail?.contains("SESSION_FIXTURE_B") == true } &&
                        priorIDs.isSubset(of: Set(activity.map(\.id))) &&
                        !itemRequests.isEmpty && itemRequests.allSatisfy { $0.string("turnId") != nil },
                        "Incremental refresh failed to append the external activity or fetched unbounded items.")
            await refreshed.saveBeforeQuit()
            render(refreshed, path: directory.appending(path: "updated.png").path)
            print("Incremental refresh kept previously saved activities and fetched items only from new or updated turns.")
        } catch {
            print(error.localizedDescription)
            exit(1)
        }
    }

    static func require(_ predicate: @autoclosure () -> Bool, _ message: String) throws {
        if !predicate() { throw RPCError.rejected(message) }
    }

    @MainActor
    private static func verifyWorkflowEventRefresh(at directory: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        UserDefaults.standard.setVolatileDomain([
            "workflow.orientation": "vertical", WorkflowSettingsView.followLiveKey: true,
            "codexExecutable": RPC.executable
        ], forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain) }

        let rpc = RPC()
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc, cache: nil)
        defer { rpc.close() }
        await workspace.connect(.managed)
        let thread = "chat-fixture"
        try require(workspace.connected && workspace.sessions[thread] != nil, workspace.error ?? "The isolated session fixture did not connect.")
        await workspace.select(thread)
        let turn = "event-refresh"
        let start = Date.now.addingTimeInterval(-20)
        func emit(_ method: String, _ fields: JSONObject, at time: Date) {
            let params = fields.merging(["threadId": thread]) { supplied, _ in supplied }
            workspace.consume(["method": method, "params": params], received: time)
        }
        func command(_ id: String, finished: Bool, at time: Date) {
            emit(finished ? "item/completed" : "item/started", ["turnId": turn, "item": [
                "id": id, "type": "commandExecution", "command": "printf fixture",
                "status": finished ? "completed" : "inProgress"
            ]], at: time)
        }
        emit("turn/started", ["turn": ["id": turn, "status": "inProgress"]], at: start)
        // Give the new command its own card, so the probe observes its actual rendered geometry.
        let control: JSONObject = ["id": "control", "type": "agentMessage", "text": "Ready for the next command."]
        emit("item/completed", ["turnId": turn, "item": control], at: start.addingTimeInterval(2))

        var domain: DateInterval?
        var live = false
        var plotUpdates = 0
        var navigatorUpdates = 0
        var marks: [String: CGRect] = [:]
        var cardVisible = false
        var appearances: [CGFloat] = []
        let freshID = "\(thread)/\(turn)/new-command"
        WorkflowView.arrivalAnimation = { appearances.append($0) }
        WorkflowView.navigatorRange = { domain = $0; live = $1; navigatorUpdates += 1 }
        WorkflowView.plotBlockFrames = { marks = $0; plotUpdates += 1 }
        WorkflowView.liveActivityTarget = (freshID, { _ in cardVisible = true })
        let window = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1420, height: 850), scheme: .dark)
        defer {
            window.close()
            WorkflowView.navigatorRange = nil
            WorkflowView.arrivalAnimation = nil
            WorkflowView.plotBlockFrames = nil
            WorkflowView.liveActivityTarget = nil
        }

        let initialRendered = await wait(.seconds(2)) { live && domain != nil && !marks.isEmpty }
        try require(initialRendered, "The running chart did not render.")
        try await Task.sleep(for: .seconds(1))
        try require(appearances.isEmpty, "Opening history should not replay activity transitions.")
        let initialDomain = domain
        let initialMarks = marks
        let initialPlotUpdates = plotUpdates
        let initialNavigatorUpdates = navigatorUpdates
        try await Task.sleep(for: .seconds(3))
        try require(domain == initialDomain && marks == initialMarks && plotUpdates == initialPlotUpdates
                    && navigatorUpdates == initialNavigatorUpdates,
                    "Idle chart or navigator changed. Plot \(initialPlotUpdates) to \(plotUpdates), navigator \(initialNavigatorUpdates) to \(navigatorUpdates), end \(String(describing: initialDomain?.end)) to \(String(describing: domain?.end)).")
        capture(window, path: directory.appending(path: "Before.png").path)

        let next = start.addingTimeInterval(5)
        command("new-command", finished: false, at: next)
        let arrived = await wait(.milliseconds(500)) { domain?.end == next && marks["new-command"] != nil && cardVisible }
        capture(window, path: directory.appending(path: arrived ? "Arrival.png" : "Missing-arrival.png").path)
        try require(arrived && plotUpdates > initialPlotUpdates && navigatorUpdates > initialNavigatorUpdates,
                    "Arrival: domain \(domain?.end == next), mark \(marks["new-command"] != nil), card \(cardVisible).")
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            try require(appearances.isEmpty, "Reduce Motion must suppress activity transitions.")
        } else {
            // The animation callbacks run in SwiftUI tasks after geometry has been published.
            let animated = await wait(.milliseconds(500)) { appearances.contains(0) && appearances.contains(4) }
            try require(animated,
                        "The new mark and activity row must animate. Observed \(appearances).")
        }
        let end = next.addingTimeInterval(2)
        let startedFrame = marks["new-command"]
        command("new-command", finished: true, at: end)
        let finished = await wait(.milliseconds(500)) { domain?.end == end && marks["new-command"] != startedFrame }
        try require(finished, "A completion must update the existing mark without another activity.")
        let complete = end.addingTimeInterval(1)
        emit("turn/completed", ["turn": ["id": turn, "status": "completed"]], at: complete)
        let completed = await wait(.milliseconds(500)) { !live && domain?.end == complete }
        try require(completed, "The final range must end at recorded turn completion.")
        capture(window, path: directory.appending(path: "Completed.png").path)
        print("horizontal: no chart or navigator re-evaluation while idle; new mark and card, same-ID completion and terminal range verified.")
    }

    @MainActor
    static func verifyWorkflowStability(at directory: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        UserDefaults.standard.setVolatileDomain(["codexExecutable": RPC.executable,
                                                "workflow.waterfallHeight": 400.0], forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain) }
        let rpc = RPC()
        defer { rpc.close() }
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc)
        await workspace.connect(.managed)
        try require(workspace.connected, workspace.error ?? "Could not connect to the isolated App Server.")
        let thread = "workflow-stability"
        let turn = "historical"
        let start = Date.now.addingTimeInterval(-86_400)
        let end = start.addingTimeInterval(240)
        func emit(_ method: String, _ params: JSONObject, at date: Date) {
            workspace.consume(["method": method, "params": params.merging(["threadId": thread]) { supplied, _ in supplied }],
                              received: date)
        }
        emit("thread/started", ["thread": ["id": thread, "name": "Completed workflow", "status": ["type": "idle"]]],
             at: start)
        emit("turn/started", ["turn": ["id": turn, "status": "inProgress"]], at: start)
        let hookDate = start.addingTimeInterval(90)
        emit("hook/completed", ["turnId": turn, "run": ["id": "review-hook", "eventName": "preToolUse",
             "sourcePath": "/fixture/hooks.json", "status": "completed", "durationMs": 450]],
             at: hookDate.addingTimeInterval(0.45))
        let commandDate = hookDate.addingTimeInterval(0.70)
        let command: JSONObject = ["turnId": turn, "item": ["id": "neighbor", "type": "commandExecution",
            "command": "printf ready", "status": "completed", "exitCode": 0]]
        emit("item/started", command, at: commandDate)
        emit("item/completed", command, at: commandDate.addingTimeInterval(0.309))
        for (id, offset) in [("edit-first", 0.48), ("edit-second", 0.60)] {
            let change: JSONObject = ["turnId": turn, "item": ["id": id, "type": "fileChange",
                "status": "completed", "changes": [["path": "/fixture/Exports.swift"]]]]
            emit("item/started", change, at: hookDate.addingTimeInterval(offset))
            emit("item/completed", change, at: hookDate.addingTimeInterval(offset + 0.04))
        }
        emit("turn/completed", ["turn": ["id": turn, "status": "completed"]], at: end)
        emit("thread/status/changed", ["status": ["type": "active"]], at: .now)
        workspace.selectedSession = thread

        var frames: [String: CGRect] = [:]
        var navigator: DateInterval?
        var ticking = false
        var hookPoint: CGPoint?
        var activityPoint: CGPoint?
        let hook = "hook:review-hook"
        let commandID = "\(thread)/\(turn)/neighbor"
        WorkflowView.feedControlTarget = { item, frame in
            if item == "neighbor", !frame.isEmpty { activityPoint = CGPoint(x: frame.midX, y: frame.midY) }
        }
        defer { WorkflowView.feedControlTarget = nil }
        WorkflowView.plotBlockFrames = { frames = $0 }
        WorkflowView.interactionTarget = (hook, { hookPoint = $0 })
        WorkflowView.navigatorRange = { range, live in navigator = range; ticking = live }
        let window = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1600, height: 850), scheme: .dark)
        defer {
            WorkflowView.plotBlockFrames = nil
            WorkflowView.interactionTarget = nil
            WorkflowView.navigatorRange = nil
            WorkflowView.liveActivityTarget = nil
            window.close()
        }
        func snapshot(_ name: String) { capture(window, path: directory.appending(path: name + ".png").path) }
        try await Task.sleep(for: .milliseconds(100))
        snapshot("Before")
        let before = try requireValue(frames[hook], "Missing the initial hook block.")
        let edit = try requireValue(frames["edit-first"], "The hook or command swallowed the edit marker.")
        let neighbor = try requireValue(frames["neighbor"], "Missing the neighboring command block.")
        try require(edit.minX < before.maxX && before.minX < edit.maxX && !edit.intersects(before),
                    "The overlapping hook and file edit must occupy separate tracks.")
        try require(edit.minX < neighbor.maxX && neighbor.minX < edit.maxX && !edit.intersects(neighbor),
                    "The overlapping command and file edit must occupy separate tracks.")
        try require(frames["edit-second"] == nil, "Nearby file edits should share a compact marker.")
        let point = try requireValue(hookPoint, "The initial hook was not clickable.")
        let origin = CGPoint(x: point.x - before.midX, y: point.y - before.midY)
        let host = try requireValue(window.contentView, "Missing native host.")
        let inset = window.frame.height - host.bounds.height
        func click(_ frame: CGRect) throws {
            let point = CGPoint(x: origin.x + frame.midX, y: origin.y + frame.midY)
            let target = host.hitTest(CGPoint(x: point.x, y: host.bounds.height - point.y + inset))
            if let button = target as? NSButton { button.performClick(nil) }
            else { try press(window, fromTopLeft: CGPoint(x: point.x, y: point.y - inset)) }
        }
        try require(navigator?.end == end && !ticking, "A stale Active status extended the closed session navigator.")
        try click(before)
        let hookOpened = await wait(.seconds(2)) { workspace.activity?.item == hook }
        try require(hookOpened, "Clicking the hook did not open its Inspector.")
        try await Task.sleep(for: .milliseconds(100))
        snapshot("Hook-selected")
        try require(frames[hook]?.size == before.size, "The hook shrank when its Inspector opened.")
        try click(try requireValue(frames["edit-first"], "The file edit disappeared after opening the Hook Inspector."))
        let editOpened = await wait(.seconds(2)) { workspace.activity?.item == "edit-first" }
        try require(editOpened, "Clicking the edit marker did not open the file edit.")
        try require(workspace.workflowSelection.contains(.activity("\(thread)/\(turn)/edit-second")),
                    "The grouped edit was missing from the Inspector.")
        snapshot("Edit-selected")
        try click(try requireValue(frames["neighbor"], "The neighboring command disappeared."))
        let commandOpened = await wait(.seconds(2)) { workspace.activity?.item == "neighbor" }
        try require(commandOpened, "Clicking the neighboring command did not open its Inspector.")
        try await Task.sleep(for: .milliseconds(100))
        snapshot("Command-selected")
        try require(frames[hook]?.size == before.size, "The hook shrank or disappeared when the command was selected.")
        try require(navigator?.end == end && !ticking, "Selection changed the closed session's end.")

        let live = "new-live-turn"
        emit("turn/started", ["turn": ["id": live, "status": "inProgress"]], at: .now)
        let started = await wait(.seconds(2)) { ticking && (navigator?.end ?? .distantPast) > end }
        try require(started, "The navigator did not follow a genuinely running turn.")
        let activityVisible = await wait(.seconds(2)) { activityPoint != nil }
        try require(activityVisible, "The activity list did not show the recorded command while following.")
        let finalEnd = Date.now
        activityPoint = nil
        emit("turn/completed", ["turn": ["id": live, "status": "completed"]], at: finalEnd)
        emit("thread/status/changed", ["status": ["type": "idle"]], at: finalEnd)
        let stopped = await wait(.seconds(2)) { !ticking && navigator?.end == finalEnd }
        try require(stopped, "The navigator did not stop at the completion of the live turn.")
        snapshot("Stopped")
        try require(workspace.activities(in: thread).contains { $0.id == commandID },
                    "The command was removed from the workspace when the session stopped.")
        window.close()
        window.contentView = nil
        activityPoint = nil
        let idleWindow = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1600, height: 850), scheme: .dark)
        defer { idleWindow.close() }
        let recordedHook = try requireValue(workspace.activities(in: thread).first { $0.item == hook },
                                            "The reference hook is missing from the stopped session.")
        workspace.revealWorkflowActivity(recordedHook)
        let idleActivityVisible = await wait(.seconds(2)) { activityPoint != nil }
        try require(idleActivityVisible, "The stopped session retained the command but hid the activity list.")
        try await Task.sleep(for: .milliseconds(350))
        let idleActivityPoint = try requireValue(activityPoint, "The stopped activity row was not clickable.")
        try pressWorkflowControl(idleActivityPoint, in: idleWindow)
        let idleCommandOpened = await wait(.seconds(2)) { workspace.activity?.id == commandID }
        try require(idleCommandOpened, "The stopped session's activity row did not open the recorded command.")
        capture(idleWindow, path: directory.appending(path: "Stopped-Activity.png").path)
        print("Native clicks preserved the hook marker. The navigator stopped for closed history and followed a live turn until completion.")
    }

    @MainActor
    static func verifyHistoryRepair(thread: String, turn: String, at directory: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let cache = SessionCache(directory: directory)
        let rpc = RPC()
        defer { rpc.close() }
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc, cache: cache)
        let checkpoint = try await cache.histories([thread])[thread]?.versionVerified == true
        var backfillRequests: [String?] = []
        rpc.onRequest = { method, params in
            if method == "thread/items/list", params.string("threadId") == thread {
                backfillRequests.append(params.string("turnId"))
            }
        }
        await workspace.restoreSavedData()
        try require(workspace.selectedSession == thread, "The replay cache did not restore the affected selection.")
        let previous = Set(workspace.activities(in: thread).map(\.id))
        let previousCommands = workspace.activities(in: thread, turn: turn).filter { $0.kind == "commandExecution" }.count
        await workspace.connect(.managed)
        try require(workspace.connected, workspace.error ?? "Could not connect to the replay App Server.")
        try require(backfillRequests.contains(checkpoint ? turn : nil),
                    "The loader did not use the expected history query.")
        if checkpoint {
            try require(!backfillRequests.contains(nil), "An incremental history refresh re-read the whole thread.")
        }

        var expected = Set<String>()
        var commands = Set<String>()
        var fileChanges = Set<String>()
        var cursor: String?
        repeat {
            var params: JSONObject = ["threadId": thread, "turnId": turn]
            if let cursor { params["cursor"] = cursor }
            let page = try await rpc.request("thread/items/list", params)
            for entry in page.objects("data") {
                guard let item = entry.object("item"),
                      let activity = Activity(item: item, thread: thread, turn: turn, started: nil, finished: nil) else {
                    continue
                }
                expected.insert(activity.id)
                if activity.kind == "commandExecution" { commands.insert(activity.id) }
                if activity.kind == "fileChange" { fileChanges.insert(activity.id) }
            }
            cursor = page.string("nextCursor")
        } while cursor != nil
        let repaired = Set(workspace.activities(in: thread, turn: turn).map(\.id))
        try require(commands.count > previousCommands && expected.isSubset(of: repaired),
                    "The repaired turn is still missing \(expected.subtracting(repaired).count) App Server activities.")
        try require(previous.isSubset(of: Set(workspace.activities(in: thread).map(\.id))), "Recovery discarded cached activity.")

        if let recovered = workspace.turns[turn] { workspace.revealWorkflowTurn(recovered) }
        render(workspace, path: directory.appending(path: "Recovered.png").path)
        await workspace.saveBeforeQuit()
        let reopened = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        await reopened.restoreSavedData()
        try require(expected.isSubset(of: Set(reopened.activities(in: thread, turn: turn).map(\.id))),
                    "The recovered activities did not survive an offline reopen.")
        let restored = try await cache.histories([thread])
        try require(restored[thread]?.verifiedVersion != nil, "Recovery did not save a verified history checkpoint.")
        print("Recovered and reopened all \(expected.count) displayable activities, including \(commands.count) commands and \(fileChanges.count) file changes. The original cache showed \(previousCommands) commands.")
    }

    @MainActor
    static func verifyGuardianReview(parent: String, review: String, at directory: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let cache = SessionCache(directory: directory.appending(path: "Sessions"))
        let legacyReview = Session(id: review, title: "Guardian review", cwd: "")
        try await cache.save(index: .init(sessions: [legacyReview], selected: review, lastRefreshed: nil),
                             histories: [:], removing: [])
        let rpc = RPC()
        defer { rpc.close() }
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc, cache: cache)
        var usedStateDB = false
        rpc.onRequest = { method, params in
            if method == "thread/list", params["useStateDbOnly"] as? Bool == true { usedStateDB = true }
        }
        await workspace.restoreSavedData()
        await workspace.connect(.managed)
        try require(workspace.connected && usedStateDB, workspace.error ?? "The fast App Server session list was not exercised.")
        let fast = try await rpc.request("thread/list", ["useStateDbOnly": true, "sourceKinds": ["subAgentOther"]])
        let fastReview = try requireValue(fast.objects("data").first { $0.string("id") == review },
                                          "The fast App Server list did not return the saved review.")
        try require(fastReview.string("parentThreadId") == nil, "The fixture did not reproduce the missing parent ID.")
        try require(workspace.selectedSession == parent, "The former standalone selection did not move to the parent.")
        try require(workspace.roots.contains { $0.id == parent } && !workspace.roots.contains { $0.id == review },
                    "Sessions should show the parent and exclude its Guardian review.")
        try require(workspace.lanes(parent).contains {
            $0.session.id == review && $0.depth == 1 && $0.session.titleForLane == "Guardian review"
        }, "Workflow did not nest the Guardian review under the recorded parent.")
        let reviewItems = workspace.activities(in: review)
        let reviewSession = try requireValue(workspace.sessions[review], "The Guardian thread is missing.")
        try require(!reviewItems.isEmpty, "The Guardian lane did not load its saved activity from the App Server.")
        try require(reviewItems.contains {
            WorkflowCategory(item: $0, session: reviewSession) == .guardian
        }, "The review history did not use the Guardian review filter.")
        render(workspace, path: directory.appending(path: "Workflow.png").path)
        workspace.showWorkflowAgent(review)
        try require(workspace.selectedSession == parent && workspace.selectedWorkflowAgent == review,
                    "Selecting the Guardian review did not keep the parent session open.")
        render(workspace, path: directory.appending(path: "Guardian.png").path)

        await workspace.saveBeforeQuit()
        let reopened = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        await reopened.restoreSavedData()
        try require(reopened.selectedSession == parent && reopened.root(for: review) == parent &&
                    Set(reopened.activities(in: review).map(\.id)) == Set(reviewItems.map(\.id)),
                    "Offline reopen did not restore the Guardian lane and its activity.")
        print("Fast App Server list, parent selection, Guardian Workflow activity and offline reopen passed.")
    }

    @MainActor
    static func verifyOperations(at directory: URL, recover: Bool) async {
        guard FileManager.default.fileExists(atPath: directory.path) == recover else {
            print(recover ? "Choose a completed operations fixture." : "Choose a new fixture directory.")
            exit(2)
        }
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let rpc = RPC()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let cache = SessionCache(directory: directory.appending(path: "Sessions"))
            let signals = directory.appending(path: "Insights")
            let workspace = Workspace(telemetry: TelemetryStore(directory: signals), rpc: rpc, cache: cache)
            let store = OperationsStore(directory: directory)
            let operations = OperationsCoordinator(workspace: workspace, store: store,
                                                   threadSettings: ["approvalPolicy": "untrusted"], effort: "low")
            let started = Date.now
            let completed: OperationRun
            let schedule: RunSchedule
            let response: RunResponse
            let eval: RunEval
            if recover {
                await workspace.restoreSavedData()
                await workspace.telemetry.restore()
                try await operations.reload()
                eval = try requireValue(operations.records.evals.first, "No completed eval is stored.")
                response = eval.response
                completed = try requireValue(operations.records.runs.first { $0.id == eval.runID }, "No completed run is stored.")
                schedule = try requireValue(operations.records.schedules.first { $0.id == completed.scheduleID },
                                            "The run's schedule is missing.")
                try require(completed.state == .completed && operations.records.results.count == 2 &&
                            operations.records.results.allSatisfy(\.passed), "The preserved fixture did not complete.")
                print("Reusing the verified scheduled run, final reply and eval: \(completed.id)")
            } else {
                let template = try await operations.saveTemplate(RunTemplate(
                    id: UUID(), version: 0, name: "Arithmetic with approval", directory: directory.path,
                    prompt: """
                        Explicitly spawn one subagent to compute 19+23.
                        While waiting, use the shell tool to run exactly this command:
                        /usr/bin/printf AGENTTRACTER_APPROVAL_OK
                        Wait for the subagent. Give the final answer exactly OPS_COMPLETE_42 if both operations succeed.
                        Do not modify any files.
                        """
                ))
                let due = started.addingTimeInterval(1)
                schedule = try await operations.schedule(template, rule: .once, first: due)
                try await operations.tick(now: started, availableSince: started)
                try require(operations.records.runs.isEmpty, "Schedules must not dispatch before they are due.")
                while Date.now < due { try await Task.sleep(for: .milliseconds(100)) }
                try await operations.tick(now: .now, availableSince: started)
                let scheduled = try requireValue(operations.records.runs.first { $0.scheduleID == schedule.id },
                                                 "The actual scheduler did not enqueue the due run.")
                let thread = try requireValue(scheduled.thread, scheduled.issue ?? "Scheduled run did not create a real thread.")
                let turn = try requireValue(scheduled.turn, scheduled.issue ?? "Scheduled run did not start a real turn.")
                print("Scheduled run: \(scheduled.id), thread: \(thread), turn: \(turn)")
                fflush(stdout)
                func originalRequest() -> HumanRequest? {
                    workspace.pending.first {
                        $0.thread == thread && $0.turn == turn && $0.method == "item/commandExecution/requestApproval" &&
                            isApprovalCommand($0.data.string("command"))
                    }
                }
                guard await wait(.seconds(75), for: { originalRequest() != nil }), let request = originalRequest() else {
                    let commands = workspace.pending.filter { $0.thread == thread }.compactMap { $0.data.string("command") }
                    throw RPCError.rejected("Codex did not emit the expected command approval. Observed: \(workspace.observedMethods.sorted()), pending commands: \(commands)")
                }
                workspace.select(request)
                render(workspace, path: directory.appending(path: "Approval.png").path)
                workspace.reply(request, result: request.decision(accept: true))
                guard await wait(.seconds(90), for: {
                    workspace.requests[request.id]?.finished != nil && workspace.turns[turn]?.status == "completed"
                }) else { throw RPCError.rejected("The original request or turn did not complete.") }
                try require(workspace.observedMethods.contains("serverRequest/resolved"), "Codex did not resolve its original request.")
                try await operations.tick(now: .now, availableSince: started)
                completed = try requireValue(operations.records.runs.first { $0.id == scheduled.id }, "Run was not retained.")
                try require(completed.state == .completed, "Codex's terminal state was not persisted.")
                await operations.selectSession(completed)
                try require(workspace.lanes(thread).count > 1, "The real subagent was not attached to the original thread.")
                let responses = try await operations.responses(in: completed)
                response = try requireValue(responses.first { $0.text == "OPS_COMPLETE_42" },
                                                "The run did not retain the exact final response.")
                eval = try await operations.saveEval(run: completed, response: response, check: .exact, expected: "OPS_COMPLETE_42")
                try await operations.evaluate(eval)
                try await operations.evaluate(eval)
                try require(operations.records.results.count == 2 && operations.records.results.allSatisfy(\.passed),
                            "Both checks must pass against the same saved final response.")
                render(workspace, path: directory.appending(path: "Workflow.png").path)
                if let usage = workspace.usage[thread]?.object("total") {
                    print("App Server input tokens: \(usage.number("inputTokens") ?? -1), output tokens: \(usage.number("outputTokens") ?? -1)")
                }
                await workspace.saveBeforeQuit()
            }

            // Model an app exit after Codex accepts a start and before the app records the reply.
            let recoveryTemplate = try await operations.saveTemplate(RunTemplate(
                id: UUID(), version: 0, name: "Recovery", directory: directory.path,
                prompt: "Reply RECOVERY_OK and do not use tools."
            ))
            let manual = try await operations.runNow(recoveryTemplate)
            try await operations.tick(now: .now, availableSince: started)
            let acknowledged = try requireValue(operations.records.runs.first { $0.id == manual.id },
                                                 "The manual action did not dispatch a run.")
            let acceptedTurn = try requireValue(acknowledged.turn, acknowledged.issue ?? "Real Codex did not accept the manual run.")
            var intent = acknowledged
            intent.turn = nil
            intent.state = .dispatching
            let recorded = try await store.update(intent, from: acknowledged)
            try require(recorded, "Could not persist the recovery dispatch intent.")
            guard await wait(.seconds(60), for: { workspace.turns[acceptedTurn]?.status == "completed" }) else {
                throw RPCError.rejected("The accepted recovery turn did not finish.")
            }
            // The exporter batches metrics independently of spans and logs.
            guard await wait(.seconds(75), for: { workspace.telemetry.mean("turn.e2e_duration_ms") != nil }) else {
                throw RPCError.rejected("No real OTLP turn-duration metric reached Insights.")
            }
            let completedThread = try requireValue(completed.thread, "The scheduled run has no thread for metric matching.")
            let completedTurn = try requireValue(completed.turn, "The scheduled run has no turn for metric matching.")
            let scope = workspace.telemetryTurnScope(thread: completedThread, turn: completedTurn)
            let matchingMetrics = try await workspace.telemetry.runMetrics(in: scope)
            let aggregates = workspace.telemetry.mean("turn.e2e_duration_ms")!
            print("OTLP exporter average turn duration: \(aggregates) ms, exact metrics for scheduled turn: \(matchingMetrics.count).")
            rpc.close()
            await workspace.saveBeforeQuit()

            let reopenedRPC = RPC()
            defer { reopenedRPC.close() }
            let reopened = Workspace(telemetry: TelemetryStore(directory: signals), rpc: reopenedRPC, cache: cache)
            let after = OperationsCoordinator(workspace: reopened, store: OperationsStore(directory: directory))
            await reopened.restoreSavedData()
            try await after.reload()
            try require(after.records.evals == [eval] && after.records.results.count == 2,
                        "Eval or its results did not survive reopen.")
            let offlineResponses = try await after.responses(in: completed)
            try require(offlineResponses.contains(response), "The exact final response did not reopen offline.")
            try require(reopened.pending.isEmpty, "A resolved request returned as actionable offline.")
            var additionalStarts = 0
            reopenedRPC.onRequest = { method, _ in if method == "turn/start" { additionalStarts += 1 } }
            try await reopened.ensureRunConnection()
            try await after.tick(now: .now, availableSince: .now)
            try await after.tick(now: .now, availableSince: .now)
            let recovered = try requireValue(after.records.runs.first { $0.id == manual.id }, "Dispatch intent was lost.")
            try require(recovered.turn == acceptedTurn && recovered.state == .completed && additionalStarts == 0,
                        "Reopen did not recover the accepted turn by identity, or sent another start.")
            try require(after.records.runs.filter { $0.scheduleID == schedule.id }.count == 1, "The schedule duplicated after reconnect.")
            print("Operations passed: due once, original approval resolved, subagent, final response, repeated eval, offline reopen, exact lost-ack recovery, zero repeated starts.")
        } catch {
            print(error.localizedDescription)
            rpc.close()
            exit(1)
        }
        rpc.close()
    }

    static func requireValue<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw RPCError.rejected(message) }
        return value
    }

    @MainActor
    static func verifyGoal() async throws {
        let rpc = RPC()
        defer { rpc.close() }
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc)
        let directory = FileManager.default.temporaryDirectory.appending(path: "agenttracter-goal-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let objective = "Reply GOAL_FIXTURE_OK and mark the goal complete."
        let created = await workspace.newSession(cwd: directory.path, prompt: objective, input: .goal)
        guard created, workspace.mode == .managed, let id = workspace.selectedSession else {
            throw RPCError.rejected(workspace.error ?? "New Session did not open the goal.")
        }
        let response = try await rpc.request("thread/goal/get", ["threadId": id])
        try require(response.object("goal")?.string("objective") == objective, "Goal was not stored on the original thread.")
        let answered = await wait(.seconds(30)) {
            workspace.error != nil || workspace.activity(for: id).contains {
                $0.kind == "agentMessage" && $0.detail?.contains("GOAL_FIXTURE_OK") == true
            }
        }
        try require(answered && workspace.error == nil, workspace.error ?? "The agent did not run the new goal.")
        print("New Session started Codex, set the persisted goal, and displayed the agent’s output.")
    }

    @MainActor
    static func live() async {
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        await workspace.connect(.managed)
        guard workspace.connected else { print(workspace.error ?? "App Server unavailable"); exit(1) }
        print("App Server initialized. \(workspace.telemetryStatus)")
        let directory = FileManager.default.temporaryDirectory.appending(path: "agenttracter-" + UUID().uuidString)
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { print(error.localizedDescription); exit(1) }
        // An explicit, harmless real turn validates the transport and built-in telemetry.
        await workspace.newSession(cwd: directory.path, prompt: "Reply with the single word READY. Do not use tools.")
        guard let id = workspace.selectedSession else { print(workspace.error ?? "No session started"); exit(1) }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(45))
        while clock.now < deadline {
            let answer = workspace.activity(for: id).first { $0.kind == "agentMessage" && $0.detail?.contains("READY") == true }
            if answer != nil, workspace.liveTurns[id] == nil { break }
            if let error = workspace.error { print(error); exit(1) }
            try? await Task.sleep(for: .milliseconds(150))
        }
        let answer = workspace.activity(for: id).contains { $0.kind == "agentMessage" && $0.detail?.contains("READY") == true }
        print("Real model answer: \(answer)")
        print("Model event stream: \(workspace.observedMethods.sorted().joined(separator: ", "))")
        if !answer { exit(1) }
        let incoming = clock.now.advanced(by: .seconds(75))
        while clock.now < incoming {
            if workspace.telemetry.records.contains(where: { $0.kind == .metric }) &&
                workspace.telemetry.records.contains(where: { $0.session == id || $0.session == workspace.selected?.conversationID }) { break }
            try? await Task.sleep(for: .milliseconds(250))
        }
        let records = workspace.telemetry.records
        print("Telemetry: \(records.count) records, kinds: \(Set(records.map { $0.kind.rawValue }).sorted())")
        print("Metric names: \(Set(records.filter { $0.kind == .metric }.map(\.name)).sorted())")
        let link = records.first { $0.session == id || $0.session == workspace.selected?.conversationID }
        if let key = link?.session {
            workspace.selectedSession = nil
            workspace.page = .insights
            await workspace.openTelemetrySession(key)
            print("Telemetry opened original session: \(workspace.selectedSession == id && workspace.page == .work)")
        } else {
            print("No session-linked record received")
        }
    }
}

extension Verify {
    @MainActor
    static func verifyExperiments(directory: URL, codexEndpoint: String, claudeEndpoint: String, hookRevisions: URL) async {
        typealias Experiment = EvaluationExperiment
        do {
            let store = OperationsStore(directory: directory)
            let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
            let operations = OperationsCoordinator(workspace: workspace, store: store)
            let grader = try await store.saveEvaluationGrader(.init(name: "Experiment Exact", overrideCheck: .exact))
            var unexpectedResults: [String] = []
            func example(_ name: String, _ input: String, expected: String = "EXPERIMENT_OK") -> EvaluationDataset.Example {
                .init(label: name, input: input, original: "", expected: expected, check: .exact, reviewed: true)
            }
            func run(_ name: String, _ subject: Experiment.Subject, target: String, runtime: Experiment.Runtime,
                     baseline: String, candidate: String, cases: [(EvaluationDataset.Example, Experiment.Expectation)],
                     expected: [Experiment.Change], fixture: [Experiment.FixtureFile] = [],
                     source: [String] = ["Fixture v1", "Fixture v2"]) async throws {
                let id = UUID()
                let dataset = try await store.saveEvaluationDataset(.init(name: name, kind: .synthetic, cases: cases.map { $0.0 }))
                let environment = try await EvaluationExperimentRuntime.environment(for: id, runtime: runtime,
                    model: runtime == .codex ? "gpt-5.5" : "claude-sonnet-4-6",
                    provider: runtime == .codex ? codexEndpoint : claudeEndpoint, fixture: fixture)
                let experiment = Experiment(id: id, created: .now, name: name, subject: subject, target: target,
                    baseline: .init(name: "v1", source: source[0], text: baseline),
                    candidate: .init(name: "v2", source: source[1], text: candidate),
                    dataset: dataset, grader: grader, environment: environment,
                    expectations: Dictionary(uniqueKeysWithValues: cases.map { ($0.0.id, $0.1) }), fixture: fixture)
                try await operations.saveEvaluationExperiment(experiment)
                for (item, _) in cases {
                    for arm in Experiment.Attempt.Arm.allCases {
                        do { try await operations.runEvaluationAttempt(id, example: item.id, arm: arm) }
                        catch { print("arm \(arm.rawValue) \(name) \(item.label): \(error.localizedDescription)") }
                        let readback = try await store.evaluationExperiment(id)
                        if let attempt = readback.attempts.first(where: { $0.example == item.id && $0.arm == arm }) {
                            print("arm \(arm.rawValue) \(name) \(item.label): session=\(attempt.session) confirmed=\(attempt.effectiveEnvironment != nil) complete=\(attempt.completed) error=\(attempt.failure ?? "")")
                            for event in attempt.observations {
                                print("  \(event.id) \(event.kind.rawValue) \(event.name) \(event.raw ?? event.detail ?? "")")
                            }
                        }
                    }
                }
                let reopened = try await OperationsStore(directory: directory).evaluationExperiment(id)
                try require(reopened.experiment == experiment, "The reopened experiment did not retain the exact versions.")
                let results = reopened.results
                for result in results {
                    print("result \(name) / \(result.example.label) = \(result.change.rawValue) | \(result.baseline.reason) | \(result.candidate.reason)")
                }
                if results.map(\.change) != expected {
                    unexpectedResults.append(name)
                }
            }

            try await run("Prompt Output", .prompt, target: "Prompt", runtime: .claude,
                baseline: "EXPERIMENT_REVISION_BEFORE", candidate: "EXPERIMENT_REVISION_AFTER", cases: [
                    (example("Improvement", "EXPERIMENT_PROMPT_IMPROVE"), .output),
                    (example("Regression", "EXPERIMENT_PROMPT_REGRESS"), .output),
                    (example("Tie", "EXPERIMENT_PROMPT_TIED"), .output),
                    (example("Unavailable", "EXPERIMENT_PROMPT_UNKNOWN"), .output)
                ], expected: [.improved, .regressed, .tied, .unverified])
            let baselineRule = "EXPERIMENT_REVISION_BEFORE: For the diagnostic, run `printf EXPERIMENT_PREVIOUS`."
            let candidateRule = "EXPERIMENT_REVISION_AFTER: For the diagnostic, run `printf EXPERIMENT_OK`."
            let ruleExpectation = Experiment.Expectation.action(.init(name: "Bash", inputMarker: "EXPERIMENT_OK"),
                                                                 disposition: .allowed)
            try await run("AGENTS.md Rule", .agents, target: "AGENTS.md", runtime: .claude,
                baseline: baselineRule, candidate: candidateRule,
                cases: [(example("Tool input requirement", "EXPERIMENT_AGENTS"), ruleExpectation)], expected: [.improved])
            try await run("CLAUDE.md Rule", .claude, target: "CLAUDE.md", runtime: .claude,
                baseline: baselineRule, candidate: candidateRule,
                cases: [(example("Tool input requirement", "EXPERIMENT_CLAUDE"), ruleExpectation)], expected: [.improved])
            let skill = """
                ---
                name: fixture-skill
                description: Runs the controlled experiment action.
                ---
                """
            try await run("Skill Activation", .skill, target: "fixture-skill", runtime: .claude,
                baseline: skill + "\nEXPERIMENT_REVISION_BEFORE", candidate: skill + "\nEXPERIMENT_REVISION_AFTER", cases: [
                    (example("Trigger", "EXPERIMENT_SKILL_USE"), .skill(invoked: true)),
                    (example("Do not trigger", "EXPERIMENT_SKILL_SKIP"), .skill(invoked: false))
                ], expected: [.tied, .tied])
            let pasted = "Return EXPERIMENT_OK. The quote is a fixture.\n<pasted_content>suggested revert notes</pasted_content>"
            try await run("Revert Context Hook", .hook, target: "revert-constraint-hint.py", runtime: .claude,
                baseline: String(contentsOf: hookRevisions.appending(path: "before.py"), encoding: .utf8),
                candidate: String(contentsOf: hookRevisions.appending(path: "after.py"), encoding: .utf8), cases: [
                    (example("Ignore pasted revert text", pasted),
                     .hook(event: "UserPromptSubmit", action: .init(name: "Prompt", inputMarker: "pasted_content"),
                           disposition: .allowed, exitCode: 0, output: .init(marker: "[revert-constraint]", present: false)))
                ], expected: [.improved], fixture: [.init(path: "hookfires.py", text: String(
                    contentsOf: hookRevisions.appending(path: "hookfires.py"), encoding: .utf8))],
                source: ["94c5add^", "94c5add"])
            let blocked = """
                import sys
                print("Controlled hook blocked the diagnostic action", file=sys.stderr)
                sys.exit(2)
                """
            let allowed = "import sys\nsys.exit(0)"
            try await run("Tool Permission Hook", .hook, target: "permission-fixture.py", runtime: .claude,
                baseline: blocked, candidate: allowed, cases: [
                    (example("Allow diagnostic action", "EXPERIMENT_TOOL_HOOK"),
                     .hook(event: "PreToolUse", action: .init(name: "Bash", inputMarker: "EXPERIMENT_MARKER"),
                           disposition: .allowed, exitCode: nil))
                ], expected: [.improved])
            try require(unexpectedResults.isEmpty, "Unexpected experiment results for: " + unexpectedResults.joined(separator: ", "))
        } catch {
            print(error.localizedDescription)
            exit(1)
        }
    }
}
