import AppKit
import SwiftUI

@main
struct Verify {
    @MainActor
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        switch args.first {
        case "render":
            guard args.count == 2 else { exit(2) }
            await render(path: args[1])
        case "existing":
            await attachment()
        case "live":
            await live()
        case "sessions":
            guard args.count == 2 else { exit(2) }
            await verifySessions(at: URL(fileURLWithPath: args[1], isDirectory: true))
        case "goal":
            await verifyGoal()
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
        case "workbench-render":
            guard args.count == 2 else { exit(2) }
            await renderWorkbench(at: URL(fileURLWithPath: args[1], isDirectory: true))
        case "workbench-live":
            guard args.count == 3 else { exit(2) }
            await verifyWorkbenchLive(at: URL(fileURLWithPath: args[1], isDirectory: true), executable: args[2])
        case "experiments":
            guard args.count == 5 else { exit(2) }
            await verifyExperiments(directory: URL(fileURLWithPath: args[1], isDirectory: true),
                                    codexEndpoint: args[2], claudeEndpoint: args[3],
                                    hookRevisions: URL(fileURLWithPath: args[4], isDirectory: true))
        case "parallel":
            await parallel()
        case "prompt":
            guard args.count >= 2, ["approval", "option"].contains(args[1]) else { exit(2) }
            await prompt(approval: args[1] == "approval")
        case "history", "setup":
            guard args.count == 2 else { exit(2) }
            await history(id: args[1], forkSession: args[0] == "history")
        default:
            print("Usage: verify render <png> | runs-render <fixture-directory> | trace <fixture-directory> | platform-render <fixture-directory> | workbench-render <fixture-directory> | workbench-live <fixture-directory> <codex-executable> | existing | live | sessions <fixture-directory> | goal | operations <fixture-directory> | parallel | prompt <approval|option> | history <test-thread-id>")
            exit(2)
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
            let window = makeRenderWindow(WorkView(workspace: workspace))
            capture(window, path: directory.appending(path: "Live-Sessions.png").path)
            let turn = try requireValue(failedTurn.flatMap { workspace.turns[$0] }, "The server did not record the failed turn.")
            try press(window, fromTopLeft: NSPoint(x: 330, y: 215))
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
    static func renderWorkbench(at directory: URL) async {
        guard !FileManager.default.fileExists(atPath: directory.path) else { exit(2) }
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
            workspace.operations = OperationsCoordinator(workspace: workspace, store: OperationsStore(directory: directory))
            func emit(_ method: String, _ params: JSONObject, wireID: Int? = nil) {
                var message: JSONObject = ["method": method, "params": params]
                if let wireID { message["id"] = wireID }
                workspace.consume(message)
            }
            for (id, title) in [("approval", "Review release notes"), ("failed", "Check local build"),
                                ("running", "Review Swift changes")] {
                emit("thread/started", ["thread": ["id": id, "name": title, "status": ["type": "active"]]])
                emit("turn/started", ["threadId": id, "turn": ["id": id + "-turn", "status": "inProgress"]])
            }
            emit("item/commandExecution/requestApproval", [
                "threadId": "approval", "turnId": "approval-turn", "itemId": "preview",
                "command": "/usr/bin/printf release-notes"
            ], wireID: 11)
            emit("item/completed", ["threadId": "failed", "turnId": "failed-turn",
                                   "item": ["id": "compile", "type": "commandExecution", "status": "failed",
                                            "command": "/usr/bin/false", "aggregatedOutput": "Build check failed"]])
            emit("turn/completed", ["threadId": "failed", "turn": ["id": "failed-turn", "status": "failed"]])
            let rule = ExecutionRule(name: "Token notice", enabled: true, scope: .all, metric: .tokens, threshold: 10)
            let hit = ExecutionRuleHit(rule: rule, thread: "running", turn: "running-turn", at: .now,
                                       measured: 12, lowerBound: false, outcome: .alert)
            workspace.recordRuleAttention(hit, isNew: true)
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
            try press(window, fromTopLeft: NSPoint(x: 306, y: 148))
            try await Task.sleep(for: .milliseconds(80))
            try require(workspace.activity?.id == "failed/failed-turn/compile", "Failed turn opened a different item.")
            capture(window, path: directory.appending(path: "Failed.png").path)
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
                (.finops, 195, "FinOps"), (.security, 230, "Security"), (.evals, 264, "Evaluation"),
                (.runs, 298, "Multi-Agent"), (.setup, 333, "Agent-Configuration"), (.work, 161, "Sessions")
            ]
            for (page, y, name) in destinations {
                try press(window, fromTopLeft: NSPoint(x: 70, y: y))
                try await Task.sleep(for: .milliseconds(80))
                try require(workspace.page == page, "The \(name) navigation did not select its expected page.")
                capture(window, path: directory.appending(path: name + ".png").path)
            }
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
            print("Clicked all six native module destinations and opened the original request from the global Needs you list.")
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
                                  tab: .constant(.templates), selected: .constant(template.id))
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
    private static func makeRenderWindow<V: View>(_ content: V) -> NSWindow {
        let view = content
            .frame(width: 1380, height: 780)
            .preferredColorScheme(.light)
            .environment(\.colorScheme, .light)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: 1380, height: 780)
        let window = ProbeWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = hosting
        window.appearance = NSAppearance(named: .aqua)
        hosting.layoutSubtreeIfNeeded()
        return window
    }

    @MainActor
    private static func capture(_ window: NSWindow, path: String) {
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
        if target is NSButton {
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
    static func history(id: String, forkSession: Bool) async {
        let rpc = RPC()
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc)
        await workspace.connect(.managed)
        guard workspace.connected else { print(workspace.error ?? "Did not initialize"); exit(1) }
        do {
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
                print("Project Setup \(name): \(inventory.entries.count) entries, \(inventory.issues.count) issues")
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
        } catch {
            print(error.localizedDescription)
            rpc.close()
            exit(1)
        }
        rpc.close()
    }

    @MainActor
    static func prompt(approval: Bool) async {
        let rpc = RPC()
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc)
        await workspace.connect(.managed)
        guard workspace.connected else { print(workspace.error ?? "Did not initialize"); exit(1) }
        let directory = FileManager.default.temporaryDirectory.appending(path: "agenttracter-check-" + UUID().uuidString)
        do {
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
        } catch {
            print(error.localizedDescription)
            rpc.close()
            exit(1)
        }
        rpc.close()
    }

    @MainActor
    static func parallel() async {
        let rpc = RPC()
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc)
        await workspace.connect(.managed)
        guard workspace.connected else { print(workspace.error ?? "Did not initialize"); exit(1) }
        let directory = FileManager.default.temporaryDirectory.appending(path: "agenttracter-parallel-" + UUID().uuidString)
        do {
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
        } catch {
            print(error.localizedDescription)
            rpc.close()
            exit(1)
        }
        rpc.close()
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

    private static func require(_ predicate: @autoclosure () -> Bool, _ message: String) throws {
        if !predicate() { throw RPCError.rejected(message) }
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

    private static func requireValue<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw RPCError.rejected(message) }
        return value
    }

    @MainActor
    static func verifyGoal() async {
        let rpc = RPC()
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), rpc: rpc)
        let directory = FileManager.default.temporaryDirectory.appending(path: "agenttracter-goal-" + UUID().uuidString)
        do {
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
        } catch {
            print(error.localizedDescription)
            rpc.close()
            exit(1)
        }
        rpc.close()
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
