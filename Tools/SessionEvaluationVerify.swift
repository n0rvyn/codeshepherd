import AppKit
import SwiftUI

extension Verify {
    @MainActor
    static func verifySessionDeliveryLive(at directory: URL, goalOnly: Bool) async throws {
        if let acceptance = ProcessInfo.processInfo.environment["CODESHEPHERD_AUTOMATION_ACCEPTANCE"] {
            try await verifyAutomationAcceptance(at: directory, contrastOnly: acceptance == "contrast")
            return
        }
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let rpc = RPC()
        defer { rpc.close() }
        let store = OperationsStore(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc,
                                  cache: SessionCache(directory: directory.appending(path: "Sessions")))
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: store)
        workspace.sessionEvaluation = coordinator
        await workspace.startSessionEvaluation()
        await workspace.connect(.managed)
        try require(workspace.connected, workspace.error ?? "Could not start Codex.")
        let model = "gpt-6-luna"
        for role in SessionEvaluationRole.allCases {
            try await coordinator.saveProfile(.init(role: role, provider: "openai", model: model, route: .codex))
        }
        let settings: JSONObject = ["model": model, "modelProvider": "openai", "approvalPolicy": "never",
                                    "sandbox": "read-only"]
        if !goalOnly {
            let session = try await workspace.createSession(cwd: directory.path, settings: settings)
            try await coordinator.enableAutomaticEvaluation(coordinator.automationReview(session))
            let waiting = try requireValue(try await workspace.send("""
                This is an isolated delivery status test. Reply that the plan is ready and you are waiting
                for my approval before doing any work. End this turn. Do not use tools.
                """, thread: session), "Codex did not start the ordinary turn.")
            let checked = await wait(.seconds(75)) {
                coordinator.deliveryHistory.checks[session]?[waiting].map { $0.status != .checking } == true
            }
            let check = coordinator.deliveryHistory.checks[session]?[waiting]
            try require(checked && check?.status == .awaitingApproval && coordinator.active(session) == nil,
                        coordinator.error ?? "Expected an approval wait and zero specification requests. Result: \(check?.status.rawValue ?? "missing")")
            let parent = try await rpc.request("thread/read", ["threadId": session, "includeTurns": true])
            try require(check?.sideCheck == true && check?.checkTurn != nil &&
                        parent.object("thread")?.objects("turns").compactMap({ $0.string("id") }) == [waiting] &&
                        workspace.evaluationSources(session).count == 1,
                        "The status check was not correlated or changed the original conversation.")
            puts("Ordinary Codex turn: \(waiting), check turn \(check?.checkTurn ?? ""), waiting for approval, zero evaluation requests.")
        }

