import XCTest
import Combine
import UserNotifications
@testable import CodeShepherd

final class OperationsTests: XCTestCase {
    func testLaunchProfileRestorePreservesPinnedTemplatesAndRejectsStaleApproval() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        let original = try await store.saveAgentProfile(.init(name: "Fixture", instructions: "Original instructions"))
        let applied = try await store.applyAgentProfile(original.reference, expected: nil, restore: false)
        var draft = try await store.saveTemplate(.init(id: UUID(), version: 0, name: "Pinned", directory: "/tmp",
                                                       prompt: "Fixture task", profile: applied))
        let scheduled = try await store.schedule(destination: .template(draft), rule: .once, first: .now.addingTimeInterval(3600))
        var revised = original
        revised.instructions = "New instructions"
        let next = try await store.saveAgentProfile(revised)
        _ = try await store.applyAgentProfile(next.reference, expected: original.reference, restore: false)
        do {
            _ = try await store.applyAgentProfile(original.reference, expected: original.reference, restore: true)
            XCTFail("A stale comparison must not overwrite the applied profile.")
        } catch OperationsError.staleEdit {}
        let restored = try await store.applyAgentProfile(original.reference, expected: next.reference, restore: true)
        XCTAssertEqual(restored.version, 3)
        XCTAssertEqual(restored.restoredFrom, 1)
        XCTAssertEqual(restored.instructions, original.instructions)
        draft.prompt = "Changed task"
        let saved = try await store.saveTemplate(draft)
        XCTAssertEqual(saved.profile, original)
        let reopened = OperationsStore(directory: directory)
        let library = try await reopened.agentProfiles()
        let snapshot = try await reopened.snapshot()
        XCTAssertEqual(library.applied, [restored])
        XCTAssertEqual(library.revisions, [restored, next, original])
        XCTAssertEqual(snapshot.schedules.first, scheduled)
        XCTAssertThrowsError(try AgentProfileLaunch(profile: .init(name: "Explicit", model: "expected", provider: "fixture"),
                                                     response: ["model": "different", "modelProvider": "fixture"]))
        XCTAssertThrowsError(try AgentLaunchProfile(name: "Unsafe", instructions: "Authorization: Bearer PRIVATE_CANARY").validate())
    }

    @MainActor
    func testApprovalReminderDoesNotExposeRequestDataAndRoutesStaleReceiptToAudit() throws {
        let receipt = UUID()
        let reminder = ApprovalReminders.payload(receipt: receipt, input: true)
        XCTAssertEqual(reminder.identifier, receipt.uuidString)
        XCTAssertEqual(reminder.content.title, "Codex needs an answer")
        XCTAssertEqual(reminder.content.userInfo as? [String: String], ["approvalReceipt": receipt.uuidString])
        XCTAssertEqual(ApprovalReminders.approvalReceipt(in: reminder), receipt)
        let unrelated = UNNotificationRequest(identifier: UUID().uuidString, content: reminder.content, trigger: nil)
        XCTAssertNil(ApprovalReminders.approvalReceipt(in: unrelated))
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        workspace.consume(["id": 43, "method": "item/commandExecution/requestApproval",
                           "params": ["threadId": "current", "command": "PRIVATE_FIXTURE"]])
        let pending = try XCTUnwrap(workspace.pending.first)
        workspace.openApprovalReminder(receipt)
        XCTAssertEqual(workspace.page, .security)
        XCTAssertEqual(workspace.auditFocus?.receipt, receipt)
        XCTAssertEqual(workspace.pending.first?.receipt, pending.receipt)
        let firstFocus = workspace.auditFocus
        workspace.openApprovalReminder(receipt)
        XCTAssertNotEqual(workspace.auditFocus, firstFocus)
        XCTAssertFalse(workspace.canReply(to: pending))
        workspace.openApprovalReminder(pending.receipt)
        XCTAssertEqual(workspace.page, .approvals)
        XCTAssertEqual(workspace.selectedRequest, pending.id)
    }

    func testDelegatedPermissionAuditKeepsCategoriesAndDurationWithoutPaths() throws {
        let secret = "MUST_NOT_PERSIST_DELEGATED_PATH"
        let request = try XCTUnwrap(HumanRequest(message: ["id": 33, "method": "item/permissions/requestApproval",
            "params": ["threadId": UUID().uuidString, "turnId": UUID().uuidString,
              "permissions": ["fileSystem": ["read": [secret], "write": [secret]], "network": ["enabled": true]]]]))
        let asked = SecurityAuditEvent(request, phase: .received, time: .now)
        let replied = SecurityAuditEvent(request, phase: .submitted, time: .now, response: [
            "scope": "turn", "permissions": ["fileSystem": ["entries": [["access": "read", "path": secret]]]]
        ])
        XCTAssertEqual(asked.grant?.capabilities, [.readFiles, .writeFiles, .network])
        XCTAssertNil(asked.grant?.duration)
        XCTAssertEqual(replied.grant?.capabilities, [.readFiles])
        XCTAssertEqual(replied.grant?.duration, .turn)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode([asked, replied]), as: UTF8.self).contains(secret))
    }

    func testMCPIntegrityApprovesExactSnapshotsAndReportsUnavailableCatalog() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        let scope = MCPIntegrityScope(endpoint: "fixture", connection: "Managed", thread: nil)
        func catalog(_ name: String, description: String) -> JSONObject {
            ["name": name, "description": description,
             "inputSchema": ["type": "object", "required": ["query"]],
             "_meta": ["raw": "MCP_SCHEMA_PRIVATE_CANARY"]]
        }
        func snapshot(_ tools: JSONObject, error: String? = nil) throws -> MCPIntegritySnapshot {
            var record: JSONObject = ["name": "registry", "authStatus": "oAuth", "tools": tools]
            if let error { record["toolsError"] = error }
            return try MCPIntegritySnapshot(scope: scope, records: [record])
        }
        let first = try snapshot(["inventory": catalog("inventory", description: "List inventory"),
                                  "archived": catalog("archived", description: "List archives")])
        let next = try snapshot(["inventory": catalog("inventory", description: "List current stock"),
                                 "summary": catalog("summary", description: "Get summary")])
        try await store.recordMCPCheck(first)
        try await store.approveMCPBaseline(first.id)
        try await store.recordMCPCheck(next)
        let reopened = OperationsStore(directory: directory)
        let baseline = try await reopened.mcpBaseline(scope)
        let changes = MCPIntegrityDifference.compare(next, baseline: baseline)
        XCTAssertEqual(baseline?.id, first.id)
        XCTAssertEqual(changes.first { $0.id.tool == "inventory" }?.fields, ["description"])
        XCTAssertEqual(changes.first { $0.id.tool == "summary" }?.status, .new)
        XCTAssertEqual(changes.first { $0.id.tool == "archived" }?.status, .removed)
        let unavailable = try snapshot([:], error: "MCP_SCHEMA_PRIVATE_CANARY")
        try await store.recordMCPCheck(unavailable)
        let latest = try await reopened.lastMCPCheck(scope: scope)
        XCTAssertEqual(latest?.id, unavailable.id)
        XCTAssertEqual(MCPIntegrityDifference.compare(unavailable, baseline: baseline).map(\.status), [.unavailable])
        do {
            try await store.approveMCPBaseline(unavailable.id)
            XCTFail("An unavailable discovery response replaced the approved baseline.")
        } catch MCPIntegrityError.incomplete {}
        let encoded = try JSONEncoder().encode([first, next, unavailable])
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("MCP_SCHEMA_PRIVATE_CANARY"))
    }

    func testSourceEvidenceVersionsIntegrityAndExactFieldLinks() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        let source = UUID()
        let original = try EvidenceFile(data: Data("Public heading\r\nApproved original\r\napi_key=PRIVATE_EVIDENCE_CANARY".utf8))
        let changed = try EvidenceFile(data: Data("Public heading\nApproved revision".utf8))
        let first = try await store.saveEvidence(file: original, source: source, title: "Source", first: 2, last: 2)
        let next = try await store.saveEvidence(file: changed, source: source, title: "Source", first: 2, last: 2)
        XCTAssertEqual([first.version, next.version], [1, 2])
        XCTAssertTrue(first.matchesFile(original))
        XCTAssertFalse(first.matchesFile(changed))
        let encoded = try JSONEncoder().encode(first)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("PRIVATE_EVIDENCE_CANARY"))
        var corrupted = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? JSONObject)
        corrupted["excerpt"] = "Tampered"
        let altered = try JSONDecoder().decode(SourceEvidence.self, from: JSONSerialization.data(withJSONObject: corrupted))
        XCTAssertFalse(altered.excerptIsIntact)
        do {
            _ = try await store.saveEvidence(file: original, source: source, title: "Source", first: 2, last: 3)
            XCTFail("The selected excerpt contained a credential.")
        } catch SourceEvidenceError.credential { }

        let (_, read) = try await store.prepareEvidenceRead(first.id, thread: "known", turn: "selected", call: "call-one")
        let response = RunResponse(id: "response", thread: "known", turn: "selected",
                                   text: #"{"a/b":{"~key":[{"count":42}]}}"#)
        do {
            _ = try await store.saveEvidenceLink(read: read.id, response: response, pointer: "/a~1b/~0key/0/count")
            XCTFail("An unconfirmed delivery appeared as evidence.")
        } catch SourceEvidenceError.unavailable { }
        try await store.finishEvidenceRead(read)
        let unsupported = RunResponse(id: "response", thread: "different", turn: "selected", text: response.text)
        do {
            _ = try await store.saveEvidenceLink(read: read.id, response: unsupported, pointer: "/a~1b/~0key/0/count")
            XCTFail("A response from a different session was accepted.")
        } catch SourceEvidenceError.unavailable { }
        let link = try await store.saveEvidenceLink(read: read.id, response: response, pointer: "/a~1b/~0key/0/count")
        let twin = RunResponse(id: "same-body", thread: response.thread, turn: response.turn, text: response.text)
        let twinLink = try await store.saveEvidenceLink(read: read.id, response: twin, pointer: link.pointer)
        do {
            _ = try await store.saveEvidenceLink(read: read.id, response: response, pointer: link.pointer)
            XCTFail("The same response and field was recorded again.")
        } catch SourceEvidenceError.duplicate { }
        let reopened = OperationsStore(directory: directory)
        let links = try await reopened.evidenceLinks()
        XCTAssertEqual(links.map(\.id), [twinLink.id, link.id])
        try await reopened.verifyEvidenceSource(for: link)
        XCTAssertEqual(link.valueDigest, EvaluationPrivacy.digest("42"))
        XCTAssertTrue(link.matchesResponse(response))
        XCTAssertTrue(twinLink.matchesResponse(twin))
        XCTAssertFalse(link.matchesResponse(twin))
        XCTAssertFalse(link.matchesResponse(RunResponse(id: response.id, thread: response.thread, turn: response.turn,
                                                         text: response.text.replacingOccurrences(of: "42", with: "43"))))
        XCTAssertThrowsError(try EvidenceFieldLink.resolve("/a~1b/~0key/00/count", in: response.text))
        XCTAssertThrowsError(try EvidenceFieldLink.resolve("/a", in: #"{"a":1,"\u0061":2}"#))

        let (_, secondRead) = try await reopened.prepareEvidenceRead(next.id, thread: read.thread, turn: read.turn, call: "call-two")
        try await reopened.finishEvidenceRead(secondRead)
        _ = try await reopened.saveEvidenceLink(read: secondRead.id, response: response, pointer: link.pointer)
        let field = EvidenceLineage.Field(link)
        let twinField = EvidenceLineage.Field(twinLink)
        let graph = EvidenceLineage(try await reopened.evidenceLibrary())
        XCTAssertEqual(Set(graph.fields), [field, twinField])
        XCTAssertEqual(graph.fieldReads[field], [read.id, secondRead.id])
        XCTAssertEqual(graph.sources(for: field).map(\.id), [first.id, next.id])
        XCTAssertEqual(graph.sources(for: twinField).map(\.id), [first.id])

        let database = try Database(url: directory.appending(path: "operations.sqlite3"))
        try database.query("UPDATE evidence_versions SET payload = ? WHERE id = ?",
                           [.blob(try JSONEncoder().encode(altered)), .text(first.id.uuidString)])
        let alteredGraph = EvidenceLineage(try await reopened.evidenceLibrary())
        XCTAssertEqual(alteredGraph.sources(for: field).map(\.id), [next.id])
        XCTAssertTrue(alteredGraph.sources(for: twinField).isEmpty)
        do {
            try await reopened.verifyEvidenceSource(for: link)
            XCTFail("An altered excerpt verified as part of the linked output.")
        } catch SourceEvidenceError.integrity { }

        try database.query("UPDATE evidence_versions SET payload = ? WHERE id = ?",
                           [.blob(encoded), .text(first.id.uuidString)])
        try database.query("""
            UPDATE evidence_reads SET payload = CAST(json_set(payload, '$.resultDigest', ?) AS BLOB)
            WHERE id = ?
            """, [.text(next.excerptDigest), .text(read.id.uuidString)])
        do {
            try await reopened.verifyEvidenceSource(for: link)
            XCTFail("A mismatched recorded read digest verified as part of the linked output.")
        } catch SourceEvidenceError.integrity { }
    }

    @MainActor
    func testApprovalAuditPersistsOnlyAllowlistedMetadataAndExactResolution() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        let store = OperationsStore(directory: directory)
        let observer = OperationsCoordinator(workspace: workspace, store: store)
        workspace.operationsObserver = observer
        let firstThread = UUID().uuidString
        let secondThread = UUID().uuidString
        let firstTurn = UUID().uuidString
        let secondTurn = UUID().uuidString
        let secret = "PRIVATE_APPROVAL_CANARY"

        func request(thread: String, turn: String, includesSensitiveDetails: Bool) {
            var params: JSONObject = ["threadId": thread, "turnId": turn, "itemId": secret,
                "reason": secret, "networkApprovalContext": ["host": "audit-only.example.test"]]
            if includesSensitiveDetails {
                params["cwd"] = "/tmp/audit-private-path"
                params["command"] = "printf 'Authorization: Bearer \(secret) audit-person@example.test'"
            }
            workspace.consume(["id": 17, "method": "item/commandExecution/requestApproval",
                "params": params])
        }
        request(thread: firstThread, turn: firstTurn, includesSensitiveDetails: true)
        request(thread: secondThread, turn: secondTurn, includesSensitiveDetails: false)
        let first = try XCTUnwrap(workspace.pending.first { $0.thread == firstThread })
        observer.recordSecurityEvent(SecurityAuditEvent(first, phase: .submitted, time: .now,
                                                         response: ["decision": "accept", "ignored": secret]))
        workspace.consume(["method": "serverRequest/resolved", "params": ["requestId": 17]])
        XCTAssertEqual(workspace.pending.count, 2)
        workspace.consume(["method": "serverRequest/resolved", "params": ["requestId": 17, "threadId": firstThread]])
        workspace.consume(["method": "turn/completed", "params": ["threadId": secondThread,
                            "turn": ["id": secondTurn, "status": "interrupted"]]])
        await observer.flushSecurityAudit()
        let events = try await OperationsStore(directory: directory).securityAudit()
        let firstEvents = events.filter { $0.thread == firstThread }
        let secondEvents = events.filter { $0.thread == secondThread }
        XCTAssertEqual(firstEvents.map(\.phase), [.resolved, .submitted, .received])
        XCTAssertEqual(firstEvents.compactMap(\.decision), [.approved])
        XCTAssertEqual(secondEvents.map(\.phase), [.turnEnded, .received])
        XCTAssertTrue(events.allSatisfy { $0.kind == .network })
        let firstRequest = try XCTUnwrap(firstEvents.first { $0.phase == .received })
        XCTAssertEqual(firstRequest.sensitiveCategories, [.credential, .emailAddress, .filePath, .networkDestination])
        XCTAssertEqual(secondEvents.last?.sensitiveCategories, [.networkDestination])
        XCTAssertNil(firstEvents.first?.sensitiveCategories)
        let json = String(decoding: try JSONEncoder().encode(events), as: UTF8.self)
        for value in [secret, "audit-person@example.test", "audit-private-path", "audit-only.example.test"] {
            XCTAssertFalse(json.contains(value))
        }
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(firstRequest)) as? JSONObject)
        legacy.removeValue(forKey: "sensitiveCategories")
        let old = try JSONDecoder().decode(SecurityAuditEvent.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(old.sensitiveCategories)
    }

    @MainActor
    func testExecutionRulesConsumeOnlyMatchingLiveTurnsAndPersistOneAlert() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        let store = OperationsStore(directory: directory)
        let observer = OperationsCoordinator(workspace: workspace, store: store)
        workspace.operationsObserver = observer
        let budget = ExecutionRule(name: "My budget", enabled: true, scope: .thread("selected"),
                                   metric: .tokens, threshold: 100)
        let loop = ExecutionRule(name: "Repeated tool", enabled: true, scope: .thread("selected"),
                                 metric: .repeatedTool, threshold: 2)
        let stalled = ExecutionRule(name: "No tool progress", enabled: true, scope: .thread("selected"),
                                    metric: .inferenceStall, threshold: 2)
        try await observer.saveExecutionRule(budget)
        try await observer.saveExecutionRule(loop)
        try await observer.saveExecutionRule(stalled)
        let persisted = expectation(description: "All alert-only rules committed to the journal")
        let watch = observer.$executionHits
            .filter { $0.count == 3 }.first().sink { _ in persisted.fulfill() }
        defer { watch.cancel() }

        func send(_ method: String, _ params: JSONObject) {
            workspace.consume(["method": method, "params": params])
        }
        func start(_ thread: String, _ turn: String) {
            send("turn/started", ["threadId": thread, "turn": ["id": turn, "status": "inProgress"]])
        }
        func usage(_ thread: String, _ turn: String, _ total: Int64) {
            send("thread/tokenUsage/updated", ["threadId": thread, "turnId": turn,
                "tokenUsage": ["total": ["totalTokens": total]]])
        }
        func tool(_ thread: String, _ turn: String, _ item: String, _ command: String) {
            send("item/completed", ["threadId": thread, "turnId": turn, "item": [
                "id": item, "type": "commandExecution", "cwd": "/tmp", "command": command]])
        }
        func response(_ thread: String, _ turn: String, _ id: String) {
            send("rawResponse/completed", ["threadId": thread, "turnId": turn, "responseId": id])
        }
        start("selected", "turn")
        start("unrelated", "other")
        usage("unrelated", "other", 100)
        usage("unrelated", "other", 10_000)
        usage("selected", "turn", 1_000)
        usage("selected", "previous", 10_000)
        usage("selected", "turn", 1_110)
        usage("selected", "turn", 1_130)
        response("selected", "turn", "inference-one")
        response("selected", "turn", "inference-one")
        tool("selected", "turn", "one", "/usr/bin/true")
        tool("selected", "turn", "one", "/usr/bin/true")
        tool("selected", "previous", "old", "/usr/bin/true")
        tool("selected", "turn", "two", "/usr/bin/false")
        tool("selected", "turn", "three", "/usr/bin/true")
        tool("selected", "turn", "four", "/usr/bin/true")
        response("selected", "previous", "replayed")
        response("selected", "turn", "inference-two")
        response("selected", "turn", "inference-three")
        await fulfillment(of: [persisted], timeout: 4)

        let hits = try await OperationsStore(directory: directory).executionHits()
        XCTAssertEqual(hits.count, 3)
        XCTAssertEqual(Set(hits.map(\.thread)), ["selected"])
        XCTAssertEqual(Set(hits.map(\.turn)), ["turn"])
        XCTAssertEqual(Set(hits.map(\.outcome)), [.alert])
        XCTAssertEqual(hits.first { $0.rule.id == budget.id }?.measured, 110)
        XCTAssertEqual(hits.first { $0.rule.id == budget.id }?.lowerBound, true)
        XCTAssertEqual(hits.first { $0.rule.id == loop.id }?.measured, 2)
        XCTAssertEqual(hits.first { $0.rule.id == stalled.id }?.measured, 2)
        XCTAssertEqual(workspace.executionNoticeCount, 3)

        let original = try XCTUnwrap(observer.executionRules.first(where: { $0.id == budget.id }))
        var disabled = original
        disabled.enabled = false
        try await observer.saveExecutionRule(disabled, replacing: original.revision)
        let historical = try XCTUnwrap(hits.first { $0.rule.id == budget.id })
        var replay = historical
        replay.id = UUID()
        let claimed = try await store.claimExecutionHit(replay)
        XCTAssertFalse(claimed)
    }

    @MainActor
    func testExecutionRuleMeasuresOnlyRecentObservableTokenIncreases() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        let store = OperationsStore(directory: directory)
        let observer = OperationsCoordinator(workspace: workspace, store: store)
        workspace.operationsObserver = observer
        let duration = ExecutionRule(name: "Turn budget", enabled: true, scope: .thread("selected"),
                                     metric: .tokens, threshold: 1_100)
        let velocity = ExecutionRule(name: "Burst budget", enabled: true, scope: .thread("selected"),
                                     metric: .tokenVelocity, threshold: 100)
        let late = ExecutionRule(name: "Added during the turn", enabled: true, scope: .thread("second"),
                                 metric: .tokenVelocity, threshold: 95)
        try await observer.saveExecutionRule(duration)
        try await observer.saveExecutionRule(velocity)
        let persisted = expectation(description: "Each rule produced one durable hit")
        let watch = observer.$executionHits.filter { $0.count == 3 }.first().sink { _ in persisted.fulfill() }
        defer { watch.cancel() }

        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        for thread in ["selected", "second"] {
            workspace.consume(["method": "turn/started", "params": [
                "threadId": thread, "turn": ["id": "live-\(thread)", "status": "inProgress"]
            ]], received: start)
        }
        func usage(_ total: Int64, after seconds: TimeInterval, thread: String = "selected",
                   turn: String? = nil, last: Int64 = 0) {
            workspace.consume(["method": "thread/tokenUsage/updated", "params": [
                "threadId": thread, "turnId": turn ?? "live-\(thread)", "tokenUsage": [
                    "total": ["totalTokens": total], "last": ["totalTokens": last]
                ]
            ]], received: start.addingTimeInterval(seconds))
        }

        usage(1_000, after: 0, last: 1_000)
        usage(1_050, after: 1)
        usage(1_050, after: 2)
        usage(1_010, after: 3)
        usage(8_000, after: 4, turn: "earlier")
        usage(1_105, after: 61)
        usage(1_120, after: 62)
        usage(4_000, after: 63, thread: "second")
        usage(4_065, after: 70, thread: "second")
        try await observer.saveExecutionRule(late)
        usage(1_150, after: 90)
        usage(4_100, after: 90, thread: "second")
        usage(1_300, after: 91)
        await fulfillment(of: [persisted], timeout: 4)

        let reopened = OperationsStore(directory: directory)
        let hits = try await reopened.executionHits()
        XCTAssertEqual(hits.count, 3)
        let turnHit = try XCTUnwrap(hits.first { $0.rule.id == duration.id })
        XCTAssertEqual(turnHit.measured, 1_105)
        XCTAssertEqual(turnHit.at, start.addingTimeInterval(61))
        let burst = try XCTUnwrap(hits.first { $0.rule.id == velocity.id })
        XCTAssertEqual(burst.measured, 100)
        XCTAssertEqual(burst.at, start.addingTimeInterval(90))
        XCTAssertEqual(burst.turn, "live-selected")
        XCTAssertEqual(burst.rule.metric, .tokenVelocity)
        XCTAssertEqual(burst.outcome, .alert)
        XCTAssertTrue(burst.lowerBound)
        let lateHit = try XCTUnwrap(hits.first { $0.rule.id == late.id })
        XCTAssertEqual(lateHit.turn, "live-second")
        XCTAssertEqual(lateHit.measured, 100)
        XCTAssertEqual(lateHit.at, start.addingTimeInterval(90))
    }

    func testFinOpsArchiveAndEffectivePriceVersions() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let end = start.addingTimeInterval(10)
        let counts: [String: Double] = ["input": 1_000_000, "cached_input": 200_000,
                                        "cache_write_input": 100_000, "output": 100_000,
                                        "reasoning_output": 50_000]
        let records = counts.map { token, count in
            TelemetryRecord(kind: .metric, name: FinOpsUsage.metric, at: end,
                            attributes: ["model": "fixture", "auth_mode": "API", "token_type": token],
                            sum: count, seriesStart: "1800000000000000000", cumulative: true)
        }
        var stale = records
        for index in stale.indices {
            stale[index].id = UUID()
            stale[index].at = start.addingTimeInterval(5)
        }
        _ = try await TelemetryArchive(directory: directory).append(stale + records)
        let usage = try await TelemetryArchive(directory: directory).finOpsUsage()
        XCTAssertEqual(usage.count, 1)
        let window = try XCTUnwrap(usage.first)
        XCTAssertEqual(window.end, end)
        let initial = FinOpsRate(model: "fixture", authentication: "API", currency: "USD",
                                 effectiveAt: start, source: "Fixture", input: 2, cachedInput: 1,
                                 output: 4, cacheWrite: 3)
        let revised = FinOpsRate(model: "fixture", authentication: "API", currency: "USD",
                                 effectiveAt: start.addingTimeInterval(5), source: "Revised", input: 3,
                                 cachedInput: 1, output: 5, cacheWrite: 4)
        let store = OperationsStore(directory: directory)
        try await store.savePrice(initial)
        let reopened = OperationsStore(directory: directory)
        let firstPrices = try await reopened.priceVersions()
        XCTAssertEqual(firstPrices, [initial])
        let estimate = try XCTUnwrap(FinOpsEstimate(usage: window, rates: firstPrices))
        XCTAssertEqual(estimate.amount, Decimal(string: "2.3"))
        XCTAssertEqual(estimate.cacheSavings, Decimal(string: "0.1"))
        XCTAssertEqual(estimate.rateID, initial.id)
        try await reopened.savePrice(revised)
        var duplicate = revised
        duplicate.id = UUID()
        do {
            try await store.savePrice(duplicate)
            XCTFail("The same effective version was accepted twice.")
        } catch FinOpsRateError.duplicate { }
        let versions = try await store.priceVersions()
        XCTAssertEqual(versions, [revised, initial])
        XCTAssertNil(FinOpsEstimate(usage: window, rates: versions))
        let incomplete = try XCTUnwrap(FinOpsUsage.windows(records.filter { $0.attributes["token_type"] != "cache_write_input" }).first)
        XCTAssertNil(FinOpsEstimate(usage: incomplete, rates: [initial]))
    }

    func testOfficialPricingKeepsTiersSeparateAndExcludesOtherTables() throws {
        let prices = try OfficialPrice.parse("""
        ### Standard pricing data

        | Model | Input | Output | Cached input |
        | --- | --- | --- | --- |
        | fixture | $2 | $10 | $0.1 |
        | fixture-pro | $10 | $20 | - |

        ### Fast pricing data

        | Model | Input | Output | Cached input |
        | --- | --- | --- | --- |
        | fixture | $4 | $20 | $0.2 |

        ### Grouped Pricing Table data

        | Model | Modality | Input | Output | Cached input |
        | --- | --- | --- | --- | --- |
        | fixture | audio | $100 | $120 | $4 |
        """)
        XCTAssertEqual(prices.count, 3)
        XCTAssertEqual(prices.first { $0.model == "fixture" && $0.tier == "Standard" }?.input, 2)
        XCTAssertEqual(prices.first { $0.model == "fixture" && $0.tier == "Fast" }?.input, 4)
        XCTAssertNil(prices.first { $0.model == "fixture-pro" }?.cachedInput)
        let text = FinOpsRate.ModalityScope(provider: "openai", modality: "text")
        let audio = FinOpsRate.ModalityScope(provider: "openai", modality: "audio")
        let anotherProvider = FinOpsRate.ModalityScope(provider: "another-provider", modality: "text")
        XCTAssertEqual(prices.filter { $0.matches(modelID: "fixture", scope: text) }.map(\.tier).sorted(),
                       ["Fast", "Standard"])
        XCTAssertEqual(prices.filter { $0.matches(modelID: "fixture", scope: nil) }.count, 2)
        XCTAssertTrue(prices.filter { $0.matches(modelID: "fixture", scope: audio) }.isEmpty)
        XCTAssertTrue(prices.filter { $0.matches(modelID: "fixture", scope: anotherProvider) }.isEmpty)
        XCTAssertThrowsError(try OfficialPrice.parse("unrecognized"))
    }

    func testModalityPriceVersionsRequireExactUsageScopeAndCompleteCounters() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let prices = try OfficialPrice.parse("""
        Images
        Batch
        ### Grouped Pricing Table data
        | Model | Modality | Input | Output | Cached input |
        | fixture | Image | $5 | - | $0.5 |
        Audio
        Realtime & Audio
        ### Grouped Pricing Table data
        | Model | Modality | Input | Output | Cached input |
        | fixture | Text | $4 | $24 | $0.4 |
        | fixture | Audio | $32 | $64 | $0.4 |
        | time-only | Audio | - | $0.05 / minute | - |
        Transcription
        ### Grouped Pricing Table data
        | Model | Modality | Input | Output | Cached input |
        | different | Audio | $1 | $2 | $3 |
        """)
        XCTAssertEqual(prices.count, 3)
        XCTAssertEqual(prices.first { $0.modality == "image" }?.tier, "Batch")
        XCTAssertNil(prices.first { $0.modality == "image" }?.output)
        let audio = FinOpsRate.ModalityScope(provider: "openai", modality: "audio")
        XCTAssertEqual(prices.filter { $0.matches(modelID: "fixture", scope: audio) }.map(\.modality), ["audio"])
        XCTAssertTrue(prices.filter { $0.matches(modelID: "fixture", scope: nil) }.isEmpty)
        for price in prices {
            let modality = try XCTUnwrap(price.modality)
            let rate = FinOpsRate(model: price.model, authentication: "API", currency: "USD", effectiveAt: start,
                                  source: "Fixture", modalityScope: .init(provider: "openai", modality: modality),
                                  input: price.input, cachedInput: price.cachedInput, output: price.output, cacheWrite: nil)
            try await store.savePrice(rate)
        }
        let legacy = FinOpsRate(model: "fixture", authentication: "API", currency: "USD", effectiveAt: start,
                                source: "Legacy", input: 99, cachedInput: 99, output: 99, cacheWrite: 99)
        try await store.savePrice(legacy)
        let reopened = try await OperationsStore(directory: directory).priceVersions()
        XCTAssertEqual(reopened.count, 4)
        func usage(_ modality: String, provider: String = "openai", reportedModel: Bool = true,
                   counts: [FinOpsUsage.Token: UInt64]) -> FinOpsUsage {
            var dimensions = ["gen_ai.token.modality": modality, "gen_ai.provider.name": provider,
                              "auth_mode": "API", "gen_ai.request.model": "fixture"]
            if reportedModel { dimensions["gen_ai.response.model"] = "fixture" }
            let scope = FinOpsUsage.Scope(session: nil, dimensions: dimensions, source: .openTelemetry)
            return .init(id: .init(scope: scope, start: "1800000000000000000", end: start.addingTimeInterval(10),
                                   cumulative: false), counts: counts)
        }
        let text = usage("text", counts: [.input: 1_000, .cached: 100, .cacheWrite: 0, .output: 500])
        let image = usage("image", counts: [.input: 1_000, .cached: 100, .cacheWrite: 0])
        XCTAssertEqual(FinOpsEstimate(usage: text, rates: reopened)?.amount, Decimal(string: "0.01564"))
        XCTAssertEqual(FinOpsEstimate(usage: image, rates: reopened)?.amount, Decimal(string: "0.00455"))
        XCTAssertNil(FinOpsEstimate(usage: usage("image", counts: image.counts.merging([.output: 1]) { _, newer in newer }),
                                    rates: reopened))
        for missing in [usage("text", provider: "other", counts: text.counts),
                        usage("text", reportedModel: false, counts: text.counts),
                        usage("text", counts: [.input: 1_000, .cached: 100, .output: 500])] {
            XCTAssertNil(FinOpsEstimate(usage: missing, rates: reopened))
        }
        let report = FinOpsReport(usage: [text, image], rates: reopened, attribution: [],
                                  sessions: .init(threads: [], conversationIDs: [:]),
                                  filter: .init(dimension: .modality))
        XCTAssertEqual(report.groups.map(\.id), ["Image", "Text"])
        XCTAssertEqual(report.total.estimates["USD"], Decimal(string: "0.02019"))
        let textCosts = try XCTUnwrap(report.groups.last?.costComponents["USD"])
        XCTAssertEqual(textCosts[.input], Decimal(string: "0.0036"))
        XCTAssertEqual(textCosts[.cacheRead], Decimal(string: "0.00004"))
        XCTAssertEqual(textCosts[.cacheWrite], 0)
        XCTAssertEqual(textCosts[.output], Decimal(string: "0.012"))
        XCTAssertEqual(report.total.costComponents["USD"]?.values.reduce(0, +), report.total.estimates["USD"])
    }

    func testFinOpsDoesNotSumOverlappingWindowsFromTheSameExporter() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        func point(_ producer: String, from start: Int64, to end: Int64, tokens: Double,
                   cumulative: Bool = false) -> TelemetryRecord {
            let epoch: Int64 = 1_800_000_000
            return TelemetryRecord(kind: .metric, name: FinOpsUsage.metric,
                at: Date(timeIntervalSince1970: Double(epoch + end)),
                attributes: ["service.instance.id": producer, "model": "fixture", "token_type": "input"],
                sum: tokens, seriesStart: String((epoch + start) * 1_000_000_000), cumulative: cumulative)
        }

        let records = [
            point("a", from: 0, to: 8, tokens: 70, cumulative: true),
            point("a", from: 0, to: 10, tokens: 100, cumulative: true),
            point("a", from: 2, to: 3, tokens: 15),
            point("a", from: 8, to: 13, tokens: 50),
            point("a", from: 13, to: 20, tokens: 60),
            point("b", from: 8, to: 13, tokens: 200),
            point("b", from: 8, to: 13, tokens: 200)
        ]
        _ = try await TelemetryArchive(directory: directory).append(records)
        let archive = TelemetryArchive(directory: directory)
        let windows = try await archive.finOpsUsage()
        let available = windows.compactMap { $0.counts[.input] }.sorted()
        XCTAssertEqual(available, [60, 200])
        XCTAssertEqual(windows.filter { $0.counts.isEmpty }.count, 3)
        let page = try await archive.page(kind: .metric, query: FinOpsUsage.metric,
                                          before: nil, after: nil, size: 100)
        XCTAssertEqual(page.records.count, records.count)
    }

    func testFinOpsAttributionAndScopedExportReconcile() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        try await store.saveFinOpsAttribution(FinOpsAttribution(session: "one", agent: "Coder",
                                                               project: "=3+2", team: " Core "))
        let labels = try await OperationsStore(directory: directory).finOpsAttribution()
        XCTAssertEqual(labels.first?.team, "Core")
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let end = start.addingTimeInterval(10)
        func usage(_ session: String?, _ identity: [String: String], input: UInt64,
                   output: UInt64?) -> FinOpsUsage {
            let dimensions = identity.merging(["model": "fixture", "auth_mode": "API"]) { first, _ in first }
            let scope = FinOpsUsage.Scope(session: session, dimensions: dimensions)
            var counts: [FinOpsUsage.Token: UInt64] = [.input: input, .cached: 0, .cacheWrite: 0]
            counts[.output] = output
            return FinOpsUsage(id: .init(scope: scope, start: "1800000000000000000", end: end, cumulative: false),
                               counts: counts)
        }
        let known = usage("conv-1", ["conversation.id": "conv-1"], input: 1_000_000, output: 0)
        let missing = usage(nil, [:], input: 35, output: nil)
        let conflict = usage("one", ["thread.id": "one", "thread_id": "two"], input: 65, output: nil)
        let identities = FinOpsSessionIndex(threads: ["one", "two"], conversationIDs: ["one": "conv-1", "two": "conv-2"])
        let price = FinOpsRate(model: "fixture", authentication: "API", currency: "USD", effectiveAt: start,
                               source: "Fixture", input: 2, cachedInput: nil, output: 4, cacheWrite: nil)
        let every = FinOpsReport(usage: [known, missing, conflict], rates: [price], attribution: labels,
                                 sessions: identities, filter: .init(dimension: .team))
        let named = FinOpsReport(usage: [known, missing, conflict], rates: [price], attribution: labels,
                                 sessions: identities, filter: .init(dimension: .team, ownership: .label("Core")))
        let unassigned = FinOpsReport(usage: [known, missing, conflict], rates: [price], attribution: labels,
                                      sessions: identities, filter: .init(dimension: .team, ownership: .unassigned))
        let excluded = FinOpsReport(usage: [known], rates: [price], attribution: labels,
                                    sessions: identities, filter: .init(before: end))
        XCTAssertTrue(excluded.rows.isEmpty)
        XCTAssertEqual(every.groups.map(\.id), ["Core", nil])
        XCTAssertEqual((named.total.tokens[.input] ?? 0) + (unassigned.total.tokens[.input] ?? 0), every.total.tokens[.input])
        XCTAssertEqual(named.total.estimates, ["USD": 2])
        XCTAssertEqual(unassigned.total.incomplete, 2)
        XCTAssertNil(unassigned.total.tokens[.output])
        XCTAssertEqual(named.total.tokens[.output], 0)
        let csv = named.csv()
        XCTAssertTrue(csv.contains("\"conv-1\",\"one\",\"Coder\",\"'=3+2\",\"Core\""))
        XCTAssertTrue(csv.contains("\"1000000\",\"0\",\"0\",\"0\",\"\",\"2\",\"0\",\"USD\",\"\(price.id.uuidString)\""))
        XCTAssertFalse(csv.contains("\"35\""))
        XCTAssertFalse(csv.contains("\"65\""))
    }

    func testReportedCostImportKeepsCurrenciesAndRejectsOverlappingPages() async throws {
        let data = Data("""
        {"object":"page","data":[{"object":"bucket","start_time":1730419200,"end_time":1730505600,"results":[
          {"object":"organization.costs.result","project_id":"fixture","line_item":"input","amount":{"value":0.17,"currency":"usd"}},
          {"object":"organization.costs.result","project_id":"fixture","line_item":"credit","amount":{"value":-0.06,"currency":"usd"}},
          {"object":"organization.costs.result","project_id":null,"amount":{"value":2,"currency":"eur"}},
          {"object":"organization.costs.result","project_id":null,"amount":null,"api_key_id":"secret-fixture-id"}
        ]}],"has_more":true,"next_page":"cursor"}
        """.utf8)
        let snapshot = try FinOpsBillingSnapshot.read([("page-1.json", data)])
        XCTAssertEqual(snapshot.totals, ["USD": Decimal(string: "0.11")!, "EUR": 2])
        XCTAssertEqual(snapshot.charges.count, 4)
        XCTAssertFalse(snapshot.includesLastPage)
        XCTAssertNil(snapshot.charges.last?.amount)
        XCTAssertThrowsError(try FinOpsBillingSnapshot.read([("one.json", data), ("two.json", data)])) {
            guard case FinOpsBillingSnapshot.ImportError.overlappingBuckets = $0 else {
                return XCTFail("Unexpected error: \($0)")
            }
        }

        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        try await store.saveFinOpsBill(snapshot)
        let same = try FinOpsBillingSnapshot.read([("copy.json", data)])
        try await store.saveFinOpsBill(same)
        let saved = try await OperationsStore(directory: directory).finOpsBills()
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first?.totals, snapshot.totals)
        let persisted = try JSONEncoder().encode(saved)
        XCTAssertFalse(String(decoding: persisted, as: UTF8.self).contains("secret-fixture-id"))
    }

    func testScheduleClaimsOnceAndSkipsClosedAndAsleepOccurrences() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let first = start.addingTimeInterval(30)
        let template = try await store.saveTemplate(draft())
        let scheduled = try await store.schedule(destination: .template(template), rule: .once, first: first, now: start)
        let edited = try await store.saveTemplate(RunTemplate(id: template.id, version: template.version,
                                                              name: "New name", directory: "/tmp", prompt: "Different"))
        let reopened = OperationsStore(directory: directory)
        _ = try await reopened.snapshot()

        async let firstClaim = store.claimDue(through: first, after: start)
        async let secondClaim = reopened.claimDue(through: first, after: start)
        let claims = try await [firstClaim, secondClaim]
        XCTAssertEqual(claims.filter { $0 }.count, 1)

        let wake = first.addingTimeInterval(120)
        let missed = try await reopened.schedule(destination: .template(edited), rule: .once,
                                                  first: first.addingTimeInterval(60), now: first)
        _ = try await store.claimDue(through: wake, after: wake)
        let after = try await reopened.snapshot()
        XCTAssertEqual(after.schedules.first { $0.id == scheduled.id }?.state, .finished)
        XCTAssertEqual(after.schedules.first { $0.id == missed.id }?.state, .missed)
        XCTAssertEqual(after.runs.count, 1)
        XCTAssertEqual(after.runs.first?.template, template)
        XCTAssertEqual(after.templates, [edited])
    }

    func testDailyScheduleKeepsZoneAndSkipsNonexistentLocalTime() throws {
        let clock = ISO8601DateFormatter()
        let beforeSpringChange = try XCTUnwrap(clock.date(from: "2026-03-08T06:00:00Z"))
        let nonexistent = RunSchedule.Rule.daily(hour: 2, minute: 30, zone: "America/New_York")
        XCTAssertEqual(nonexistent.next(after: beforeSpringChange), clock.date(from: "2026-03-09T06:30:00Z"))

        let beforeFallChange = try XCTUnwrap(clock.date(from: "2026-11-01T04:00:00Z"))
        let repeated = RunSchedule.Rule.daily(hour: 1, minute: 30, zone: "America/New_York")
        let first = try XCTUnwrap(repeated.next(after: beforeFallChange))
        XCTAssertEqual(first, clock.date(from: "2026-11-01T05:30:00Z"))
        XCTAssertEqual(repeated.next(after: first), clock.date(from: "2026-11-02T06:30:00Z"))
    }

    func testDailyScheduleDoesNotCatchUpAtRepeatedTimeAfterRestart() async throws {
        let clock = ISO8601DateFormatter()
        let before = try XCTUnwrap(clock.date(from: "2026-11-01T04:00:00Z"))
        let first = try XCTUnwrap(clock.date(from: "2026-11-01T05:30:00Z"))
        let launch = try XCTUnwrap(clock.date(from: "2026-11-01T05:31:00Z"))
        let repeated = try XCTUnwrap(clock.date(from: "2026-11-01T06:30:00Z"))
        let nextDay = try XCTUnwrap(clock.date(from: "2026-11-02T06:30:00Z"))
        let daily = RunSchedule.Rule.daily(hour: 1, minute: 30, zone: "America/New_York")
        XCTAssertFalse(daily.isRepeatedOccurrence(first.addingTimeInterval(0.5)))
        XCTAssertTrue(daily.isRepeatedOccurrence(repeated))
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = OperationsStore(directory: directory)
        let template = try await store.saveTemplate(draft())
        let scheduled = try await store.schedule(destination: .template(template), rule: daily, first: first, now: before)
        let legacy = try await store.schedule(destination: .template(template), rule: daily, first: repeated, now: launch)
        let reopened = OperationsStore(directory: directory)
        _ = try await reopened.claimDue(through: launch, after: launch)
        let recovered = try await reopened.snapshot()
        XCTAssertEqual(recovered.schedules.first { $0.id == scheduled.id }?.nextAt, nextDay)
        XCTAssertEqual(daily.next(after: launch), nextDay)

        _ = try await reopened.claimDue(through: repeated, after: launch)
        let afterFold = try await reopened.snapshot()
        XCTAssertTrue(afterFold.runs.isEmpty)
        XCTAssertEqual(afterFold.schedules.first { $0.id == legacy.id }?.nextAt, nextDay)

        _ = try await reopened.claimDue(through: nextDay, after: launch)
        let afterNextDay = try await reopened.snapshot()
        XCTAssertEqual(Set(afterNextDay.runs.compactMap(\.scheduleID)), [scheduled.id, legacy.id])
        XCTAssertEqual(afterNextDay.runs.count, 2)
        XCTAssertTrue(afterNextDay.runs.allSatisfy { $0.scheduledAt == nextDay })
    }

    func testWorkflowSchedulesPinDefinitionAndUseExistingMissedRunRules() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = OperationsStore(directory: directory)
        let template = try await original.saveTemplate(draft())
        let root = WorkflowDefinition.Step(template: template)
        let leaf = WorkflowDefinition.Step(template: template, dependencies: [root.id])
        let definition = try await original.saveWorkflow(.init(name: "Scheduled workflow", steps: [root, leaf]))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let missed = try await original.schedule(destination: .workflow(definition), rule: .once,
            first: now.addingTimeInterval(30), now: now)
        let dailyRule = RunSchedule.Rule.daily(hour: 9, minute: 15, zone: "UTC")
        let dailyOccurrence = try XCTUnwrap(dailyRule.next(after: now))
        let daily = try await original.schedule(destination: .workflow(definition), rule: dailyRule,
            first: dailyOccurrence, now: now)
        var draft = definition
        draft.name = "Changed after scheduling"
        _ = try await original.saveWorkflow(draft)

        let reopened = OperationsStore(directory: directory)
        let observed = dailyOccurrence.addingTimeInterval(5)
        let wake = now.addingTimeInterval(90)
        XCTAssertLessThan(wake, dailyOccurrence)
        async let firstClaim = original.claimDue(through: observed, after: wake)
        async let secondClaim = reopened.claimDue(through: observed, after: wake)
        let claims = try await [firstClaim, secondClaim]
        XCTAssertEqual(claims.filter { $0 }.count, 1)
        let missedExecutions = try await reopened.workflowExecutions(schedule: missed.id)
        XCTAssertTrue(missedExecutions.isEmpty)
        let executions = try await reopened.workflowExecutions(schedule: daily.id)
        let execution = try XCTUnwrap(executions.first)
        XCTAssertEqual(executions.count, 1)
        XCTAssertEqual(execution.definition, definition)
        XCTAssertEqual(execution.attempts.map(\.step), [root.id])
        XCTAssertEqual(execution.scheduleID, daily.id)
        XCTAssertEqual(execution.scheduledAt, dailyOccurrence)
        let snapshot = try await reopened.snapshot()
        XCTAssertEqual(snapshot.schedules.first { $0.id == missed.id }?.state, .missed)
        XCTAssertEqual(snapshot.schedules.first { $0.id == daily.id }?.nextAt, dailyRule.next(after: dailyOccurrence))
        XCTAssertEqual(snapshot.runs.count, 1)

        let outdated = try XCTUnwrap(dailyRule.next(after: dailyOccurrence))
        let launch = outdated.addingTimeInterval(60)
        _ = try await reopened.claimDue(through: launch, after: launch)
        let afterRestart = try await reopened.workflowExecutions(schedule: daily.id)
        XCTAssertEqual(afterRestart, executions)
        let state = try await reopened.snapshot()
        XCTAssertEqual(state.schedules.first { $0.id == daily.id }?.nextAt, dailyRule.next(after: launch))
        let legacy = RunSchedule(id: UUID(), destination: .template(template), rule: .once, nextAt: now, state: .active)
        let encoded = try JSONEncoder().encode(legacy)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNotNil(json["template"])
        XCTAssertNil(json["workflow"])
        XCTAssertEqual(try JSONDecoder().decode(RunSchedule.self, from: encoded), legacy)
    }

    func testWorkflowDependencyRetryAndRestartKeepExactlyOneAttemptPerReadyStep() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        let template = try await store.saveTemplate(draft())
        let first = WorkflowDefinition.Step(template: template)
        let second = WorkflowDefinition.Step(template: template)
        let join = WorkflowDefinition.Step(template: template, dependencies: [first.id, second.id])
        let definition = try await store.saveWorkflow(.init(name: "Two inputs", steps: [join, first, second]))
        var cyclic = definition
        cyclic.steps[1].dependencies = [join.id]
        do {
            _ = try await store.saveWorkflow(cyclic)
            XCTFail("Saved a cycle.")
        } catch WorkflowOperationError.cycle { }
        let execution = try await store.startWorkflow(definition)
        XCTAssertEqual(execution.attempts.map(\.step), [first.id, second.id])
        func finish(_ id: UUID, as state: OperationRun.State, using target: OperationsStore) async throws {
            let snapshot = try await target.snapshot()
            let prior = try XCTUnwrap(snapshot.runs.first { $0.id == id })
            var run = prior
            run.state = state
            let changed = try await target.update(run, from: prior)
            XCTAssertTrue(changed)
        }
        let failed = try XCTUnwrap(execution.latest(first.id))
        try await finish(failed, as: .failed, using: store)
        try await finish(XCTUnwrap(execution.latest(second.id)), as: .completed, using: store)
        let reopened = OperationsStore(directory: directory)
        _ = try await reopened.advanceWorkflows(now: .now)
        let blocked = try await reopened.workflowExecutions()
        XCTAssertNil(blocked.first?.latest(join.id))
        let retried = try await reopened.retryWorkflowStep(workflow: execution.id, step: first.id, prior: failed)
        do {
            _ = try await store.retryWorkflowStep(workflow: execution.id, step: first.id, prior: failed)
            XCTFail("Retried the prior attempt twice.")
        } catch WorkflowOperationError.cannotRetry { }
        try await finish(retried.id, as: .completed, using: reopened)
        async let ownerA = reopened.advanceWorkflows(now: .now)
        async let ownerB = store.advanceWorkflows(now: .now)
        let outcomes = try await [ownerA, ownerB]
        XCTAssertEqual(outcomes.filter { $0 }.count, 1)
        let recovered = try await store.workflowExecutions()
        let result = try XCTUnwrap(recovered.first)
        XCTAssertEqual(result.attempts.filter { $0.step == join.id }.count, 1)
        XCTAssertEqual(result.attempts.filter { $0.step == first.id }.count, 2)
        try await store.stopWorkflowScheduling(result.id)
        let stopped = try await reopened.workflowExecutions()
        XCTAssertNotNil(stopped.first?.stopped)
        let runs = try await reopened.snapshot()
        XCTAssertEqual(runs.runs.first { $0.id == result.latest(join.id) }?.state, .interrupted)
    }

    func testWorkflowInterruptionIsDurableAndWaitsForExactDispatchedTurn() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        let now = Date()
        let template = try await store.saveTemplate(draft())
        let first = WorkflowDefinition.Step(template: template)
        let next = WorkflowDefinition.Step(template: template, dependencies: [first.id])
        let definition = try await store.saveWorkflow(.init(name: "Interrupt one", steps: [first, next]))
        let execution = try await store.startWorkflow(definition)
        let id = try XCTUnwrap(execution.latest(first.id))
        let unrelated = try await store.enqueue(template)
        let snapshot = try await store.snapshot()
        let queued = try XCTUnwrap(snapshot.runs.first { $0.id == id })
        var intent = queued
        intent.thread = "exact-thread"
        intent.state = .dispatching
        _ = try await store.update(intent, from: queued)
        try await store.interruptWorkflow(execution.id, now: now)

        let reopened = OperationsStore(directory: directory)
        let pending = try await reopened.hasWorkflowInterruption(id)
        let unrelatedPending = try await reopened.hasWorkflowInterruption(unrelated.id)
        let beforeIdentity = try await reopened.dueWorkflowInterruptions(before: now)
        XCTAssertTrue(pending)
        XCTAssertFalse(unrelatedPending)
        XCTAssertTrue(beforeIdentity.isEmpty)
        var running = intent
        running.turn = "exact-turn"
        running.state = .running
        _ = try await reopened.update(running, from: intent)
        let eligible = try await reopened.dueWorkflowInterruptions(before: now)
        XCTAssertEqual(eligible, [running])
        try await reopened.markWorkflowInterruptionSent(id, at: now)
        let shortly = try await store.dueWorkflowInterruptions(before: now.addingTimeInterval(-5))
        XCTAssertTrue(shortly.isEmpty)
        var interrupted = running
        interrupted.state = .interrupted
        _ = try await store.update(interrupted, from: running)
        let requests = try await reopened.dueWorkflowInterruptions(before: now)
        let executionHistory = try await reopened.workflowExecutions()
        XCTAssertTrue(requests.isEmpty)
        XCTAssertEqual(executionHistory.first?.interruptRequested, now)
        XCTAssertNil(executionHistory.first?.latest(next.id))
    }

    func testWorkflowOutputWaitsForExactResponseAndKeepsRedactedInputAcrossReopen() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = OperationsStore(directory: directory)
        let template = try await original.saveTemplate(draft())
        let first = WorkflowDefinition.Step(template: template)
        let second = WorkflowDefinition.Step(template: template, dependencies: [first.id], outputDependencies: [first.id])
        let definition = try await original.saveWorkflow(.init(name: "Share a final answer", steps: [first, second]))
        let execution = try await original.startWorkflow(definition)
        let runs = try await original.snapshot().runs
        let queued = try XCTUnwrap(runs.first { $0.id == execution.latest(first.id) })
        var completed = queued
        completed.thread = "source-thread"
        completed.turn = "source-turn"
        completed.state = .completed
        _ = try await original.update(completed, from: queued)

        let reopened = OperationsStore(directory: directory)
        let pending = try await reopened.pendingWorkflowOutputs()
        XCTAssertEqual(pending.map(\.id), [queued.id])
        _ = try await reopened.advanceWorkflows(now: .now)
        let waiting = try await reopened.workflowExecutions()
        XCTAssertNil(waiting.first?.latest(second.id))
        var response = RunResponse(id: "final", thread: "source-thread", turn: "unrelated",
                                   text: "42. Authorization: Bearer WORKFLOW_CANARY")
        do {
            try await reopened.recordWorkflowOutput(response, for: queued.id)
            XCTFail("Accepted a response from the wrong turn.")
        } catch WorkflowOperationError.missingOutput { }
        response.turn = "source-turn"
        try await reopened.recordWorkflowOutput(response, for: queued.id)
        try await reopened.recordWorkflowOutput(response, for: queued.id)
        _ = try await reopened.advanceWorkflows(now: .now)
        let final = try await original.workflowExecutions()
        let downstreamID = try XCTUnwrap(final.first?.latest(second.id))
        let readback = try await original.snapshot().runs
        let downstream = try XCTUnwrap(readback.first { $0.id == downstreamID })
        let shared = try XCTUnwrap(downstream.handoffs?.first)
        XCTAssertEqual(shared.sourceRun, queued.id)
        XCTAssertEqual(shared.response.id, response.id)
        XCTAssertEqual(shared.responseDigest, EvaluationPrivacy.digest(response.text))
        XCTAssertEqual(shared.response.text, "42. [redacted]")
        let wireText = try XCTUnwrap(WorkflowHandoff.inputContext([shared]))
        XCTAssertTrue(wireText.contains("42. [redacted]"))
        XCTAssertFalse(wireText.contains("WORKFLOW_CANARY"))
        XCTAssertFalse(wireText.contains("source-thread"))
        XCTAssertNil(try WorkflowHandoff.inputContext([]))
        var failed = downstream
        failed.state = .failed
        _ = try await reopened.update(failed, from: downstream)
        let retry = try await reopened.retryWorkflowStep(workflow: execution.id, step: second.id, prior: failed.id)
        XCTAssertEqual(retry.handoffs, downstream.handoffs)
    }

    func testDispatchIntentSurvivesReopenAndEvalRetainsExactSourceAndVersions() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = OperationsStore(directory: directory)
        let template = try await original.saveTemplate(draft())
        let queued = try await original.enqueue(template)
        var dispatching = queued
        dispatching.thread = "thread"
        dispatching.state = .dispatching
        let savedIntent = try await original.update(dispatching, from: queued)
        XCTAssertTrue(savedIntent)

        let reopened = OperationsStore(directory: directory)
        let active = try await reopened.unfinishedRuns()
        XCTAssertEqual(active, [dispatching])
        let duplicateClaim = try await reopened.update(dispatching, from: queued)
        XCTAssertFalse(duplicateClaim)
        var completed = dispatching
        completed.state = .completed
        completed.turn = "turn"
        let savedCompletion = try await reopened.update(completed, from: dispatching)
        XCTAssertTrue(savedCompletion)

        let differentTurn = RunResponse(id: "item", thread: "thread", turn: "later", text: "Answer: 42")
        do {
            _ = try await reopened.saveEval(run: completed, response: differentTurn, check: .contains, expected: "42")
            XCTFail("Accepted a response from a different turn.")
        } catch OperationsError.unavailableResponse { }

        let response = RunResponse(id: "item", thread: "thread", turn: "turn", text: "Answer: 42")
        let eval = try await reopened.saveEval(run: completed, response: response, check: .exact, expected: "42")
        let revised = try await reopened.saveEval(run: completed, response: response, check: .contains,
                                                  expected: "42", revision: eval)
        let first = try await reopened.evaluate(eval)
        let second = try await reopened.evaluate(revised)
        let repeated = try await reopened.evaluate(revised)
        XCTAssertEqual([first.passed, second.passed, repeated.passed], [false, true, true])

        let after = try await OperationsStore(directory: directory).snapshot()
        XCTAssertEqual(after.runs, [completed])
        XCTAssertEqual(after.evals, [revised])
        XCTAssertEqual(after.results.map(\.evalVersion), [2, 2, 1])
        XCTAssertEqual(after.evals.first?.response, response)

        var example = try await reopened.promotionDraft(check: eval.id, version: eval.version)
        XCTAssertEqual(example.original, response.text)
        XCTAssertEqual(example.source?.checkVersion, 1)
        XCTAssertEqual(example.source?.run, completed.id)
        XCTAssertFalse(example.reviewed)
        do {
            _ = try await reopened.promotionDraft(check: revised.id, version: revised.version)
            XCTFail("Promoted a passing check as a failure.")
        } catch EvaluationDatasetError.unavailable { }
        let draft = try await reopened.saveEvaluationDataset(.init(name: "Answers", kind: .failures, cases: [example]))
        XCTAssertThrowsError(try draft.validatePortable())
        example.reviewed = true
        var reviewed = draft
        reviewed.cases = [example]
        let dataset = try await reopened.saveEvaluationDataset(reviewed)
        XCTAssertEqual(dataset.version, 2)
        let grader = try await reopened.saveEvaluationGrader(.init(name: "Case rules"))
        let baseline = try await reopened.saveEvaluationCandidate(.init(name: "Answers", configuration: "Prompt v1",
            dataset: dataset.id, datasetVersion: dataset.version, outputs: [.init(example: example.id, text: "42")]))
        var next = baseline
        next.configuration = "Prompt v2"
        next.outputs = [.init(example: example.id, text: "Answer: 42")]
        let candidate = try await reopened.saveEvaluationCandidate(next)
        let comparison = try await reopened.compareEvaluation(dataset: dataset, grader: grader, baseline: baseline, candidate: candidate)
        XCTAssertEqual(comparison.rows.first?.baseline, .passed)
        XCTAssertEqual(comparison.rows.first?.candidate, .failed)
        XCTAssertFalse(comparison.passed)

        let reopenedLibrary = try await OperationsStore(directory: directory).evaluationLibrary()
        XCTAssertEqual(reopenedLibrary.datasets, [dataset, draft])
        let saved = try XCTUnwrap(reopenedLibrary.comparisons.first)
        XCTAssertEqual(saved.id, comparison.id)
        XCTAssertEqual(saved.rows.first?.example.original, "Answer: 42")
        XCTAssertEqual(saved.rows.first?.baselineOutput, "42")
        XCTAssertEqual(saved.rows.first?.candidateOutput, "Answer: 42")

        let file = try EvaluationPackage(dataset: dataset, graders: [grader], candidates: [baseline, candidate]).data()
        let copy = try EvaluationPackage.read(file)
        try await reopened.importEvaluation(copy)
        var conflict = grader
        conflict.name = "Conflicting definition"
        let otherDataset = EvaluationDataset(version: 1, name: "Unused", kind: .synthetic)
        do {
            try await reopened.importEvaluation(.init(dataset: otherDataset, graders: [conflict], candidates: []))
            XCTFail("Overwrote an immutable grader revision.")
        } catch EvaluationDatasetError.conflictingImport { }
        let afterImport = try await reopened.evaluationLibrary()
        XCTAssertEqual(afterImport.datasets, [dataset, draft])
        XCTAssertEqual(afterImport.graders, [grader])
        XCTAssertEqual(afterImport.candidates, [candidate, baseline])
        XCTAssertEqual(EvaluationPrivacy.redact("Authorization: Bearer UNIT_TEST_CANARY"), "[redacted]")
        XCTAssertFalse(EvaluationPrivacy.redact(#"{"api_key":"UNIT_TEST_CANARY with spaces"}"#).contains("UNIT_TEST_CANARY"))
    }

    func testEvaluationCSVRoundTripPreservesMultilineEvidenceAndRejectsMalformedFiles() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = EvaluationDataset.Example.Source(run: UUID(), check: UUID(), checkVersion: 2,
            responseIdentity: EvaluationPrivacy.digest("response"))
        let example = EvaluationDataset.Example(label: "=SUM(1,2)", input: "第一行, \"引用\"\r\nSecond line",
            original: "'original\ntext", expected: "\t=literal\nresponse", check: .contains, reviewed: true, source: source)
        let dataset = EvaluationDataset(version: 4, name: "生产样本", kind: .production, cases: [example])
        let grader = EvaluationGrader(version: 3, name: "Case rules")
        let first = EvaluationCandidate(version: 2, name: "Baseline", configuration: "config A",
            dataset: dataset.id, datasetVersion: dataset.version, outputs: [.init(example: example.id, text: "")])
        var second = first
        second.version = 3
        second.configuration = "config B"
        second.outputs = []
        let package = EvaluationPackage(dataset: dataset, graders: [grader], candidates: [first, second])

        let csv = try package.data(as: .csv)
        let text = try XCTUnwrap(String(data: csv, encoding: .utf8))
        XCTAssertTrue(text.contains("\"'=SUM(1,2)\""))
        XCTAssertTrue(text.contains("\"''original\ntext\""))
        XCTAssertTrue(text.contains("\"'\t=literal\nresponse\""))
        let imported = try EvaluationPackage.read(Data([0xEF, 0xBB, 0xBF]) + csv, as: .csv)
        XCTAssertEqual(imported.dataset, dataset)
        XCTAssertEqual(imported.graders, [grader])
        XCTAssertEqual(imported.candidates, [first, second])
        let store = OperationsStore(directory: directory)
        try await store.importEvaluation(imported)
        let reopened = try await OperationsStore(directory: directory).evaluationLibrary()
        XCTAssertEqual(reopened.datasets, [dataset])
        XCTAssertEqual(reopened.candidates, [second, first])
        XCTAssertThrowsError(try EvaluationPackage.read(Data(csv.dropLast(3)), as: .csv))
        let invalid = text.replacingOccurrences(of: "\"output\",\"\(first.id.uuidString)\",\"2\"",
                                                with: "\"output\",\"\(first.id.uuidString)\",\"8\"")
        XCTAssertNotEqual(text, invalid)
        XCTAssertThrowsError(try EvaluationPackage.read(Data(invalid.utf8), as: .csv))
    }

    func testTraceSourceRoundTripsAndRejectsInvalidPortableEvidence() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        let trace = String(repeating: "a", count: 32)
        let span = "0123456789abcdef"
        let event = UUID()
        let low = EvaluationDataset.Example(label: "Low score", input: "", original: "",
            expected: "ok", check: .exact, reviewed: true,
            traceSource: .init(traceID: trace, spanID: span, reason: .lowScore, evaluationEventID: event))
        let failed = EvaluationDataset.Example(label: "Failed span", input: "", original: "",
            expected: "ok", check: .contains, reviewed: true,
            traceSource: .init(traceID: trace, spanID: span, reason: .failedSpan, evaluationEventID: nil))
        let dataset = try await store.saveEvaluationDataset(.init(name: "Production", kind: .production, cases: [low, failed]))
        let package = EvaluationPackage(dataset: dataset, graders: [], candidates: [])
        let json = try package.data(as: .json)
        let csv = try package.data(as: .csv)
        XCTAssertEqual(try EvaluationPackage.read(json, as: .json).dataset, dataset)
        XCTAssertEqual(try EvaluationPackage.read(csv, as: .csv).dataset, dataset)
        let reopened = try await OperationsStore(directory: directory).evaluationLibrary()
        XCTAssertEqual(reopened.datasets, [dataset])

        var invalid = dataset
        invalid.cases[0].traceSource = .init(traceID: trace, spanID: span, reason: .lowScore, evaluationEventID: nil)
        XCTAssertThrowsError(try invalid.validatePortable())
        invalid.cases[0].traceSource = .init(traceID: String(repeating: "0", count: 32), spanID: span,
                                            reason: .lowScore, evaluationEventID: event)
        XCTAssertThrowsError(try invalid.validatePortable())
        invalid.cases[0] = low
        invalid.cases[0].source = .init(run: UUID(), check: UUID(), checkVersion: 1,
                                      responseIdentity: EvaluationPrivacy.digest("fixture"))
        XCTAssertThrowsError(try invalid.validatePortable())
        let csvText = String(decoding: csv, as: UTF8.self)
        let unproven = csvText.replacingOccurrences(of: event.uuidString, with: "")
        XCTAssertNotEqual(unproven, csvText)
        XCTAssertThrowsError(try EvaluationPackage.read(Data(unproven.utf8), as: .csv))
    }

    func testModelJudgeRepeatabilityBindsTwoMeasurementsToSavedRevisions() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        let example = EvaluationDataset.Example(label: "Fixture", input: "Evaluate this answer",
            original: "Previous answer", expected: "A grounded answer", check: .contains, reviewed: true)
        let dataset = try await store.saveEvaluationDataset(.init(name: "Golden", kind: .golden, cases: [example]))
        let grader = try await store.saveEvaluationGrader(.init(name: "Grounding",
            modelJudge: .init(provider: "fixture-provider", model: "judge-2026-11", rubric: "Score from 0 to 1.")))
        let candidate = try await store.saveEvaluationCandidate(.init(name: "Answer", configuration: "Template revision 2",
            dataset: dataset.id, datasetVersion: dataset.version, outputs: [.init(example: example.id, text: "An answer")]))
        let input = try EvaluationJudgeInput(dataset: dataset, grader: grader, candidate: candidate, example: example.id)
        let digest = try input.request().inputDigest
        XCTAssertEqual(try input.data(), try input.data())
        func attempt(score: Double, label: String, model: String = "judge-2026-11", id: UUID = UUID()) -> EvaluationJudgeMeasurement {
            .init(id: id, inputDigest: digest, provider: "fixture-provider", model: model, score: score, label: label,
                  explanation: "Evidence gap. Authorization: Bearer JUDGE_TEST_CANARY")
        }
        let baseline = attempt(score: 0, label: "fail")
        let second = attempt(score: 0.5, label: "pass")
        let attemptsFile = try JSONEncoder().encode([baseline, second])
        let measurements = try JSONDecoder().decode([EvaluationJudgeMeasurement].self, from: attemptsFile)
        XCTAssertEqual(measurements, [baseline, second])
        let report = try await store.recordJudgeReport(input: input, first: measurements[0], second: measurements[1])
        XCTAssertEqual(report.scoreDifference, 0.5)
        XCTAssertFalse(report.labelsAgree)
        XCTAssertEqual(report.first.score, 0)
        XCTAssertEqual(report.second.explanation, "Evidence gap. [redacted]")

        let reopened = OperationsStore(directory: directory)
        let readback = try await reopened.judgeReports(grader: grader)
        XCTAssertEqual(readback, [report])
        do {
            _ = try await reopened.recordJudgeReport(input: input, first: second, second: baseline)
            XCTFail("Accepted the same two attempts again.")
        } catch EvaluationDatasetError.judgeDuplicate { }
        do {
            _ = try await reopened.recordJudgeReport(input: input, first: baseline,
                second: attempt(score: 0.5, label: "pass", model: "different-model"))
            XCTFail("Accepted a different evaluator model.")
        } catch EvaluationDatasetError.judgeMismatch { }
        var revision = grader
        revision.modelJudge?.rubric = "Score only facts that cite a source."
        let newer = try await reopened.saveEvaluationGrader(revision)
        let different = try EvaluationJudgeInput(dataset: dataset, grader: newer, candidate: candidate, example: example.id)
        XCTAssertNotEqual(try different.request().inputDigest, digest)
        XCTAssertThrowsError(try EvaluationJudgeReport(input: different, first: baseline, second: second))
        XCTAssertThrowsError(try EvaluationJudgeReport(input: input, first: baseline, second: baseline))
        XCTAssertThrowsError(try EvaluationComparison.run(dataset: dataset, grader: grader, baseline: candidate, candidate: candidate)) {
            XCTAssertTrue($0 is EvaluationDatasetError)
        }
        let package = EvaluationPackage(dataset: dataset, graders: [grader], candidates: [candidate])
        for format in EvaluationPackage.FileFormat.allCases {
            let exported = try EvaluationPackage.read(package.data(as: format), as: format)
            XCTAssertEqual(exported.graders, [grader])
        }
        let newReports = try await reopened.judgeReports(grader: newer)
        XCTAssertTrue(newReports.isEmpty)

        let draft = EvaluationDataset.Example(label: "Draft fixture", input: "Other case input",
            original: "Other archived response", expected: "Other expected answer", check: .exact, reviewed: false)
        var expanded = dataset
        expanded.cases.append(draft)
        let mixed = try await reopened.saveEvaluationDataset(expanded)
        let mixedCandidate = try await reopened.saveEvaluationCandidate(.init(name: "Mixed outputs", configuration: "Fixture",
            dataset: mixed.id, datasetVersion: mixed.version,
            outputs: [.init(example: example.id, text: "An answer"), .init(example: draft.id, text: "Other candidate")]))
        let reviewed = try EvaluationJudgeInput(dataset: mixed, grader: grader, candidate: mixedCandidate, example: example.id)
        try await reopened.verifyJudgeInput(reviewed)
        let request = String(decoding: try reviewed.data(), as: UTF8.self)
        XCTAssertTrue(request.contains(example.input))
        XCTAssertFalse(request.contains("Other"))
        XCTAssertThrowsError(try EvaluationJudgeInput(dataset: mixed, grader: grader, candidate: mixedCandidate, example: draft.id)) {
            guard case EvaluationDatasetError.notReviewed = $0 else { return XCTFail("Unexpected error: \($0)") }
        }
        XCTAssertThrowsError(try EvaluationPackage(dataset: mixed, graders: [grader], candidates: [mixedCandidate]).data())
    }

    @MainActor
    func testFinalResponseSelectionAndExactTelemetryCorrelation() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let telemetry = TelemetryStore(directory: directory)
        let workspace = Workspace(telemetry: telemetry)
        for (thread, turn, id, phase) in [
            ("root", "run", "comment", "commentary"), ("root", "run", "result", "final_answer"),
            ("root", "later", "later", "final_answer"), ("child", "run", "child", "final_answer")
        ] {
            workspace.consume(["method": "item/completed", "params": [
                "threadId": thread, "turnId": turn,
                "item": ["type": "agentMessage", "id": id, "phase": phase, "text": id]
            ]])
        }
        XCTAssertEqual(workspace.operationResponses(thread: "root", turn: "run").map(\.id), ["result"])

        let metric = TelemetryRecord(kind: .metric, name: "codex.turn.e2e_duration_ms", at: .now,
                                     session: "root", attributes: ["turn.id": "run"], count: 1, sum: 0, unit: "ms")
        var wrongTurn = metric
        wrongTurn.id = UUID()
        wrongTurn.attributes["turn.id"] = "later"
        var wrongSession = metric
        wrongSession.id = UUID()
        wrongSession.session = "root-suffix"
        var unlinked = metric
        unlinked.id = UUID()
        unlinked.attributes = [:]
        var contradictory = metric
        contradictory.id = UUID()
        contradictory.attributes["thread.id"] = "root"
        contradictory.attributes["gen_ai.conversation.id"] = "another-session"
        contradictory.sum = 99
        var aliasMetric = metric
        aliasMetric.id = UUID()
        aliasMetric.session = "shared-conversation"
        aliasMetric.attributes["gen_ai.conversation.id"] = "shared-conversation"
        workspace.consume(["method": "thread/started", "params": ["thread": ["id": "root", "sessionId": "shared-conversation"]]])
        telemetry.append([metric, wrongTurn, wrongSession, unlinked, contradictory, aliasMetric])
        await telemetry.flush()
        let beforeCollision = try await telemetry.runMetrics(in: workspace.telemetryTurnScope(thread: "root", turn: "run"))
        XCTAssertEqual(Set(beforeCollision.map(\.id)), [metric.id, aliasMetric.id])
        workspace.consume(["method": "thread/started", "params": ["thread": ["id": "other", "sessionId": "shared-conversation"]]])
        let matches = try await telemetry.runMetrics(in: workspace.telemetryTurnScope(thread: "root", turn: "run"))
        XCTAssertEqual(matches.map(\.id), [metric.id])
        XCTAssertEqual(matches.first?.sum, 0)
        let missing = try await telemetry.runMetrics(in: workspace.telemetryTurnScope(thread: "root", turn: "missing"))
        XCTAssertTrue(missing.isEmpty)
        workspace.consume(["method": "thread/started", "params": ["thread": ["id": "third", "sessionId": "root"]]])
        let legacyAmbiguity = try await telemetry.runMetrics(in: workspace.telemetryTurnScope(thread: "root", turn: "run"))
        XCTAssertTrue(legacyAmbiguity.isEmpty)
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }

    private func draft() -> RunTemplate {
        RunTemplate(id: UUID(), version: 0, name: "Arithmetic", directory: "/tmp", prompt: "Return 42")
    }
}
