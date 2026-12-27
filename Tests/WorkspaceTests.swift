import AppKit
import SwiftUI
import XCTest
import SQLite3
import Testing
@testable import CodeShepherd

func writeAppServerFixture(in directory: URL, script: String) throws -> URL {
    let executable = directory.appending(path: "app-server")
    try script.write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    return executable
}

@Test func storedFingerprintsKeepTheirHexEncoding() throws {
    let digest = "73475cb40a568e8da8a045ced110137e159f890ac4da883b6b17dc651b3a8049"
    #expect(EvaluationPrivacy.digest("42") == digest)
    #expect(try EvidenceFile(data: Data("42".utf8)).digest == digest)
    let gateway = ClaudeConnection(baseURL: "http://127.0.0.1:8080", credential: "fixture")
    let runtime = ClaudeRuntime(id: "test", name: "Test", connection: gateway)
    #expect(runtime.endpointFingerprint == "d30a576c0318716717366ab932e3d7dfbc4009a5bc10176403b60892912f070e")
    #expect(ClaudeRuntime.subscription.endpointFingerprint == nil)
}

@MainActor @Test(arguments: [false, true])
func failedEvaluationUnsubscribesOnce(canSend: Bool) async throws {
    let evaluation = CodexEvaluationSession()
    var requests: [String] = []
    evaluation.wire.onRequest = { method, params in
        requests.append(method)
        #expect(params.string("threadId") == "check")
    }
    do {
        _ = try await evaluation.reply(thread: "check", request: ["threadId": "check"], maySend: { canSend })
        Issue.record("The fixture has no connection.")
    } catch SessionEvaluationError.busy {
        #expect(!canSend)
    } catch RPCError.offline {
        #expect(canSend)
    }
    #expect(requests == (canSend ? ["turn/start", "thread/unsubscribe"] : ["thread/unsubscribe"]))
}

@MainActor @Test(arguments: [false, true])
func telemetryNotifiesOnlyAffectedViewsOncePerBatch(persistence: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = TelemetryStore(persistence: persistence, directory: directory)
    try await store.acceptExport([])
    #expect(store.revision == 0)
    try await store.acceptExport([TelemetryRecord(kind: .event, name: FinOpsUsage.metric, at: .now, attributes: [:])])
    #expect(store.finOpsRevision == 0)
    let metrics = [1, 2].map { TelemetryRecord(kind: .metric, name: FinOpsUsage.metric, at: .now,
                                              attributes: [:], sum: Double($0)) }
    try await store.acceptExport(metrics)
    #expect(store.revision == 2)
    #expect(store.finOpsRevision == 1)
    #expect(store.evaluationRevision == 0)
    #expect(store.evaluationTargetRevision == 0)
    #expect(store.propagationRevision == 0)
    #expect(store.latencyRevision == 0)
}

@Test(arguments: [600.0, 3_600.0, 172_800.0])
func horizontalZoomKeepsThePointUnderTheCursor(duration: TimeInterval) {
    let domain = DateInterval(start: Date(timeIntervalSinceReferenceDate: 0), duration: duration)
    let zoomed = WorkflowZoom.magnify(domain, within: domain, by: 2, anchor: 0.75)
    #expect(zoomed.duration == duration / 2)
    #expect(zoomed.start.addingTimeInterval(zoomed.duration * 0.75) == domain.start.addingTimeInterval(duration * 0.75))
    #expect(WorkflowZoom.magnify(zoomed, within: domain, by: 0.5, anchor: 0.75) == domain)
}

@Test func horizontalHoverChoosesTheTopmostContainingMark() {
    let first = CGRect(x: 10, y: 20, width: 8, height: 20)
    let next = CGRect(x: 15, y: 20, width: 10, height: 20)
    let front = CGRect(x: 12, y: 25, width: 10, height: 20)
    let rows = [[first, next], [], [front]]
    func hit(_ x: CGFloat, _ y: CGFloat) -> CGRect? {
        WorkflowMark.hovered(in: rows, at: CGPoint(x: x, y: y), rect: \.self)
    }
    #expect(hit(11, 28) == first)
    #expect(hit(16, 22) == next)
    #expect(hit(16, 28) == front)
    #expect(hit(23, 28) == next)
    #expect(hit(9, 28) == nil)
}

struct MarkdownLinkTests {
    @MainActor @Test
    func documentLinksUseFileURLs() throws {
        for target in ["docs/report%201.md#L12", "/Users/test/project/docs/report%201.md",
                       "file:///Users/test/project/docs/report%201.md"] {
            let message = try AttributedString(markdown: "[report](\(target))")
            let link = try #require(message.runs.first?.link)
            var opened: [URL] = []
            InspectorImagePreview.openLink(link, directory: "/Users/test/project") { opened.append($0) }
            #expect(opened == [URL(fileURLWithPath: "/Users/test/project/docs/report 1.md")])
        }
    }

    @MainActor @Test
    func imageWebAndUnresolvedLinks() throws {
        let image = try #require(URL(string: "assets/photo%201.png"))
        #expect(InspectorImagePreview.localLink(image, directory: "/Users/test") ==
                URL(fileURLWithPath: "/Users/test/assets/photo 1.png"))
        let web = try #require(URL(string: "https://example.org/photo.png?q=a#section"))
        var opened: [URL] = []
        for link in [web, image, try #require(URL(string: "#section")), try #require(URL(string: "//host/path"))] {
            InspectorImagePreview.openLink(link, directory: nil) { opened.append($0) }
        }
        #expect(opened == [web])
    }
}

struct TelemetryLinkTests {
    @Test("Explicit item links distinguish missing, repeated, conflicting, and invalid attributes")
    func explicitItemLinks() throws {
        let parsers: [(String, ([JSONObject]) -> String??)] = [
            ("agenttracter.response.item_id", { TraceOutputLink($0).map(\.itemID) }),
            ("agenttracter.activity.item_id", { TraceActivityLink($0).map(\.itemID) })
        ]
        for (key, parse) in parsers {
            func field(_ item: String) -> JSONObject { ["key": key, "value": ["stringValue": item]] }
            let first = field("item-1")
            let invalid = field("invalid item")
            let cases: [([JSONObject], String?)] = [
                ([first], "item-1"),
                ([first, first], "item-1"),
                ([first, field("item-2")], nil),
                ([first, invalid], nil),
                ([invalid], nil)
            ]
            #expect(parse([]) == nil)
            for (attributes, expected) in cases {
                let item = try #require(parse(attributes))
                #expect(item == expected)
            }
        }
    }
}

@MainActor
struct SessionClosureTests {
    @Test func closurePersistsWithoutChangingHistoryOrOrder() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = SessionCache(directory: directory)
        let first = Session(id: "first", title: "Favorite", cwd: "")
        let target = Session(id: "second", title: "Long session", cwd: "/project")
        let child = Session(id: "child", title: "Child", cwd: "", parent: target.id)
        let turn = TurnSpan(id: "done", thread: target.id, started: .now, finished: .now, status: "completed")
        try await cache.save(index: .init(sessions: [first, target, child], selected: first.id,
                                          lastRefreshed: nil, favorites: [first.id]),
                             histories: [target.id: .init(activities: [], turns: [turn], requests: [], diffs: [:],
                                                         usage: nil, reviewTurns: [], version: nil, complete: true,
                                                         includesPrompts: nil)], removing: [])
        func load() async -> Workspace {
            let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: SessionCache(directory: directory))
            await workspace.restoreSavedData()
            return workspace
        }
        let workspace = await load()
        #expect(workspace.closedSessions.isEmpty)
        await workspace.setSessionClosed(true, for: child.id)
        await workspace.setSessionClosed(true, for: target.id)
        #expect(workspace.selectedSession == first.id)
        let restored = await load()
        #expect(restored.closedSessions == [target.id])
        #expect(restored.favoriteSessions == [first.id])
        #expect(restored.workbenchTasks.map(\.session.id) == [first.id, target.id])
        restored.query = "long"
        #expect(restored.workbenchTasks.map(\.session.id) == [target.id])
        await restored.selectTask(target.id, failedTurn: nil)
        #expect(restored.turns[turn.id]?.status == "completed")
        #expect(restored.closedSessions == [target.id])
        await restored.setSessionClosed(false, for: target.id)
        let reopened = await load()
        #expect(reopened.closedSessions.isEmpty)
        #expect(reopened.favoriteSessions == [first.id])
        #expect(reopened.turns[turn.id]?.status == "completed")
    }

    @Test func closureKeepsRuntimeAlertsVisible() {
        for status in ["Idle", "History", "Completed"] {
            #expect(WorkView.sidebarStatus(status, closed: false) == status)
            #expect(WorkView.sidebarStatus(status, closed: true) == "Closed")
        }
        #expect(WorkView.sidebarStatus("Closed", closed: false) == "Shut down")
        for status in ["Running", "Needs you", "Failed", "Awaiting approval"] {
            #expect(WorkView.sidebarStatus(status, closed: true) == status + " · Closed")
        }
    }
}