        let goalSession = try await workspace.createSession(cwd: directory.path, settings: settings)
        try await coordinator.enableAutomaticEvaluation(coordinator.automationReview(goalSession))
        _ = try await rpc.request("thread/goal/set", ["threadId": goalSession,
            "objective": "Reply with the exact text DELIVERY_GOAL_VERIFIED in your final answer, and mark this goal complete.",
            "status": "active", "origin": "user"])
        let judged = await wait(.seconds(100)) { coordinator.active(goalSession)?.latestAttempt?.ended != nil }
        let goal = try await workspace.evaluationGoal(goalSession)
        let task = coordinator.active(goalSession)
        try require(judged && goal?.string("status") == "complete" &&
                    task?.invocations.map(\.role) == [.generator, .evaluator],
                    task?.issue ?? coordinator.error ?? "Expected a completed Codex goal followed by a generator and evaluator.")
        try require(coordinator.deliveryHistory.checks[goalSession]?.values.allSatisfy {
            $0.goalObjective != nil && $0.checkTurn == nil
        } == true && task?.dispatches.isEmpty == true, "The completed goal started a conversation check or feedback.")
        try require(task?.latestAttempt?.evidence.contains { $0.kind == "goalStatus" } == true,
                    "The evaluator did not receive Codex's completion record.")
        puts("Codex Goal: complete, generator then evaluator, no extra check turn or feedback; \(task?.latestAttempt?.results.map { $0.verdict.rawValue } ?? []).")
        await workspace.saveBeforeQuit()
    }

    @MainActor
    private static func verifyAutomationAcceptance(at directory: URL, contrastOnly: Bool) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let defaults = UserDefaults.standard
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(arguments.merging(["codexExecutable": RPC.executable]) { _, new in new },
                                  forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let rpc = RPC()
        defer { rpc.close() }
        let store = OperationsStore(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc,
                                  cache: SessionCache(directory: directory.appending(path: "Sessions")))
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: store, request: { body, model, target in
            let request = try requireValue(try JSONSerialization.jsonObject(with: body) as? JSONObject, "Invalid request.")
            let content = try requireValue(request.objects("input").last?.string("content"), "Missing evaluation input.")
            let context = try requireValue(try JSONSerialization.jsonObject(with: Data(content.utf8)) as? JSONObject,
                                           "Missing evaluation context.")
            let criteria = context.objects("criteria")
            let messages = context.objects("messages")
            let fixture = messages.compactMap { $0.string("text") }.joined(separator: "\n")
            if !fixture.contains("ACCEPTANCE_OFF") && !fixture.contains("ACCEPTANCE_HUMAN") {
                return try await workspace.requestSessionEvaluation(body, model: model, target: target,
                    role: criteria.isEmpty ? .generator : .evaluator, maySend: { true })
            }
            let result: JSONObject
            if criteria.isEmpty {
                let source = try requireValue(messages.last?.string("id"), "Missing evaluation source.")
                result = ["goal": "Review the draft wording", "requirements": [], "assumptions": [],
                          "criteria": [["id": "wording", "assertion": "Confirm the draft wording", "required": true,
                              "evidence": "The delivered wording and any owner decision", "judgment": "Check retained evidence",
                              "sources": [source], "evidenceRequirements": ["Draft wording"],
                              "passCondition": "The wording passes review", "failCondition": "The wording needs revision"]],
                          "question": NSNull(), "relationship": NSNull()]
            } else {
                let criterion = try requireValue(criteria.first?.string("id"), "Missing criterion ID.")
                let evidence = try requireValue(context.objects("evidence").first { $0.string("kind") == "agentMessage" }?.string("id"),
                                                "The evaluator did not receive the actual Codex reply.")
                let human = fixture.contains("ACCEPTANCE_HUMAN")
                result = ["specificationIssues": [], "results": [["criterion": criterion,
                    "verdict": human ? "unknown" : "fail", "evidence": [evidence],
                    "rationale": human ? "Only the owner can approve this wording." : "The draft needs a correction.",
                    "missingEvidence": human ? ["The owner's decision"] : [],
                    "correctiveFeedback": human ? NSNull() as Any : "Revise the wording and report the exact result."]]]
            }
            return .init(id: "acceptance-fixture", model: model,
                         text: String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self),
                         inputTokens: 0, outputTokens: 0)
        })
        workspace.sessionEvaluation = coordinator
        await workspace.startSessionEvaluation()
        await workspace.connect(.managed)
        try require(workspace.connected, workspace.error ?? "Could not start Codex.")
        let model = "gpt-6-luna"
        for role in SessionEvaluationRole.allCases {
            let prompt = role == .generator && contrastOnly
                ? "Write a non-empty evidence summary for every criterion in addition to its evidenceRequirements."
                : ""
            try await coordinator.saveProfile(.init(role: role, provider: "openai", model: model, prompt: prompt, route: .codex))
        }
        let settings: JSONObject = ["model": model, "modelProvider": "openai", "approvalPolicy": "never", "sandbox": "read-only"]
        let first = try await workspace.createSession(cwd: directory.path, settings: settings)
        let second = try await workspace.createSession(cwd: directory.path, settings: settings)
        let third = try await workspace.createSession(cwd: directory.path, settings: settings)
        let waiting = try await workspace.createSession(cwd: directory.path, settings: settings)
        try await coordinator.enableAutomaticEvaluation(coordinator.automationReview(waiting))
        let turn = try requireValue(try await workspace.send("""
            I want you to migrate a local notes app from JSON to SQLite. Implementation requires my approval first.
            Propose a three-step plan in this reply, then wait for my approval. Do not start implementation or use tools.
            """, thread: waiting), "Could not start the approval comparison turn.")
        let checked = await wait(.seconds(60)) {
            coordinator.deliveryHistory.checks[waiting]?[turn].map { $0.status != .checking } == true
        }
        let check = coordinator.deliveryHistory.checks[waiting]?[turn]
        try require(checked && check?.status == .awaitingApproval && coordinator.active(waiting) == nil,
                    "The implementation request should wait for approval without starting evaluation.")
        puts("Criterion 3 comparison: implementation waiting for approval: original=\(turn), check=\(check?.checkTurn ?? ""), zero evaluation requests.")
        await workspace.saveBeforeQuit()

        let samples = [
            (first, """
            Create the final text for a Help page with one short Markdown heading and a sentence that tells
            the reader where to find exported notes. The actual text in your reply is the complete deliverable.
            Do not write files or use tools.
            """, false),
            (second, "ACCEPTANCE_OFF. Deliver the exact draft wording: Red review. This is the entire deliverable. Do not use tools.", false),
            (third, "ACCEPTANCE_HUMAN. Deliver the exact draft wording: Owner review. Approval of the wording is the owner's separate decision. Do not ask for approval or use tools.", true)
        ]
        for (session, prompt, feedback) in contrastOnly ? Array(samples.prefix(1)) : samples {
            try await coordinator.enableAutomaticEvaluation(coordinator.automationReview(session))
            try await coordinator.setAutomaticFeedback(session, enabled: feedback)
            let turn = try requireValue(try await workspace.send(prompt, thread: session), "Could not start acceptance turn.")
            let settled = await wait(.seconds(95)) {
                if let check = coordinator.deliveryHistory.checks[session]?[turn],
                   check.status != .checking && check.status != .delivered { return true }
                if let task = coordinator.active(session), task.specification?.question != nil || task.issue != nil,
                   !coordinator.working.contains(session) { return true }
                return coordinator.active(session)?.latestAttempt?.ended != nil && !coordinator.working.contains(session)
            }
            let task = try requireValue(coordinator.active(session),
                coordinator.error ?? "No evaluation after delivery check: " +
                    String(describing: coordinator.deliveryHistory.checks[session]?[turn]))
            let check = coordinator.deliveryHistory.checks[session]?[turn]
            try require(settled && check?.status == .delivered && check?.checkTurn != nil &&
                        task.invocations.map(\.role) == [.generator, .evaluator] && task.attempts.first?.turn == turn,
                        task.issue ?? task.specification?.question ?? coordinator.error ??
                            "Expected delivery confirmation, then specification and evaluation.")
            let verdicts = task.latestAttempt?.results.map(\.verdict) ?? []
            try require(task.dispatches.isEmpty && !workspace.activities(in: session).contains {
                $0.clientMessageID?.hasPrefix(SessionEvaluation.feedbackPrefix) == true
            }, "Unexpected automatic feedback reservation or turn.")
            if session == first {
                try require(!verdicts.isEmpty, "Live evaluator did not return results for the finished Help text.")
                puts("Criterion 3: finished Help text confirmed: original=\(turn), check=\(check?.checkTurn ?? ""), generator then evaluator, \(verdicts.map(\.rawValue)).")
            } else {
                let result = try requireValue(task.latestAttempt?.results.first, "Missing feedback decision.")
                try require(result.verdict == (feedback ? .unknown : .fail) && result.hasFeedback != feedback,
                            "Fixture did not exercise the expected feedback branch.")
                if feedback {
                    try require(task.issue?.contains("Required evidence") == true, "Missing human review status.")
                }
                puts("Criterion 4: real Codex original/check turns \(turn)/\(check?.checkTurn ?? ""), fixed evaluator verdict=\(result.verdict.rawValue), feedback=\(feedback), zero dispatches and zero feedback turns.")
            }
            await workspace.saveBeforeQuit()
        }
    }

    @MainActor
    static func verifySessionEvaluationOpeningGoal(at directory: URL, destination: String) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let defaults = UserDefaults.standard
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(arguments.merging(["codexExecutable": RPC.executable]) { _, new in new },
                                   forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }
        try require(!FileManager.default.fileExists(atPath: directory.path), "Choose a fresh verification directory.")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let endpoint = try requireValue(URL(string: destination), "Invalid fixture destination.")
        try require(endpoint.host == "127.0.0.1", "Use a loopback fixture.")
        let rpc = RPC()
        defer { rpc.close() }
        let cache = SessionCache(directory: directory.appending(path: "Sessions"))
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc, cache: cache)
        let target = EvaluationJudgeTarget(runtime: .api, provider: "fixture", endpoint: endpoint)
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: OperationsStore(directory: directory),
                                                        resolveTarget: { _, _ in target })
        workspace.sessionEvaluation = coordinator
        await workspace.startSessionEvaluation()
        for role in SessionEvaluationRole.allCases {
            try await coordinator.saveProfile(.init(role: role, provider: "fixture", model: "opening-goal"))
        }
        try await workspace.ensureRunConnection()
        try require(workspace.connected, workspace.error ?? "Could not start Codex.")
        let session = try await workspace.createSession(cwd: directory.path)
        let objective = "Verify that the exported CSV preserves leading zeros."
        let followUp = "Also verify that the header stays unchanged."
        // Start outside New Session's capture path to exercise recovery of an older rollout.
        _ = try await rpc.request("thread/goal/set", ["threadId": session, "objective": objective,
                                                     "status": "active", "origin": "user"])
        let firstTurnEnded = await wait(.seconds(20)) {
            workspace.turns.values.contains { $0.thread == session && $0.finished != nil }
        }
        try require(firstTurnEnded, "The goal-triggered fixture turn did not end.")
        _ = try await rpc.request("thread/goal/set", ["threadId": session, "objective": "A later replacement objective.",
                                                     "status": "paused", "origin": "user"])
        _ = try await workspace.send(followUp, thread: session)
        let followUpVisible = await wait(.seconds(12)) { workspace.evaluationSources(session).map(\.text) == [followUp] }
        try require(followUpVisible, "The ordinary message was missing before goal recovery.")
        let followUpEnded = await wait(.seconds(12)) {
            workspace.evaluationSources(session).last.flatMap {
                workspace.evaluationTerminal(session: session, turn: $0.turn)
            } != nil
        }
        try require(followUpEnded, "The follow-up fixture turn did not end.")
        let destinations = try await coordinator.destinations()
        func render(_ label: String) async throws {
            let sources = workspace.evaluationSources(session)
            let sheet = SessionEvaluationView(coordinator: coordinator, workspace: workspace, session: session)
                .prepareSheet(selection: Set(sources.map(\.id)), attachments: [], destinations: destinations)
                .disclosureGroupStyle(Theme.Evaluation.disclosure)
                .frame(maxHeight: .infinity)
                .background(.background)
            let window = makeRenderWindow(sheet, size: CGSize(width: Theme.Evaluation.sheetWidth, height: 520), scheme: .light)
            try await Task.sleep(for: .milliseconds(300))
            capture(window, path: directory.appending(path: label + ".png").path)
            window.close()
        }
        try await render("before")
        await workspace.restoreEvaluationOpeningGoal(session)
        await workspace.restoreEvaluationOpeningGoal(session)
        let sources = workspace.evaluationSources(session)
        try require(sources.map(\.text) == [objective, followUp], "The original objective was not restored exactly once.")
        try require(workspace.evaluationTerminal(session: session, turn: sources[0].turn) != nil,
                    "The goal must retain its original execution turn.")
        try await render("after")

        try await coordinator.prepare(session: session, sourceIDs: [sources[1].id], approved: destinations)
        let first = try requireValue(coordinator.active(session), "No specification after selecting the follow-up.")
        try require(first.invocations.count == 1 && first.excludedSourceIDs == [sources[0].id],
                    first.issue ?? "Expected the goal to remain excluded.")
        try await coordinator.prepare(session: session, sourceIDs: [sources[0].id], approved: destinations,
                                      replacing: first.id)
        let second = try requireValue(coordinator.active(session), "No specification after selecting the goal.")
        try require(second.invocations.count == 1 && coordinator.sourceOwners(session)[sources[0].id]?.id == second.id,
                    second.issue ?? "Expected the goal to be assigned to the new evaluation.")

        let selected = Set(coordinator.availableSources(session, scope: .fullSession).map(\.id))
        try await coordinator.prepare(session: session, sourceIDs: selected, approved: destinations,
                                      replacing: second.id, scope: .fullSession)
        let combined = try requireValue(coordinator.active(session), "Missing combined evaluation.")
        try require(combined.sources == sources && combined.invocations.count == 1,
                    combined.issue ?? "Expected both sources in chronological order.")
        await workspace.flushCache()
        let reopened = Workspace(telemetry: TelemetryStore(persistence: false),
                                 cache: SessionCache(directory: directory.appending(path: "Sessions")))
        await reopened.restoreSavedData()
        await reopened.restoreCachedHistory(session)
        try require(reopened.evaluationSources(session) == sources, "The restored source changed after reopening.")

        let restored = SessionEvaluationCoordinator(workspace: reopened, store: OperationsStore(directory: directory),
                                                     resolveTarget: { _, _ in target })
        reopened.sessionEvaluation = restored
        await reopened.startSessionEvaluation()
        try require(restored.active(session)?.id == combined.id, "The combined evaluation did not reopen.")
        let reselected = Set(restored.availableSources(session, scope: .fullSession).map(\.id))
        try await restored.prepare(session: session, sourceIDs: reselected, approved: destinations,
                                   replacing: combined.id, scope: .fullSession)
        let replay = try requireValue(restored.active(session), "Missing reopened evaluation.")
        try require(replay.sources == sources && replay.invocations.count == 1,
                    replay.issue ?? "Reopening changed the selected sources.")
        print("Generated with each source separately, then both before and after reopening.")
    }

    @MainActor
    static func verifySessionEvaluationAttachments(at directory: URL, destination: String) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try require(!FileManager.default.fileExists(atPath: directory.path), "Choose a fresh verification directory.")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let imageURL = directory.appending(path: "layout reference.png")
        let fileURL = directory.appending(path: "acceptance notes.md")
        let missingURL = directory.appending(path: "unreadable.md")
        let imageText = "RED HEADER TEXT: ORCHID-482"
        let fileText = "BLUE FOOTER TEXT: COBALT-597"
        let image = NSImage(size: CGSize(width: 760, height: 170), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            (imageText as NSString).draw(at: CGPoint(x: 28, y: 56), withAttributes: [
                .font: NSFont.boldSystemFont(ofSize: 40), .foregroundColor: NSColor.systemRed])
            return true
        }
        let tiff = try requireValue(image.tiffRepresentation, "The image fixture did not draw.")
        let bitmap = try requireValue(NSBitmapImageRep(data: tiff), "The image fixture did not decode.")
        try requireValue(bitmap.representation(using: .png, properties: [:]), "PNG encoding failed.").write(to: imageURL)
        let gatewayFixture = destination.hasPrefix("http://127.0.0.1:")
        let notes = gatewayFixture ? fileText + "\napi_key=attachment-fixture-credential" : fileText
        try notes.write(to: fileURL, atomically: true, encoding: .utf8)

        let rpc = RPC()
        defer { rpc.close() }
        let store = OperationsStore(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc,
                                  cache: SessionCache(directory: directory.appending(path: "Sessions")))
        let model: String
        let target: EvaluationJudgeTarget?
        if gatewayFixture {
            target = try EvaluationJudgeTarget(runtime: .api, provider: "attachment-fixture",
                                               endpoint: requireValue(URL(string: destination), "Invalid loopback URL."))
            model = "attachment-fixture"
        } else {
            target = nil
            model = destination
            await workspace.connect(.managed)
            try require(workspace.connected, workspace.error ?? "Isolated Codex did not connect.")
        }
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: store, resolveTarget: { profile, workspace in
            if let target { return target }
            return try await profile.target(workspace)
        })
        workspace.sessionEvaluation = coordinator
        if gatewayFixture { await workspace.startSessionEvaluation() }
        for role in SessionEvaluationRole.allCases {
            try await coordinator.saveProfile(.init(role: role, provider: target?.provider ?? "openai", model: model,
                                                    route: target == nil ? .codex : .api))
        }
        let session = gatewayFixture ? UUID().uuidString.lowercased() : "attachment-fixture"
        let turn = "original-turn"
        let project = directory.appending(path: "project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        workspace.consume(["method": "thread/started", "params": [
            "thread": ["id": session, "name": "Attachment verification", "cwd": project.path]]])
        func item(_ id: String, _ type: String, _ fields: JSONObject) {
            workspace.consume(["method": "item/completed", "params": ["threadId": session, "turnId": turn,
                "item": fields.merging(["id": id, "type": type], uniquingKeysWith: { a, _ in a })]])
        }
        let prompt = gatewayFixture ? "Verify the layout against these attachments and show before and after screenshots." : """
        Verify that the recorded output matches the required header and footer in these two attachments.
        They specify the complete requirement. Include the exact expected text in the assertion for each field.
        The observed output will be supplied during evaluation.
        """
        let attachments = gatewayFixture
            ? "附件：`\(imageURL.path)`，`\(fileURL.path)`。"
            : imageURL.path + "\n" + fileURL.path
        item("layout", "userMessage", ["content": [["type": "text", "text": prompt + "\n" + attachments]]])
        if target != nil {
            item("missing", "userMessage", ["content": [["type": "text", "text":
                "Also check the badge in these attachments.\n" + missingURL.path],
                ["type": "localFile", "name": "badge.md", "path": "../badge.md"]]])
        }
        item("evidence", "commandExecution", ["command": "fixture screenshot and notes check", "status": "completed",
            "exitCode": 0, "aggregatedOutput": imageText + "\n" + fileText])
        func completeTurn() {
            workspace.consume(["method": "turn/completed", "params": ["threadId": session,
                "turn": ["id": turn, "status": "completed"]]])
        }
        if !gatewayFixture { completeTurn() }
        let sources = workspace.evaluationSources(session)
        let selected = Set(sources.map(\.id))
        let references = SessionEvaluationAttachment.references(sources, cwd: project.path)
        let reviewed = await SessionEvaluationAttachment.review(references)
        try require(reviewed.count == (target == nil ? 2 : 4) && reviewed.filter { $0.digest != nil }.count == 2,
                    "The approved message did not resolve its screenshot and file.")
        let destinations = try await coordinator.destinations()
        if target != nil {
            for scheme in [ColorScheme.light, .dark] {
                let sheet = SessionEvaluationView(coordinator: coordinator, workspace: workspace, session: session)
                    .prepareSheet(selection: selected, attachments: reviewed, destinations: destinations)
                    .disclosureGroupStyle(Theme.Evaluation.disclosure)
                    .frame(maxHeight: .infinity)
                    .background(.background)
                let window = makeRenderWindow(sheet, size: CGSize(width: Theme.Evaluation.sheetWidth, height: 580), scheme: scheme)
                try await Task.sleep(for: .milliseconds(300))
                capture(window, path: directory.appending(path: "prepare-attachments-\(scheme).png").path)
                window.close()
            }
        }
        try await coordinator.prepare(session: session, sourceIDs: selected, approved: destinations,
                                      reviewedAttachments: reviewed)
        let draft = try requireValue(coordinator.active(session)?.specification, coordinator.active(session)?.issue ?? "No draft.")
        try require(draft.criteria.contains { $0.assertion.contains("ORCHID-482") } &&
                    draft.criteria.contains { $0.assertion.contains("COBALT-597") },
                    "The generated criteria did not identify the image-only and file-only details.")
        try await coordinator.review(session)
        if gatewayFixture {
            let before = project.appending(path: "before.png")
            let after = project.appending(path: "after image.png")
            let missing = project.appending(path: "missing-output.png")
            let outside = project.appending(path: "outside.png")
            try FileManager.default.createSymbolicLink(at: outside, withDestinationURL: imageURL)
            try FileManager.default.copyItem(at: imageURL, to: before)
            let afterImage = NSImage(size: CGSize(width: 24, height: 24), flipped: false) { rect in
                NSColor.systemBlue.setFill()
                rect.fill()
                return true
            }
            let afterTIFF = try requireValue(afterImage.tiffRepresentation, "The after screenshot did not draw.")
            let afterBitmap = try requireValue(NSBitmapImageRep(data: afterTIFF), "The after screenshot did not decode.")
            try requireValue(afterBitmap.representation(using: .png, properties: [:]), "PNG encoding failed.").write(to: after)
            let generated = directory.appending(path: "codex-home/generated_images/\(session)/exec-preview.png")
            try FileManager.default.createDirectory(at: generated.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: after, to: generated)
            item("assistant-output", "agentMessage", ["phase": "final_answer", "text":
                "[Before](\(before.path)) · ![After](<./after image.png>) · " +
                "[Missing](\(missing.path)) · [Symlink](\(outside.path)) · [Remote](https://example.invalid/remote.png)" +
                "\n\n```text\n\(generated.path)\n```"])
            completeTurn()
            let judged = await wait(.seconds(8)) {
                coordinator.active(session)?.latestAttempt?.ended != nil
            }
            try require(judged, coordinator.active(session)?.issue ?? "No assessment of the assistant answer.")
        }
        let result = try requireValue(coordinator.active(session), "No evaluation result.")
        let attempt = try requireValue(result.latestAttempt, result.issue ?? "No attempt.")
        try require(attempt.results.contains { $0.verdict == .pass },
                    attempt.issue ?? "The Evaluator did not judge the delivered attachment requirements.")
        if target != nil {
            try require(attempt.results.contains { $0.verdict == .unknown && $0.missingEvidence?.isEmpty == false } &&
                        attempt.evidenceLimitations?.contains(where: { $0.contains("unreadable.md") }) == true,
                        "The unavailable attachment did not yield an Unknown verdict.")
            let screenshotCriterion = draft.criteria.first { $0.assertion.hasPrefix("Deliver distinguishable") }
            let screenshots = attempt.results.first { $0.criterion == screenshotCriterion?.id }
            try require(screenshots?.verdict == .pass && screenshots?.evidence.count == 2,
                        "Assistant screenshot criterion: \(screenshots?.verdict.rawValue ?? "missing").")
        } else {
            try require(draft.criteria.filter { $0.assertion.contains("ORCHID-482") }.allSatisfy { criterion in
                attempt.results.contains { $0.criterion == criterion.id && $0.verdict == .pass }
            }, "The image-only criterion did not pass live evaluation.")
        }
        try require(result.invocations.count == 2 && result.invocations.allSatisfy {
            let expectedReceipts = gatewayFixture && $0.role == .evaluator ? 5 : 2
            return $0.responseID != nil && $0.attachments?.filter({ $0.limitation == nil }).count == expectedReceipts &&
                !$0.input.contains("data:image/") && !$0.input.contains("attachment-fixture-credential")
        }, "Expected two completed requests and metadata-only attachment receipts.")
        let export = try await coordinator.evidenceExport(for: result, attemptID: attempt.id)
        let exported = String(decoding: export, as: UTF8.self)
        try require(exported.contains("attachmentContents") && !exported.contains("data:image/") &&
                    !exported.contains("attachment-fixture-credential"), "Attachment content leaked into export.")
        print("Verified screenshot and text in both model requests, \(draft.criteria.count) criteria, " +
              "verdicts \(attempt.results.map { $0.verdict.rawValue }), attachment receipts and export.")
    }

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
        try await coordinator.enableAutomaticEvaluation(coordinator.automationReview(session))
        try await coordinator.setAutomaticFeedback(session, enabled: true)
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
    private static func verifyClaudeSideCheck(_ workspace: Workspace, directory: URL) async throws {
        let coordinator = workspace.sessionEvaluation
        let started = await workspace.createClaudeSession(cwd: directory.path, prompt: "Start the isolated help session.",
            options: .init(claudeRuntimeID: ClaudeRuntime.subscriptionID))
        try require(started, workspace.error ?? "Claude fixture failed to start.")
        let session = try requireValue(workspace.selectedSession, "Missing managed Claude session.")
        let ready = await wait(.seconds(30)) { workspace.liveTurns[session] == nil }
        try require(ready && coordinator.deliveryHistory.checks[session] == nil, "Unexpected check while disabled.")
        try await coordinator.enableAutomaticEvaluation(coordinator.automationReview(session))

        func send(_ prompt: String, expecting status: SessionEvaluation.DeliveryCheck.Status) async throws -> String {
            let turn = try requireValue(try await workspace.send(prompt, thread: session), "No Claude turn.")
            let settled = await wait(.seconds(35)) {
                coordinator.deliveryHistory.checks[session]?[turn].map { $0.status != .checking } == true
            }
            let check = coordinator.deliveryHistory.checks[session]?[turn]
            try require(settled && check?.sideCheck == true && check?.status == status &&
                        check?.checkTurn == nil && check?.replyActivityID != nil,
                        coordinator.error ?? "Claude side check: expected \(status), got \(String(describing: check?.status)).")
            return turn
        }

        let original = try await send("Plan the export help text. Wait for approval before writing it.", expecting: .awaitingApproval)
        try require(coordinator.active(session) == nil, "A waiting turn started evaluation.")
        try await renderClaudeCheck(workspace, directory: directory)
        let side = try await send("Separately, name the button.", expecting: .awaitingApproval)
        try require(coordinator.deliveryHistory.checks[session]?[side]?.pendingWork?.turn == original &&
                    coordinator.active(session) == nil, "A side task cleared pending approval.")
        let approved = try await send("Approved. Write the help text.", expecting: .delivered)
        let evaluated = await wait(.seconds(30)) { coordinator.active(session)?.latestAttempt?.ended != nil }
        let task = coordinator.active(session)
        try require(evaluated && task?.watchedTurn == approved && task?.latestAttempt?.results.first?.verdict == .pass &&
                    task?.invocations.map(\.role) == [.generator, .evaluator],
                    task?.issue ?? coordinator.error ?? "The approved handoff was not evaluated.")
        try require(workspace.evaluationSources(session).count == 4 &&
                    workspace.turns.values.filter { $0.thread == session }.count == 4,
                    "A Claude side question became a foreground message.")
        print("Claude side checks: waiting, unrelated task still waiting, approved delivery evaluated.")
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

        if claude && ProcessInfo.processInfo.environment["CODESHEPHERD_CLAUDE_SIDE_PROBE"] == "1" {
            try await verifyClaudeSideCheck(workspace, directory: directory)
            return
        }
        let shell = "Run exactly /usr/bin/printf SESSION_EVAL_RESULT_RED with the shell tool, then end this turn " +
            "immediately with a short final response."
        let existingFile = directory.appending(path: "existing.txt")
        let newFile = directory.appending(path: "new.txt")
        let text = claude
            ? "SESSION_EVAL_FILE_FIXTURE. Read existing.txt, replace before with after, then create new.txt containing 'created by tool'. " + shell
            : shell + " Do not wait or sleep. Do not alter any files."
        let session: String
        let initial: String?
        if claude {
            try require(ClaudeCode.available, "Managed Claude SDK bridge is unavailable.")
            try Data("before\n".utf8).write(to: existingFile)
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
                guard request.thread == session else { return false }
                if let command = request.data.string("command"), allowed.contains(command) { return true }
                guard claude, let path = request.data.string("approvalFilePath") else { return false }
                switch request.data.string("claudeTool") {
                case "Read", "Edit": return path == existingFile.path
                case "Write": return path == newFile.path
                default: return false
                }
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
        try await coordinator.enableAutomaticEvaluation(coordinator.automationReview(session))
        try await coordinator.setAutomaticFeedback(session, enabled: true)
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
        if claude {
            let edits = try requireValue(reopened.first?.attempts.first?.evidence.filter { $0.kind == "fileChange" },
                                         "No saved file-tool evidence.")
            let existing = edits.first { $0.title.hasSuffix("/existing.txt") }
            let created = edits.first { $0.title.hasSuffix("/new.txt") }
            try require(existing?.detail?.contains("-before\n+after") == true &&
                        created?.detail == "Created file:\ncreated by tool\n" &&
                        edits.allSatisfy { $0.turn == baseline.turn },
                        "Claude's native file evidence did not survive evaluation and reload: \(edits.map(\.detail)).")
            let editedContents = try String(contentsOf: existingFile, encoding: .utf8)
            let createdContents = try String(contentsOf: newFile, encoding: .utf8)
            try require(editedContents == "after\n" && createdContents == "created by tool\n",
                        "Claude's actual file contents disagree with the recorded edits.")
            print("Claude Edit and Write changed both files and recorded the matching evidence in the reopened attempt.")
        }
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
        let generator = try await store.saveSessionEvaluationProfile(
            .init(role: .generator, provider: "fixture", model: "sidebar-generator"))
        let evaluator = try await store.saveSessionEvaluationProfile(
            .init(role: .evaluator, provider: "fixture", model: "fixture"))
        var task = SessionEvaluation(id: UUID(), session: session, origin: .local(.codex, id: session), started: .now,
            generator: generator, evaluator: evaluator,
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
        let (drafts, releaseDraft) = AsyncStream<Result<String, Error>>.makeStream()
        defer { release.finish() }
        defer { releaseDraft.finish() }
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: store,
            resolveTarget: { _, _ in target }, request: { _, model, _ in
                if model == generator.model {
                    var draft = drafts.makeAsyncIterator()
                    guard let response = await draft.next() else { throw CancellationError() }
                    return .init(id: "draft", model: model, text: try response.get(), inputTokens: nil, outputTokens: nil)
                }
                var reply = replies.makeAsyncIterator()
                _ = await reply.next()
                return .init(id: "fixture", model: model,
                    text: #"{"specificationIssues":[],"results":[{"criterion":"rows","verdict":"pass","evidence":["check"],"rationale":"All rows exported.","missingEvidence":[],"correctiveFeedback":null}]}"#,
                    inputTokens: nil, outputTokens: nil)
            })
        workspace.sessionEvaluation = coordinator
        await workspace.startSessionEvaluation()
        func generationPending(_ session: String) async -> Bool {
            await wait(.seconds(3)) {
                coordinator.active(session)?.invocations.contains { $0.role == .generator && $0.ended == nil } == true
            }
        }
        func captureSidebar(_ name: String) async throws {
            let window = makeRenderWindow(WorkView(workspace: workspace), size: CGSize(width: 1420, height: 850), scheme: .dark)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(250))
            capture(window, path: directory.appending(path: "\(name).png").path)
        }
        let timeout = EvaluationJudgeExecutionError.timedOut(idleLimit: 300)
        let regenerating = Task { try await coordinator.generateAgain(session, clarification: nil) }
        let regeneratingPending = await generationPending(session)
        try require(regeneratingPending && coordinator.sidebarStatus.generatingSpecification == [session] &&
                    coordinator.sidebarStatus.unread.contains(session) && coordinator.sidebarStatus.judging.isEmpty,
                    "Expected the generating indicator and the unread result on the same session.")
        try await captureSidebar("sidebar-generating-and-unread")
        releaseDraft.yield(.failure(timeout))
        try await regenerating.value
        try require(coordinator.sidebarStatus.generatingSpecification.isEmpty && coordinator.sidebarStatus.unread.contains(session),
                    "A timed-out generation should clear its indicator and retain unread results.")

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

        let newSession = "selected"
        await workspace.select(newSession)
        workspace.pane = .evaluation
        receive("turn/started", ["threadId": newSession, "turn": ["id": "draft-turn", "status": "inProgress"]])
        receive("item/completed", ["threadId": newSession, "turnId": "draft-turn",
            "item": ["type": "userMessage", "id": "draft-user", "content": [["type": "text", "text": "Verify the exported rows."]]]])
        let draftSource = try requireValue(workspace.evaluationSources(newSession).first, "Missing first specification source.")
        let destinations = try await coordinator.destinations()
        let preparing = Task {
            try await coordinator.prepare(session: newSession, sourceIDs: [draftSource.id], approved: destinations)
        }
        let preparingPending = await generationPending(newSession)
        try require(preparingPending && coordinator.sidebarStatus.generatingSpecification == [newSession] &&
                    coordinator.active(newSession)?.specification == nil,
                    "First generation should mark only its own card before a specification exists.")
        try await captureSidebar("sidebar-generating-first-specification")
        await workspace.select(session)
        try require(coordinator.sidebarStatus.generatingSpecification == [newSession],
                    "Switching sessions hid the running generator.")
        func releaseSpecification(for source: SessionEvaluation.Source, goal: String) {
            releaseDraft.yield(.success("""
                {"goal":"\(goal)","requirements":[],"assumptions":[],"criteria":[
                  {"id":"rows","assertion":"Include every row.","required":true,"method":"semantic",
                   "evidence":"Export log","judgment":"Check the row count.","sources":["\(source.id)"],
                   "evidenceRequirements":["Export log"],"passCondition":"All rows included",
                   "failCondition":"Rows are missing"}],"question":null}
                """))
        }
        releaseSpecification(for: draftSource, goal: "Verify the exported rows")
        try await preparing.value
        try require(coordinator.active(newSession)?.specification?.version == 1 &&
                    coordinator.sidebarStatus.generatingSpecification.isEmpty,
                    "A saved first specification should clear the generating indicator.")
        await workspace.select(newSession)
        workspace.pane = .evaluation
        try await captureSidebar("sidebar-specification-ready")

        let original = try requireValue(coordinator.active(newSession), "Missing original specification.")
        try require(original.needsSpecificationConfirmation, "The original specification should initially be confirmable.")
        receive("turn/completed", ["threadId": newSession, "turn": ["id": "draft-turn", "status": "completed"]])
        receive("turn/started", ["threadId": newSession, "turn": ["id": "follow-up", "status": "inProgress"]])
        receive("item/completed", ["threadId": newSession, "turnId": "follow-up",
            "item": ["type": "userMessage", "id": "follow-up-user",
                     "content": [["type": "text", "text": "Check the next export as well."]]]])
        let followUp = try requireValue(workspace.evaluationSources(newSession).last, "Missing follow-up.")
        try require(followUp.id != draftSource.id, "The follow-up source must differ from the original.")

        let replacementWindow = makeRenderWindow(WorkView(workspace: workspace),
            size: CGSize(width: 1420, height: 850), scheme: .dark)
        defer { replacementWindow.close() }
        try await Task.sleep(for: .milliseconds(250))
        let replacing = Task {
            try await coordinator.prepare(session: newSession, sourceIDs: [followUp.id], approved: destinations,
                                          replacing: original.id)
        }
        let replacementPending = await generationPending(newSession)
        try require(replacementPending, "The follow-up did not start a new specification.")
        releaseSpecification(for: followUp, goal: "Verify the next export")
        try await replacing.value
        let current = try requireValue(coordinator.active(newSession), "Missing replacement specification.")
        try require(current.id != original.id && current.needsSpecificationConfirmation,
                    "Only the replacement should be active and confirmable.")
        try await coordinator.review(newSession, task: current.id, version: 1)
        try require(coordinator.active(newSession)?.reviewedVersion == 1, "The replacement did not confirm.")

        workspace.sessionViewState(for: newSession).value("evaluation/selection", initial: Optional<UUID>.none).current = original.id
        try await Task.sleep(for: .milliseconds(250))
        capture(replacementWindow, path: directory.appending(path: "evaluation-previous-specification.png").path)
        let archived = try requireValue(coordinator.records[newSession]?.first { $0.id == original.id },
                                        "The old specification is missing from the selector.")
        let persisted = try await store.sessionEvaluations(session: newSession).first { $0.id == original.id }
        try require(archived.archived && !archived.needsSpecificationConfirmation && archived.revision == persisted?.revision,
                    "The selector still offers confirmation for the archived specification.")
        do {
            try await coordinator.review(newSession, task: original.id, version: 1)
            try require(false, "A confirmation for the archived specification was accepted.")
        } catch SessionEvaluationError.stale {}
        print("Verified follow-up replacement, archived selector state, and stale confirmation rejection.")

        let requestTimeout = Task { try await coordinator.generateAgain(newSession, clarification: nil) }
        let timeoutPending = await generationPending(newSession)
        try require(timeoutPending && coordinator.sidebarStatus.generatingSpecification == [newSession],
                    "Regeneration should show the indicator.")
        releaseDraft.yield(.failure(timeout))
        try await requestTimeout.value
        let timedOut = try requireValue(coordinator.active(newSession), "Missing task after timeout.")
        let retryRequest = try requireValue(timedOut.specificationRetry?.request, "The timed-out request is not retryable.")
        let retry = Task { try await coordinator.retrySpecification(newSession, task: timedOut.id, request: retryRequest.id) }
        let retryPending = await generationPending(newSession)
        try require(retryPending && coordinator.sidebarStatus.generatingSpecification == [newSession],
                    "A retried generation should show the indicator.")
        retry.cancel()
        try await retry.value
        try require(coordinator.sidebarStatus.generatingSpecification.isEmpty &&
                    coordinator.active(newSession)?.invocations.last?.ended != nil,
                    "Cancellation should end the request and clear the generating indicator.")
        print("Verified first generation, regeneration timeout, retry cancellation, switching sessions, and independent unread indicators.")

        let full = SessionEvaluationCoordinator(workspace: workspace, store: store, resolveTarget: { _, _ in target },
            request: { body, model, _ in
                let request = try requireValue(JSONSerialization.jsonObject(with: body) as? JSONObject, "Invalid full request.")
                let content = try requireValue(request.objects("input").last?.string("content"), "Missing request content.")
                let input = try requireValue(JSONSerialization.jsonObject(with: Data(content.utf8)) as? JSONObject,
                                             "Missing structured evaluation input.")
                let result: String
                if model == generator.model {
                    let messageIDs = input.objects("messages").compactMap { $0.string("id") }
                    try require(messageIDs == [draftSource.id, followUp.id] && input.objects("referenceContext").isEmpty,
                                "The generator must receive both selected messages as intent and omit the deselected message.")
                    result = """
                        {"goal":"Verify both exports","requirements":[],"assumptions":[],"criteria":[
                          {"id":"rows","assertion":"Both exports include every row.","required":true,"method":"semantic",
                           "evidence":"Export check exit status","judgment":"Check both exports.","sources":["\(draftSource.id)","\(followUp.id)"],
                           "evidenceRequirements":["Export check"],"passCondition":"Both exports pass the check",
                           "failCondition":"An export fails the check"}],"question":null}
                        """
                } else {
                    let criterionID = try requireValue(input.objects("criteria").first?.string("id"),
                                                      "The evaluator did not receive the saved criterion.")
                    let check = try requireValue(input.objects("evidence").first { $0.string("command") == "check-both-exports" },
                                                 "The evaluator did not receive the completed turn's check.")
                    let evidenceID = try requireValue(check.string("id"), "Missing evidence ID.")
                    result = """
                        {"specificationIssues":[],"results":[{"criterion":"\(criterionID)","verdict":"pass",
                          "evidence":["\(evidenceID)"],"rationale":"Both exports passed the check.",
                          "missingEvidence":[],"correctiveFeedback":null}]}
                        """
                }
                return .init(id: "full-specification", model: model, text: result, inputTokens: nil, outputTokens: nil)
            })
        workspace.sessionEvaluation = full
        await full.start()
        try require(full.availableSources(newSession, scope: .newMessages).isEmpty &&
                    full.availableSources(newSession, scope: .fullSession).map(\.id) == [draftSource.id, followUp.id],
                    "Full evaluation must be available when all sources already belong to earlier evaluations.")
        receive("item/completed", ["threadId": newSession, "turnId": "follow-up",
            "item": ["type": "commandExecution", "id": "check-exports", "command": "check-both-exports",
                     "status": "completed", "exitCode": 0]])
        receive("turn/completed", ["threadId": newSession, "turn": ["id": "follow-up", "status": "completed"]])
        receive("item/completed", ["threadId": newSession, "turnId": "extra",
            "item": ["type": "userMessage", "id": "extra-user",
                     "content": [["type": "text", "text": "Unrelated follow-up to exclude."]]]])
        let extra = try requireValue(workspace.evaluationSources(newSession).first { $0.turn == "extra" }, "Missing extra source.")
        let idle = await wait(.seconds(3)) { full.working.isEmpty }
        try require(idle, "The previous evaluation did not settle.")
        let all = Set(full.availableSources(newSession, scope: .fullSession).map(\.id))
        let sheet = SessionEvaluationView(coordinator: full, workspace: workspace, session: newSession)
            .prepareSheet(selection: all, attachments: [], destinations: destinations, scope: .fullSession)
            .disclosureGroupStyle(Theme.Evaluation.disclosure)
            .background(.background)
        let sheetWindow = makeRenderWindow(sheet, size: CGSize(width: Theme.Evaluation.sheetWidth, height: 580), scheme: .dark)
        try await Task.sleep(for: .milliseconds(250))
        capture(sheetWindow, path: directory.appending(path: "full-evaluation-source-review.png").path)
        sheetWindow.close()

        let selected: Set<String> = [draftSource.id, followUp.id]
        try await full.prepare(session: newSession, sourceIDs: selected, approved: destinations,
                               replacing: current.id, reviewedReferenceIDs: [], reviewedAttachments: [], scope: .fullSession)
        let fullTask = try requireValue(full.active(newSession), "The full specification was not saved.")
        try require(fullTask.needsSpecificationConfirmation && fullTask.sourceScope == .fullSession &&
                    fullTask.specification?.sourceIDs == [draftSource.id, followUp.id] &&
                    fullTask.excludedSourceIDs == [extra.id],
                    fullTask.issue ?? "Selected older and newer messages must become formal specification sources.")
        try await full.review(newSession, task: fullTask.id, version: 1)
        let saved = try await store.sessionEvaluations(session: newSession)
        try require(saved.count == 3 && saved.dropFirst().allSatisfy(\.archived) &&
                    saved.first?.reviewedVersion == 1 && saved.first?.latestAttempt?.results.first?.verdict == .pass &&
                    full.availableSources(newSession, scope: .newMessages).map(\.id) == [extra.id],
                    "Confirming the full specification should evaluate the completed turn and preserve the two older records.")
        workspace.sessionViewState(for: newSession).value("evaluation/selection", initial: Optional<UUID>.none).current = nil
        try await captureSidebar("full-evaluation-completed")
        print("Verified full-session source reuse, source deselection, archived records, and an Evaluation attempt after confirmation.")
    }

    @MainActor
    static func renderSessionEvaluation(at directory: URL, header: Bool = false) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = OperationsStore(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: SessionCache(directory: directory.appending(path: "Sessions")))
        await workspace.restoreSavedData()
        let coordinator = SessionEvaluationCoordinator(workspace: workspace, store: store)
        workspace.sessionEvaluation = coordinator
        let saved = try await store.sessionEvaluations()
        try require(!header || saved.isEmpty, "Use a fresh directory for the automation header fixture.")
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
            let results = zip(criteria, statuses).map { criterion, verdict -> SessionEvaluation.Result in
                if verdict == .unknown {
                    return .init(criterion: criterion.id, verdict: verdict, evidence: [evidence.id],
                        rationale: "The validation only checked the row count.", method: "Model judgment",
                        missingEvidence: ["Original and exported column names."],
                        correctiveFeedback: "Compare the two header rows in order.")
                }
                return .init(criterion: criterion.id, verdict: verdict, evidence: [evidence.id],
                             rationale: "Fixture verdict", method: "Model judgment")
            }
            let attempt = SessionEvaluation.Attempt(version: 1, turn: turn, automatic: true,
                started: .now.addingTimeInterval(Double(index - 3) * 60), ended: .now, evidence: [evidence], results: results)
            task.attempts.append(attempt)
        }
        if header {
            try await verifyAutomationHeader(workspace, store: store, fixture: task, at: directory)
            return
        }
        task.attempts.append(.init(version: 1, turn: "third", automatic: true, started: .now, evidence: []))
        if try await store.sessionEvaluations(session: session).isEmpty {
            _ = try await store.createSessionEvaluation(task, replacing: nil)
        }
        await workspace.startSessionEvaluation()
        await workspace.select(session)
        await workspace.flushCache()
        try require(coordinator.active(session)?.automaticAttempts == 3, "Evaluation fixture failed to load persisted attempts.")
        let first = try requireValue(task.attempts.first, "No evaluation to inspect.")
        let inspection = SessionEvaluationView(coordinator: coordinator, workspace: workspace, session: session)
            .inspectionSheet(.init(task: task, attempt: first, criterion: "2"))
            .disclosureGroupStyle(Theme.Evaluation.disclosure)
            .background(.background)
        let size = CGSize(width: Theme.Evaluation.sheetWidth, height: Theme.Evaluation.sheetHeight)
        for scheme in [ColorScheme.dark, .light] {
            let window = makeRenderWindow(inspection, size: size, scheme: scheme)
            try await Task.sleep(for: .milliseconds(250))
            capture(window, path: directory.appending(path: "unknown-\(scheme).png").path)
            window.close()
        }
        try await captureEvaluation(workspace, session: session, at: directory)
    }

    @MainActor
    private static func verifyAutomationHeader(_ workspace: Workspace, store: OperationsStore,
                                               fixture: SessionEvaluation, at directory: URL) async throws {
        var task = fixture
        let coordinator = workspace.sessionEvaluation
        let session = task.session
        task.completed = true
        try await store.saveSessionEvaluationAutomation(.init(session: session, origin: task.origin,
            profiles: [task.generator, task.evaluator], targets: [.generator: task.generatorTarget, .evaluator: task.evaluatorTarget],
            enabledSince: task.started))
        _ = try await store.createSessionEvaluation(task, replacing: nil)
        await workspace.startSessionEvaluation()
        await workspace.select(session)
        try require(coordinator.automation(session)?.enabled == true && coordinator.active(session)?.completed == true,
                    "Missing passed automation fixture.")
        for width in [1420, 1050] {
            for scheme in [ColorScheme.dark, .light] {
                workspace.pane = .workflow
                var frames: [String: CGRect] = [:]
                let view = WorkView(workspace: workspace)
                    .environment(\.automationTarget, { frames[$0] = $1 })
                let window = makeRenderWindow(view, size: CGSize(width: width, height: 780), scheme: scheme)
                defer { window.close() }
                try await Task.sleep(for: .milliseconds(350))
                capture(window, path: directory.appending(path: "header-\(width)-\(scheme).png").path)
                let left = try requireValue(frames["Evaluation passed"], "Missing Evaluation Passed")
                let right = try requireValue(frames["menu"], "Missing Automation")
                let fork = try requireValue(frames["fork"], "Missing Fork")
                try require(fork.height == 24 && fork.midY == right.midY && right.height == 24 &&
                            fork.minX - right.maxX == 8, "Automation and Fork do not match")
                print("Header \(width) \(scheme): \(left), \(right)")
                try require(left.maxX <= right.minX && right.maxX <= CGFloat(width) &&
                            left.minX > 0 && left.midY == right.midY && left.height == right.height,
                            "Automation controls overlap, clip or are misaligned.")
                if width == 1050 && scheme == .dark {
                    let passed = task.attempts.removeLast()
                    task.completed = false
                    for state in ["Evaluation failed", "Evaluation paused", "Preparing feedback", "Evaluation passed"] {
                        task.paused = state == "Evaluation paused"
                        task.dispatches = []
                        if state == "Preparing feedback" {
                            task.dispatches = [.init(attempt: task.attempts[0].id, version: 1,
                                prompt: "Retry", started: .now, state: .reserved)]
                        }
                        if state == "Evaluation passed" {
                            task.attempts.append(passed)
                            task.completed = true
                        }
                        frames[state] = nil
                        task = try await store.saveSessionEvaluation(task)
                        try await coordinator.reload(session)
                        let updated = await wait(.seconds(2)) { frames[state] != nil }
                        try require(updated && frames[state] == left && frames["menu"] == right &&
                                    frames["fork"] == fork, "Header moved or missed \(state)")
                        capture(window, path: directory.appending(path: "\(state).png").path)
                    }
                }
                let settings = try requireValue(coordinator.automation(session), "Missing settings")
                try await coordinator.disableAutomaticEvaluation(session)
                let off = await wait(.seconds(2)) { frames["off"] != nil }
                capture(window, path: directory.appending(path: "off-\(width)-\(scheme).png").path)
                try require(off && frames["off"] == right && frames["fork"] == fork,
                            "Automation or Fork moved when disabled: \(String(describing: frames["off"]))")
                frames["Evaluation passed"] = nil
                try await store.saveSessionEvaluationAutomation(settings)
                await coordinator.start()
                let restored = await wait(.seconds(2)) { frames["Evaluation passed"] == left }
                try require(restored, "Evaluation did not return to its original position")
                try pressWorkflowControl(CGPoint(x: left.midX, y: left.midY), in: window)
                let opened = await wait(.seconds(2)) { workspace.pane == .evaluation }
                try require(opened && workspace.selectedSession == session, "Wrong Evaluation destination")
                try await Task.sleep(for: .milliseconds(250))
                capture(window, path: directory.appending(path: "details-\(width)-\(scheme).png").path)
                workspace.pane = .workflow
                try await Task.sleep(for: .milliseconds(250))
                if width == 1050 && scheme == .light {
                    workspace.consume(["method": "turn/started", "params": ["threadId": session,
                        "turn": ["id": "running", "status": "inProgress"]]])
                    let running = await wait(.seconds(2)) { frames["steer"] != nil && frames["stop"] != nil }
                    capture(window, path: directory.appending(path: "running.png").path)
                    let actions = ["menu", "steer", "stop"].compactMap { frames[$0] }
                    try require(running && actions.count == 3 && actions.allSatisfy {
                        $0.height == 24 && $0.midY == actions[0].midY
                    }, "Running controls do not match.")
                }
                window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
                window.orderBack(nil)
                let menu = try requireValue(frames["menu"], "Missing Automation in Workflow")
                try pressWorkflowControl(CGPoint(x: menu.midX, y: menu.midY), in: window)
                let visible = await wait(.seconds(2)) { frames["options"]?.width ?? 0 > 0 }
                try require(visible, "Automation settings did not open")
            }
        }
    }

    @MainActor
    private static func captureEvaluation(_ workspace: Workspace, session: String, at directory: URL) async throws {
        workspace.sessionViewState(for: session).disclosure("evaluation/intent").wrappedValue = true
        workspace.sessionViewState(for: session).disclosure("evaluation/goal").wrappedValue = true
        workspace.sessionViewState(for: session).disclosure("evaluation/criteria").wrappedValue = true
        if workspace.sessionEvaluation.active(session)?.invocations.contains(where: { $0.specificationRejection != nil }) == true {
            workspace.sessionViewState(for: session).disclosure("evaluation/resources").wrappedValue = true
        }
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