final class WorkspaceTests: XCTestCase {
    @MainActor
    func testClaudeSkillSubmissionPreservesSlash() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bridge = try writeAppServerFixture(in: directory, script: #"""
        #!/usr/bin/python3
        import json, pathlib, sys
        for line in sys.stdin:
            request = json.loads(line)
            if request["method"] == "turn/start":
                pathlib.Path(__file__).with_name("prompt").write_text(request["params"]["text"])
            print(json.dumps({"id": request["id"], "result": {}}), flush=True)
            if request["method"] == "turn/start": break
        """#)
        let keys = ["AGENTTRACTER_CLAUDE_NODE", "AGENTTRACTER_CLAUDE_BRIDGE", "AGENTTRACTER_CLAUDE"]
        let original = ProcessInfo.processInfo.environment
        defer {
            for key in keys {
                if let value = original[key] { setenv(key, value, 1) } else { unsetenv(key) }
            }
        }
        for key in keys { setenv(key, bridge.path, 1) }
        let cache = SessionCache(directory: directory.appending(path: "Sessions"))
        var session = Session(id: "claude:skill-test", title: "Slash test", cwd: directory.path)
        session.claudeManaged = true
        session.claudeLaunchOptions = .init(claudeRuntimeID: ClaudeRuntime.subscriptionID)
        try await cache.save(index: .init(sessions: [session], selected: nil, lastRefreshed: nil), histories: [:], removing: [])
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        await workspace.restoreSavedData()
        try await workspace.sendSessionChat("/issue file this", thread: session.id, action: .send)
        XCTAssertEqual(try String(contentsOf: directory.appending(path: "prompt"), encoding: .utf8), "/issue file this")
    }

    @MainActor
    func testCodexSkillSubmission() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = try writeAppServerFixture(in: directory, script: #"""
        #!/usr/bin/python3
        import json, sys
        for line in sys.stdin:
            req = json.loads(line)
            if "id" not in req: continue
            method, p = req["method"], req.get("params", {})
            result = {"data": []}
            if method == "skills/list":
                skills = [{"name": n, "enabled": True, "path": "/" + n + "/SKILL.md",
                           "description": "File a report. api_key=fixture-secret-value"}
                          for n in ["dev-workflow:issue", "a:check", "b:check", "a:review"]]
                result = {"data": [{"cwd": p["cwds"][0], "skills": skills}]}
            elif method == "thread/start":
                result = {"thread": {"id": "skill-test", "cwd": p["cwd"], "status": {"type": "idle"}}}
            elif method == "turn/start" and p["input"][0].get("text", "").startswith("please"):
                result = {"turn": {"id": "active", "status": "inProgress"}}
            elif method == "turn/start":
                result = {"turn": {"id": "opening", "status": "completed"}}
            elif method == "turn/steer":
                result = {"turnId": p["expectedTurnId"]}
            print(json.dumps({"id": req["id"], "result": result}), flush=True)
        """#)
        let rpc = RPC()
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc,
                                  cache: SessionCache(directory: directory.appending(path: "Sessions")))
        let original = UserDefaults.standard.object(forKey: "codexExecutable")
        defer { rpc.close(); UserDefaults.standard.set(original, forKey: "codexExecutable") }
        workspace.executable = executable.path
        await workspace.connect(.managed)
        var sent: [String] = []
        await workspace.restoreSavedData()
        var submissions: [[JSONObject]] = []
        rpc.onRequest = { method, params in
            guard ["turn/start", "turn/steer"].contains(method) else { return }
            let items = params.objects("input")
            submissions.append(items)
            sent.append(method + " " + (items.first?.string("text") ?? ""))
            XCTAssertEqual(items.map { $0.string("type") }, ["text", "skill"])
            XCTAssertEqual(items.last?.string("name"), "dev-workflow:issue")
            XCTAssertEqual(items.last?.string("path"), "/dev-workflow:issue/SKILL.md")
        }
        let created = await workspace.newSession(cwd: directory.path, prompt: "/issue file this")
        XCTAssertTrue(created, workspace.error ?? "")
        let opening = try XCTUnwrap(submissions.first)
        let message = try XCTUnwrap(Activity(item: ["id": "message", "type": "userMessage", "content": opening],
            thread: "skill-test", turn: "opening", started: nil, finished: nil))
        XCTAssertEqual(message.detail, "$dev-workflow:issue file this")
        XCTAssertEqual(message.evaluationSourceParts?.last?.name, "dev-workflow:issue")
        let catalog = try await workspace.codexSlashSkills(cwd: directory.path)
        let issue = try XCTUnwrap(catalog.first { $0.name == "dev-workflow:issue" })
        let chinese = try await workspace.prepareCodexInput("请用/issue 提交", cwd: directory.path, selections: [])
        XCTAssertEqual(chinese.text, "请用$dev-workflow:issue 提交")
        try await workspace.sendSessionChat("please /dev-workflow:issue and /issue", thread: "skill-test",
                                            action: .send, slashSelections: [issue])
        try await workspace.sendSessionChat("/dev-workflow:issue", thread: "skill-test",
                                            action: .steer("active"), slashSelections: [issue])
        XCTAssertEqual(sent, ["turn/start $dev-workflow:issue file this",
                              "turn/start please $dev-workflow:issue and $dev-workflow:issue",
                              "turn/steer $dev-workflow:issue"])
        await workspace.flushCache()
        let cache = SessionCache(directory: directory.appending(path: "Sessions"))
        let index = try await cache.index()
        let restored = try XCTUnwrap(index?.sessions.first { $0.id == "skill-test" })
        let path = try XCTUnwrap(issue.skillPath)
        for (i, content) in submissions.enumerated() {
            let source = SessionEvaluation.Source(id: "m", turn: i == 0 ? "opening" : "active",
                text: sent[i], redacted: false, parts: content.compactMap(SessionEvaluation.Source.Part.init))
            XCTAssertEqual(restored.submittedPurpose(for: source, name: issue.name, path: path),
                           "File a report. [redacted]")
            XCTAssertNil(restored.submittedPurpose(for: source, name: issue.name, path: "/other/SKILL.md"))
            XCTAssertNil(restored.submittedPurpose(for: source, name: "other:issue", path: path))
        }
        let oldData = try JSONEncoder().encode(Session(id: "legacy", title: "Legacy", cwd: "/tmp"))
        XCTAssertFalse(String(decoding: oldData, as: UTF8.self).contains("submittedSkillPurposes"))
        XCTAssertNil(try JSONDecoder().decode(Session.self, from: oldData).submittedSkillPurposes)
        let literal = "/review /tmp/issue https://example.org/issue `/issue` \"/issue\" /unknown"
        let untouched = try await workspace.prepareCodexInput(literal, cwd: directory.path, selections: [])
        XCTAssertEqual(untouched.text, literal)
        XCTAssertTrue(untouched.skills.isEmpty)
        let native = try await workspace.prepareCodexInput("$dev-workflow:issue /a:check /issue.",
                                                           cwd: directory.path, selections: [])
        XCTAssertEqual(native.text, "$dev-workflow:issue $a:check $dev-workflow:issue.")
        XCTAssertEqual(native.skills.map(\.name), ["dev-workflow:issue", "a:check"])
        let goal = try await workspace.prepareCodexInput("/goal use /issue", cwd: directory.path, selections: [])
        XCTAssertTrue(goal.goal)
        XCTAssertEqual(goal.text, "use /issue")
        XCTAssertTrue(goal.skills.isEmpty)
        let stale = CodexSlashCommand(name: issue.name, detail: "", skillPath: "/missing/SKILL.md")
        for (prompt, selections) in [("please /check", []), ("/dev-workflow:issue", [stale])] {
            do {
                _ = try await workspace.prepareCodexInput(prompt, cwd: directory.path, selections: selections)
                XCTFail("Expected rejection for \(prompt)")
            } catch RPCError.rejected { }
        }
    }

    @MainActor
    func testDecisionProfilesAreExplicitScopedAndPersistent() throws {
        let domain = "CodeShepherdTests.DecisionProfiles." + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { preferences.removePersistentDomain(forName: domain) }
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), apiPreferences: preferences)
        let project = "/tmp/docs"
        let rule = DecisionProfile.Rule(project: project, kind: .computerUse, target: "Google Chrome", action: .accept)
        var profile = DecisionProfile(name: "Docs review", rules: [rule])
        let legacy: JSONObject = [
            "id": profile.id.uuidString, "name": profile.name,
            "rules": [["id": rule.id.uuidString, "project": project, "kind": "computerUse",
                       "target": "Google Chrome", "action": "accept"]]
        ]
        let migrated = try JSONDecoder().decode(DecisionProfile.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(migrated.rules, [rule])
        XCTAssertNil(migrated.llm)
        XCTAssertTrue(workspace.saveDecisionProfile(profile))
        XCTAssertNil(workspace.decisionProfiles.active)
        workspace.selectDecisionProfile(profile.id)

        let restored = Workspace(telemetry: TelemetryStore(persistence: false), apiPreferences: preferences)
        XCTAssertEqual(restored.decisionProfiles.active?.id, profile.id)
        XCTAssertEqual(restored.decisionProfiles.active?.rules, profile.rules)
        let facts = DecisionProfile.Facts(project: project, kind: .computerUse, target: rule.target)
        XCTAssertEqual(profile.recommendation(for: facts), .suggested(.accept, .computerUse))
        XCTAssertEqual(profile.recommendation(for: .init(project: project + "-other", kind: .computerUse,
                                                         target: rule.target)), .noMatch)
        XCTAssertEqual(profile.recommendation(for: .init(project: project, kind: .computerUse,
                                                         target: rule.target, actions: [.decline])),
                       .manual("The matching rule uses an action unavailable on this request."))
        XCTAssertEqual(profile.recommendation(for: nil), .noMatch)
        let file = project + "/README.md"
        var fileParams: JSONObject = ["threadId": "thread", "turnId": "turn", "itemId": "file"]
        func fileRequest() throws -> HumanRequest {
            try XCTUnwrap(HumanRequest(message: ["id": 2, "method": "item/fileChange/requestApproval",
                                                  "params": fileParams]))
        }
        let changedFile: JSONObject = ["path": file]
        XCTAssertEqual(try fileRequest().decisionFacts(project: project, changedFiles: [changedFile])?.target, file)
        XCTAssertNil(try fileRequest().decisionFacts(project: project, changedFiles: []))
        workspace.consume(["id": 2, "method": "item/fileChange/requestApproval", "params": fileParams])
        let pending = try XCTUnwrap(workspace.pending.first)
        workspace.select(pending)
        workspace.approvalsSection = .history
        workspace.select(pending)
        XCTAssertEqual(workspace.approvalsSection, .pending)
        fileParams["grantRoot"] = project
        XCTAssertNil(try fileRequest().decisionFacts(project: project, changedFiles: [changedFile]))
        var conflict = DecisionProfile.Rule(project: project, kind: rule.kind, target: rule.target)
        conflict.action = .decline
        profile.rules.append(conflict)
        XCTAssertTrue(restored.saveDecisionProfile(profile))
        XCTAssertEqual(restored.decisionProfiles.active?.recommendation(for: facts), .conflictingRules)
        restored.removeDecisionProfile(profile.id)
        XCTAssertNil(restored.decisionProfiles.active)
    }

    func testChromeConsentOnlyClassifiesTheKnownEmptyForm() throws {
        let prompt = "Allow Computer Use to use ‘Google Chrome’?"
        let empty: JSONObject = ["type": "object", "properties": [:] as JSONObject]
        func request(server: String, schema: JSONObject, mode: String = "form", message: String = prompt,
                     url: String? = nil) throws -> HumanRequest {
            var params: JSONObject = ["serverName": server, "threadId": "thread", "mode": mode,
                                      "message": message, "requestedSchema": schema]
            if let url { params["url"] = url }
            return try XCTUnwrap(HumanRequest(message: ["id": 1, "method": "mcpServer/elicitation/request",
                                                         "params": params]))
        }
        let chrome = try request(server: "cua_repl", schema: empty)
        XCTAssertEqual(chrome.computerUseApp, "Google Chrome")
        XCTAssertEqual(chrome.title, "Computer Use approval")
        XCTAssertEqual(chrome.computerUseDecision(.once)?.string("action"), "accept")
        XCTAssertEqual(chrome.computerUseDecision(.once)?.object("content")?.isEmpty, true)
        XCTAssertEqual(chrome.computerUseDecision(.decline)?.string("action"), "decline")
        XCTAssertTrue(chrome.computerUseDecision(.decline)?["content"] is NSNull)
        XCTAssertNil(try request(server: "another", schema: empty).computerUseApp)
        XCTAssertNil(try request(server: "cua_repl", schema: empty, mode: "url",
                                 url: "https://example.com").computerUseApp)
        XCTAssertNil(try request(server: "cua_repl", schema: empty, message: prompt + " Extra text.").computerUseApp)
        XCTAssertEqual(try request(server: "cua_repl", schema: empty,
                                   message: "Allow Computer Use to use ‘Notes’?").computerUseApp, "Notes")
        XCTAssertEqual(try request(server: "another", schema: empty)
            .decisionFacts(project: "/tmp/docs")?.kind, .mcpApproval)
        XCTAssertNil(try request(server: "cua_repl", schema: ["type": "object", "properties": [
            "field": ["type": "string"]
        ]]).computerUseApp)
    }

    func testComputerUseScopesAreExplicitAndBoundToTheRequest() throws {
        func request(_ modes: Any, server: String = "cua_repl", connector: String = "computer-use",
                     kind: String = "mcp_tool_call") throws -> HumanRequest {
            let params: JSONObject = [
                "serverName": server, "threadId": "thread", "mode": "form",
                "message": "Allow Computer Use to use \"Google Chrome\"?",
                "requestedSchema": ["type": "object", "properties": [:] as JSONObject] as JSONObject,
                "_meta": ["codex_approval_kind": kind, "connector_id": connector, "persist": modes] as JSONObject
            ]
            return try XCTUnwrap(HumanRequest(message: ["id": 0, "method": "mcpServer/elicitation/request",
                                                         "params": params]))
        }
        let chrome = try request(["always", "session", "session", "unknown"])
        XCTAssertEqual(chrome.computerUseChoices, [.once, .session, .always, .cancel])
        XCTAssertEqual(chrome.decisionFacts(project: "/tmp/docs")?.actions, [.accept, .cancel])
        XCTAssertNil(chrome.computerUseDecision(.once)?["_meta"])
        XCTAssertNil(chrome.computerUseDecision(.decline))
        for choice in [HumanRequest.ComputerUseChoice.session, .always] {
            let reply = try XCTUnwrap(chrome.computerUseDecision(choice))
            XCTAssertEqual(reply.string("action"), "accept")
            XCTAssertEqual(reply.object("content")?.isEmpty, true)
            XCTAssertEqual(reply["_meta"] as? [String: String], ["persist": choice.rawValue])
        }
        let cancel = try XCTUnwrap(chrome.computerUseDecision(.cancel))
        XCTAssertEqual(cancel.string("action"), "cancel")
        XCTAssertTrue(cancel["content"] is NSNull)
        XCTAssertEqual(cancel["_meta"] as? [String: String], ["codex_approval_cancellation_reason": "user"])
        let session = try request(["session"])
        XCTAssertEqual(session.computerUseChoices, [.once, .session, .cancel])
        XCTAssertNil(session.computerUseDecision(.always))
        XCTAssertEqual(try request(["always"]).computerUseChoices, [.once, .always, .cancel])
        XCTAssertEqual(try request(["unknown"]).computerUseChoices, [.once, .cancel])
        for other in try [request("always"), request(["always"], server: "other"),
                          request(["always"], connector: "other"), request(["always"], kind: "other")] {
            XCTAssertEqual(other.computerUseChoices, [.decline, .once])
            XCTAssertNil(other.computerUseDecision(.always))
        }
    }

    func testApprovalModelRequestScopesProjectExcerptsAndValidatesActions() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appending(path: ".git"), withIntermediateDirectories: true)
        let instructions = "Use xcodebuild test from the project root.\nUse the green app icon.\n"
        try instructions.write(to: folder.appending(path: "AGENTS.md"), atomically: true, encoding: .utf8)
        try instructions.write(to: folder.appending(path: "CLAUDE.md"), atomically: true, encoding: .utf8)
        let facts = DecisionProfile.Facts(project: folder.path, kind: .command, target: "xcodebuild test",
                                          actions: [.decline])
        let context = ApprovalContext(facts: facts, runtime: "Codex", reason: "Review {{allowed_actions}}",
                                      targetPaths: [])
        let excerpts = context.projectInstructions(sources: [.agents, .claude])
        XCTAssertEqual(excerpts.map(\.path), ["AGENTS.md"])
        XCTAssertEqual(excerpts.first?.lineRange, "1")
        var llm = DecisionProfile.LLM()
        llm.connectionId = "test"
        llm.modelId = "example-model"
        var profile = DecisionProfile(name: "Review", llm: llm)
        let remote = EvaluationJudgeTarget(runtime: .api, provider: "test", endpoint: URL(string: "https://example.test/responses")!)
        let blocked = try ApprovalModelRequest(profile: profile, context: context, excerpts: excerpts, target: remote)
        XCTAssertTrue(blocked.excerptsExcluded)
        XCTAssertFalse(blocked.userMessage.contains("Use xcodebuild test from"))
        profile.projectContext = .init(remoteDestinations: [.init(connectionId: "test", endpoint: remote.endpoint)])
        let payload = try ApprovalModelRequest(profile: profile, context: context, excerpts: excerpts, target: remote)
        XCTAssertTrue(payload.userMessage.contains("Use xcodebuild test from"))
        XCTAssertTrue(payload.userMessage.contains("Review {{allowed_actions}}"))
        XCTAssertFalse(payload.userMessage.contains("Approve once"))
        let changed = EvaluationJudgeTarget(runtime: .api, provider: "test", endpoint: URL(string: "https://changed.test/responses")!)
        XCTAssertTrue(try ApprovalModelRequest(profile: profile, context: context, excerpts: excerpts, target: changed).excerpts.isEmpty)
        XCTAssertThrowsError(try payload.recommendation(
            #"{"outcome":"recommend","actionId":"accept","rationale":"Use the rule","evidenceIds":["project-1"]}"#))
        XCTAssertThrowsError(try payload.recommendation(
            #"{"outcome":"recommend","actionId":"decline","rationale":"Use the rule","evidenceIds":["unavailable"]}"#))
        XCTAssertEqual(try payload.recommendation(
            #"{"outcome":"recommend","actionId":"decline","rationale":"Use the rule","evidenceIds":["project-1"]}"#),
            .model(.decline, .command, "Use the rule", excerpts))
    }

    @MainActor
    func testNewCodexSessionHandoffPrecedesFirstSubmissionAndKeepsRejectedThread() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = try writeAppServerFixture(in: directory, script: #"""
        #!/usr/bin/python3
        import json, sys, time

        starts = 0
        for line in sys.stdin:
            request = json.loads(line)
            if "id" not in request:
                continue
            method = request["method"]
            params = request.get("params", {})
            reply = {"id": request["id"], "result": {"data": []}}
            if method == "thread/start":
                starts += 1
                if starts == 5:
                    reply = {"id": request["id"], "error": {"code": -32602, "message": "Thread rejected"}}
                else:
                    reply["result"] = {"thread": {"id": f"new-{starts}", "cwd": params["cwd"],
                                                  "status": {"type": "idle"}}}
            elif method == "thread/goal/set":
                time.sleep(0.2)
                if params["objective"] == "Rejected objective":
                    reply = {"id": request["id"], "error": {"code": -32602, "message": "Goal rejected"}}
            elif method == "turn/start":
                time.sleep(0.2)
                if params["threadId"] == "new-4":
                    print(json.dumps({"method": "turn/started", "params": {"threadId": "new-4",
                                     "turn": {"id": "recovery", "status": "inProgress"}}}), flush=True)
                elif params["threadId"] in ("new-1", "new-3"):
                    reply["result"] = {"turn": {"id": params["threadId"] + "-opening", "status": "inProgress"}}
            print(json.dumps(reply), flush=True)
        """#)

        let rpc = RPC()
        let cache = SessionCache(directory: directory.appending(path: "Sessions"))
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc, cache: cache)
        let originalExecutable = UserDefaults.standard.object(forKey: "codexExecutable")
        defer { rpc.close(); UserDefaults.standard.set(originalExecutable, forKey: "codexExecutable") }
        workspace.executable = executable.path
        await workspace.connect(.managed)
        XCTAssertTrue(workspace.connected, workspace.error ?? "")

        var starts = 0
        var handedOff: String?
        var submissionMethods: [String] = []
        rpc.onRequest = { method, params in
            if method == "thread/start" { starts += 1 }
            if method == "thread/goal/set" || method == "turn/start" {
                XCTAssertEqual(params.string("threadId"), handedOff, "The sheet's dismissal must precede submission.")
                submissionMethods.append(method)
            }
        }
        let inputs: [(Workspace.SessionInput, String, [String])] = [
            (.task, "/goal A slash goal", ["thread/goal/set", "turn/start"]),
            (.task, "An ordinary task", ["turn/start"]),
            (.goal, "A dedicated goal", ["thread/goal/set", "turn/start"]),
            (.task, "/goal Rejected objective", ["thread/goal/set"])
        ]
        for (index, input) in inputs.enumerated() {
            handedOff = nil
            submissionMethods.removeAll()
            let id = "new-\(index + 1)"
            let created = await workspace.newSession(cwd: directory.path, prompt: input.1, input: input.0) {
                XCTAssertNil(handedOff)
                XCTAssertEqual(workspace.selectedSession, id)
                XCTAssertNotNil(workspace.sessions[id])
                guard case .unavailable = workspace.sessionChatAction(for: id) else {
                    return XCTFail("The composer accepted another send before Codex acknowledged the first submission.")
                }
                handedOff = id
            }
            XCTAssertTrue(created)
            XCTAssertEqual(handedOff, id)
            XCTAssertEqual(submissionMethods, input.2)
            XCTAssertNil(workspace.error)
        }
        XCTAssertEqual(workspace.sessionIssue(for: "new-4")?.message, "Goal rejected")
        XCTAssertEqual(workspace.sessionChatAction(for: "new-4"), .send)
        try await workspace.sendSessionChat("Continue in this session", thread: "new-4", action: .send)
        XCTAssertNil(workspace.sessionIssue(for: "new-4"))
        XCTAssertEqual(starts, 4, "Recovery must use the original thread.")

        let created = await workspace.newSession(cwd: directory.path, prompt: "Rejected launch") {
            XCTFail("The sheet dismissed even though Codex rejected thread creation.")
        }
        XCTAssertFalse(created)
        XCTAssertEqual(workspace.error, "Thread rejected")
        XCTAssertEqual(workspace.selectedSession, "new-4")
        XCTAssertEqual(workspace.evaluationSources("new-1").map(\.text), ["A slash goal"])
        XCTAssertEqual(workspace.evaluationSources("new-1").map(\.turn), ["new-1-opening"])
        XCTAssertEqual(workspace.evaluationSources("new-3").map(\.text), ["A dedicated goal"])
        XCTAssertTrue(workspace.evaluationSources("new-4").isEmpty)
        await workspace.flushCache()
        let reopened = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        await reopened.restoreSavedData()
        XCTAssertEqual(reopened.evaluationSources("new-1"), workspace.evaluationSources("new-1"))
        XCTAssertEqual(reopened.evaluationSources("new-3"), workspace.evaluationSources("new-3"))
    }

    @MainActor
    func testOpenSessionTabsKeepDisplayOrderAndDrafts() async {
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        for id in ["a", "b", "c", "unopened"] {
            workspace.consume(["method": "thread/started", "params": ["thread": ["id": id]]])
        }
        for id in ["a", "b", "c", "b"] { await workspace.select(id) }
        XCTAssertEqual(workspace.openSessionIDs, ["a", "b", "c"])
        workspace.pane = .changes
        SessionChatDraft.saved(in: workspace, thread: "b").edit("keep me")
        workspace.switchSessionTab(backward: false)
        XCTAssertEqual(workspace.selectedSession, "c")
        workspace.switchSessionTab(backward: false)
        XCTAssertEqual(workspace.selectedSession, "a")
        workspace.switchSessionTab(backward: true)
        XCTAssertEqual(workspace.selectedSession, "c")
        workspace.activateSessionTab("b")
        XCTAssertEqual(workspace.pane, .changes)
        workspace.closeSessionTab("b")
        XCTAssertEqual(workspace.selectedSession, "c")
        workspace.closeSessionTab("a")
        workspace.switchSessionTab(backward: true)
        XCTAssertEqual(workspace.selectedSession, "c")
        workspace.closeSessionTab("c")
        XCTAssertNil(workspace.selectedSession)
        XCTAssertTrue(workspace.openSessionIDs.isEmpty)
        await workspace.select("b")
        XCTAssertEqual(workspace.openSessionIDs, ["b"])
        XCTAssertEqual(SessionChatDraft.saved(in: workspace, thread: "b").text, "keep me")

        await workspace.select("a")
        workspace.page = .projects
        workspace.consume(["method": "thread/archived", "params": ["threadId": "a"]])
        XCTAssertEqual(workspace.page, .projects)
        XCTAssertEqual(workspace.openSessionIDs, ["b"])
        XCTAssertEqual(workspace.selectedSession, "b")
    }

    @MainActor
    func testSessionSwitchRestoresTabAndInspectorWithoutOverwritingOtherSessions() async throws {
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        for id in ["a", "b"] {
            workspace.consume(["method": "thread/started", "params": ["thread": ["id": id]]])
            workspace.consume(["method": "item/completed", "params": ["threadId": id, "turnId": id + "-turn",
                "item": ["id": "step", "type": "commandExecution", "command": "pwd", "status": "completed"]]])
        }
        await workspace.select("a")
        let activity = try XCTUnwrap(workspace.activities(in: "a").first)
        workspace.selectWorkflowBlock(.activity(activity.id), nearby: [])
        let block = workspace.workflowBlockSelectionID
        workspace.pane = .insight
        workspace.sessionViewState(for: "a").value("/workflow.hiddenTypes", initial: Set<WorkflowActivityType>()).current = [.user, .shell]
        await workspace.select("b")
        XCTAssertEqual(workspace.pane, .workflow)
        XCTAssertNil(workspace.workflowInspectorDestination)
        XCTAssertFalse(workspace.sessionViewState(for: "b").value("/workflow.hiddenTypes", initial: Set<WorkflowActivityType>()).current.contains(.shell))
        workspace.pane = .changes

        await workspace.select("a")
        XCTAssertEqual(workspace.pane, .insight)
        XCTAssertEqual(workspace.workflowInspectorDestination, .activity(activity.id))
        XCTAssertEqual(workspace.workflowBlockSelectionID, block)
        XCTAssertTrue(workspace.sessionViewState(for: "a").value("/workflow.hiddenTypes", initial: Set<WorkflowActivityType>()).current.contains(.shell))
        await workspace.select("b")
        XCTAssertEqual(workspace.pane, .changes)
        XCTAssertNil(workspace.workflowInspectorDestination)
        workspace.revealWorkflowActivity(activity)
        XCTAssertEqual(workspace.selectedSession, "a")
        XCTAssertEqual(workspace.pane, .workflow)
        XCTAssertEqual(workspace.workflowInspectorDestination, .activity(activity.id))
        XCTAssertNotNil(workspace.workflowReveal)
    }

    @MainActor
    func testTitleJobsDoNotReappearFromSparseEventsOrEnterTheCache() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = SessionCache(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        await workspace.restoreSavedData()
        func emit(_ method: String, _ params: JSONObject) {
            workspace.consume(["method": method, "params": params])
        }
        emit("thread/status/changed", ["threadId": "title", "status": ["type": "active"]])
        emit("thread/started", ["thread": ["id": "title", "ephemeral": true, "threadSource": "thread_title"]])
        emit("turn/completed", ["threadId": "title", "turn": ["id": "title-turn", "status": "completed"]])
        emit("thread/closed", ["threadId": "title"])
        emit("thread/status/changed", ["threadId": "title", "status": ["type": "notLoaded"]])
        emit("thread/started", ["thread": ["id": "side-chat", "ephemeral": true]])
        emit("thread/started", ["thread": ["id": "ordinary", "ephemeral": false]])
        XCTAssertNil(workspace.sessions["title"])
        XCTAssertNil(workspace.turns["title-turn"])
        XCTAssertFalse(workspace.unreadSessions.contains("title"))
        await workspace.flushCache()
        let index = try await cache.index()
        XCTAssertEqual(Set(index?.sessions.map(\.id) ?? []), ["ordinary", "side-chat"])
    }

    @MainActor
    func testAttachmentHidesOnlyConfirmedEmptyLegacyRowsAndPreservesTheirCache() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = SessionCache(directory: directory)
        let ids = ["gone", "available", "with-history", "other-error"]
        let records = ids.map { Session(id: $0, title: "Untitled session", cwd: "/fixture") }
        let histories = Dictionary(uniqueKeysWithValues: ids.map { id in
            (id, SessionCache.History(activities: [], turns: [], requests: [],
                diffs: id == "with-history" ? ["turn": "saved change"] : [:], usage: nil, reviewTurns: [],
                version: nil, complete: false, includesPrompts: false,
                sessionIssue: .init(title: "Couldn’t resume session", message: "no rollout found for thread id " + id, turn: nil)))
        })
        try await cache.save(index: .init(sessions: records, selected: "gone", lastRefreshed: nil),
                             histories: histories, removing: [])
        let executable = try writeAppServerFixture(in: directory, script: #"""
        #!/usr/bin/python3
        import json, sys
        for line in sys.stdin:
            request = json.loads(line)
            if "id" not in request:
                continue
            method = request["method"]
            thread = request.get("params", {}).get("threadId")
            reply = {"id": request["id"], "result": {"data": []}}
            if method == "thread/loaded/list":
                reply["result"]["data"] = ["background-title"]
            if method == "thread/read" and thread in ("available", "background-title"):
                reply["result"]["thread"] = {"id": thread, "ephemeral": thread == "background-title",
                                             "threadSource": "thread_title" if thread == "background-title" else None}
            elif method == "thread/read":
                message = "temporary service error" if thread == "other-error" else "thread not loaded: " + thread
                reply = {"id": request["id"], "error": {"code": -32600, "message": message}}
            print(json.dumps(reply), flush=True)
        """#)
        let rpc = RPC()
        var resumed: [String] = []
        rpc.onRequest = { method, params in
            if method == "thread/resume", let thread = params.string("threadId") { resumed.append(thread) }
        }
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc, cache: cache)
        let originalExecutable = UserDefaults.standard.object(forKey: "codexExecutable")
        defer { rpc.close(); UserDefaults.standard.set(originalExecutable, forKey: "codexExecutable") }
        workspace.executable = executable.path
        await workspace.restoreSavedData()
        await workspace.connect(.managed)
        XCTAssertTrue(workspace.connected, workspace.error ?? "")
        XCTAssertNil(workspace.selectedSession)
        XCTAssertNil(workspace.error)
        XCTAssertEqual(Set(workspace.sessions.keys), ["available", "with-history", "other-error"])
        XCTAssertTrue(resumed.isEmpty)
        await workspace.flushCache()
        let index = try await cache.index()
        XCTAssertEqual(Set(index?.sessions.map(\.id) ?? []), Set(ids))
        let saved = try await cache.histories(["gone"])
        XCTAssertEqual(saved["gone"]?.sessionIssue?.message, histories["gone"]?.sessionIssue?.message)
    }

    @MainActor
    func testUnreadTurnCompletionPersistsUntilItsSessionIsOpened() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = SessionCache(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        await workspace.restoreSavedData()
        for thread in ["viewing", "away"] {
            workspace.consume(["method": "thread/started", "params": ["thread": ["id": thread]]])
        }
        await workspace.select("viewing")
        func complete(_ thread: String, on target: Workspace) {
            target.consume(["method": "turn/completed", "params": [
                "threadId": thread, "turn": ["id": thread + "-turn", "status": "completed"]
            ]])
        }
        complete("viewing", on: workspace)
        complete("away", on: workspace)
        XCTAssertEqual(workspace.unreadSessions, ["away"])
        await workspace.flushCache()

        let reopened = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        await reopened.restoreSavedData()
        XCTAssertEqual(reopened.unreadSessions, ["away"])
        await reopened.select("away")
        complete("away", on: reopened)
        XCTAssertTrue(reopened.unreadSessions.isEmpty)
        await reopened.flushCache()
        let index = try await cache.index()
        XCTAssertEqual(index?.unread, [])
    }

    @MainActor
    func testAsyncQuestionStaysOpenAcrossTurnsAndMatchesPartialExternalRepliesByID() throws {
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        func item(_ payload: JSONObject, on thread: String, turn: String) {
            workspace.consume(["method": "item/completed", "params": ["threadId": thread, "turnId": turn, "item": payload]])
        }
        let question: JSONObject = ["id": "question", "type": "agentMessage", "delivery": "async", "text": "Two choices",
                                    "questions": [["title": "Which build?", "options": ["Debug", "Release"]],
                                                  ["title": "What destination?"]]]
        item(question, on: "root", turn: "first")
        workspace.consume(["method": "turn/completed", "params": [
            "threadId": "root", "turn": ["id": "first", "status": "completed"]
        ]])
        let request = try XCTUnwrap(workspace.pending.first)
        let questionIDs = request.questions.compactMap { $0.string("id") }
        XCTAssertEqual(questionIDs, [#"["request_user_input_async","question",0]"#, #"["request_user_input_async","question",1]"#])
        XCTAssertEqual(request.questions[0].objects("options").compactMap { $0.string("label") }, ["Debug", "Release"])
        workspace.selectWorkflowRequest(request)
        XCTAssertEqual(workspace.page, .work)
        XCTAssertEqual(workspace.selectedRequest, request.id)

        func answer(_ id: String, value: String, on thread: String, itemID: String) throws {
            let replies = [["questionItemId": id, "answer": value, "question": "fixture"]]
            let json = try JSONSerialization.data(withJSONObject: replies)
            let text = HumanRequest.questionReplyStart + "\n" + String(decoding: json, as: UTF8.self) + "\n" + HumanRequest.questionReplyEnd
            item(["id": itemID, "type": "userMessage", "content": [["type": "text", "text": text]]],
                 on: thread, turn: "later")
        }
        try answer(questionIDs[0], value: "Debug", on: "different-thread", itemID: "irrelevant")
        XCTAssertEqual(workspace.pending.first?.unansweredQuestions.count, 2)
        try answer(questionIDs[0], value: "Debug", on: "root", itemID: "partial")
        let partial = try XCTUnwrap(workspace.pending.first)
        XCTAssertEqual(partial.unansweredQuestions.compactMap { $0.string("id") }, [questionIDs[1]])
        XCTAssertThrowsError(try partial.asyncAnswerMessage(request.response(answers: [questionIDs[0]: "Again"])))
        let result = try partial.asyncAnswerMessage(request.response(answers: [questionIDs[1]: "Local"]))
        XCTAssertEqual(HumanRequest.asyncAnswers(in: result).first?["questionItemId"], questionIDs[1])
        try answer(questionIDs[1], value: "Local", on: "root", itemID: "remainder")
        item(question, on: "root", turn: "first")
        XCTAssertTrue(workspace.pending.isEmpty)
        XCTAssertEqual(workspace.requests[request.id]?.resolvedByServer, true)
        XCTAssertTrue(workspace.activities(in: "root").contains { $0.kind == "userMessage" && $0.detail == "Local" })
    }

    @MainActor
    func testAsyncQuestionReplyWindowExpiresFromTheOriginalTurnEnd() async throws {
        let suite = "CodeShepherd.QuestionWindow." + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), apiPreferences: preferences)
        XCTAssertEqual(workspace.asyncQuestionReplyMinutes, 5)
        let now = Date.now
        workspace.consume(["method": "turn/started", "params": [
            "threadId": "root", "turn": ["id": "original", "status": "inProgress"]
        ]], received: now.addingTimeInterval(-600))
        workspace.consume(["method": "item/completed", "params": [
            "threadId": "root", "turnId": "original",
            "item": ["id": "choice", "type": "agentMessage", "text": "Which build?",
                     "questions": [["title": "Which build?", "options": ["Debug", "Release"]]]]
        ]], received: now.addingTimeInterval(-590))
        let question = try XCTUnwrap(workspace.pending.first)
        workspace.setAsyncQuestionReplyMinutes(1)
        XCTAssertEqual(workspace.pending.first?.id, question.id)

        let ended = Date.now.addingTimeInterval(-59)
        workspace.consume(["method": "turn/completed", "params": [
            "threadId": "root", "turn": ["id": "original", "status": "completed"]
        ]], received: ended)
        workspace.consume(["method": "turn/started", "params": [
            "threadId": "root", "turn": ["id": "later", "status": "inProgress"]
        ]])
        workspace.consume(["id": 0, "method": "item/tool/requestUserInput", "params": [
            "threadId": "root", "turnId": "later", "itemId": "blocking",
            "questions": [["id": "blocking", "question": "Proceed?"]]
        ]])
        XCTAssertEqual(workspace.pending.count, 2)
        let limit = ContinuousClock.now + .seconds(4)
        while workspace.requests[question.id]?.expired != true, ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(workspace.pending.map(\.method), ["item/tool/requestUserInput"])
        let expired = try XCTUnwrap(workspace.requests[question.id])
        XCTAssertTrue(expired.expired)
        XCTAssertEqual(expired.finished, ended.addingTimeInterval(60))
        XCTAssertFalse(expired.resolvedByServer)
        XCTAssertFalse(workspace.canReply(to: expired))
        XCTAssertEqual(workspace.activities(in: "root").first { $0.kind == "agentMessage" }?.detail, "Which build?")
        let saved = try XCTUnwrap(SessionCache.History.ResolvedRequest(expired))
        let roundTrip = try JSONDecoder().decode(SessionCache.History.ResolvedRequest.self,
                                                 from: JSONEncoder().encode(saved))
        XCTAssertEqual(try roundTrip.restore()?.closedLabel, "Expired")
        let reopened = Workspace(telemetry: TelemetryStore(persistence: false), apiPreferences: preferences)
        XCTAssertEqual(reopened.asyncQuestionReplyMinutes, 1)
    }

    @MainActor
    func testCodexRuntimeUsesReportedValuesAndSurvivesSparseSessionUpdates() throws {
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        func started(_ record: JSONObject) {
            workspace.consume(["method": "thread/started", "params": ["thread": record]])
        }

        started(["id": "known", "model": "fixture-model", "cliVersion": "0.172.0"])
        started(["id": "known", "reasoningEffort": "high"])
        started(["id": "unknown", "model": ""])

        let receipt = try XCTUnwrap(workspace.sessions["known"]?.launchReceipt)
        XCTAssertEqual(receipt.model, "fixture-model")
        XCTAssertEqual(receipt.effort, "high")
        XCTAssertEqual(receipt.runtimeVersion, "0.172.0")
        XCTAssertNil(workspace.sessions["unknown"]?.launchReceipt)
    }

    @MainActor
    func testExternalClaudeSessionsFollowTerminalStatusAndReturnToHistory() throws {
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        let first = UUID().uuidString
        let second = UUID().uuidString
        let firstID = ClaudeCode.prefix + first
        let secondID = ClaudeCode.prefix + second

        workspace.mergeClaudeSessionRecords([["sessionId": first, "terminalStatus": "busy"],
                                             ["sessionId": second, "terminalStatus": "idle"]])
        XCTAssertEqual(workspace.workbenchTasks.first(where: { $0.session.id == firstID })?.status, "Running")
        XCTAssertEqual(workspace.workbenchTasks.first(where: { $0.session.id == secondID })?.status, "Idle")
        XCTAssertTrue(try XCTUnwrap(workspace.sessions[secondID]).isIdleClaudeTerminal)
        XCTAssertEqual(workspace.sessionChatAction(for: firstID), .unavailable("This Claude Code transcript is read-only."))
        XCTAssertEqual(workspace.evaluationFeedbackBlocker(firstID, origin: workspace.evaluationOrigin(firstID)),
                       "Automatic feedback is unavailable in read-only conversations.")

        workspace.mergeClaudeSessionRecords([["sessionId": first], ["sessionId": second, "terminalStatus": "busy"]])
        XCTAssertEqual(workspace.workbenchStatus(try XCTUnwrap(workspace.sessions[firstID])), "History")
        XCTAssertEqual(workspace.workbenchStatus(try XCTUnwrap(workspace.sessions[secondID])), "Running")
    }

    func testClaudeGatewaySelectsOneCredentialAndKeepsRouteSpecificHeaders() throws {
        var connection = ClaudeConnection(baseURL: "http://127.0.0.1:8080", credential: "fixture-token",
                                          gatewayHints: "fixture-hint")
        XCTAssertEqual(try connection.validated().environment?["ANTHROPIC_AUTH_TOKEN"], "fixture-token")
        XCTAssertNil(connection.environment?["ANTHROPIC_API_KEY"])
        XCTAssertEqual(connection.environment?["CLAUDE_CODE_GATEWAY_HINT_HEADERS"], "fixture-hint")
        connection.authentication = .apiKey
        XCTAssertEqual(connection.environment?["ANTHROPIC_API_KEY"], "fixture-token")
        XCTAssertNil(connection.environment?["ANTHROPIC_AUTH_TOKEN"])
        connection.usesGateway = false
        XCTAssertNil(try connection.validated().environment)
    }

    @MainActor
    func testClaudeFailedSuccessEnvelopePreservesProviderDiagnostic() throws {
        let detail = "Failed to authenticate: OAuth session expired and could not be refreshed"
        let message = try XCTUnwrap(ClaudeSessionAdapter.Message([
            "type": "result", "subtype": "success", "is_error": true, "result": detail
        ]))
        guard case .result(let status, let diagnostic, _, _, _, _) = message.content else { return XCTFail("Expected a result") }
        XCTAssertEqual(status, "failed")
        XCTAssertEqual(diagnostic, detail)
        XCTAssertEqual(ClaudeSessionAdapter.savedFailure(in: [
            ["type": "user", "message": ["content": "count swift file."]],
            ["type": "assistant", "message": ["model": "<synthetic>", "content": [["type": "text", "text": detail]]]]
        ]), detail)
    }

    @MainActor
    func testSavedClaudeWorkflowKeepsBashOutputOnItsOriginalTool() throws {
        func row(_ uuid: String, _ type: String, _ second: Int, _ message: JSONObject) -> JSONObject {
            ["uuid": uuid, "type": type, "timestamp": "2026-11-26T01:36:0\(second).000Z", "message": message]
        }
        let rows = [
            row("prompt", "user", 1, ["content": "Count the Swift files."]),
            row("call", "assistant", 2, ["content": [
                ["type": "tool_use", "id": "bash", "name": "Bash", "input": ["command": "printf 81"]]
            ]]),
            row("result", "user", 3, ["content": [
                ["type": "tool_result", "tool_use_id": "bash", "content": "81"]
            ]]),
            row("reply", "assistant", 4, ["stop_reason": "end_turn", "content": [
                ["type": "text", "text": "There are 81 Swift files."]
            ]])
        ]
        let result = ClaudeSessionAdapter().savedHistory(rows, thread: "claude:example")
        XCTAssertEqual(result.turns.count, 1)
        XCTAssertEqual(result.turns.first?.status, "completed")
        XCTAssertEqual(result.activities.map(\.kind), ["userMessage", "commandExecution", "agentMessage"])
        let command = try XCTUnwrap(result.activities.first { $0.item == "bash" })
        XCTAssertEqual(command.commandOutput, "81")
        XCTAssertEqual(try XCTUnwrap(command.finished).timeIntervalSince(XCTUnwrap(command.started)), 1)
    }

    func testLegacySessionIDsRetainTheirOriginalPlatformAndPublicID() throws {
        let decoder = JSONDecoder()
        for (id, platform, nativeID) in [
            ("codex-session", AgentPlatform.codex, "codex-session"),
            ("claude:claude-session", .claudeCode, "claude-session")
        ] {
            let legacy = try JSONSerialization.data(withJSONObject: [
                "id": id, "title": "Saved session", "cwd": "/tmp", "status": "notLoaded", "flags": []
            ])
            var session = try decoder.decode(Session.self, from: legacy)
            XCTAssertEqual(session.platform, platform)
            session.origin = .legacy(session.id)
            let restored = try decoder.decode(Session.self, from: JSONEncoder().encode(session))
            XCTAssertEqual(restored.id, id)
            XCTAssertEqual(restored.origin, .local(platform, id: nativeID))
        }
    }

    func testClaudeRuntimeCatalogPreservesTheLegacyGatewayAndRejectsAChangedEndpoint() throws {
        let legacy = ClaudeConnection(baseURL: "https://legacy.example", credential: "fixture")
        var catalog = ClaudeRuntimeCatalog(legacy: legacy)
        let migrated = try XCTUnwrap(catalog.legacyRuntime())
        let second = ClaudeRuntime(id: "test-second", name: "Second gateway",
                                   connection: ClaudeConnection(baseURL: "https://second.example", credential: "other"),
                                   models: ["other-sonnet", "other-opus"], defaultModel: "other-opus")
        try catalog.save(second)
        let encoded = try JSONEncoder().encode(catalog)
        let reopened = try JSONDecoder().decode(ClaudeRuntimeCatalog.self, from: encoded)
        XCTAssertEqual(reopened.runtimes.map(\.id), [ClaudeRuntime.subscriptionID, migrated.id, second.id])
        XCTAssertEqual(try reopened.legacyRuntime(), migrated)
        XCTAssertEqual(try reopened.runtime(second.id).defaultModel, "other-opus")
        XCTAssertEqual(try reopened.runtime(second.id).environment["ANTHROPIC_BASE_URL"], "https://second.example")
        XCTAssertEqual(try reopened.runtime(ClaudeRuntime.subscriptionID).environment, [:])

        var renamed = second
        renamed.name = "Renamed gateway"
        try catalog.save(renamed)
        XCTAssertEqual(try catalog.runtime(second.id, expectedEndpoint: second.endpointFingerprint), renamed)
        XCTAssertEqual(catalog.gateways.count, 2)

        var moved = migrated
        moved.connection?.baseURL = "https://moved.example"
        try catalog.save(moved)
        XCTAssertThrowsError(try catalog.runtime(migrated.id, expectedEndpoint: migrated.endpointFingerprint))
        XCTAssertThrowsError(try catalog.legacyRuntime())
        XCTAssertThrowsError(try catalog.runtime("missing"))

        var disabled = legacy
        disabled.usesGateway = false
        let retained = ClaudeRuntimeCatalog(legacy: disabled)
        XCTAssertNil(try retained.legacyRuntime())
        XCTAssertEqual(try retained.runtime(migrated.id), migrated)
    }

    @MainActor
    func testClaudeAdapterRoutesAnAnswerToItsOriginalSessionTurnAndRequest() throws {
        let adapter = ClaudeSessionAdapter()
        let origin = SessionOrigin(platform: .claudeCode, connection: "gateway-test", nativeID: "native")
        let event = try XCTUnwrap(adapter.event([
            "event": "request/pending", "sessionId": "native", "turnId": "original-turn",
            "requestId": "original-question", "name": "AskUserQuestion",
            "input": ["questions": [["question": "Select sections", "multiSelect": true]]]
        ], origin: { _ in origin }))
        guard case .approval(let request) = event.update else { return XCTFail("Expected an approval event") }
        XCTAssertEqual(request.platform, .claudeCode)
        XCTAssertEqual(request.origin, origin)
        let reply = try XCTUnwrap(adapter.replyParameters(
            request, result: request.response(selections: ["Select sections": ["A", "B"]])
        ))
        XCTAssertEqual(reply.string("sessionId"), "native")
        XCTAssertEqual(reply.string("turnId"), "original-turn")
        XCTAssertEqual(reply.string("requestId"), "original-question")
        XCTAssertEqual(reply.object("answers")?["Select sections"] as? [String], ["A", "B"])
        XCTAssertNil(adapter.replyParameters(request, result: ["answers": [:]]))
    }

    @MainActor
    func testSessionInsightChartsCountRecordedEvidenceAndDistinguishUnknownStages() throws {
        let at = Date(timeIntervalSince1970: 1_200)
        func activity(_ id: String, _ kind: String, _ status: String, extra: JSONObject = [:]) throws -> Activity {
            try XCTUnwrap(Activity(item: extra.merging(["id": id, "type": kind, "status": status]) { _, value in value },
                                   thread: "root", turn: "turn", started: at, finished: at.addingTimeInterval(1)))
        }
        let hook = try activity("hook", "hookRun", "failed")
        let blocked = try activity("block", "hookRun", "blocked")
        let request = try activity("request", "skillRequest", "requested")
        let read = try activity("read", "commandExecution", "completed", extra: [
            "exitCode": 0, "commandActions": [["type": "read", "path": "/skills/example/SKILL.md"]]
        ])
        let change = try activity("change", "fileChange", "completed", extra: [
            "changes": [["path": "Sources.swift", "kind": ["type": "update"]],
                        ["path": "/workspace/Sources.swift", "kind": ["type": "update"]],
                        ["path": "notes.txt", "kind": ["type": "add"]]]
        ])
        let image = try activity("output", "imageGeneration", "completed", extra: ["savedPath": "/output/image.png"])
        let stats = SessionInsightStatistics(hooks: [hook, blocked], commands: [], skillEvents: [request, read],
                                             changes: [change], generated: [image], directories: ["root": "/workspace"])
        XCTAssertEqual(stats.hooks.compactMap(\.count), [0, 1, 1, 0, 0])
        XCTAssertEqual(stats.hookTrend.map(\.count).reduce(0, +), 2)
        XCTAssertEqual(stats.skills.map(\.count), [1, 1, nil, nil, nil])
        XCTAssertEqual(stats.outputs.map(\.count), [1, 1, 0, 0, 1])
        XCTAssertEqual(stats.outputs.last?.evidence?.first?.activity.id, image.id)
        let requestForModel = SessionChartExplanationRequest(panel: .outputs, statistics: stats)
        let modelBody = String(decoding: try requestForModel.body(model: "fixture-model"), as: UTF8.self)
        XCTAssertTrue(modelBody.contains("Images saved"))
        XCTAssertFalse(modelBody.contains("Sources.swift"))
        XCTAssertFalse(modelBody.contains("image.png"))
        func explanation(metric: String, nextCheck: String? = "Open the saved image and compare it with the request.") throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "assessment": "verify", "takeaway": "The save record confirms an output exists. Visual correctness needs inspection.",
                "nextCheck": nextCheck as Any? ?? NSNull(), "sourceMetric": metric
            ])
        }
        let modelResult = try requestForModel.validate(explanation(metric: "Images saved"))
        XCTAssertEqual(requestForModel.example(for: modelResult)?.id, image.id)
        XCTAssertThrowsError(try requestForModel.validate(explanation(metric: "Files deleted")))
        XCTAssertThrowsError(try requestForModel.validate(explanation(metric: "Images saved", nextCheck: nil)))
    }

    @MainActor
    func testInsightTurnTimingPartitionsOverlapAndLinksLongestMeasuredEvent() throws {
        func time(_ seconds: Double) -> Date { Date(timeIntervalSince1970: 1_000 + seconds) }
        func tool(_ id: String, from start: Double, to end: Double?) throws -> Activity {
            try XCTUnwrap(Activity(item: ["id": id, "type": "commandExecution", "command": id],
                                   thread: "root", turn: "turn", started: time(start), finished: end.map(time)))
        }
        let turn = TurnSpan(id: "turn", thread: "root", started: time(0), finished: time(20), status: "completed")
        let first = try tool("first", from: -5, to: 7)
        let second = try tool("second", from: 5, to: 10)
        let untimed = try tool("unmeasured", from: 16, to: nil)
        var request = try XCTUnwrap(HumanRequest(message: [
            "id": "approval", "method": "item/commandExecution/requestApproval",
            "params": ["threadId": "root", "turnId": "turn"]
        ], received: time(8)))
        request.finished = time(16)
        request.resolvedByServer = true
        let timing = try XCTUnwrap(SessionInsightTurnTiming(
            turn: turn, activities: [first, second, untimed], requests: [request]))
        XCTAssertEqual(timing.segments.map(\.seconds), [8, 6, 2, 4])
        XCTAssertEqual(timing.elapsed, 20)
        XCTAssertEqual(timing.untimedTools, 1)
        XCTAssertEqual(timing.longest?.source.id, request.id)
        XCTAssertEqual(timing.longest?.seconds, 8)
    }

    @MainActor
    func testWorkbenchPrioritizesAttentionAndOpensTheFailedActivityAndRuleTurn() async throws {
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        func emit(_ method: String, _ params: JSONObject, request: Int? = nil) {
            var message: JSONObject = ["method": method, "params": params]
            if let request { message["id"] = request }
            workspace.consume(message)
        }
        for id in ["approval", "failed", "running"] {
            emit("thread/started", ["thread": ["id": id, "name": id, "status": ["type": "active"]]])
            emit("turn/started", ["threadId": id, "turn": ["id": id + "-turn", "status": "inProgress"]])
        }
        emit("item/commandExecution/requestApproval",
             ["threadId": "approval", "turnId": "approval-turn", "itemId": "check"], request: 1)
        emit("item/completed", ["threadId": "failed", "turnId": "failed-turn",
                               "item": ["id": "shell", "type": "commandExecution", "status": "failed"]])
        emit("turn/completed", ["threadId": "failed", "turn": ["id": "failed-turn", "status": "failed"]])
        emit("thread/status/changed", ["threadId": "failed", "status": ["type": "idle"]])

        XCTAssertEqual(workspace.page, .work)
        XCTAssertEqual(workspace.workbenchTasks.map(\.status), ["Needs you", "Failed", "Running"])
        let running = try XCTUnwrap(workspace.turns["running-turn"])
        emit("turn/plan/updated", ["threadId": "running", "turnId": "running-turn",
                                   "plan": [["step": "Review logs", "status": "completed"],
                                            ["step": "Run checks", "status": "inProgress"]]])
        emit("turn/plan/updated", ["threadId": "failed", "turnId": "running-turn", "plan": []])
        XCTAssertEqual(workspace.taskProgress(running), "1/2 plan steps")
        emit("item/completed", ["threadId": "running", "turnId": running.id,
                                "item": ["id": "handoff", "type": "collabAgentToolCall", "tool": "spawnAgent",
                                         "receiverThreadIds": ["child"]]])
        for (thread, turn, path) in [("child", running.id, "current.swift"),
                                     ("child", "previous-turn", "previous.swift"),
                                     ("unrelated", running.id, "unrelated.swift")] {
            emit("item/completed", ["threadId": thread, "turnId": turn,
                                    "item": ["id": "edit", "type": "fileChange", "changes": [["path": path]]]])
        }
        XCTAssertEqual(workspace.taskProgress(running), "1/2 plan steps · 1 change · 1 handoff")
        let replacement: JSONObject = ["threadId": "child", "turnId": running.id, "item": [
            "id": "edit", "type": "fileChange", "changes": [["path": "current.swift"], ["path": "another.swift"]]
        ]]
        emit("item/completed", replacement)
        emit("item/completed", replacement)
        XCTAssertEqual(workspace.taskProgress(running), "1/2 plan steps · 2 changes · 1 handoff")
        let failed = try XCTUnwrap(workspace.workbenchTasks.first { $0.session.id == "failed" }?.turn)
        await workspace.selectTask("failed", failedTurn: failed)
        XCTAssertEqual(workspace.selectedTurn, "failed-turn")
        XCTAssertEqual(workspace.activity?.id, "failed/failed-turn/shell")
        XCTAssertNil(workspace.turnStatus("failed-turn", thread: "running"))
        workspace.query = "running"
        XCTAssertEqual(workspace.workbenchTasks.map(\.session.id), ["running"])
        XCTAssertEqual(workspace.selected.map(workspace.workbenchStatus), "Failed")
        workspace.query = ""

        let rule = ExecutionRule(name: "Token notice", enabled: true, scope: .all, metric: .tokens, threshold: 10)
        var hit = ExecutionRuleHit(rule: rule, thread: "running", turn: "running-turn", at: .now,
                                   measured: 10, lowerBound: false, outcome: .dispatching)
        workspace.recordRuleAttention(hit, isNew: true)
        workspace.selectRuleHit(hit)
        XCTAssertEqual(workspace.selectedSession, "running")
        XCTAssertEqual(workspace.selectedTurn, "running-turn")
        XCTAssertNil(workspace.selectedActivity)
        workspace.dismissRuleAttention(hit.id)
        hit.outcome = .accepted
        workspace.recordRuleAttention(hit)
        XCTAssertTrue(workspace.attentionRuleHits.isEmpty)
        XCTAssertEqual(workspace.selectedRuleHit?.outcome, .accepted)

        let pending = try XCTUnwrap(workspace.pending.first)
        workspace.select(pending)
        XCTAssertEqual(workspace.page, .approvals)
        XCTAssertEqual(workspace.request?.receipt, pending.receipt)
        XCTAssertNil(workspace.selectedTurn)
        XCTAssertEqual(workspace.workbenchTasks.first?.status, "Needs you")
        emit("serverRequest/resolved", ["threadId": "approval", "requestId": 1])
        XCTAssertEqual(workspace.request?.resolvedByServer, true)
        XCTAssertEqual(workspace.workbenchTasks.first?.session.id, "failed")
        XCTAssertEqual(workspace.workbenchTasks.first { $0.session.id == "approval" }?.status, "Running")
        emit("turn/completed", ["threadId": "approval", "turn": ["id": "approval-turn", "status": "completed"]])
        XCTAssertEqual(workspace.turnStatus("approval-turn", thread: "approval"), "Completed")
    }

    @MainActor
    func testWorkbenchShowsKnownTurnOutcomesWhenReopeningSavedSessions() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = SessionCache(directory: directory)
        let completed = Session(id: "saved-completed", title: "Saved completion", cwd: "")
        let running = Session(id: "saved-running", title: "Saved running turn", cwd: "")
        let unknown = Session(id: "saved-unloaded", title: "Saved session", cwd: "")
        let start = Date(timeIntervalSince1970: 100)
        func history(for session: Session, status: String, finished: Date?) -> SessionCache.History {
            let turn = TurnSpan(id: session.id + "-turn", thread: session.id, started: start,
                                finished: finished, status: status)
            return .init(activities: [], turns: [turn], requests: [], diffs: [:], usage: nil,
                         reviewTurns: [], version: nil, complete: true, includesPrompts: nil)
        }
        try await cache.save(index: .init(sessions: [completed, running, unknown],
                                          selected: completed.id, lastRefreshed: nil),
                             histories: [completed.id: history(for: completed, status: "completed",
                                                               finished: start.addingTimeInterval(5)),
                                         running.id: history(for: running, status: "inProgress", finished: nil)],
                             removing: [])
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        await workspace.restoreSavedData()
        XCTAssertEqual(workspace.selected.map(workspace.workbenchStatus), "Completed")
        XCTAssertEqual(workspace.workbenchTasks.first { $0.session.id == running.id }?.status, "History")

        await workspace.selectTask(running.id, failedTurn: nil)
        XCTAssertEqual(workspace.selected.map(workspace.workbenchStatus), "Last seen running")
        XCTAssertEqual(workspace.turnStatus(running.id + "-turn", thread: running.id), "Last seen running")
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: workspace.workbenchTasks.map { ($0.session.id, $0.status) }),
                       [completed.id: "Completed", running.id: "Last seen running", unknown.id: "History"])
        XCTAssertTrue(workspace.pending.isEmpty)
    }

    @MainActor
    func testFailedSocketProbePreservesSuccessfulManagedConnection() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = try writeAppServerFixture(in: directory, script: #"""
        #!/usr/bin/python3
        import json, sys
        for line in sys.stdin:
            request = json.loads(line)
            if "id" in request:
                print(json.dumps({"id": request["id"], "result": {"data": []}}), flush=True)
        """#)
        let cache = SessionCache(directory: directory.appending(path: "Sessions"))
        let rpc = RPC()
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc, cache: cache)
        let original = UserDefaults.standard.object(forKey: "codexExecutable")
        defer { rpc.close(); UserDefaults.standard.set(original, forKey: "codexExecutable") }
        workspace.executable = executable.path
        await workspace.restoreSavedData()
        await workspace.connect(.managed)
        XCTAssertEqual(workspace.mode, .managed)
        rpc.close()
        rpc.onDisconnect?("fixture disconnected")
        await workspace.connect(.existing, socketPath: directory.appending(path: "absent").path, quietly: true)
        XCTAssertFalse(workspace.connected)
        XCTAssertEqual(workspace.codexSessionConnection, "local")
        await workspace.flushCache()
        await workspace.reconnect()
        XCTAssertEqual(workspace.mode, .managed)
        rpc.close()
        let restored = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc, cache: cache)
        await restored.restoreSavedData()
        await restored.reconnect()
        XCTAssertEqual(restored.mode, .managed)
    }

    @MainActor
    func testInvalidUnixSocketPathReturnsAnError() {
        for path in ["", "/tmp/has\0null", "/" + String(repeating: "界", count: 35)] {
            XCTAssertThrowsError(try UnixWebSocket(path: path, onText: { _ in }, onError: { _ in })) { error in
                guard case RPCError.launch = error else { return XCTFail("Unexpected error: \(error)") }
            }
        }
        XCTAssertNoThrow(try UnixWebSocket(path: "/tmp/codex-test.sock", onText: { _ in }, onError: { _ in }))
    }

    @MainActor
    func testActiveTraceLinksRequireExactTurnAndConsistentSessionEvidence() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        func record(trace: String, span: String, attributes: [String: String], name: String = "test record") -> TelemetryRecord {
            let fields: [JSONObject] = attributes.map { ["key": $0.key, "value": ["stringValue": $0.value]] }
            return OTLP.signalRecord(["traceId": trace, "spanId": span, "name": name, "attributes": fields],
                                     resource: [:], isLog: false)
        }
        let matched = record(trace: String(repeating: "1", count: 32), span: String(repeating: "a", count: 16),
                             attributes: ["turn.id": "turn-ok", "gen_ai.conversation.id": "conversation"])
        let wrongTurn = record(trace: String(repeating: "2", count: 32), span: String(repeating: "b", count: 16),
                               attributes: ["turn.id": "turn-ok-old", "thread.id": "thread"])
        let disputed = record(trace: String(repeating: "3", count: 32), span: String(repeating: "c", count: 16),
                              attributes: ["turn.id": "turn-ok", "thread.id": "thread", "thread_id": "other"])
        let wrongScope = record(trace: String(repeating: "4", count: 32), span: String(repeating: "d", count: 16),
                                attributes: ["turn.id": "turn-ok"])
        let duplicate = record(trace: String(repeating: "1", count: 32), span: String(repeating: "a", count: 16),
                               attributes: ["turn.id": "turn-ok", "thread.id": "thread"])
        let swapped = record(trace: String(repeating: "5", count: 32), span: String(repeating: "e", count: 16),
                             attributes: ["turn.id": "turn-ok", "thread.id": "conversation", "gen_ai.conversation.id": "thread"])
        let direct = record(trace: String(repeating: "6", count: 32), span: String(repeating: "f", count: 16),
                            attributes: ["turn.id": "turn-ok", "thread.id": "thread"])
        let child = record(trace: String(repeating: "7", count: 32), span: String(repeating: "7", count: 16),
                           attributes: ["turn.id": "child-turn", "thread.id": "child"], name: "Child trace fixture")
        let unrelated = record(trace: String(repeating: "8", count: 32), span: String(repeating: "8", count: 16),
                               attributes: ["turn.id": "other-turn", "thread.id": "other"], name: "Unrelated trace fixture")
        let before = TelemetryStore(directory: directory)
        try await before.acceptExport([matched, duplicate, wrongTurn, disputed, wrongScope, swapped, direct, child, unrelated])
        let store = TelemetryStore(directory: directory)
        await store.restore()
        let active = TelemetryTurnScope(id: "turn-ok", thread: "thread", conversations: ["thread", "conversation"])
        let linked = try await store.traces(on: [active])
        XCTAssertEqual(Set(linked.map(\.id)), [matched.id, direct.id])
        let directOnly = TelemetryTurnScope(id: active.id, thread: active.thread, conversations: [])
        let unambiguous = try await store.traces(on: [directOnly])
        XCTAssertEqual(unambiguous.map(\.id), [direct.id])
        let absent = try await store.traces(on: [])
        XCTAssertTrue(absent.isEmpty)

        let workspace = Workspace(telemetry: store)
        workspace.consume(["method": "thread/started", "params": [
            "thread": ["id": "thread", "sessionId": "conversation"]
        ]])
        workspace.consume(["method": "turn/started", "params": [
            "threadId": "thread", "turn": ["id": "turn-ok", "status": "inProgress"]
        ]])
        workspace.consume(["method": "thread/started", "params": [
            "thread": ["id": "child", "parentThreadId": "thread"]
        ]])
        for (thread, turn) in [("child", "child-turn"), ("other", "other-turn")] {
            workspace.consume(["method": "turn/started", "params": [
                "threadId": thread, "turn": ["id": turn, "status": "inProgress"]
            ]])
        }
        await workspace.selectTask("thread", failedTurn: nil)
        let selected = try XCTUnwrap(workspace.selectedSession)
        let sessionTraces = try await workspace.traces(forSession: selected)
        XCTAssertEqual(Set(sessionTraces.map(\.id)), [matched.id, direct.id, child.id])
        let otherTraces = try await workspace.traces(forSession: "other")
        XCTAssertEqual(otherTraces.map(\.id), [unrelated.id])
        let childTrace = try XCTUnwrap(sessionTraces.first { $0.id == child.id }?.spanFocus)
        workspace.openTrace(childTrace)
        XCTAssertEqual(workspace.page, .insights)
        XCTAssertEqual(workspace.traceFocus, child.spanFocus)
    }

    func testDecodeRateInvertsIntervalAndPreservesOpenEnd() throws {
        let rate = try XCTUnwrap(OutputTokenRate(secondsPerToken: .init(lowerExclusive: 0.02, upperInclusive: 0.1)))
        XCTAssertEqual(rate.lowerInclusive, 10)
        XCTAssertEqual(rate.upperExclusive, 50)
        let firstBucket = try XCTUnwrap(OutputTokenRate(secondsPerToken: .init(lowerExclusive: nil, upperInclusive: 0.02)))
        XCTAssertEqual(firstBucket.lowerInclusive, 50)
        XCTAssertNil(firstBucket.upperExclusive)
        XCTAssertNil(OutputTokenRate(secondsPerToken: .init(lowerExclusive: nil, upperInclusive: 0)))
    }

    @MainActor
    func testRetrievalAndFailedSpanFiltersShareCanonicalTraceIdentity() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let traceID = "10000000000000000000000000000000"
        func span(_ id: String, operation: String, status: Int, error: String? = nil) -> TelemetryRecord {
            var attributes: [JSONObject] = [
                ["key": "gen_ai.operation.name", "value": ["stringValue": operation]],
                ["key": "gen_ai.retrieval.top_k", "value": ["intValue": "5"]],
                ["key": "gen_ai.data_source.id", "value": ["stringValue": "fixture-collection"]],
                ["key": "gen_ai.embeddings.dimension.count", "value": ["intValue": "768"]],
                ["key": "gen_ai.retrieval.query.text", "value": ["stringValue": "PRIVATE_RETRIEVAL_CANARY"]]
            ]
            if let error { attributes.append(["key": "error.type", "value": ["stringValue": error]]) }
            return OTLP.signalRecord(["traceId": traceID, "spanId": id, "name": "Recorded operation",
                                      "status": ["code": status], "attributes": attributes],
                                     resource: ["service.name": "fixture-retriever"], isLog: false)
        }
        let retrieval = span("1000000000000001", operation: "retrieval", status: 0, error: "timeout")
        let duplicate = span("1000000000000001", operation: "retrieval", status: 1)
        let otherError = span("1000000000000002", operation: "execute_tool", status: 2)
        let conflicting = span("1000000000000003", operation: "retrieval", status: 1, error: "timeout")
        let invalid = span("0000000000000000", operation: "retrieval", status: 2)
        let embedding = span("1000000000000004", operation: "embeddings", status: 1)
        let records = [retrieval, duplicate, otherError, conflicting, invalid, embedding]
        XCTAssertEqual(retrieval.attributes["gen_ai.retrieval.top_k"], "5")
        XCTAssertEqual(retrieval.attributes["gen_ai.data_source.id"], "fixture-collection")
        XCTAssertEqual(retrieval.attributes["gen_ai.embeddings.dimension.count"], "768")
        XCTAssertFalse(retrieval.attributes.values.contains("PRIVATE_RETRIEVAL_CANARY"))
        XCTAssertNil(otherError.attributes["gen_ai.retrieval.top_k"])
        XCTAssertNil(otherError.attributes["gen_ai.data_source.id"])
        XCTAssertNil(otherError.attributes["gen_ai.embeddings.dimension.count"])
        XCTAssertNil(embedding.attributes["gen_ai.data_source.id"])
        XCTAssertEqual(embedding.attributes["gen_ai.embeddings.dimension.count"], "768")

        let memory = TelemetryStore(persistence: false)
        memory.append(records)
        let stored = TelemetryStore(directory: directory)
        try await stored.acceptExport(records)
        let reopened = TelemetryStore(directory: directory)
        await reopened.restore()
        for store in [memory, reopened] {
            let retrievals = try await store.page(kind: nil, query: "fixture-retriever", before: nil, spanFilter: .retrieval)
            let failures = try await store.page(kind: nil, query: "", before: nil, spanFilter: .failed)
            let vectorSize = try await store.page(kind: .span, query: "768", before: nil)
            XCTAssertEqual(retrievals.records.map(\.id), [conflicting.id, retrieval.id])
            XCTAssertEqual(Set(vectorSize.records.map(\.id)), [conflicting.id, retrieval.id, duplicate.id, invalid.id, embedding.id])
            XCTAssertEqual(failures.records.map(\.id), [otherError.id, retrieval.id])
            XCTAssertEqual(failures.records.last?.spanFocus, TraceFocus(traceID: traceID, spanID: "1000000000000001"))
        }
    }

    @MainActor
    func testOpenTelemetryTokenModalitiesStaySearchableAndSeparateFromCodexPrices() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        func field(_ key: String, _ value: String) -> JSONObject {
            ["key": key, "value": ["stringValue": value]]
        }
        func point(_ key: String, _ value: String, _ amount: Int) -> JSONObject {
            ["startTimeUnixNano": "1000000000", "timeUnixNano": "2000000000", "asInt": String(amount),
             "attributes": [field(key, value), field("gen_ai.request.model", "fixture")]]
        }
        let counts: [JSONObject] = [point("gen_ai.token.modality", "text", 50),
                                   point("gen_ai.token.modality", "audio", 23),
                                   point("gen_ai.token.modality", "image", 11)]
        let legacy: [JSONObject] = ["input", "output"].map { direction in
            var sample = point("gen_ai.token.type", direction, 7)
            sample.removeValue(forKey: "asInt")
            sample["count"] = "1"
            sample["sum"] = 7
            sample["bucketCounts"] = ["1"]
            sample["explicitBounds"] = []
            return sample
        }
        let metrics: [JSONObject] = [
            ["name": "gen_ai.client.inference.usage.input_tokens", "unit": "{token}",
             "sum": ["aggregationTemporality": "AGGREGATION_TEMPORALITY_CUMULATIVE", "dataPoints": counts]],
            ["name": "gen_ai.client.token.usage", "unit": "{token}",
             "histogram": ["aggregationTemporality": "AGGREGATION_TEMPORALITY_CUMULATIVE", "dataPoints": legacy]]
        ]
        let records = try XCTUnwrap(OTLP.decode(
            ["resourceMetrics": [["scopeMetrics": [["metrics": metrics]]]]], path: "/v1/metrics"))
        XCTAssertEqual(Set(records.map(\.seriesKey)).count, 5)
        let store = TelemetryStore(directory: directory)
        try await store.acceptExport(records)
        let reopened = TelemetryStore(directory: directory)
        let audio = try await reopened.page(kind: .metric, query: "audio", before: nil)
        XCTAssertEqual(audio.records.map { $0.attributes["gen_ai.token.modality"] }, ["audio"])
        XCTAssertEqual(audio.records.first?.sum, 23)
        let directions = try await reopened.page(kind: .metric, query: "gen_ai.client.token.usage", before: nil)
        XCTAssertEqual(Set(directions.records.compactMap { $0.attributes["gen_ai.token.type"] }), ["input", "output"])
        let codexUsage = try await reopened.finOpsUsage()
        XCTAssertTrue(codexUsage.isEmpty)
    }

    @MainActor
    func testStandardInferenceCountersDeduplicateWindowsWithoutMixingModalities() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        func attribute(_ key: String, _ value: String) -> JSONObject {
            ["key": key, "value": ["stringValue": value]]
        }
        func point(_ modality: String?, _ begin: Int, _ end: Int, _ tokens: UInt64,
                   extra: [JSONObject] = []) -> JSONObject {
            let labels = modality.map { [attribute("gen_ai.token.modality", $0)] } ?? []
            return ["startTimeUnixNano": String(begin * 1_000_000_000), "timeUnixNano": String(end * 1_000_000_000),
                    "asInt": String(tokens), "attributes": labels + [attribute("gen_ai.request.model", "standard-model")] + extra]
        }
        func metric(_ category: InferenceTokenUsage.Category, _ temporality: Int, _ points: [JSONObject],
                    monotonic: Bool = true) -> JSONObject {
            ["name": category.rawValue, "unit": "{token}",
             "sum": ["isMonotonic": monotonic, "aggregationTemporality": temporality, "dataPoints": points]]
        }
        let repeated = point("text", 1, 3, 15)
        let exact: UInt64 = 9_007_199_254_740_993
        let metrics = [
            metric(.input, 2, [point("text", 1, 2, 10), repeated, repeated, point("text", 3, 4, 2)]),
            metric(.input, 1, [point("image", 1, 2, 7), point("image", 2, 3, 8)]),
            metric(.input, 1, [point("audio", 1, 3, 60), point("audio", 2, 4, 90)]),
            metric(.cacheRead, 1, [point("text", 1, 4, 4)]),
            metric(.reasoning, 1, [point(nil, 1, 2, exact)]),
            metric(.output, 1, [point("unknown", 1, 2, 0)]),
            metric(.output, 1, [point("video", 1, 2, 30, extra: [attribute("server.address", "not retained")])]),
            metric(.output, 1, [point("audio", 1, 2, 99)], monotonic: false)
        ]
        let identity: JSONObject = ["attributes": [attribute("service.name", "fixture"),
                                                  attribute("service.instance.id", "fixture-producer")]]
        let payload: JSONObject = ["resourceMetrics": [["resource": identity, "scopeMetrics": [[
            "scope": ["name": "fixture-inference"], "metrics": metrics
        ]]]]]
        let records = try XCTUnwrap(OTLP.decode(payload, path: "/v1/metrics"))
        let stored = TelemetryStore(directory: directory)
        let memory = TelemetryStore(persistence: false)
        try await stored.acceptExport(records)
        memory.append(records)
        for store in [memory, TelemetryStore(directory: directory)] {
            let report = try await store.inferenceTokenUsage()
            let amounts = Dictionary(uniqueKeysWithValues: report.totals.map { sample in
                (sample.id.category.rawValue + ":" + (sample.id.dimensions["gen_ai.token.modality"] ?? ""), sample.tokens)
            })
            XCTAssertEqual(amounts, [
                InferenceTokenUsage.Category.input.rawValue + ":text": 17,
                InferenceTokenUsage.Category.input.rawValue + ":image": 15,
                InferenceTokenUsage.Category.cacheRead.rawValue + ":text": 4,
                InferenceTokenUsage.Category.reasoning.rawValue + ":": exact,
                InferenceTokenUsage.Category.output.rawValue + ":unknown": 0
            ])
            XCTAssertEqual(report.incompatibleSeries, 1)
            XCTAssertEqual(report.unavailableSamples, 2)
            let codex = try await store.finOpsUsage()
            XCTAssertTrue(codex.isEmpty)
            let standard = try await store.finOpsUsage(source: .openTelemetry)
            XCTAssertTrue(standard.allSatisfy { $0.scope.source == .openTelemetry })
            let finOps = FinOpsReport(usage: standard, rates: [], attribution: [],
                                     sessions: .init(threads: [], conversationIDs: [:]), filter: .init())
            XCTAssertEqual(finOps.groups.map(\.id), ["standard-model"])
            XCTAssertEqual(finOps.total.tokens[.input], 32)
            XCTAssertEqual(finOps.total.tokens[.output], 0)
            XCTAssertEqual(finOps.total.tokens[.cached], 4)
            XCTAssertEqual(finOps.total.tokens[.reasoning], Decimal(exact))
            XCTAssertTrue(finOps.total.estimates.isEmpty)
            XCTAssertTrue(finOps.csv().contains("usage_source,provider,producer_instance,instrumentation_scope,token_modality"))
            XCTAssertTrue(finOps.csv().contains("\"OpenTelemetry\",\"\",\"fixture-producer\",\"fixture-inference\",\"image\""))
        }
    }

    @MainActor
    func testOTLPMetadataDoesNotPersistRecognizedCredentials() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TelemetryStore(directory: directory)
        func field(_ key: String, _ string: String) -> JSONObject {
            ["key": key, "value": ["stringValue": string]]
        }
        let canary = "Authorization: Bearer METADATA_SECRET_CANARY"
        let resource: JSONObject = ["attributes": [field("service.name", "collector \(canary)"),
            field("conversation.id", "resource-conversation"), field("turn_id", "resource-turn")]]
        let trace: JSONObject = ["traceId": "10000000000000000000000000000000", "spanId": "0000000000000001",
                                 "name": "Request \(canary)", "attributes": [
                                    field("thread.id", canary), field("turn.id", canary), field("tool", canary)]]
        let event: JSONObject = ["eventName": "Event \(canary)", "attributes": [field("source", canary)]]
        let gauge: JSONObject = ["name": "Gauge \(canary)", "unit": canary, "gauge": ["dataPoints": [
            ["asInt": "3", "startTimeUnixNano": canary],
            ["asInt": "4", "startTimeUnixNano": "1000000000"]
        ]]]
        let spans = try XCTUnwrap(OTLP.decode(
            ["resourceSpans": [["resource": resource, "scopeSpans": [["spans": [trace]]]]]], path: "/v1/traces"))
        let logs = try XCTUnwrap(OTLP.decode(
            ["resourceLogs": [["resource": resource, "scopeLogs": [["logRecords": [event]]]]]], path: "/v1/logs"))
        let metrics = try XCTUnwrap(OTLP.decode(
            ["resourceMetrics": [["resource": resource, "scopeMetrics": [["metrics": [gauge]]]]]], path: "/v1/metrics"))
        try await store.acceptExport(spans + logs + metrics)
        let reopened = TelemetryStore(directory: directory)
        let page = try await reopened.page(kind: nil, query: "", before: nil)
        XCTAssertEqual(page.records.count, 4)
        let serialized = try JSONEncoder().encode(page.records)
        XCTAssertFalse(String(decoding: serialized, as: UTF8.self).contains("METADATA_SECRET_CANARY"))
        let span = try XCTUnwrap(page.records.first { $0.kind == .span })
        XCTAssertEqual(span.name, "Request [redacted]")
        XCTAssertEqual(span.attributes["service.name"], "collector [redacted]")
        XCTAssertEqual(span.attributes["tool"], "[redacted]")
        XCTAssertNil(span.session)
        XCTAssertNil(span.attributes["turn.id"])
        XCTAssertNil(span.attributes["turn_id"])
        XCTAssertEqual(page.records.first { $0.kind == .event }?.name, "Event [redacted]")
        let gauges = page.records.filter { $0.kind == .metric }
        XCTAssertEqual(gauges.map(\.session), ["resource-conversation", "resource-conversation"])
        XCTAssertEqual(gauges.map(\.seriesStart), ["1000000000", nil])
        XCTAssertEqual(gauges.map(\.unit), ["[redacted]", "[redacted]"])
    }

    @MainActor
    func testTraceCandidatesPreserveNewAndArchivedEvidence() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let badTrace = String(repeating: "a", count: 32)
        let goodTrace = String(repeating: "b", count: 32)
        let incomplete = String(repeating: "c", count: 32)
        let root = "0000000000000001"
        let child = "0000000000000002"
        let start = "10000000000"
        func field(_ key: String, _ value: Any, type: String = "stringValue") -> JSONObject {
            ["key": key, "value": [type: value]]
        }
        func span(_ trace: String, _ id: String, status: Int, end: String? = nil,
                  parent: String? = nil, response: String? = nil) -> TelemetryRecord {
            var fields = [field("gen_ai.operation.name", "invoke_agent")]
            if let response { fields.append(field("gen_ai.response.id", response)) }
            var wire: JSONObject = ["traceId": trace, "spanId": id, "startTimeUnixNano": start,
                                    "status": ["code": status], "attributes": fields]
            wire["endTimeUnixNano"] = end
            wire["parentSpanId"] = parent
            return OTLP.signalRecord(wire, resource: [:], isLog: false)
        }
        func score(_ value: Double, response: String? = nil, trace: String? = nil,
                   time: String = "12000000000", error: String? = nil) -> TelemetryRecord {
            var fields = [field("gen_ai.evaluation.name", "Grounded"),
                          field("gen_ai.evaluation.score.value", value, type: "doubleValue")]
            if let response { fields.append(field("gen_ai.response.id", response)) }
            if let error { fields.append(field("error.type", error)) }
            var wire: JSONObject = ["eventName": EvaluationSignal.eventName, "timeUnixNano": time, "attributes": fields]
            if let trace {
                wire["traceId"] = trace
                wire["spanId"] = root
            }
            return OTLP.signalRecord(wire, resource: [:], isLog: true)
        }
        let slow = span(badTrace, root, status: 1, end: "12500000000", response: "bad-original")
        let failed = span(badTrace, child, status: 2, parent: root)
        let successful = span(goodTrace, root, status: 1, end: "11000000000", response: "good-response")
        let noEnd = span(incomplete, root, status: 1, response: "unique")
        let orphan = span(incomplete, child, status: 0, end: "50000000000", parent: "0000000000000009")
        let low = score(0, trace: badTrace)
        let high = score(0.9, response: "good-response")
        let records = [slow, failed, successful, noEnd, orphan,
                       span(badTrace, root, status: 0, response: "conflicting"),
                       low, high, score(0, response: "conflicting"), score(0, response: "unique", error: "Timeout"),
                       score(0, response: "unique", time: "13000000000")]
        let criteria = TraceCandidateCriteria(
            interval: DateInterval(start: Date(timeIntervalSince1970: 10), end: Date(timeIntervalSince1970: 13)),
            invocationMilliseconds: 2_500, scores: ["Grounded": .init(below: 0.25, atLeast: 0.8)])
        let memory = TelemetryStore(persistence: false)
        memory.append(records)
        let archived = TelemetryStore(directory: directory)
        try await archived.acceptExport(records)
        for store in [memory, TelemetryStore(directory: directory)] {
            let candidates = try await store.traceCandidates(matching: criteria)
            XCTAssertEqual(Set(candidates.map(\.id)), [badTrace, goodTrace])
            let bad = try XCTUnwrap(candidates.first { $0.id == badTrace })
            XCTAssertEqual(bad.evidence.map(\.reason), [.slowInvocation, .failedSpan, .lowScore])
            XCTAssertEqual(bad.evidence.map { $0.record.id }, [slow.id, failed.id, low.id])
            XCTAssertEqual(bad.evidence.compactMap { $0.traceSource?.evaluationEventID }, [low.id])
            let good = try XCTUnwrap(candidates.first { $0.id == goodTrace })
            XCTAssertEqual(good.evidence.map(\.reason), [.successfulInvocation])
            XCTAssertEqual(good.evidence.first?.record.id, high.id)
            XCTAssertEqual(good.evidence.first?.focus, TraceFocus(traceID: goodTrace, spanID: root))
            XCTAssertEqual(good.evidence.first?.traceSource?.evaluationEventID, high.id)

            let workspace = Workspace(telemetry: store)
            let operations = OperationsCoordinator(workspace: workspace, store: OperationsStore(directory: directory))
            let choice = try XCTUnwrap(good.evidence.first)
            var draft = try await operations.promotionDraft(from: choice, label: "Selected evidence", check: .contains)
            XCTAssertEqual(draft.traceSource, choice.traceSource)
            XCTAssertEqual([draft.input, draft.original, draft.expected], ["", "", ""])
            XCTAssertFalse(draft.reviewed)
            draft.expected = "reviewed fixture"
            var dataset = try await operations.saveEvaluationDataset(.init(
                name: "Trace promotion", kind: .production, cases: [draft]))
            XCTAssertThrowsError(try EvaluationPackage(dataset: dataset, graders: [], candidates: []).data())
            dataset.cases[0].reviewed = true
            let reviewed = try await operations.saveEvaluationDataset(dataset)
            let exported = try EvaluationPackage(dataset: reviewed, graders: [], candidates: []).data(as: .csv)
            XCTAssertEqual(try EvaluationPackage.read(exported, as: .csv).dataset.cases.first?.traceSource, choice.traceSource)

            try await store.acceptExport([span(goodTrace, root, status: 0, response: "late-conflict")])
            do {
                _ = try await operations.promotionDraft(from: choice, label: "Stale selection", check: .exact)
                XCTFail("Stale trace evidence was promoted.")
            } catch EvaluationDatasetError.traceEvidenceUnavailable { }
            XCTAssertTrue(workspace.telemetry === store)
        }
    }

    @MainActor
    func testTraceReviewReturnsOnlyFinalRepliesFromItsUnambiguousTurn() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let telemetry = TelemetryStore(directory: directory.appending(path: "telemetry"))
        let cache = SessionCache(directory: directory.appending(path: "sessions"))
        let workspace = Workspace(telemetry: telemetry, cache: cache)
        await workspace.restoreSavedData()
        func session(_ id: String, _ conversation: String) {
            workspace.consume(["method": "thread/started", "params": ["thread": ["id": id, "sessionId": conversation]]])
        }
        session("original", "origin-alias")
        session("different", "other-alias")
        func item(_ id: String, _ thread: String, _ turn: String, _ phase: String = "final_answer",
                  text: String? = nil) {
            workspace.consume(["method": "item/completed", "params": ["threadId": thread, "turnId": turn,
                "item": ["id": id, "type": "agentMessage", "text": text ?? id, "phase": phase]]])
        }
        item("first-final", "original", "target")
        let unredacted = "The selected answer. Authorization: Bearer TRACE_REVIEW_CANARY"
        item("second-final", "original", "target", text: unredacted)
        item("progress", "original", "target", "commentary")
        item("wrong-turn", "original", "unrelated")
        item("wrong-thread", "different", "target")
        for id in ["first-tool", "selected-tool"] {
            workspace.consume(["method": "item/completed", "params": ["threadId": "original", "turnId": "target",
                "item": ["id": id, "type": "commandExecution", "command": "printf " + id,
                         "aggregatedOutput": "result for " + id, "status": "completed"]]])
        }
        await workspace.flushCache()
        let reopened = Workspace(telemetry: telemetry, cache: SessionCache(directory: directory.appending(path: "sessions")))

        func failure(_ id: Int, scope: [String: String], repeated: [(String, String)] = [],
                     resource: [String: String] = [:]) -> TelemetryRecord {
            let attributes: [JSONObject] = (Array(scope) + repeated).map { key, value in
                ["key": key, "value": ["stringValue": value]]
            }
            return OTLP.signalRecord(["traceId": String(repeating: "a", count: 32),
                "spanId": String(format: "%016x", id), "status": ["code": 2], "attributes": attributes],
                resource: resource, isLog: false)
        }
        let matches = failure(1, scope: ["thread.id": "original", "gen_ai.conversation.id": "origin-alias", "turn.id": "target"])
        let aliasOnly = failure(2, scope: ["gen_ai.conversation.id": "origin-alias", "turn.id": "target"])
        let wrongAlias = failure(3, scope: ["thread.id": "original", "gen_ai.conversation.id": "other-alias", "turn.id": "target"])
        let conflictingTurn = failure(4, scope: ["thread.id": "original", "turn.id": "target", "turn_id": "unrelated"])
        let missingTurn = failure(5, scope: ["thread.id": "original"])
        let unresolved = failure(6, scope: ["gen_ai.conversation.id": "unresolved", "turn.id": "target"])
        let duplicateThread = failure(7, scope: ["thread.id": "different", "turn.id": "target"],
                                      repeated: [("thread.id", "original")])
        let duplicateTurn = failure(8, scope: ["thread.id": "original", "turn.id": "unrelated"],
                                    repeated: [("turn.id", "target")])
        let resourceConflict = failure(9, scope: ["thread.id": "original", "turn.id": "target"],
                                       resource: ["thread.id": "different"])
        let identical = failure(10, scope: ["thread.id": "original", "turn.id": "target"],
                                 repeated: [("thread.id", "original"), ("turn.id", "target")])
        let unrelatedID = failure(11, scope: ["thread.id": "original", "thread_id": "different", "turn.id": "target"])
        func explicitLink(_ id: Int, item: String, thread: String = "original") -> TelemetryRecord {
            failure(id, scope: ["thread.id": thread, "turn.id": "target",
                                "gen_ai.response.id": "fixture-completion-\(id)", "agenttracter.response.item_id": item])
        }
        let linked = explicitLink(12, item: "second-final")
        let wrongItem = explicitLink(13, item: "wrong-turn")
        let changedOwner = explicitLink(14, item: "second-final")
        func toolLink(_ span: Int, item: String, turn: String = "target") -> TelemetryRecord {
            failure(span, scope: ["thread.id": "original", "turn.id": turn,
                                  "agenttracter.activity.item_id": item])
        }
        let linkedTool = toolLink(15, item: "selected-tool")
        let conflict = toolLink(16, item: "first-tool")
        let otherTurn = toolLink(17, item: "selected-tool", turn: "unrelated")
        try await telemetry.acceptExport([matches, aliasOnly, wrongAlias, conflictingTurn, missingTurn, unresolved,
                                          duplicateThread, duplicateTurn, resourceConflict, identical, unrelatedID,
                                          linked, explicitLink(12, item: "second-final"), wrongItem, changedOwner,
                                          explicitLink(14, item: "second-final", thread: "different"), linkedTool,
                                          toolLink(15, item: "selected-tool"), conflict,
                                          toolLink(16, item: "selected-tool"), otherTurn])
        func evidence(_ span: TelemetryRecord) throws -> TraceCandidate.Evidence {
            try .init(reason: .failedSpan, focus: XCTUnwrap(span.spanFocus), record: span)
        }
        for span in [matches, aliasOnly, identical] {
            let replies = try await reopened.finalResponsesInTraceTurn(for: evidence(span))
            XCTAssertEqual(Set(replies.map(\.id)), ["first-final", "second-final"])
            XCTAssertEqual(Set(replies.map(\.thread)), ["original"])
            XCTAssertEqual(Set(replies.map(\.turn)), ["target"])
        }
        for span in [wrongAlias, conflictingTurn, missingTurn, unresolved, duplicateThread, duplicateTurn,
                     resourceConflict, unrelatedID] {
            let replies = try await reopened.finalResponsesInTraceTurn(for: evidence(span))
            XCTAssertTrue(replies.isEmpty)
        }
        let rows = try await telemetry.traceRecords(String(repeating: "a", count: 32))
        for span in [duplicateThread, resourceConflict, unrelatedID] {
            XCTAssertNil(rows.first { $0.id == span.id }?.session)
        }
        let exact = try await reopened.exactFinalResponse(for: evidence(linked))
        XCTAssertEqual(exact?.id, "second-final")
        let toolFocus = try XCTUnwrap(linkedTool.spanFocus)
        let tool = try await reopened.activity(inTrace: toolFocus)
        XCTAssertEqual(tool?.item, "selected-tool")
        XCTAssertEqual(tool?.commandOutput, "result for selected-tool")
        let toolID = try XCTUnwrap(tool?.id)
        let opened = try await reopened.openTraceActivity(toolFocus, expectedID: toolID)
        XCTAssertTrue(opened)
        XCTAssertEqual(reopened.page, .work)
        XCTAssertEqual(reopened.pane, .workflow)
        XCTAssertEqual(reopened.selectedActivity, toolID)
        for span in [matches, conflict, otherTurn, changedOwner] {
            let activity = try await reopened.activity(inTrace: XCTUnwrap(span.spanFocus))
            XCTAssertNil(activity)
        }
        let final = try await reopened.activity(inTrace: XCTUnwrap(linked.spanFocus))
        XCTAssertEqual(final?.item, "second-final")
        reopened.openTrace(try XCTUnwrap(wrongAlias.spanFocus))
        await reopened.openTelemetrySession(for: wrongAlias)
        XCTAssertEqual(reopened.traceFocus, wrongAlias.spanFocus)
        XCTAssertEqual(reopened.error, "The telemetry does not identify a single session.")
        reopened.error = nil
        await reopened.openTelemetrySession(for: aliasOnly)
        XCTAssertEqual(reopened.page, .work)
        XCTAssertEqual(reopened.selectedSession, "original")
        let operationsDirectory = directory.appending(path: "operations")
        let operations = OperationsCoordinator(workspace: reopened, store: OperationsStore(directory: operationsDirectory))
        let preview = try await operations.previewTraceReply(from: evidence(linked), selection: .producerLinked)
        XCTAssertEqual(preview?.selection, .producerLinked)
        XCTAssertEqual(preview?.text, "The selected answer. [redacted]")
        XCTAssertEqual(preview?.originalDigest, EvaluationPrivacy.digest(unredacted))
        XCTAssertEqual(preview?.changedByRedaction, true)
        for span in [matches, wrongItem, changedOwner] {
            let inferred = try await reopened.exactFinalResponse(for: evidence(span))
            XCTAssertNil(inferred)
        }
        try await telemetry.acceptExport([explicitLink(12, item: "first-final")])
        let conflicting = try await reopened.exactFinalResponse(for: evidence(linked))
        XCTAssertNil(conflicting)
        let stillReviewable = try await reopened.finalResponsesInTraceTurn(for: evidence(linked))
        XCTAssertEqual(Set(stillReviewable.map(\.id)), ["first-final", "second-final"])
        let stale = try await operations.previewTraceReply(from: evidence(linked), selection: .producerLinked)
        XCTAssertNil(stale)
        let reviewed = try await operations.previewTraceReply(from: evidence(linked), selection: .sameTurn(itemID: "second-final"))
        XCTAssertEqual(reviewed?.selection, .sameTurn(itemID: "second-final"))
        XCTAssertEqual(reviewed?.text, preview?.text)
        let outOfScope = try await operations.previewTraceReply(from: evidence(linked), selection: .sameTurn(itemID: "wrong-turn"))
        XCTAssertNil(outOfScope)
        XCTAssertFalse(FileManager.default.fileExists(atPath: operationsDirectory.appending(path: "operations.sqlite3").path))

        var example = try await operations.promotionDraft(from: evidence(linked), label: "Reviewed fixture", check: .exact)
        example.expected = "The selected answer."
        example.reviewed = true
        let dataset = EvaluationDataset(name: "Trace replies", kind: .production, cases: [example])
        var unapproved = dataset
        unapproved.cases[0].original = "Unapproved example reply"
        do {
            _ = try await operations.saveTracePromotion(unapproved, exampleID: example.id, evidence: evidence(linked),
                                                        approvedReply: nil)
            XCTFail("A reply without an approved preview was saved.")
        } catch EvaluationDatasetError.traceContentUnapproved { }
        unapproved = dataset
        unapproved.cases[0].input = "Unapproved example prompt"
        do {
            _ = try await operations.saveTracePromotion(unapproved, exampleID: example.id, evidence: evidence(linked),
                                                        approvedReply: XCTUnwrap(reviewed))
            XCTFail("A prompt without an approved preview was saved.")
        } catch EvaluationDatasetError.traceContentUnapproved { }
        do {
            _ = try await operations.saveTracePromotion(dataset, exampleID: example.id, evidence: evidence(linked),
                                                        approvedReply: XCTUnwrap(preview))
            XCTFail("A withdrawn reply preview was saved.")
        } catch EvaluationDatasetError.traceReplyChanged { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: operationsDirectory.appending(path: "operations.sqlite3").path))

        let saved = try await operations.saveTracePromotion(dataset, exampleID: example.id, evidence: evidence(linked),
                                                            approvedReply: XCTUnwrap(reviewed))
        let package = EvaluationPackage(dataset: saved, graders: [], candidates: [])
        let storedReply = try XCTUnwrap(saved.cases.first?.traceSource?.reply)
        XCTAssertEqual(storedReply.association, .sameTurn)
        XCTAssertEqual(storedReply.itemID, "second-final")
        XCTAssertEqual(storedReply.originalDigest, EvaluationPrivacy.digest(unredacted))
        XCTAssertEqual(saved.cases.first?.original, "The selected answer. [redacted]")
        for format in [EvaluationPackage.FileFormat.json, .csv] {
            let data = try package.data(as: format)
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("TRACE_REVIEW_CANARY"))
            XCTAssertEqual(try EvaluationPackage.read(data, as: format).dataset, saved)
        }
        let documents = try await OperationsStore(directory: operationsDirectory).evaluationLibrary()
        XCTAssertEqual(documents.datasets, [saved])
        var tampered = saved
        tampered.cases[0].original = "Edited without matching evidence"
        XCTAssertThrowsError(try tampered.validatePortable())

        reopened.consume(["method": "thread/started", "params": [
            "thread": ["id": "ambiguous", "sessionId": "origin-alias"]]])
        let ambiguous = try await reopened.finalResponsesInTraceTurn(for: evidence(aliasOnly))
        XCTAssertTrue(ambiguous.isEmpty)
    }

    @MainActor
    func testFailureRateIncludesOnlyClassifiedCountsAfterArchiveReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TelemetryStore(directory: directory)
        let date = Date()
        let rows: [(String, [String: String], Double)] = [
            ("api_request", ["status": "204"], 8),
            ("api_request", ["status": "503"], 2),
            ("api_request", ["status": "200", "success": "false"], 1),
            ("api_request", ["status": "0"], 4),
            ("tool.call", ["success": "true"], 5),
            ("tool.call", ["result": "skipped"], 2),
            ("mcp.call", ["result": "skipped"], 1),
            ("hooks.run", ["success": "false"], 0)
        ]
        try await store.acceptExport(rows.map { name, attributes, sum in
            TelemetryRecord(kind: .metric, name: "codex." + name, at: date,
                            attributes: attributes, sum: sum)
        })
        let reopened = TelemetryStore(directory: directory)
        await reopened.restore()
        let api = reopened.outcomes("api_request")
        XCTAssertEqual(api.failed, 3)
        XCTAssertEqual(api.classified, 11)
        XCTAssertEqual(api.other, 4)
        XCTAssertEqual(try XCTUnwrap(api.failureRate), 3.0 / 11, accuracy: 0.0001)
        XCTAssertEqual(reopened.outcomes("tool.call").failureRate, 0)
        XCTAssertEqual(reopened.outcomes("tool.call").other, 2)
        XCTAssertFalse(reopened.outcomes("mcp.call").hasClassifiedSamples)
        XCTAssertTrue(reopened.outcomes("hooks.run").hasClassifiedSamples)
        XCTAssertNil(reopened.outcomes("hooks.run").failureRate)
    }

    func testRuntimeConfigurationDistinguishesReportedSettingsFromDefaults() {
        let settings = AgentRuntimeConfiguration(thread: [
            "model": "effective-model", "modelProvider": "provider", "api_key": "PRIVATE_THREAD_KEY"
        ], defaults: [
            "model": "default-model", "model_reasoning_effort": "medium", "developer_instructions": "PRIVATE_PROMPT"
        ])
        XCTAssertEqual(settings.session.first { $0.label == "Model" }?.value, "effective-model")
        XCTAssertEqual(settings.project.first { $0.label == "Model" }?.value, "default-model")
        XCTAssertEqual(settings.session.first { $0.label == "Reasoning Effort" }?.value, "Not reported")
        XCTAssertEqual(settings.project.first { $0.label == "Reasoning Effort" }?.value, "medium")
        XCTAssertFalse((settings.session + settings.project).contains { $0.value.contains("PRIVATE_") })
    }

    func testPropagationProbeUsesExplicitHTTPSEndpointsOrLoopback() {
        XCTAssertNotNil(TracePropagationProbe.endpoint("https://example.com/a2a"))
        XCTAssertNotNil(TracePropagationProbe.endpoint("http://127.0.0.1:4712/mcp"))
        XCTAssertNotNil(TracePropagationProbe.endpoint("http://[::1]:4712/mcp"))
        XCTAssertNil(TracePropagationProbe.endpoint("http://example.com/mcp"))
        XCTAssertNil(TracePropagationProbe.endpoint("https://user:password@example.com/mcp"))
        XCTAssertNil(TracePropagationProbe.endpoint("file:///tmp/agent"))
    }

    func testHistogramQuantilesRetainObservedIntervalsAndRejectMalformedBuckets() throws {
        let point: JSONObject = [
            "count": "100", "sum": 5_000, "explicitBounds": [10, 100], "bucketCounts": ["15", "80", "5"]
        ]
        let histogram = try XCTUnwrap(MetricHistogram(point))
        XCTAssertEqual(histogram.interval(forQuantile: 0.50), .init(lowerExclusive: 10, upperInclusive: 100))
        XCTAssertEqual(histogram.interval(forQuantile: 0.95), .init(lowerExclusive: 10, upperInclusive: 100))
        XCTAssertEqual(histogram.interval(forQuantile: 0.99), .init(lowerExclusive: 100, upperInclusive: nil))
        XCTAssertNil(MetricHistogram(point.merging(["bucketCounts": [15, 80, 6]]) { _, candidate in candidate }))
        XCTAssertNil(MetricHistogram(point.merging(["explicitBounds": [100, 10]]) { _, candidate in candidate }))
        let metrics: [JSONObject] = [["name": "test.latency", "histogram": ["dataPoints": [point]]]]
        let decoded = try XCTUnwrap(OTLP.decode(["resourceMetrics": [["scopeMetrics": [["metrics": metrics]]]]],
                                                path: "/v1/metrics"))
        let reopened = try JSONDecoder().decode([TelemetryRecord].self, from: JSONEncoder().encode(decoded))
        XCTAssertEqual(reopened.first?.histogram, histogram)
    }

    func testLatencyDistributionsMergeOnlyIndependentCompatibleExports() throws {
        let stream = MetricWindow.Stream(instance: "producer", scope: "latency-tests", version: nil)
        func sample(start: UInt64, end: UInt64, counts: [UInt64], model: String = "good",
                    bounds: [Double] = [100, 250, 500], type: MetricWindow.Temporality = .cumulative) throws -> TelemetryRecord {
            let histogram = try XCTUnwrap(MetricHistogram(["count": String(counts.reduce(0, +)),
                                                           "explicitBounds": bounds, "bucketCounts": counts.map(String.init)]))
            return TelemetryRecord(kind: .metric, name: LatencyMetric.turn.rawValue, at: Date(timeIntervalSince1970: Double(end)),
                                   attributes: ["model": model], unit: "ms", histogram: histogram,
                                   histogramWindow: .init(stream: stream, start: start, end: end, temporality: type))
        }
        let previous = try sample(start: 1, end: 2, counts: [30, 5, 0, 0])
        let latest = try sample(start: 1, end: 3, counts: [50, 40, 10, 0])
        let reset = try sample(start: 4, end: 5, counts: [10, 0, 0, 0])
        let overlapping = try sample(start: 1, end: 3, counts: [1, 0, 0, 0], model: "overlap", type: .delta)
        let second = try sample(start: 2, end: 4, counts: [1, 0, 0, 0], model: "overlap", type: .delta)
        let changed = try sample(start: 1, end: 2, counts: [1, 0, 0, 0], model: "bounds")
        let differentlyBinned = try sample(start: 3, end: 4, counts: [1, 0, 0, 0], model: "bounds", bounds: [90, 250, 500])
        let report = LatencyReport(metric: .turn, records: [previous, latest, latest, reset, overlapping, second, changed, differentlyBinned])
        XCTAssertEqual(report.incompatibleSeries, 2)
        XCTAssertEqual(report.distributions.count, 1)
        let series = try XCTUnwrap(report.distributions.first)
        XCTAssertEqual(series.histogram.counts, [60, 40, 10, 0])
        XCTAssertEqual(series.histogram.observations, 110)
        XCTAssertEqual(series.windows, 2)
        XCTAssertEqual(series.histogram.interval(forQuantile: 0.95), .init(lowerExclusive: 250, upperInclusive: 500))

        let different = try sample(start: 1, end: 2, counts: [1, 1, 0, 0],
                                   model: "other", bounds: [90, 250, 500], type: .delta)
        let zero = try sample(start: 1, end: 2, counts: [0, 0, 0, 0], model: "zero", type: .delta)
        let heatmap = LatencyHeatmap(report: LatencyReport(metric: .turn, records: [latest, reset, different, zero]))
        XCTAssertEqual(heatmap.groups.map(\.bounds), [[90, 250, 500], [100, 250, 500]])
        XCTAssertEqual(heatmap.groups[0].rows.first?.share(in: 0), 0.5)
        XCTAssertEqual(heatmap.groups[1].rows.first?.share(in: 0), 60.0 / 110)
        XCTAssertEqual(heatmap.groups[1].rows.first?.share(in: 3), 0)
        XCTAssertNil(heatmap.groups[1].rows.last?.share(in: 0))
        XCTAssertEqual(heatmap.groups[1].intervals.last, .init(lowerExclusive: 500, upperInclusive: nil))
    }

    func testOTLPSpanDurationSubtractsNanosecondsBeforeConvertingToFloatingPoint() throws {
        let span: JSONObject = [
            "traceId": "a6a6a6a6a6a6a6a6a6a6a6a6a6a6a6a6", "spanId": "2222222222222222",
            "startTimeUnixNano": "1785000000001000000", "endTimeUnixNano": "1785000000006000000"
        ]
        let record = OTLP.signalRecord(span, resource: [:], isLog: false)
        XCTAssertEqual(record.sum, 5)
        let reversed = span.merging(["endTimeUnixNano": "1785000000000999999"]) { _, end in end }
        XCTAssertNil(OTLP.signalRecord(reversed, resource: [:], isLog: false).trace?.endedAt)
    }

    @MainActor
    func testTelemetryExportAcknowledgesCommittedRetryAfterWriteFailure() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data().write(to: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TelemetryStore(directory: directory)
        func export() -> TelemetryRecord {
            TelemetryRecord(kind: .event, name: "fixture-retry", at: .now, attributes: [:])
        }
        do {
            try await store.acceptExport([export()])
            XCTFail("An export with an unavailable archive must fail.")
        } catch {
            XCTAssertNotNil(store.error)
        }
        try FileManager.default.removeItem(at: directory)
        try await store.acceptExport([export()])
        let reopened = TelemetryStore(directory: directory)
        let records = try await reopened.page(kind: .event, query: "fixture-retry", before: nil).records
        XCTAssertEqual(records.map(\.name), ["fixture-retry"])
        XCTAssertNil(store.error)
    }

    func testHistorySearchBackfillsOldRowsAndPreservesLiteralQueriesAndCursors() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try Database(url: directory.appending(path: "telemetry.sqlite3"))
        try database.execute("""
            CREATE TABLE records(sequence INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE, kind TEXT NOT NULL,
                search TEXT NOT NULL, payload BLOB NOT NULL)
            """)
        let name = #"Café "Alpha" ノート"#
        let older = TelemetryRecord(kind: .event, name: name, at: .now, attributes: [:])
        let metric = TelemetryRecord(kind: .metric, name: name, at: .now, attributes: [:])
        for record in [older, metric] {
            try database.query("INSERT INTO records(id, kind, search, payload) VALUES (?, ?, ?, ?)",
                [.text(record.id.uuidString), .text(record.kind.rawValue), .text(record.name.lowercased()),
                 .blob(try JSONEncoder().encode(record))])
        }
        let archive = TelemetryArchive(directory: directory)
        let first = try await archive.page(kind: .event, query: #"CAFÉ "ALPHA""#, before: nil, after: nil, size: 1)
        XCTAssertEqual(first.records.map(\.id), [older.id])
        let newer = TelemetryRecord(kind: .event, name: name, at: .now, attributes: ["source": "mark\0needle"])
        _ = try await archive.append([newer])
        var finished = false
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        repeat {
            try database.query("SELECT cursor = (SELECT MAX(sequence) FROM records) FROM records_search_progress") {
                finished = sqlite3_column_int($0, 0) != 0
            }
            if !finished { try await Task.sleep(for: .milliseconds(10)) }
        } while !finished && .now < deadline
        XCTAssertTrue(finished)
        try database.execute("INSERT INTO records_search(records_search, rank) VALUES ('integrity-check', 1)")
        let reopened = TelemetryArchive(directory: directory)
        let query = #""alpha" ノート"#
        let page = try await reopened.page(kind: .event, query: query, before: nil, after: nil, size: 1)
        XCTAssertEqual(page.records.map(\.id), [newer.id])
        let cursor = try XCTUnwrap(page.next)
        let previous = try await reopened.page(kind: .event, query: query, before: cursor, after: nil, size: 1)
        XCTAssertEqual(previous.records.map(\.id), [older.id])
        let oldest = try XCTUnwrap(previous.newest)
        let updated = try await reopened.page(kind: .event, query: query, before: nil, after: oldest, size: 3)
        XCTAssertEqual(updated.records.map(\.id), [newer.id])
        let later = try await reopened.page(kind: .event, query: query, before: nil, after: cursor, size: 3)
        XCTAssertTrue(later.records.isEmpty)
        let short = try await reopened.page(kind: .event, query: "ノ", before: nil, after: nil, size: 3)
        XCTAssertEqual(short.records.map(\.id), [newer.id, older.id])
        let absent = try await reopened.page(kind: nil, query: "cafe", before: nil, after: nil, size: 3)
        XCTAssertTrue(absent.records.isEmpty)
        let afterNUL = try await reopened.page(kind: .event, query: "needle", before: nil, after: nil, size: 3)
        XCTAssertEqual(afterNUL.records.map(\.id), [newer.id])
        let foreign = TelemetryRecord(kind: .event, name: "Legacy writer marker", at: .now, attributes: [:])
        try database.query("INSERT INTO records(id, kind, search, payload) VALUES (?, ?, ?, ?)",
                           [.text(foreign.id.uuidString), .text("event"), .text(foreign.name.lowercased()),
                            .blob(try JSONEncoder().encode(foreign))])
        let added = try await reopened.page(kind: .event, query: "legacy writer", before: nil, after: nil, size: 3)
        XCTAssertEqual(added.records.map(\.id), [foreign.id])
    }

    @MainActor
    func testTraceArchiveCorrelatesValidatedIDsAcrossSignalsAfterReopen() async throws {
        let traceID = "5B8EFFF798038103D269B633813FC60C"
        let spanID = "0000000000000011"
        let childID = "0000000000000012"
        let outsideTrace = "5B8EFFF798038103D269B633813FC60D"
        let linkedID = "0000000000000013"
        let invalidSpanID = "0000000000000000"
        let child: JSONObject = [
            "traceId": traceID.lowercased(), "spanId": childID, "parentSpanId": spanID, "name": "child",
            "startTimeUnixNano": "2000000000", "endTimeUnixNano": "2500000000",
            "status": ["code": 2, "message": "secret-status-canary"],
            "attributes": [
                ["key": "error.type", "value": ["stringValue": "provider_error"]],
                ["key": "gen_ai.response.finish_reasons", "value": ["arrayValue": ["values": [
                    ["stringValue": "stop"], ["stringValue": "length"],
                    ["stringValue": "secret-finish-canary"], ["stringValue": "content_filter"], ["stringValue": "error"]
                ]]]]
            ],
            "links": [["traceId": outsideTrace, "spanId": linkedID], ["traceId": outsideTrace, "spanId": linkedID]]
        ]
        let root: JSONObject = [
            "traceId": traceID, "spanId": spanID, "name": "root",
            "startTimeUnixNano": "1000000000", "endTimeUnixNano": "1000000000",
            "attributes": [["key": "gen_ai.input.messages", "value": ["stringValue": "secret-prompt-canary"]]]
        ]
        let spans: [JSONObject] = [child, root, [
            "traceId": traceID, "spanId": invalidSpanID, "name": "invalid"
        ], [
            "traceId": outsideTrace, "spanId": linkedID, "name": "outside",
            "startTimeUnixNano": "3000000000", "endTimeUnixNano": "2000000000"
        ]]
        let decoded = try XCTUnwrap(OTLP.decode(["resourceSpans": [["scopeSpans": [["spans": spans]]]]], path: "/v1/traces"))
        let logs: [JSONObject] = [
            ["traceId": traceID, "spanId": childID, "eventName": "operation.event", "timeUnixNano": "3000000000",
             "body": ["stringValue": "secret-log-canary"]],
            ["traceId": outsideTrace, "spanId": linkedID, "eventName": "outside.event"]
        ]
        let events = try XCTUnwrap(OTLP.decode(["resourceLogs": [["scopeLogs": [["logRecords": logs]]]]], path: "/v1/logs"))
        XCTAssertNil(decoded[2].trace)
        XCTAssertNil(decoded[3].trace?.endedAt)
        XCTAssertNil(decoded[3].sum)
        let retransmit = try XCTUnwrap(OTLP.decode(["resourceSpans": [["scopeSpans": [["spans": [child]]]]]],
                                                  path: "/v1/traces"))
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TelemetryStore(directory: directory)
        store.append(decoded + events + retransmit)
        await store.flush()

        let reopened = TelemetryStore(directory: directory)
        let records = try await reopened.traceRecords(traceID)
        XCTAssertEqual(records.map(\.name), ["root", "child", "operation.event"])
        XCTAssertEqual(records.map { $0.trace?.spanID }, [spanID, childID, childID])
        XCTAssertEqual(records[0].sum, 0)
        XCTAssertEqual(records[1].trace?.parentID, spanID)
        XCTAssertEqual(records[1].trace?.status, .error)
        XCTAssertEqual(records[1].attributes["error.type"], "provider_error")
        XCTAssertEqual(records[1].attributes["gen_ai.response.finish_reasons"], "stop, length, [unrecognized], content_filter, error")
        XCTAssertEqual(records[1].trace?.links, [.init(traceID: outsideTrace.lowercased(), spanID: linkedID)])
        XCTAssertEqual(records[1].sum, 500)
        let timeline = try await reopened.traceTimeline(traceID)
        XCTAssertEqual(timeline.rows.map(\.depth), [0, 1])
        XCTAssertEqual(timeline.rows.map(\.relationship), [.root, .child])
        XCTAssertEqual(timeline.events.map(\.name), ["operation.event"])
        let persisted = String(decoding: try JSONEncoder().encode(records), as: UTF8.self)
        XCTAssertFalse(persisted.contains("secret-"))

        let memory = TelemetryStore(persistence: false)
        memory.append(decoded + events + retransmit)
        let memoryRecords = try await memory.traceRecords(traceID)
        XCTAssertEqual(memoryRecords.map(\.id), records.map(\.id))
        let legacy = try JSONDecoder().decode(TelemetryRecord.self, from: Data("""
            {"id":"A38C85CE-83EE-4A36-8A15-5F4C1C5D3D29","kind":"span","name":"prior span","at":0,"attributes":{}}
            """.utf8))
        XCTAssertNil(legacy.trace)
    }

    @MainActor
    func testEvaluationSignalsPreserveZeroAndResolveOnlyExplicitIdentities() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let traceID = "5b8efff798038103d269b633813fc60c"
        let spanID = "0000000000000001"
        let otherSpan = "0000000000000002"
        let responseID = "completion-exact"
        func field(_ key: String, _ value: Any, type: String = "stringValue") -> JSONObject {
            ["key": key, "value": [type: value]]
        }
        func event(_ name: String, response: String? = nil, span: String? = nil, value: Any = 0.0) -> JSONObject {
            var fields = [
                field("gen_ai.evaluation.name", name),
                field("gen_ai.evaluation.score.value", value, type: "doubleValue"),
                field("gen_ai.evaluation.score.label", "fail"),
                field("gen_ai.evaluation.explanation", "Insufficient evidence. Authorization: Bearer SCORE_CANARY")
            ]
            if let response { fields.append(field("gen_ai.response.id", response)) }
            var result: JSONObject = ["eventName": EvaluationSignal.eventName, "timeUnixNano": "3000000000",
                                      "attributes": fields, "body": ["stringValue": "RAW_SCORE_BODY_CANARY"]]
            if let span {
                result["traceId"] = traceID
                result["spanId"] = span
            }
            return result
        }
        func spans(_ ids: [String], response: String = responseID) throws -> [TelemetryRecord] {
            let spans: [JSONObject] = ids.map { id in
                ["name": "Completion", "traceId": traceID, "spanId": id, "startTimeUnixNano": "3000000000",
                 "attributes": [field("gen_ai.response.id", response)]]
            }
            return try XCTUnwrap(OTLP.decode(["resourceSpans": [["scopeSpans": [["spans": spans]]]]], path: "/v1/traces"))
        }
        let events = [event("Direct", span: spanID), event("Response", response: responseID),
                      event("Unassociated", value: true), event("Conflict", response: "other", span: spanID)]
        let logs = try XCTUnwrap(OTLP.decode(["resourceLogs": [["scopeLogs": [["logRecords": events]]]]], path: "/v1/logs"))
        let store = TelemetryStore(directory: directory)
        let revisionBeforeScores = store.evaluationRevision
        store.append(logs)
        await store.flush()
        XCTAssertEqual(store.evaluationRevision, revisionBeforeScores + 1)
        let focus = TraceFocus(traceID: traceID, spanID: spanID)
        let waiting = try await store.evaluationTarget(for: logs[0])
        XCTAssertEqual(waiting, .awaitingSpan(focus))
        let standalone = try await store.evaluationTarget(for: logs[1])
        XCTAssertEqual(standalone, .response(responseID))
        store.append(try spans([spanID]))
        await store.flush()
        let reopened = TelemetryStore(directory: directory)
        let scores = try await reopened.evaluationRecords()
        XCTAssertEqual(scores.map { $0.evaluation?.name }, ["Conflict", "Unassociated", "Response", "Direct"])
        XCTAssertEqual(scores.last?.evaluation?.value, 0)
        XCTAssertNil(scores[1].evaluation?.value)
        XCTAssertEqual(scores.last?.evaluation?.explanation, "Insufficient evidence. [redacted]")
        for (record, expected) in zip(scores, [EvaluationTarget.conflict, .unavailable, .span(focus), .span(focus)]) {
            let match = try await reopened.evaluationTarget(for: record)
            XCTAssertEqual(match, expected)
        }
        let persisted = try Data(contentsOf: directory.appending(path: "telemetry.sqlite3-wal"))
        XCTAssertFalse(String(decoding: persisted, as: UTF8.self).contains("SCORE_CANARY"))
        XCTAssertFalse(String(decoding: persisted, as: UTF8.self).contains("RAW_SCORE_BODY_CANARY"))
        let revisionBeforeSpan = reopened.evaluationRevision
        let targetBeforeSpan = reopened.evaluationTargetRevision
        reopened.append(try spans([otherSpan]))
        await reopened.flush()
        XCTAssertEqual(reopened.evaluationRevision, revisionBeforeSpan)
        XCTAssertEqual(reopened.evaluationTargetRevision, targetBeforeSpan + 1)
        let ambiguous = try await reopened.evaluationTarget(for: logs[1])
        XCTAssertEqual(ambiguous, .ambiguous(responseID))
        let direct = try await reopened.evaluationTarget(for: logs[0])
        XCTAssertEqual(direct, .span(focus))

        // Conflicting retransmissions for one span must never identify an exact response.
        let alternateID = "completion-conflicting"
        let alternateEvent = event("Alternate response", response: alternateID)
        let scopedEvent = event("Scoped response", response: responseID, span: spanID)
        let extra = try XCTUnwrap(OTLP.decode(
            ["resourceLogs": [["scopeLogs": [["logRecords": [alternateEvent, scopedEvent]]]]]], path: "/v1/logs"))
        let memory = TelemetryStore(persistence: false)
        for candidate in [reopened, memory] {
            candidate.append(try spans([spanID]))
            candidate.append(try spans([spanID], response: alternateID))
            await candidate.flush()
            for score in extra {
                let target = try await candidate.evaluationTarget(for: score)
                XCTAssertEqual(target, .conflict)
            }
            let explicitSpan = try await candidate.evaluationTarget(for: logs[0])
            XCTAssertEqual(explicitSpan, .span(focus))
        }
    }

    @MainActor
    func testAgentHandoffRestoresExplicitPeersAndRejectsContradictorySender() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = SessionCache(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        await workspace.restoreSavedData()
        func push(_ item: JSONObject) {
            workspace.consume(["method": "item/completed",
                "params": ["threadId": "root", "turnId": "root-turn", "item": item]])
        }
        push(["id": "start", "type": "subAgentActivity", "kind": "started", "agentPath": "/root/calculator",
              "agentThreadId": "child", "model": "fixture-model", "reasoningEffort": "low"])
        push(["id": "bad", "type": "collabAgentToolCall", "senderThreadId": "other", "tool": "spawnAgent",
              "receiverThreadIds": ["unverified"], "status": "completed"])
        push(["id": "wait", "type": "collabAgentToolCall", "senderThreadId": "root", "tool": "wait",
              "receiverThreadIds": ["child", "child"], "status": "completed",
              "agentsStates": ["child": ["status": "completed", "message": "42. Authorization: Bearer AGENT_CANARY"]]])
        XCTAssertEqual(workspace.lanes("root").map { $0.session.id }, ["root", "child"])
        XCTAssertEqual(workspace.sessions["child"]?.alias, "calculator")
        XCTAssertEqual(workspace.sessions["child"]?.status, "completed")
        XCTAssertNil(workspace.sessions["unverified"])
        await workspace.flushCache()

        let reopened = Workspace(telemetry: TelemetryStore(persistence: false), cache: SessionCache(directory: directory))
        await reopened.restoreSavedData()
        await reopened.loadAgentTopology("root")
        let handoffs = reopened.activities(in: "root").compactMap(\.delegation)
        XCTAssertEqual(handoffs.count, 2)
        XCTAssertEqual(handoffs.first { $0.tool == .agentStarted }?.recipients.first?.model, "fixture-model")
        let wait = handoffs.first { $0.tool == .wait }
        XCTAssertEqual(wait?.recipients.map(\.thread), ["child"])
        XCTAssertEqual(wait?.recipients.first?.message, "42. [redacted]")
        XCTAssertEqual(reopened.lanes("root").map { $0.session.id }, ["root", "child"])
    }

    @MainActor
    func testTraceContinuityDistinguishesLatePeerMissingEdgeAndExplicitLinkAfterReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sameTrace = "5b8efff798038103d269b633813fc60c"
        let differentTrace = "5b8efff798038103d269b633813fc60d"
        let independentTrace = "5b8efff798038103d269b633813fc60e"
        let client = "0000000000000001"
        let peer = "0000000000000002"
        let linkedPeer = "0000000000000003"
        let mcp = UUID(), a2a = UUID(), linked = UUID()
        func span(_ id: UUID, protocol name: String, side: String, trace: String, span: String,
                  parent: String? = nil, links: [JSONObject] = []) throws -> TelemetryRecord {
            let attributes: [JSONObject] = [("exchange_id", id.uuidString), ("protocol", name), ("side", side)].map {
                ["key": "agenttracter.propagation." + $0.0, "value": ["stringValue": $0.1]]
            }
            var record: JSONObject = ["traceId": trace, "spanId": span, "attributes": attributes, "links": links]
            if let parent { record["parentSpanId"] = parent }
            let payload: JSONObject = ["resourceSpans": [["scopeSpans": [["spans": [record]]]]]]
            return try XCTUnwrap(OTLP.decode(payload, path: "/v1/traces")?.first)
        }
        let caller = try span(mcp, protocol: "MCP", side: "client", trace: sameTrace, span: client)
        let unknown = try span(UUID(), protocol: "MCP", side: "server", trace: sameTrace, span: peer, parent: client)
        let store = TelemetryStore(directory: directory)
        store.append([caller, unknown])
        await store.flush()
        let pending = try await store.traceContinuity(for: caller)
        XCTAssertEqual(pending?.status, .waiting)
        let server = try span(mcp, protocol: "MCP", side: "server", trace: sameTrace, span: "0000000000000004", parent: client)
        let unlinkedCaller = try span(a2a, protocol: "A2A", side: "client", trace: differentTrace, span: client)
        let unlinkedPeer = try span(a2a, protocol: "A2A", side: "server", trace: independentTrace, span: peer)
        let linkedCaller = try span(linked, protocol: "A2A", side: "client", trace: sameTrace, span: linkedPeer)
        let linkedServer = try span(linked, protocol: "A2A", side: "server", trace: independentTrace, span: linkedPeer,
                                    links: [["traceId": sameTrace, "spanId": linkedPeer]])
        store.append([server, unlinkedCaller, unlinkedPeer, linkedCaller, linkedServer, server])
        await store.flush()
        let reopened = TelemetryStore(directory: directory)
        let cases: [(TelemetryRecord, TraceContinuity.Status, String)] = [
            (caller, .parent, sameTrace), (unlinkedCaller, .missing, independentTrace), (linkedCaller, .linked, independentTrace)
        ]
        for (record, expected, trace) in cases {
            let status = try await reopened.traceContinuity(for: record)
            XCTAssertEqual(status?.status, expected)
            XCTAssertEqual(status?.peer?.traceID, trace)
        }
        let extra = try span(a2a, protocol: "A2A", side: "server", trace: sameTrace, span: "0000000000000005")
        reopened.append([extra])
        await reopened.flush()
        let ambiguous = try await reopened.traceContinuity(for: unlinkedCaller)
        XCTAssertEqual(ambiguous?.status, .ambiguous)
        XCTAssertNil(ambiguous?.peer)
    }

    func testTraceTimelineDistinguishesMissingAndCyclicParents() throws {
        let id = "5b8efff798038103d269b633813fc60c"
        let spans: [JSONObject] = [
            ["traceId": id, "spanId": "0000000000000011", "parentSpanId": "0000000000000099", "name": "orphan"],
            ["traceId": id, "spanId": "0000000000000012", "parentSpanId": "0000000000000013", "name": "cycle a"],
            ["traceId": id, "spanId": "0000000000000013", "parentSpanId": "0000000000000012", "name": "cycle b"]
        ]
        let records = try XCTUnwrap(OTLP.decode(["resourceSpans": [["scopeSpans": [["spans": spans]]]]], path: "/v1/traces"))
        let timeline = TraceTimeline(id: id, records: records)
        XCTAssertEqual(timeline.rows.map(\.relationship), [.missingParent, .cycle, .child])
        XCTAssertEqual(timeline.rows.map(\.depth), [0, 0, 1])
        XCTAssertNil(timeline.begin)
        XCTAssertNil(timeline.end)
    }

    @MainActor
    func testLiveCompletionCannotCertifyPartialCachedHistory() async throws {
        for verified in [nil, true] as [Bool?] {
            let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let cache = SessionCache(directory: directory)
            let session = Session(id: "root", title: "Session", cwd: "")
            let cutoff = Date(timeIntervalSince1970: 100)
            let history = SessionCache.History(activities: [], turns: [], requests: [], diffs: [:], usage: nil,
                                               reviewTurns: [], version: cutoff, complete: true,
                                               includesPrompts: true, versionVerified: verified)
            try await cache.save(index: .init(sessions: [session], selected: session.id, lastRefreshed: nil),
                                 histories: [session.id: history], removing: [])
            let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
            await workspace.restoreSavedData()
            workspace.consume(["method": "turn/completed", "params": [
                "threadId": session.id, "turn": ["id": "tail", "status": "completed", "completedAt": 200]
            ]])
            await workspace.flushCache()
            let snapshots = try await cache.histories([session.id])
            let saved = try XCTUnwrap(snapshots[session.id])
            XCTAssertEqual(saved.turns.first?.status, "completed")
            XCTAssertEqual(saved.verifiedVersion, verified == true ? cutoff : nil)
            XCTAssertEqual(saved.version, verified == true ? cutoff : nil)
        }
    }

    @MainActor
    func testIncrementalHistoryStopsOnlyAtPreviouslyCoveredTurn() {
        let checkpoint = Date(timeIntervalSince1970: 100)
        let prior = TurnSpan(id: "turn", thread: "root", started: nil, finished: checkpoint, status: "completed")
        XCTAssertFalse(Workspace.historyTurnIsCovered(["status": "completed", "completedAt": 200],
                                                      prior: prior, through: checkpoint))
        XCTAssertFalse(Workspace.historyTurnIsCovered(["status": "completed"], prior: prior, through: checkpoint))
        XCTAssertFalse(Workspace.historyTurnIsCovered(["status": "completed", "completedAt": 100],
                                                      prior: nil, through: checkpoint))
        XCTAssertTrue(Workspace.historyTurnIsCovered(["status": "completed", "completedAt": 100],
                                                     prior: prior, through: checkpoint))
    }

    func testLargeSavedHistoryPreservesEscapedOutputAndRejectsMalformedItems() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = SessionCache(directory: directory)
        let thread = "root"
        let line = #"Unicode 你好 🧪 /tmp/log, "activities": [{"text":"\\\""}], trailing slash \"# + "\n"
        let output = String(repeating: line, count: 1_400)
        let items = try (0..<64).map { index in
            let original: JSONObject = ["id": "item-\(index)", "type": "commandExecution",
                                        "aggregatedOutput": output + "\(index)"]
            let wire = try JSONSerialization.data(withJSONObject: original)
            let item = try XCTUnwrap(JSONSerialization.jsonObject(with: wire) as? JSONObject)
            let activity = try XCTUnwrap(Activity(
                item: item, thread: thread, turn: "turn", started: .distantPast, finished: .distantPast))
            XCTAssertEqual(activity.commandOutput, output + "\(index)")
            return try SessionCache.History.Item(activity)
        }
        let history = SessionCache.History(activities: items, turns: [], requests: [], diffs: ["turn": "diff"],
                                           usage: nil, reviewTurns: ["review"], version: .distantPast,
                                           complete: true, includesPrompts: true, versionVerified: true)
        try await cache.save(index: .init(sessions: [], selected: thread, lastRefreshed: nil),
                             histories: [thread: history], removing: [])

        let file = directory.appending(path: "\(Data(thread.utf8).base64EncodedString()).json")
        let saved = try Data(contentsOf: file)
        XCTAssertGreaterThan(saved.count, 4 * 1_024 * 1_024)
        let results = try await cache.histories([thread])
        let restored = try XCTUnwrap(results[thread])
        XCTAssertEqual(restored.activities.map(\.id), items.map(\.id))
        XCTAssertEqual(restored.activities.map(\.commandOutput), items.map(\.commandOutput))
        XCTAssertEqual(restored.diffs, history.diffs)
        XCTAssertEqual(restored.reviewTurns, history.reviewTurns)
        XCTAssertEqual(restored.includesPrompts, true)
        XCTAssertEqual(restored.verifiedVersion, history.version)

        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        var malformed = try XCTUnwrap(json["activities"] as? [[String: Any]])
        malformed[malformed.count / 2].removeValue(forKey: "title")
        json["activities"] = malformed
        try JSONSerialization.data(withJSONObject: json).write(to: file, options: .atomic)
        do {
            _ = try await cache.histories([thread])
            XCTFail("A malformed item must fail the complete restore.")
        } catch DecodingError.keyNotFound(let key, _) {
            XCTAssertEqual(key.stringValue, "title")
        }
    }

    func testWorkflowColorsKeepGuardianActivityDistinctFromMessages() throws {
        let thread = Session(id: "root", title: "Checkout", cwd: "")
        let review = Session(id: "review", title: "Guardian review", cwd: "", parent: thread.id)
        let message = try XCTUnwrap(Activity(item: ["id": "message", "type": "agentMessage"],
                                             thread: thread.id, turn: "turn", started: nil, finished: nil))
        XCTAssertEqual(WorkflowCategory(item: message, session: thread), .messages)
        XCTAssertEqual(WorkflowCategory(item: message, session: review), .guardian)
        let override = WorkflowPalette.updating(Data(), category: .guardian, to: WorkflowPalette.color(0xFFCC44))
        XCTAssertEqual(WorkflowPalette.overrides(from: override), ["guardian": 0xFFCC44])
        XCTAssertEqual(WorkflowPalette.colors(from: override)[.messages], WorkflowCategory.messages.defaultColor)
    }

    @MainActor
    func testGuardianUsesProtocolIdentityAndDoesNotAppearAsRootWithoutParent() throws {
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        func started(_ record: JSONObject) {
            workspace.consume(["method": "thread/started", "params": ["thread": record]])
        }
        started(["id": "root", "name": "Guardian review", "source": "cli"])
        started(["id": "review", "name": "Renamed reviewer", "source": ["subAgent": ["other": "guardian"]]])
        XCTAssertEqual(workspace.roots.map(\.id), ["root"])
        XCTAssertEqual(workspace.topologyRoots.map(\.id), ["root"])

        started(["id": "review", "parentThreadId": "root", "threadSource": "guardian_review"])
        let lane = try XCTUnwrap(workspace.lanes("root").last)
        XCTAssertEqual(lane.session.id, "review")
        XCTAssertEqual(lane.session.titleForLane, "Guardian review")
        XCTAssertEqual(lane.depth, 1)
    }

    func testPinchKeepsTimeUnderFingerAndReturnsToFullRange() {
        let domain = DateInterval(start: Date(timeIntervalSince1970: 1_000), duration: 120)
        let zoomed = WorkflowZoom.magnify(domain, within: domain, by: 4, anchor: 0.75)
        XCTAssertEqual(zoomed.duration, 30)
        XCTAssertEqual(zoomed.start.addingTimeInterval(zoomed.duration * 0.75),
                       domain.start.addingTimeInterval(domain.duration * 0.75))
        XCTAssertEqual(WorkflowZoom.magnify(zoomed, within: domain, by: 0.25, anchor: 0.75), domain)
    }

    func testUnitMagnificationKeepsActivityAtTheExactRangeEnd() {
        let end = Date(timeIntervalSinceReferenceDate: 818_477_700.0000365)
        let domain = DateInterval(start: end.addingTimeInterval(-500), end: end)
        let current = DateInterval(start: end.addingTimeInterval(-238.00017395), end: end)
        let visible = WorkflowZoom.magnify(current, within: domain, by: 1, anchor: 0.5)

        XCTAssertEqual(visible, current)
        XCTAssertTrue(visible.contains(end))
    }

    func testWorkflowClockRequiresLiveWorkOnTheConnectedThread() {
        let start = Date(timeIntervalSince1970: 100)
        let running = TurnSpan(id: "run", thread: "thread", started: start, finished: nil, status: "inProgress")
        let completed = TurnSpan(id: "run", thread: "thread", started: start, finished: start, status: "completed")
        XCTAssertFalse(WorkflowClock.isLive(connected: true, status: "active", turn: nil, hasPendingRequest: false))
        XCTAssertFalse(WorkflowClock.isLive(connected: true, status: "active", turn: completed, hasPendingRequest: false))
        XCTAssertFalse(WorkflowClock.isLive(connected: true, status: "idle", turn: running, hasPendingRequest: false))
        XCTAssertFalse(WorkflowClock.isLive(connected: false, status: "active", turn: running, hasPendingRequest: true))
        XCTAssertTrue(WorkflowClock.isLive(connected: true, status: "active", turn: running, hasPendingRequest: false))
        XCTAssertTrue(WorkflowClock.isLive(connected: true, status: "active", turn: nil, hasPendingRequest: true))
    }

    func testCompactHookMarkUsesSameStyleWhenInspectorNarrowsTimeline() {
        XCTAssertTrue(WorkflowMark.compact(width: 12, routineHook: true))
        XCTAssertTrue(WorkflowMark.compact(width: 9, routineHook: true))
        XCTAssertFalse(WorkflowMark.compact(width: 24, routineHook: true))
        XCTAssertFalse(WorkflowMark.compact(width: 9, routineHook: false))
    }

    func testHorizontalPanKeepsZoomAndStopsAtTimelineEdges() {
        let start = Date(timeIntervalSince1970: 1_000)
        let domain = DateInterval(start: start, duration: 120)
        let zoomed = DateInterval(start: start.addingTimeInterval(30), duration: 40)
        let later = WorkflowZoom.pan(zoomed, within: domain, delta: -100, width: 400)
        XCTAssertEqual(later, DateInterval(start: start.addingTimeInterval(40), duration: 40))
        XCTAssertEqual(WorkflowZoom.pan(later, within: domain, delta: 100, width: 400), zoomed)
        XCTAssertEqual(WorkflowZoom.pan(zoomed, within: domain, delta: 1_000, width: 400).start, domain.start)
        XCTAssertEqual(WorkflowZoom.pan(zoomed, within: domain, delta: -1_000, width: 400).end, domain.end)
        XCTAssertEqual(WorkflowZoom.pan(domain, within: domain, delta: -100, width: 400), domain)
    }

    func testInspectorProjectionKeepsPromptAndCommandContent() throws {
        let time = Date(timeIntervalSince1970: 100)
        let prompt = try XCTUnwrap(Activity(item: [
            "id": "prompt", "type": "userMessage",
            "content": [["type": "text", "text": "First line\nSecond line"], ["type": "image"]]
        ], thread: "root", turn: "turn", started: time, finished: nil))
        XCTAssertEqual(prompt.detail, "First line\nSecond line\n\nAttachment")
        XCTAssertFalse(prompt.isRunning)
        let command = try XCTUnwrap(Activity(item: [
            "id": "command", "type": "commandExecution",
            "command": "printf first\n\nprintf second", "aggregatedOutput": "firstsecond"
        ], thread: "root", turn: "turn", started: time, finished: time))
        XCTAssertEqual(command.command, "printf first\n\nprintf second")
        XCTAssertEqual(command.commandOutput, "firstsecond")
    }

    @MainActor
    func testTelemetryMigratesOnceAndUpdatesDurableCumulativeTotals() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let at = Date(timeIntervalSince1970: 100)
        let first = TelemetryRecord(kind: .metric, name: "codex.turn.ttft.duration_ms", at: at,
                                    attributes: [:], count: 1, sum: 100, seriesStart: "test", cumulative: true)
        var legacy = try JSONEncoder().encode(first)
        legacy.append(10)
        try legacy.write(to: directory.appending(path: "telemetry.jsonl"))
        let store = TelemetryStore(directory: directory)
        await store.restore()
        XCTAssertEqual(store.mean("turn.ttft.duration_ms"), 100)
        let second = TelemetryRecord(kind: .metric, name: first.name, at: at.addingTimeInterval(1),
                                     attributes: [:], count: 2, sum: 300, seriesStart: "test", cumulative: true)
        store.append([second, first])
        await store.flush()
        let reopened = TelemetryStore(directory: directory)
        await reopened.restore()
        XCTAssertEqual(reopened.mean("turn.ttft.duration_ms"), 150)
        XCTAssertNil(reopened.total("api_request"))
        let page = try await reopened.page(kind: .metric, query: "ttft", before: nil)
        XCTAssertEqual(page.records.map(\.id), [second.id, first.id])
    }

    @MainActor
    func testParallelChildrenAndRequestResolutionUseExactThread() throws {
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        workspace.consume(["method": "thread/started", "params": ["thread": ["id": "parent", "name": "Parent"]]])
        let completed = Date(timeIntervalSince1970: 100)
        workspace.consume(["method": "item/completed", "params": [
            "threadId": "parent", "turnId": "turn", "completedAtMs": 100_000,
            "item": ["type": "collabAgentToolCall", "id": "spawn", "tool": "spawnAgent",
                     "receiverThreadIds": ["a", "b"], "agentsStates": ["a": ["status": "running"], "b": ["status": "running"]]]
        ]], received: completed)
        for thread in ["a", "b"] {
            workspace.consume(["id": "pending", "method": "item/tool/requestUserInput", "params": [
                "threadId": thread, "turnId": thread + "-turn", "itemId": "choice",
                "questions": [["id": "option", "question": "Pick one", "options": [["label": "Cedar"]]]]
            ]], received: completed)
        }
        XCTAssertEqual(workspace.lanes("parent").map(\.session.id), ["parent", "a", "b"])
        XCTAssertEqual(workspace.pending.count, 2)
        let first = try XCTUnwrap(workspace.pending.first { $0.thread == "a" })
        workspace.select(first)
        XCTAssertEqual(workspace.selectedSession, "parent")
        XCTAssertEqual(workspace.request?.thread, "a")
        XCTAssertEqual(first.response(answers: ["option": "Cedar"])["answers"] as? [String: [String: [String]]],
                       ["option": ["answers": ["Cedar"]]])

        workspace.consume(["method": "serverRequest/resolved", "params": ["threadId": "b", "requestId": "pending"]],
                          received: completed.addingTimeInterval(7))
        XCTAssertEqual(workspace.pending.map(\.thread), ["a"])
        XCTAssertEqual(workspace.requests.values.first { $0.thread == "b" }?.finished, completed.addingTimeInterval(7))
    }

    @MainActor
    func testTimelineActivityRevisionsAreScopedToTheOwningThread() {
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        for id in ["root", "unrelated"] {
            workspace.consume(["method": "thread/started", "params": ["thread": ["id": id]]])
        }
        let structure = workspace.workflowStructureRevision
        let selected = workspace.workflowActivityRevision(for: "root")
        let unrelated = workspace.workflowActivityRevision(for: "unrelated")

        func complete(_ thread: String) {
            workspace.consume(["method": "item/completed", "params": [
                "threadId": thread, "turnId": "turn", "item": ["id": "command", "type": "commandExecution"]
            ]])
        }

        complete("unrelated")
        XCTAssertEqual(workspace.workflowStructureRevision, structure)
        XCTAssertEqual(workspace.workflowActivityRevision(for: "root"), selected)
        XCTAssertNotEqual(workspace.workflowActivityRevision(for: "unrelated"), unrelated)

        complete("root")
        XCTAssertEqual(workspace.workflowStructureRevision, structure)
        XCTAssertNotEqual(workspace.workflowActivityRevision(for: "root"), selected)
    }

    @MainActor
    func testWaterfallPreservesToolMetadataAndKeepsRequestSelectionInWorkflow() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = SessionCache(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        await workspace.restoreSavedData()
        let start = Date(timeIntervalSince1970: 100)
        let end = start.addingTimeInterval(2)
        for item: JSONObject in [
            ["id": "shell", "type": "commandExecution", "exitCode": 74, "durationMs": 2_000, "status": "failed"],
            ["id": "call", "type": "mcpToolCall", "server": "fixture", "tool": "inspect", "durationMs": 2_000]
        ] {
            workspace.consume(["method": "item/completed", "params": [
                "threadId": "root", "turnId": "turn", "item": item, "completedAtMs": end.timeIntervalSince1970 * 1000
            ]], received: end)
        }
        workspace.consume(["method": "item/commandExecution/requestApproval", "id": 7, "params": [
            "threadId": "root", "turnId": "turn", "itemId": "shell"
        ]], received: end)
        let request = try XCTUnwrap(workspace.pending.first)
        workspace.selectWorkflowRequest(request)
        XCTAssertEqual(workspace.page, .work)
        XCTAssertEqual(workspace.request?.receipt, request.receipt)
        workspace.clearInspectorSelection()
        XCTAssertNil(workspace.request)
        XCTAssertEqual(workspace.pending.first?.receipt, request.receipt)

        await workspace.flushCache()
        let restored = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        await restored.restoreSavedData()
        await restored.select("root")
        let items = restored.activities(in: "root")
        let shell = try XCTUnwrap(items.first { $0.item == "shell" })
        XCTAssertEqual(shell.started, start)
        XCTAssertEqual(shell.finished, end)
        XCTAssertEqual(shell.reportedDuration, 2)
        XCTAssertEqual(shell.exitCode, 74)
        XCTAssertEqual(items.first { $0.item == "call" }?.toolServer, "fixture")
        let turn = TurnSpan(id: "turn", thread: "root", started: start, finished: end, status: "completed")
        XCTAssertEqual(restored.taskProgress(turn), "2 activities")
    }

    func testWorkflowOverviewNamesTheSequenceAndKeepsOutcomesVisible() {
        let command = WorkflowOverviewLabel("Run command", plural: "commands")
        let reply = WorkflowOverviewLabel("Final reply", plural: "final replies")
        let hook = WorkflowOverviewLabel("Run hook", plural: "hook runs")
        XCTAssertEqual(WorkflowOverviewLabel.summarize([command, reply]), "Run command → Final reply")
        XCTAssertEqual(WorkflowOverviewLabel.summarize([command, command, reply]), "2 commands → Final reply")
        XCTAssertEqual(WorkflowOverviewLabel.summarize([command, hook, command, reply]), "Final reply · 2 commands · Run hook")
        XCTAssertEqual(WorkflowOverviewLabel.executable(in: "/bin/zsh -lc 'xcodebuild test'"), "xcodebuild")
        XCTAssertEqual(WorkflowOverviewLabel.executable(in: "\r\n  /bin/zsh -lc 'xcodebuild test'\nnext"), "xcodebuild")
        XCTAssertNil(WorkflowOverviewLabel.firstLine(in: "\r\n\n"))
        XCTAssertNil(WorkflowOverviewLabel.executable(in: #"shot="$PWD/Findings-Live""#))
    }

    @MainActor
    func testUserInsightsGroupSavedEvidenceAcrossDistinctSessionsAndOpenTheOriginalRecord() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = SessionCache(directory: directory)
        let first = Session(id: "first", title: "First build", cwd: "/src/A")
        let helper = Session(id: "helper", title: "Builder", cwd: "/tmp/helper", parent: first.id)
        let second = Session(id: "second", title: "Second build", cwd: "/src/B")
        let now = Date(timeIntervalSince1970: 1_800_015_000)
        func history(_ thread: String, ended: Date) throws -> SessionCache.History {
            let failure = try XCTUnwrap(Activity(item: ["id": "build", "type": "commandExecution",
                "command": "swift build", "exitCode": 1, "status": "failed"], thread: thread,
                turn: thread + "-turn", started: ended.addingTimeInterval(-15), finished: ended))
            var request = try XCTUnwrap(HumanRequest(message: ["id": 77,
                "method": "item/permissions/requestApproval", "params": ["threadId": thread]],
                received: ended.addingTimeInterval(-20)))
            request.finished = ended
            return .init(activities: [try .init(failure)], turns: [],
                         requests: [try XCTUnwrap(.init(request))], diffs: [:], usage: nil,
                         reviewTurns: [], version: nil, complete: true, includesPrompts: true)
        }
        try await cache.save(index: .init(sessions: [first, helper, second], selected: nil, lastRefreshed: nil),
            histories: [first.id: try history(first.id, ended: now.addingTimeInterval(-7_200)),
                        helper.id: try history(helper.id, ended: now.addingTimeInterval(-3_600)),
                        second.id: try history(second.id, ended: now.addingTimeInterval(-60))], removing: [])
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        await workspace.restoreSavedData()
        let saved = await workspace.savedInsightSignals(for: [first.id, helper.id, second.id])
        XCTAssertFalse(saved.incomplete)
        XCTAssertFalse(workspace.hasActivities(in: second.id))
        func report(project: String? = nil, since: Date? = nil) -> SessionInsightReport {
            .init(signals: workspace.insightSignals(merging: saved.signals), sessions: workspace.sessions,
                  root: workspace.root(for:), project: project, since: since, now: now)
        }
        let reportAll = report()
        let failure = try XCTUnwrap(reportAll.failures.first)
        XCTAssertEqual(failure.sessionCount, 2)
        XCTAssertEqual(failure.representatives.map(\.root), [second.id, first.id])
        XCTAssertEqual(reportAll.observedSessions, [first.id, second.id])
        XCTAssertEqual(failure.entries.map(\.root), [second.id, first.id, first.id])
        XCTAssertEqual(report(project: first.cwd).failures.first?.entries.count, 2)
        XCTAssertEqual(report(project: first.cwd).failures.first?.sessionCount, 1)
        XCTAssertTrue(report(since: now.addingTimeInterval(-120)).failures.isEmpty)
        XCTAssertEqual(reportAll.waits.map(\.seconds).reduce(0, +), 60)
        XCTAssertTrue(reportAll.approvals.isEmpty)
        workspace.page = .insights
        await workspace.openInsightEvidence(failure.entries[0].signal)
        XCTAssertEqual(workspace.page, .work)
        XCTAssertEqual(workspace.selectedSession, second.id)
        XCTAssertEqual(workspace.activity?.id, failure.entries[0].id)
        XCTAssertEqual(report().failures.first?.entries.count, 3)
    }

    @MainActor
    func testActivityDiagnosticsKeepExactLinksAndSessionScopeAfterReopening() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = SessionCache(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        await workspace.restoreSavedData()
        let thread = "diagnostics"
        let turn = "diagnostics-turn"
        let source = "/project/hooks.json"
        func emit(_ method: String, _ params: JSONObject) {
            workspace.consume(["method": method, "params": params.merging(["threadId": thread, "turnId": turn]) { a, _ in a }])
        }
        emit("turn/started", ["turn": ["id": turn, "status": "inProgress"]])
        for slot in [0, 0, 1, 1] {
            let tool = "exec-\(slot)-\(UUID().uuidString)"
            emit("item/completed", ["item": ["id": tool, "type": "commandExecution", "command": "printf ready",
                                                "status": "completed", "exitCode": 0]])
            emit("hook/completed", ["run": ["id": "pre-tool-use:\(slot):\(source):\(tool)", "eventName": "preToolUse",
                "sourcePath": source, "statusMessage": "Guard \(slot)", "status": "failed", "durationMs": 178,
                "entries": [["kind": "error", "text": "Invalid rewrite for guard \(slot)"]]]])
        }
        emit("item/completed", ["item": ["id": "skill-request", "type": "userMessage",
            "content": [["type": "skill", "name": "audit", "path": "/skills/audit/SKILL.md"]]]])
        emit("item/completed", ["item": ["id": "skill-read", "type": "commandExecution", "status": "failed",
            "exitCode": 1, "aggregatedOutput": "Permission denied",
            "commandActions": [["type": "read", "name": "SKILL.md", "path": "/skills/audit/SKILL.md"]]]])
        emit("item/completed", ["item": ["id": "dynamic", "type": "dynamicToolCall", "tool": "check",
            "success": false, "contentItems": [["type": "inputText", "text": "Backend unavailable"]]]])
        XCTAssertNil(workspace.sessionIssue(for: thread))
        emit("error", ["error": ["message": "Provider disconnected"], "willRetry": false])
        workspace.selectedSession = thread
        workspace.revealSessionIssue(thread)
        XCTAssertEqual(workspace.selectedSessionIssue, thread)
        await workspace.flushCache()

        let restored = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        await restored.restoreSavedData()
        await restored.restoreCachedHistory(thread)
        let items = restored.activities(in: thread)
        let hook = try XCTUnwrap(items.first { $0.diagnostics?.label == "Guard 0" })
        XCTAssertEqual(hook.diagnostics?.messages.first?.text, "Invalid rewrite for guard 0")
        let tool = try XCTUnwrap(restored.linkedTool(for: hook))
        XCTAssertEqual(tool.exitCode, 0)
        XCTAssertEqual(restored.linkedHooks(for: tool).map(\.id), [hook.id])
        XCTAssertEqual(restored.sessionIssue(for: thread)?.message, "Provider disconnected")
        XCTAssertEqual(items.first { $0.kind == "skillRequest" }?.result, "requested")
        XCTAssertEqual(items.first { $0.item == "skill-read" }?.skillReadPaths, ["/skills/audit/SKILL.md"])
        XCTAssertEqual(items.first { $0.item == "dynamic" }?.diagnostics?.output, "Backend unavailable")
        let saved = await restored.savedInsightSignals(for: [thread])
        XCTAssertFalse(saved.incomplete)
        let report = SessionInsightReport(signals: saved.signals, sessions: restored.sessions, root: restored.root(for:),
                                          project: nil, since: nil, now: .now)
        XCTAssertEqual(report.failures.map { $0.entries.count }, [2, 2])
    }

    @MainActor
    func testInsightPendingApprovalIgnoresHistoryDatesAndRecordedClosuresKeepTheirReason() throws {
        let first = Session(id: "first", title: "First", cwd: "/src/A")
        let second = Session(id: "second", title: "Second", cwd: "/src/B")
        let now = Date(timeIntervalSince1970: 1_800_015_000)
        let old = now.addingTimeInterval(-172_800)
        func approval(_ id: Int, thread: String, start: Date) throws -> HumanRequest {
            try XCTUnwrap(HumanRequest(message: ["id": id, "method": "item/commandExecution/requestApproval",
                                                 "params": ["threadId": thread]], received: start))
        }
        let open = try approval(1, thread: first.id, start: old)
        let outOfProject = try approval(2, thread: second.id, start: old)
        var closedWithTurn = try approval(3, thread: first.id, start: now.addingTimeInterval(-90))
        closedWithTurn.finished = now.addingTimeInterval(-30)
        closedWithTurn.endedWithTurn = true
        var confirmed = try approval(4, thread: first.id, start: now.addingTimeInterval(-20))
        confirmed.finished = now
        confirmed.resolvedByServer = true
        var legacy = try approval(5, thread: first.id, start: now)
        legacy.finished = now
        let saved = try XCTUnwrap(SessionCache.History.ResolvedRequest(closedWithTurn))
        let restored = try XCTUnwrap(saved.restore())
        let report = SessionInsightReport(
            signals: [open, outOfProject, restored, confirmed, legacy].compactMap(SessionInsightSignal.request),
            sessions: [first.id: first, second.id: second], root: { $0 }, project: first.cwd,
            since: now.addingTimeInterval(-3_600), now: now)
        XCTAssertEqual(report.approvals.map(\.id), [open.id])
        XCTAssertEqual(report.observedSessions, [first.id])
        let wait = try XCTUnwrap(report.waits.first)
        XCTAssertEqual(wait.seconds, 80)
        XCTAssertEqual(wait.entries.map(\.signal.approvalClosure), [.turnEnded, .confirmed, .unknown])
    }

    @MainActor
    func testWorkflowRecoveryRequiresSameTurnAndSequentialCommand() throws {
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        let start = Date(timeIntervalSince1970: 100)
        func emit(_ id: String, turn: String, status: String, code: Int, command: String, end: Double) {
            workspace.consume(["method": "item/completed", "params": [
                "threadId": "root", "turnId": turn, "item": [
                    "type": "commandExecution", "id": id, "command": command,
                    "status": status, "exitCode": code, "durationMs": 2_000
                ]
            ]], received: start.addingTimeInterval(end))
        }
        emit("failure", turn: "first", status: "failed", code: 1, command: "build", end: 5)
        emit("overlap", turn: "first", status: "completed", code: 0, command: "build", end: 6)
        emit("different", turn: "first", status: "completed", code: 0, command: "test", end: 9)
        emit("other-turn", turn: "second", status: "completed", code: 0, command: "build", end: 12)
        let before = workspace.activities(in: "root")
        let item = try XCTUnwrap(before.first { $0.item == "failure" })
        XCTAssertNil(WorkflowCommandRecovery.matching(item, in: before))
        XCTAssertNil(workspace.workflowCommandRecovery(for: item))
        emit("verified-retry", turn: "first", status: "completed", code: 0, command: "build", end: 14)
        let commands = workspace.activities(in: "root")
        let success = try XCTUnwrap(commands.first { $0.item == "verified-retry" })
        XCTAssertEqual(WorkflowCommandRecovery.matching(item, in: commands)?.success.id, success.id)
        XCTAssertEqual(WorkflowCommandRecovery.matching(success, in: commands)?.failure.id, item.id)
        XCTAssertEqual(workspace.workflowCommandRecovery(for: item)?.success.id, success.id)
        XCTAssertEqual(workspace.workflowCommandRecovery(for: success)?.failure.id, item.id)
    }

    func testLongestWorkflowTurnUsesTheRecordedCompletedCoverage() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func turn(_ id: String, _ status: String, _ from: Double, _ to: Double) -> TurnSpan {
            TurnSpan(id: id, thread: "root", started: start.addingTimeInterval(from),
                     finished: start.addingTimeInterval(to), status: status)
        }
        let long = turn("long", "completed", 0, 40)
        let short = turn("short", "completed", 35, 50)
        let failed = turn("failure", "failed", 50, 150)
        let longest = try XCTUnwrap(WorkflowLongestTurn.longest(in: [long, short, failed]))
        XCTAssertEqual(longest.turn, long)
        XCTAssertEqual(try XCTUnwrap(longest.share), 0.8, accuracy: 0.001)
        XCTAssertNil(WorkflowLongestTurn.longest(in: [long, failed])?.share)
    }

    func testInspectorDecodesStructuredApprovalAndLeavesPlainTextReadable() throws {
        let data = #"{"risk_level":"low","user_authorization":"high","outcome":"allow","rationale":"One paragraph","nestedField":{"enabled":true,"count":1}}"#
        let sections = try XCTUnwrap(InspectorDocument.sections(data))
        guard case .data(.fields(let fields)) = sections.first else { return XCTFail("Expected named fields") }
        XCTAssertEqual(fields.map(\.label), ["Risk", "User authorization", "Outcome", "Rationale", "Nested field"])
        guard case .value(let risk) = fields[0].node else { return XCTFail("Expected risk value") }
        XCTAssertEqual(risk, "Low")
        XCTAssertNil(InspectorDocument.sections("Build log printed an error"))
        let mixed = try XCTUnwrap(InspectorDocument.sections("Output\n\n" + data))
        XCTAssertEqual(mixed.count, 2)
    }

    func testInspectorDecodesNestedMCPTextAndSummarizesTurnMessages() throws {
        let cursor = #"{"turnStatus":"inProgress"}"#
        let poll = try JSONSerialization.data(withJSONObject: ["timedOut": true, "cursor": cursor])
        let envelope = try JSONSerialization.data(withJSONObject: [
            "content": [["type": "text", "text": String(decoding: poll, as: UTF8.self)]]
        ])
        let sections = try XCTUnwrap(InspectorDocument.sections(String(decoding: envelope, as: UTF8.self)))
        guard case .data(.fields(let outer)) = sections.first,
              case .list(let content) = outer.first?.node,
              case .fields(let block) = content.first,
              case .fields(let result) = block.first(where: { $0.id == "text" })?.node,
              case .fields(let state) = result.first(where: { $0.id == "cursor" })?.node,
              case .value("inProgress") = state.first?.node else {
            return XCTFail("Expected the nested MCP result and cursor to decode")
        }
        XCTAssertEqual(state.first?.label, "Turn status")
        XCTAssertEqual(InspectorDocument.preview(#"{"risk_level":"low","outcome":"allow","rationale":"Local preview"}"#),
                       "Allow · Local preview")
        XCTAssertEqual(InspectorDocument.preview(#"<send_user_message_question_reply>[{"answer":"Proceed"}]</send_user_message_question_reply>"#),
                       "Proceed")
    }

    func testWorkflowActivityTypesSeparateToolsMessagesAndInternalReviews() {
        XCTAssertEqual(WorkflowActivityType.allCases.count, 14)
        XCTAssertEqual(WorkflowActivityType(kind: "userMessage", category: .messages), .user)
        XCTAssertEqual(WorkflowActivityType(kind: "agentMessage", category: .messages), .output)
        XCTAssertEqual(WorkflowActivityType(kind: "userMessage", category: .guardian), .guardian)
        XCTAssertEqual(WorkflowActivityType(kind: "commandExecution", category: .tools), .shell)
        XCTAssertEqual(WorkflowActivityType(kind: "mcpToolCall", category: .tools), .mcp)
        XCTAssertEqual(WorkflowActivityType(kind: "imageView", category: .tools), .tool)
        XCTAssertEqual(WorkflowActivityType(kind: "commandExecution", category: .skills), .skills)
    }

    func testFullSessionMarksRequestsAndFailuresAtTheirRecordedTime() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let failed = try XCTUnwrap(Activity(
            item: ["type": "commandExecution", "id": "check", "exitCode": 1, "command": "validate"],
            thread: "root", turn: "turn", started: start, finished: start.addingTimeInterval(40)))
        let request = try XCTUnwrap(HumanRequest(message: [
            "id": 1, "method": "item/commandExecution/requestApproval",
            "params": ["threadId": "root", "turnId": "turn"]
        ], received: start.addingTimeInterval(41)))
        let turn = TurnSpan(id: "turn", thread: "root", started: start,
                            finished: start.addingTimeInterval(50), status: "failed")
        let alerts = WorkflowAlert.collect(activities: [(failed, .tools)], requests: [request], turns: [turn])
        XCTAssertEqual(alerts.map(\.failure), [true, false])
        XCTAssertEqual(alerts.map(\.date), [failed.finished, Optional(request.started)].compactMap { $0 })
        let range = DateInterval(start: start, duration: 100)
        let markers = WorkflowAlert.markers(alerts, in: range, width: 500, hiding: [])
        XCTAssertEqual(markers.map(\.x), [200])
        XCTAssertEqual(markers.map(\.failure), [true])
        let visible = WorkflowAlert.markers(alerts, in: range, width: 500, hiding: [.tools])
        XCTAssertEqual(WorkflowAlert.markers(alerts, in: range, width: 500, hiding: [], types: [.shell]).map(\.x), [205])
        XCTAssertEqual(WorkflowAlert.markers(alerts, in: range, width: 500, hiding: [], types: [.mcp]).map(\.x), [200])
        XCTAssertTrue(WorkflowAlert.markers(alerts, in: range, width: 500, hiding: [], agent: "child").isEmpty)
        XCTAssertEqual(visible.map(\.x), [205])
        XCTAssertEqual(visible.map(\.failure), [false])
    }

    func testWorkflowRangeUsesHorizontalBrushAndIncludesOnlyOverlappingRecords() throws {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        func date(_ seconds: Double) -> Date { base.addingTimeInterval(seconds) }
        let viewport = DateInterval(start: base, duration: 100)
        let range = try XCTUnwrap(WorkflowZoom.brush(from: 70, to: 50, width: 100, in: viewport))
        XCTAssertEqual(range, DateInterval(start: date(40), end: date(60)))
        XCTAssertNil(WorkflowZoom.brush(from: -4, to: 9, width: 100, in: viewport))
        func tool(_ id: String, _ turn: String, _ start: Double, _ end: Double?) throws -> Activity {
            try XCTUnwrap(Activity(item: ["id": id, "type": "commandExecution", "command": "check"],
                                   thread: "root", turn: turn, started: date(start), finished: end.map(date)))
        }
        let overlap = try tool("overlap", "first", 35, 45)
        let outside = try tool("outside", "first", 5, 17)
        let running = try tool("running", "active", 37, nil)
        let stale = try tool("stale", "first", 32, nil)
        let detail = WorkflowRangeDetail(interval: range, activities: [overlap, outside, running, stale],
                                         requests: [], liveTurns: ["root": "active"])
        XCTAssertEqual(detail.tools.map(\.item), ["overlap", "running"])
    }

    func testWorkflowLocatePreservesZoomUntilActivityNeedsMoreRoom() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func range(_ from: Double, _ to: Double) -> DateInterval {
            DateInterval(start: start.addingTimeInterval(from), end: start.addingTimeInterval(to))
        }
        let domain = range(0, 100)
        let visible = range(70, 90)
        XCTAssertEqual(WorkflowZoom.reveal(range(75, 75.5), in: visible, within: domain), visible)
        XCTAssertEqual(WorkflowZoom.reveal(range(18, 22), in: visible, within: domain), range(10, 30))
        XCTAssertEqual(WorkflowZoom.reveal(range(15, 65), in: visible, within: domain), range(15, 65))
        XCTAssertEqual(WorkflowZoom.reveal(range(2, 3), in: visible, within: domain), range(0, 20))
    }

    @MainActor
    func testSelectedTurnUsesOnlyScopedEvidenceAndUnionsMeasuredToolTime() throws {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let turn = TurnSpan(id: "turn", thread: "root", started: base, finished: base.addingTimeInterval(30), status: "completed")
        func command(_ id: String, _ thread: String, _ key: String, _ end: Double, _ duration: Int,
                     _ command: String, _ output: String = "") throws -> Activity {
            try XCTUnwrap(Activity(item: ["type": "commandExecution", "id": id, "command": command,
                "aggregatedOutput": output, "exitCode": 0, "durationMs": duration], thread: thread, turn: key,
                started: base, finished: base.addingTimeInterval(end)))
        }
        let test = try command("test", "root", "turn", 20, 10_000, "rg 'Executed|TEST SUCCEEDED' test.log",
                               "800:Executed 73 tests, with 0 failures\n804:** TEST SUCCEEDED **")
        let render = try command("render", "root", "turn", 25, 10_000, "swift winlist.swift CodeShepherd",
                                 "12 layer=0 1920x994 CodeShepherd")
        let detail = WorkflowTurnDetail(turn: turn, activities: [test, render], requests: [])
        XCTAssertEqual(detail.recordedToolTime, 15)
        XCTAssertEqual(detail.evidence.map(\.title), ["73 tests passed", "App window opened"])
        let failed = try command("fake", "root", "turn", 20, 10_000, "xcodebuild test", "Executed 12 tests, with 0 failures")
        XCTAssertTrue(WorkflowTurnDetail(turn: turn, activities: [failed], requests: []).evidence.isEmpty)

        let active = TurnSpan(id: "turn", thread: "root", started: base, finished: nil, status: "inProgress")
        let running = try XCTUnwrap(Activity(item: ["type": "commandExecution", "id": "running",
            "command": "sleep", "status": "inProgress"], thread: "root", turn: "turn",
            started: base.addingTimeInterval(15), finished: nil))
        let snapshot = WorkflowTurnDetail(turn: active, activities: [test, render, running], requests: [])
        let early = snapshot.updatingLiveEnd(base.addingTimeInterval(28))
        let later = snapshot.updatingLiveEnd(base.addingTimeInterval(35))
        XCTAssertNil(snapshot.interval)
        XCTAssertEqual(early.interval?.duration, 28)
        XCTAssertEqual(early.recordedToolTime, 18)
        XCTAssertEqual(later.recordedToolTime, 25)
        XCTAssertEqual(later.timedTools, 3)
        XCTAssertEqual(later.longestCalls.first?.activity.id, running.id)
        XCTAssertEqual(later.evidence.map(\.id), detail.evidence.map(\.id))
    }

    @MainActor
    func testHookInvocationsUseMeasuredTimingAndRepairSavedReceiptIntervals() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = SessionCache(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        await workspace.restoreSavedData()
        let epoch = 1_800_000_000.0
        let start = Date(timeIntervalSince1970: epoch)
        let received = start.addingTimeInterval(550)
        func emit(_ method: String, startAt: Double, duration: Int? = nil, linkedItem: String? = nil) {
            var run: JSONObject = ["id": "shared-handler", "eventName": "userPromptSubmit",
                                   "startedAt": startAt, "status": duration == nil ? "running" : "completed"]
            run["toolUseId"] = linkedItem
            if let duration {
                run["durationMs"] = duration
                run["completedAt"] = startAt
            }
            workspace.consume(["method": method, "params": ["threadId": "root", "turnId": "turn", "run": run]],
                              received: received)
        }
        for id in ["first", "second"] {
            workspace.consume(["method": "item/completed", "params": ["threadId": "root", "turnId": "turn",
                "item": ["id": id, "type": "commandExecution"]]], received: received)
        }
        let first = try XCTUnwrap(workspace.workflowActivity("root/turn/first"))
        let second = try XCTUnwrap(workspace.workflowActivity("root/turn/second"))
        emit("hook/started", startAt: epoch, linkedItem: first.item)
        let hook = try XCTUnwrap(workspace.linkedHooks(for: first).first)
        emit("hook/completed", startAt: epoch, duration: 85, linkedItem: second.item)
        XCTAssertTrue(workspace.linkedHooks(for: first).isEmpty)
        XCTAssertEqual(workspace.linkedHooks(for: second).map(\.id), [hook.id])
        emit("hook/started", startAt: epoch + 3)
        emit("hook/completed", startAt: epoch + 3, duration: 148)
        let hooks = workspace.activities(in: "root", turn: "turn").filter { $0.kind == "hookRun" }
            .sorted { $0.timelineDate < $1.timelineDate }
        XCTAssertEqual(hooks.count, 2)
        XCTAssertEqual(hooks.map(\.started), [start, start.addingTimeInterval(3)])
        for (hook, duration) in zip(hooks, [0.085, 0.148]) {
            XCTAssertEqual(try XCTUnwrap(hook.finished).timeIntervalSince(XCTUnwrap(hook.started)), duration, accuracy: 0.000001)
        }

        // The old observer stored the notification's receipt time as the end.
        let legacy = try XCTUnwrap(Activity(item: ["id": "legacy", "type": "hookRun", "durationMs": 85],
                                            thread: "root", turn: "turn", started: start, finished: received))
        workspace.selectedSession = "root"
        await workspace.flushCache()
        let saved = try await cache.histories(["root"])
        let existing = try XCTUnwrap(saved["root"])
        let history = SessionCache.History(activities: existing.activities + [try .init(legacy)],
            turns: existing.turns, requests: existing.requests, diffs: existing.diffs, usage: existing.usage,
            reviewTurns: existing.reviewTurns, version: existing.version, complete: existing.complete,
            includesPrompts: existing.includesPrompts)
        let index = try await cache.index()
        try await cache.save(index: XCTUnwrap(index), histories: ["root": history], removing: [])
        let restored = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        await restored.restoreSavedData()
        await restored.restoreCachedHistory("root")
        let repaired = try XCTUnwrap(restored.activities(in: "root").first { $0.item == "legacy" })
        XCTAssertEqual(try XCTUnwrap(repaired.finished).timeIntervalSince(XCTUnwrap(repaired.started)), 0.085, accuracy: 0.000001)
    }

    @MainActor
    func testWorkflowTimingUnionsOverlappingToolsAndPreservesHookAndSkillEvidence() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = SessionCache(directory: directory)
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        await workspace.restoreSavedData()
        let start = Date(timeIntervalSince1970: 100)
        func emit(_ method: String, _ fields: JSONObject, _ second: TimeInterval, id: Int? = nil) {
            var message: JSONObject = ["method": method, "params":
                fields.merging(["threadId": "root", "turnId": "turn"]) { $1 }]
            if let id { message["id"] = id }
            workspace.consume(message, received: start.addingTimeInterval(second))
        }
        emit("turn/started", ["turn": ["id": "turn", "status": "inProgress"]], 0)
        let shell: JSONObject = ["type": "commandExecution", "exitCode": 0, "status": "completed",
                                 "commandActions": [["type": "read", "path": "/skills/a/SKILL.md"]]]
        let items: [(JSONObject, TimeInterval)] = [
            (shell.merging(["id": "skill", "durationMs": 6_000]) { $1 }, 8),
            (shell.merging(["id": "failed", "exitCode": 1, "durationMs": 4_000]) { $1 }, 9),
            (["id": "mcp", "type": "mcpToolCall", "durationMs": 5_000], 10)
        ]
        for (item, at) in items { emit("item/completed", ["item": item], at) }
        let hook: JSONObject = ["id": "hook", "eventName": "preToolUse"]
        emit("hook/started", ["run": hook.merging(["status": "running"]) { $1 }], 3)
        emit("hook/completed", ["run": hook.merging(["status": "blocked", "durationMs": 2_000]) { $1 }], 5)
        emit("item/commandExecution/requestApproval", ["itemId": "skill"], 3, id: 7)
        emit("serverRequest/resolved", ["requestId": 7], 6)
        emit("turn/completed", ["turn": ["id": "turn", "status": "completed"]], 12)

        let timing = try XCTUnwrap(workspace.workflowTimings(in: "root").first)
        XCTAssertEqual(timing.elapsed, 12)
        XCTAssertEqual(timing.toolTime, 8)
        XCTAssertEqual(timing.approvalTime, 3)
        XCTAssertEqual(timing.tools.count, 3)
        XCTAssertEqual(timing.skillReads.map(\.item), ["skill"])
        let completed = try XCTUnwrap(timing.hooks.first)
        XCTAssertEqual(timing.hooks.count, 1)
        XCTAssertEqual(completed.started, start.addingTimeInterval(3))
        XCTAssertEqual(completed.reportedDuration, 2)
        XCTAssertEqual(completed.turn, "turn")
        XCTAssertTrue(completed.failed)

        workspace.showWorkflowAgent("root")
        XCTAssertEqual(workspace.selectedWorkflowAgent, "root")
        workspace.revealWorkflowActivity(completed)
        XCTAssertNil(workspace.selectedWorkflowAgent)
        XCTAssertEqual(workspace.activity?.id, completed.id)

        await workspace.flushCache()
        let restored = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        await restored.restoreSavedData()
        await restored.restoreCachedHistory("root")
        let restoredTiming = try XCTUnwrap(restored.workflowTimings(in: "root").first)
        XCTAssertEqual(restoredTiming.skillReads.first?.skillReadPaths, ["/skills/a/SKILL.md"])
        XCTAssertEqual(restoredTiming.hooks.first?.id, completed.id)
    }

    @MainActor
    func testActivityIndexReplacesAndRestoresChangesWithoutDuplicates() async throws {
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        let start = Date(timeIntervalSince1970: 100)
        let end = start.addingTimeInterval(5)
        for thread in ["root", "unrelated"] {
            let item: JSONObject = ["id": "edit", "type": "fileChange", "changes": [["path": "note.txt"]]]
            let params: JSONObject = ["threadId": thread, "turnId": "turn", "item": item]
            workspace.consume(["method": "item/started", "params": params], received: start)
            workspace.consume(["method": "item/completed", "params": params], received: end)
            workspace.consume(["method": "item/started", "params": params], received: start)
        }

        let root = workspace.activity(for: "root")
        let item = try XCTUnwrap(root.first)
        XCTAssertEqual(root.count, 1)
        XCTAssertEqual(item.started, start)
        XCTAssertEqual(item.finished, end)
        XCTAssertEqual(workspace.changeCount(for: "root"), 1)
        XCTAssertEqual(workspace.changeItems(for: "unrelated").count, 1)
        workspace.select(item)
        XCTAssertEqual(workspace.activity?.id, item.id)

        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = SessionCache(directory: directory)
        let session = Session(id: "root", title: "Root", cwd: "")
        let history = SessionCache.History(activities: [try .init(item)], turns: [], requests: [], diffs: [:],
                                           usage: nil, reviewTurns: [], version: end, complete: true, includesPrompts: nil)
        try await cache.save(index: .init(sessions: [session], selected: session.id, lastRefreshed: nil),
                             histories: [session.id: history], removing: [])
        let restored = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        await restored.restoreSavedData()
        XCTAssertEqual(restored.changeItems(for: session.id).map(\.id), [item.id])
        XCTAssertEqual(restored.changeCount(for: session.id), 1)

        restored.consume(["method": "item/completed", "params": [
            "threadId": session.id, "turnId": "turn", "item": ["id": "edit", "type": "fileChange"]
        ]], received: end)
        XCTAssertEqual(restored.activity(for: session.id).map(\.id), [item.id])
        XCTAssertTrue(restored.changeItems(for: session.id).isEmpty)
        XCTAssertEqual(restored.changeCount(for: session.id), 0)
    }

    @MainActor
    func testTelemetryDistinguishesMissingMeasurementsAndReplacesCumulativeSamples() throws {
        let store = TelemetryStore(persistence: false)
        XCTAssertNil(store.mean("turn.ttft.duration_ms"))
        XCTAssertNil(store.total("api_request"))
        let metric: JSONObject = [
            "resourceMetrics": [["scopeMetrics": [["metrics": [[
                "name": "codex.turn.ttft.duration_ms", "unit": "ms",
                "histogram": ["aggregationTemporality": 2, "dataPoints": [
                    ["count": "1", "sum": 200, "startTimeUnixNano": "1000000000", "timeUnixNano": "2000000000"],
                    ["count": "2", "sum": 500, "startTimeUnixNano": "1000000000", "timeUnixNano": "3000000000"]
                ]]
            ]]]]]]
        ]
        let decoded = try XCTUnwrap(OTLP.decode(metric, path: "/v1/metrics"))
        store.append(decoded)
        XCTAssertEqual(store.samples("turn.ttft.duration_ms").count, 1)
        XCTAssertEqual(store.mean("turn.ttft.duration_ms"), 250)
        XCTAssertNil(store.total("api_request"))
    }

    func testLogLinkRetainsSessionIDAndDiscardsRawBody() throws {
        let payload: JSONObject = ["resourceLogs": [["scopeLogs": [["logRecords": [[
            "body": ["stringValue": "codex.tool_result sensitive output"],
            "attributes": [
                ["key": "conversation.id", "value": ["stringValue": "conversation-123"]],
                ["key": "output", "value": ["stringValue": "secret"]]
            ]
        ]]]]]]]
        let records = try XCTUnwrap(OTLP.decode(payload, path: "/v1/logs"))
        let entry = try XCTUnwrap(records.first)
        XCTAssertEqual(entry.session, "conversation-123")
        XCTAssertEqual(entry.name, "codex.tool_result")
        XCTAssertNil(entry.attributes["output"])
    }
}

struct OpeningScreenshotTests {
    private let path = "/var/folders/fixture/drop/T/TemporaryItems/NSIRD_screencaptureui_test/Screen shot.png"

    @Test @MainActor func screenshotThumbnailWithEmptyProviderRetainsPathAndBytes() async throws {
        let item = NSPasteboardItem()
        item.setString(URL(fileURLWithPath: path).absoluteString, forType: .fileURL)
        let bytes = Data("floating screenshot".utf8)
        item.setData(bytes, forType: .png)
        let files = await withCheckedContinuation { continuation in
            TemporaryScreenshot.loadFiles([NSItemProvider()], dragItems: [item]) {
                continuation.resume(returning: $0)
            }
        }
        let copy = try #require(files.first?.screenshot)
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        #expect(files.first?.path == path)
        #expect(try Data(contentsOf: copy) == bytes)
    }

    @Test @MainActor func fileOnlyProviderUsesMatchingDragItemBeforeItExpires() async throws {
        let url = URL(fileURLWithPath: path)
        let provider = NSItemProvider(object: url as NSURL)
        let bytes = Data("original screenshot".utf8)
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        item.setData(bytes, forType: .png)
        let unrelated = NSPasteboardItem()
        unrelated.setString(url.deletingLastPathComponent().appending(path: "Other.png").absoluteString, forType: .fileURL)
        unrelated.setData(Data("different screenshot".utf8), forType: .png)
        let files = await withCheckedContinuation { continuation in
            TemporaryScreenshot.loadFiles([provider], dragItems: [unrelated, item]) {
                continuation.resume(returning: $0)
            }
            item.setData(Data(), forType: .png)
        }
        let copy = try #require(files.first?.screenshot)
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        #expect(files.first?.path == path)
        #expect(try Data(contentsOf: copy) == bytes)
    }

    @Test @MainActor func providerBytesReplaceOnlyDroppedScreenshot() async throws {
        let provider = NSItemProvider()
        let url = URL(fileURLWithPath: path)
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO++T5cAAAAASUVORK5CYII="))
        provider.registerDataRepresentation(forTypeIdentifier: "public.file-url", visibility: .all) { done in
            done(url.dataRepresentation, nil)
            return nil
        }
        provider.registerDataRepresentation(forTypeIdentifier: "public.png", visibility: .all) { done in
            done(png, nil)
            return nil
        }
        let files = await withCheckedContinuation { continuation in
            TemporaryScreenshot.loadFiles([provider]) { continuation.resume(returning: $0) }
        }
        let copy = try #require(files.first?.screenshot)
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        var drops = OpeningScreenshots()
        drops.record(files)
        let pasted = path.replacingOccurrences(of: "Screen shot", with: "Pasted")
        let prefix = "/issue inspect\n" + pasted
        let draft = TemporaryScreenshot.appending(files, to: prefix)
        #expect(draft == prefix + "\n" + path)
        let sent = try await drops.submission(draft)
        #expect(sent == prefix + "\n" + copy.path)
        #expect(try Data(contentsOf: copy) == png)
    }

    @Test func missingDropBlocksOnlyWhilePresent() async throws {
        var drops = OpeningScreenshots()
        let text = "/issue inspect\n" + path
        #expect(try await drops.submission(text) == text)
        drops.record([(path, nil)])
        do {
            _ = try await drops.submission(text)
            Issue.record("Expired drop bypassed validation")
        } catch RPCError.rejected(let message) {
            #expect(message == String(localized: "This temporary screenshot is gone. Take a new screenshot and drop it here."))
        }
        drops.retainPaths(in: "/issue inspect")
        #expect(try await drops.submission(text) == text)
    }

    @Test func deniedReadAndRecovery() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "TemporaryItems/NSIRD_screencaptureui_" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = directory.appending(path: "Screenshot.png")
        let bytes = Data("fixture".utf8)
        try bytes.write(to: image)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: image.path)
        var drops = OpeningScreenshots()
        drops.record([(image.path, nil)])
        do {
            _ = try await drops.submission(image.path)
            Issue.record("Unreadable drop bypassed validation")
        } catch RPCError.rejected(let message) {
            #expect(message == String(localized: "Can’t read this temporary screenshot. Drop the screenshot itself or save it to a folder and use that path."))
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: image.path)
        let sent = try await drops.submission(image.path)
        try #require(sent != image.path)
        let copy = URL(fileURLWithPath: sent)
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        #expect(try Data(contentsOf: copy) == bytes)
    }

    @Test func normalFilesDoNotRequireScreenshotAccess() async throws {
        var drops = OpeningScreenshots()
        drops.record([("/tmp/ordinary.png", nil), ("/tmp/test.txt", nil)])
        let text = "Review\n/tmp/ordinary.png\n/tmp/test.txt"
        #expect(try await drops.submission(text) == text)
    }
}

@MainActor
struct MessageCompositionTests {
    @Test func partialDropKeepsReadablePathsAndReportsFailure() async throws {
        let draft = SessionChatDraft("Inspect")
        let invalid = NSItemProvider()
        invalid.registerDataRepresentation(forTypeIdentifier: "public.file-url", visibility: .all) { done in
            done(Data("https://example.org/image.png".utf8), nil)
            return nil
        }
        draft.receiveFiles([invalid, NSItemProvider(object: URL(fileURLWithPath: "/tmp/valid.png") as NSURL)])
        let deadline = ContinuousClock.now + .seconds(4)
        while !draft.canSubmit, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(draft.canSubmit)
        #expect(draft.text == "Inspect\n/tmp/valid.png")
        #expect(draft.error == TemporaryScreenshot.dropError)
    }

    @Test func pendingDropsStayWithTheirOriginalDraft() async throws {
        let draft = SessionChatDraft("Inspect")
        let other = SessionChatDraft("Unaffected")
        let gate = AsyncStream<Void>.makeStream()
        let delayed = NSItemProvider()
        let path = "/tmp/Image sample.png"
        delayed.registerDataRepresentation(forTypeIdentifier: "public.file-url", visibility: .all) { done in
            Task {
                for await _ in gate.stream { break }
                done(URL(fileURLWithPath: path).dataRepresentation, nil)
            }
            return nil
        }
        defer { gate.continuation.finish() }
        draft.receiveFiles([delayed])
        #expect(!draft.canSubmit)
        #expect(other.canSubmit)
        draft.edit("Inspect both")
        draft.receiveFiles([NSItemProvider(object: URL(fileURLWithPath: "/tmp/example.txt") as NSURL)])
        let deadline = ContinuousClock.now + .seconds(4)
        while draft.text == "Inspect both", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(draft.text == "Inspect both\n/tmp/example.txt")
        #expect(!draft.canSubmit)
        gate.continuation.yield()
        while !draft.canSubmit, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(draft.canSubmit)
        #expect(draft.text == "Inspect both\n/tmp/example.txt\n" + path)
        #expect(other.text == "Unaffected")
    }

    @Test func markedTextSurvivesComposerRefresh() async throws {
        let draft = SessionChatDraft("去查")
        var sends = 0
        func composer(_ revision: Int) -> some View {
            SessionChatComposer(action: .steer("turn"), draft: draft, shellDirectory: nil,
                                slashContext: nil, messageHistory: { ["Message \(revision)"] },
                                send: { sends += 1 })
                .frame(width: 750, height: 100)
        }
        let host = NSHostingView(rootView: composer(0))
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 750, height: 100),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        window.orderBack(nil)
        func findEditor(_ view: NSView) -> NSTextView? {
            if let editor = view as? NSTextView, editor.isEditable { return editor }
            return view.subviews.lazy.compactMap(findEditor).first
        }
        try await Task.sleep(for: .milliseconds(250))
        let editor = try #require(findEditor(host))
        try #require(window.makeFirstResponder(editor))
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        let selection = NSRange(location: NSNotFound, length: 0)
        for (revision, code) in ["u", "uk", "ukd"].enumerated() {
            editor.setMarkedText(code, selectedRange: NSRange(location: code.utf16.count, length: 0),
                                 replacementRange: selection)
            try #require(editor.hasMarkedText())
            // Recreate the parent's closures as WorkView does on incoming activity.
            host.rootView = composer(revision + 1)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            #expect(window.firstResponder === editor)
            #expect(editor.markedRange() == NSRange(location: 2, length: code.utf16.count))
            #expect(editor.string == "去查" + code)
            #expect(draft.text == "去查")
        }
        editor.insertText("问", replacementRange: selection)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!editor.hasMarkedText())
        #expect(editor.string == "去查问")
        #expect(draft.text == "去查问")
        #expect(sends == 0)
    }

    @Test func editingStillClearsRecallAndStaleDraftState() {
        let draft = SessionChatDraft()
        #expect(draft.recallMessage(older: true) { ["older"] })
        draft.error = "Previous error"
        draft.droppedScreenshots["/tmp/example.png"] = URL(fileURLWithPath: "/tmp/copy.png")
        draft.editableText = "去查问"
        #expect(draft.error == nil)
        #expect(draft.droppedScreenshots.isEmpty)
        #expect(!draft.recallMessage(older: false) { [] })
        #expect(draft.text == "去查问")
    }
}

@MainActor
struct SessionChangeTests {
    private func sample() -> Workspace {
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: nil)
        for thread in ["demo", "other"] {
            workspace.consume(["method": "thread/started", "params": ["thread": ["id": thread, "cwd": "/fixture"]]])
        }
        return workspace
    }

    private func send(_ workspace: Workspace, _ id: String, _ diff: String, type: String = "update",
                      path: String = "/fixture/a.txt", turn: String? = nil, thread: String = "demo",
                      status: String = "completed") {
        let change: JSONObject = ["path": path, "kind": ["type": type], "diff": diff]
        let item: JSONObject = ["id": id, "type": "fileChange", "status": status, "changes": [change]]
        workspace.consume(["method": "item/completed", "params": ["threadId": thread, "turnId": turn ?? id, "item": item]])
    }

    @Test func oneFileAcrossTurns() {
        let workspace = sample()
        send(workspace, "a", "@@ -2 +2 @@\n-draft\n+ready")
        send(workspace, "b", "@@ -8 +8 @@\n-off\n+on")
        #expect(workspace.changeCount(for: "demo") == 1)
        send(workspace, "c", "@@ -2 +2 @@\n-ready\n+draft", turn: "b")
        #expect(workspace.changeCount(for: "demo") == 1)
        send(workspace, "d", "@@ -8 +8 @@\n-on\n+off")
        #expect(workspace.changeCount(for: "demo") == 0)
    }

    @Test func transientFilesAndFailures() {
        let workspace = sample()
        send(workspace, "add", "new\n", type: "add")
        send(workspace, "failed", "@@ -1 +1 @@\n-new\n+changed", path: "bad", status: "failed")
        send(workspace, "other", "foreign", type: "add", thread: "other")
        send(workspace, "delete", "new\n", type: "delete")
        #expect(workspace.changeCount(for: "demo") == 0)
        #expect(workspace.changeCount(for: "other") == 1)
    }

    @Test func revisionInsertionAndReversal() throws {
        let workspace = sample()
        send(workspace, "first", "@@ -2 +2 @@\n-draft\n+ready")
        send(workspace, "next", "@@ -8 +8 @@\n-off\n+on")
        send(workspace, "again", "@@ -2 +2 @@\n-ready\n+final")
        let result = try #require(workspace.sessionChanges(for: "demo").files.first)
        #expect(result.diff == "@@ -2,1 +2,1 @@\n-draft\n+final\n@@ -8,1 +8,1 @@\n-off\n+on\n")
        #expect(result.additions == 2 && result.deletions == 2)
        send(workspace, "insert", "@@ -0,0 +1 @@\n+prefix")
        send(workspace, "undo", "@@ -2,3 +2,3 @@\n before\n-final\n+draft\n after\n@@ -9 +9 @@\n-on\n+off")
        #expect(workspace.sessionChanges(for: "demo").files.first?.diff == "@@ -0,0 +1,1 @@\n+prefix\n")
        send(workspace, "remove", "@@ -1 +0,0 @@\n-prefix")
        #expect(workspace.sessionChanges(for: "demo").files.isEmpty)
    }

    @Test func snapshotsReplaceRatherThanAccumulate() throws {
        let workspace = sample()
        func snapshot(_ patch: String) {
            workspace.consume(["method": "turn/diff/updated", "params": [
                "threadId": "demo", "turnId": "turn",
                "diff": "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -2 +2 @@\n-a\n+" + patch
            ]])
        }
        snapshot("b")
        snapshot("c")
        #expect(workspace.sessionChanges(for: "demo").files.first?.diff.contains("+c") == true)
        send(workspace, "item", "@@ -2 +2 @@\n-a\n+c", turn: "turn")
        let file = try #require(workspace.sessionChanges(for: "demo").files.first)
        #expect(!file.incomplete && file.additions == 1)
        send(workspace, "item", "@@ -2 +2 @@\n-a\n+d", turn: "turn")
        #expect(workspace.sessionChanges(for: "demo").files.first?.diff.contains("+d") == true)
        send(workspace, "unexpected", "@@ -2 +2 @@\n-foreign\n+other")
        #expect(workspace.sessionChanges(for: "demo").files.first?.incomplete == true)
        #expect(workspace.sessionChanges(for: "demo").history.count == 2)
    }

    @Test func reviewLifecycleAndHistory() throws {
        let workspace = sample()
        func item(_ turn: String, _ kind: String, _ text: String) {
            workspace.consume(["method": "item/completed", "params": ["threadId": "demo", "turnId": turn,
                "item": ["type": kind, "id": kind, "review": text, "text": text]]])
        }
        #expect(workspace.reviews(for: "demo").isEmpty)
        item("one", "enteredReviewMode", "Working tree")
        #expect(workspace.reviews(for: "demo").first?.state == .running)
        let output = "[P1] Preserve line — a.txt:8\nDetails\n\n[P2] Count files — b.txt:3-5\nMore"
        item("one", "agentMessage", output)
        item("one", "exitedReviewMode", output)
        let run = try #require(workspace.reviews(for: "demo").first)
        #expect(run.state == .complete)
        #expect(run.findings.map(\.location) == ["a.txt:8", "b.txt:3-5"])
        #expect(run.findings.first?.detail == "Details")
        item("two", "enteredReviewMode", "Base branch")
        #expect(workspace.reviews(for: "demo").first?.state == .running)
        item("two", "exitedReviewMode", "No findings.")
        #expect(workspace.reviews(for: "demo").map(\.state) == [.clean, .complete])
        #expect(workspace.reviews(for: "other").isEmpty)
        item("three", "enteredReviewMode", "Commit")
        workspace.consume(["method": "turn/completed", "params": ["threadId": "demo",
            "turn": ["id": "three", "status": "failed"]]])
        #expect(workspace.reviews(for: "demo").first?.state == .failed)
    }

    @Test func reloadPreservesSameTurnOrder() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = SessionCache(directory: directory)
        let session = Session(id: "demo", title: "Demo", cwd: "/fixture")
        try await cache.save(index: .init(sessions: [session], selected: "demo", lastRefreshed: nil), histories: [:], removing: [])
        func load() async -> Workspace {
            let w = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
            await w.restoreSavedData()
            return w
        }
        let workspace = await load()
        let changes = ["z", "a"].enumerated().map { index, key -> JSONObject in
            let change: JSONObject = ["path": "a.txt", "diff": index == 0 ? "@@ -1 +1 @@\n-a\n+b" : "@@ -1 +1 @@\n-b\n+c"]
            return ["id": key, "type": "fileChange", "status": "completed", "changes": [change]]
        }
        workspace.consume(["method": "thread/started", "params": ["thread": ["id": "demo", "cwd": "/fixture",
            "turns": [["id": "saved", "status": "completed", "items": changes]]]]])
        await workspace.flushCache()
        let restored = await load()
        #expect(restored.sessionChanges(for: "demo").files.first?.diff == "@@ -1,1 +1,1 @@\n-a\n+c\n")
    }

    @Test func patchReplacementsAndIncompleteRecords() {
        let workspace = sample()
        send(workspace, "edit", "@@ -1 +1 @@\n-a\n+b")
        let updated: JSONObject = ["path": "a.txt", "kind": ["type": "update"], "diff": "@@ -1 +1 @@\n-a\n+c"]
        workspace.consume(["method": "item/fileChange/patchUpdated", "params": [
            "threadId": "demo", "turnId": "edit", "itemId": "edit", "changes": [updated]]])
        #expect(workspace.sessionChanges(for: "demo").files.first?.diff == "@@ -1,1 +1,1 @@\n-a\n+c\n")
        workspace.consume(["method": "turn/diff/updated", "params": [
            "threadId": "other", "turnId": "t", "diff": "Binary files differ"]])
        #expect(workspace.sessionChanges(for: "other").hasUnknownFiles)
    }
}

struct TelemetryMetricBatchTests {
    @Test func failedMetricRollsBackBatchAndRetryRebindsEverySeries() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = TelemetryArchive(directory: directory)
        _ = try await archive.load()
        let db = try Database(url: directory.appending(path: "telemetry.sqlite3"))
        try db.execute("""
            CREATE TRIGGER reject_output BEFORE INSERT ON metric_heads WHEN NEW.token_type = 'output'
            BEGIN SELECT RAISE(ABORT, 'output rejected'); END;
            """)
        func metric(_ type: String, _ at: Double, _ sum: Double) -> TelemetryRecord {
            TelemetryRecord(kind: .metric, name: "codex.fixture", at: Date(timeIntervalSince1970: at),
                            attributes: ["token_type": type], count: 2, sum: sum, seriesStart: "1", cumulative: true)
        }
        let input = metric("input", 1, 10)
        let output = metric("output", 2, 30)
        let batch = [input, output, input, metric("input", 3, 50), metric("output", 1, 90)]
        do {
            _ = try await archive.append(batch)
            Issue.record("Expected the second metric to abort the transaction")
        } catch {
            #expect(error.localizedDescription.contains("output rejected"))
        }
        let empty = try await archive.load()
        #expect(!empty.hasRecords && empty.rollups.isEmpty)
        try db.execute("DROP TRIGGER reject_output")
        _ = try await archive.append(batch)
        let reopened = TelemetryArchive(directory: directory)
        let summary = try await reopened.load()
        #expect(summary.rollups.count == 2)
        #expect(summary.rollups.first { $0.tokenType == "input" }?.sum == 50)
        #expect(summary.rollups.first { $0.tokenType == "output" }?.sum == 30)
        let page = try await reopened.page(kind: .metric, query: "", before: nil, after: nil, size: 10)
        #expect(page.records.map(\.id) == [batch[4].id, batch[3].id, output.id, input.id])
    }
}
