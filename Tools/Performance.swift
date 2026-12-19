import Foundation
import Combine
import AppKit
import Darwin
import SwiftUI

@main
struct Benchmark {
    static let budgetExceededStatus: Int32 = 2

    private struct RenderReading: Codable {
        let milliseconds: Double
        let peakMiB: Double
    }

    @MainActor static func main() async {
        if CommandLine.arguments.count > 1 {
            let args = CommandLine.arguments
            if args.count == 2, args[1] == "sidebar" {
                measureSidebar()
                return
            }
            guard args.count == 3 else { usage() }
            switch args[1] {
            case "render": render(to: args[2])
            case "check": check(in: args[2])
            case "interactions":
                alarm(60)
                do { try await WorkflowPerformance.run(in: URL(fileURLWithPath: args[2], isDirectory: true)) }
                catch WorkflowPerformance.Failure.layoutBudget { print("Workflow layout budget exceeded."); exit(budgetExceededStatus) }
                catch WorkflowPerformance.Failure.interactionBudget { print("Workflow interaction budget exceeded."); exit(budgetExceededStatus) }
                catch { print("Workflow interaction check failed: \(error)"); exit(1) }
            case "session-tabs":
                alarm(60)
                do { try WorkflowPerformance.sessionTabs(in: URL(fileURLWithPath: args[2], isDirectory: true)) }
                catch { print("Session tab check failed: \(error)"); exit(1) }
            case "waterfall-scroll":
                alarm(120)
                do { try WorkflowPerformance.waterfallScroll(in: URL(fileURLWithPath: args[2], isDirectory: true)) }
                catch { print("Waterfall scroll check failed: \(error)"); exit(1) }
            case "session-switch", "switch-tabs", "switch-keys":
                alarm(90)
                do { try await WorkflowPerformance.sessionSwitch(route: args[1], in: URL(fileURLWithPath: args[2], isDirectory: true)) }
                catch { print("Session switch check failed: \(error)"); exit(1) }
            case "evaluation-turn":
                alarm(120)
                do { try await evaluationTurn(in: URL(fileURLWithPath: args[2], isDirectory: true)) }
                catch { print("Evaluation turn check failed: \(error)"); exit(1) }
            case "metric-ingest":
                do { try await metricIngest(in: URL(fileURLWithPath: args[2], isDirectory: true)) }
                catch { print("Metric ingest failed: \(error)"); exit(1) }
            case "storage":
                alarm(60)
                do { try await checkStorage(in: URL(fileURLWithPath: args[2], isDirectory: true)) }
                catch StorageFailure.restoreBudget { print("Saved session restore budget exceeded."); exit(budgetExceededStatus) }
                catch StorageFailure.telemetryBudget { print("SQLite telemetry budget exceeded."); exit(budgetExceededStatus) }
                catch { print("Storage benchmark failed: \(error)"); exit(1) }
            case "render-checked":
                alarm(30)
                render(to: args[2], enforceBudget: true)
            default: usage()
            }
            return
        }
        let timer = ContinuousClock()
        func measure(_ name: String, _ operation: () -> Int) {
            let start = timer.now
            let check = operation()
            let elapsed = start.duration(to: timer.now).components
            let milliseconds = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
            print("\(name): \(String(format: "%.2f", milliseconds)) ms (check \(check))")
        }
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        let t = Date(timeIntervalSince1970: 1_700_000_000)
        let threadIDs = (0..<30).map { "session-\($0)" }
        let itemEvents: [JSONObject] = (0..<24_000).map { i in
            let thread = threadIDs[i % threadIDs.count]
            return ["method": "item/completed", "params": [
                "threadId": thread, "turnId": "turn-\(i / 100)", "completedAtMs": (t.timeIntervalSince1970 + Double(i)) * 1000,
                "item": ["id": "item-\(i)", "type": "commandExecution", "status": "completed", "command": "read fixture", "durationMs": 12]
            ]]
        }
        var changes = 0
        let observer = workspace.objectWillChange.sink { changes += 1 }
        measure("App Server replay (24k item events)") {
            for event in itemEvents { workspace.consume(event, received: t) }
            return workspace.activity(for: threadIDs[0]).count
        }
        let before = changes
        let delta: JSONObject = ["method": "item/agentMessage/delta", "params": ["threadId": threadIDs[0], "delta": "x"]]
        measure("Ignored stream (10k deltas)") {
            for _ in 0..<10_000 { workspace.consume(delta, received: t) }
            return changes - before
        }
        measure("Selected session lookup (300 reads)") {
            var check = 0
            for i in 0..<300 { check += workspace.activity(for: threadIDs[i % threadIDs.count]).count }
            return check
        }
        let store = TelemetryStore(persistence: false)
        let names = ["turn.ttft.duration_ms", "turn.e2e_duration_ms", "api_request", "tool.call", "mcp.call", "hooks.run"]
        let records: [TelemetryRecord] = (0..<90_000).map { i in
            let kind: TelemetryRecord.Kind = i % 30 == 0 ? .metric : .event
            let name = kind == .metric ? "codex." + names[i / 30 % names.count] : "codex.event"
            return TelemetryRecord(kind: kind, name: name,
                at: t.addingTimeInterval(Double(i)), session: threadIDs[i % 30], attributes: ["model": "fixture", "success": "true"],
                count: 2, sum: 120, unit: "ms", seriesStart: String(i / 6000), cumulative: true)
        }
        measure("Telemetry ingest (90k records)") {
            for start in stride(from: 0, to: records.count, by: 1_000) {
                store.append(Array(records[start..<(start + 1_000)]))
            }
            return store.records.count
        }
        measure("Insights metric queries (30 refreshes)") {
            var check = 0
            for _ in 0..<30 {
                for name in names { check += Int(store.total(name) ?? 0) }
            }
            return check
        }
        withExtendedLifetime(observer) {}
    }

    @MainActor
    private static func measureSidebar() {
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let sessionCount = 30
        let visibleCount = 12
        let turnCount = 40
        let activitiesPerTurn = 20
        let passes = 200

        for section in 0..<sessionCount {
            let thread = "sidebar-\(section)"
            workspace.consume(["method": "thread/started", "params": ["thread": [
                "id": thread, "name": "Fixture \(section)", "cwd": "/fixture", "status": ["type": "idle"]
            ]]], received: start)

            for index in 0..<turnCount {
                let turn = "\(thread)-turn-\(index)"
                let timestamp = start.timeIntervalSince1970 + Double(index)
                workspace.consume(["method": "turn/completed", "params": ["threadId": thread, "turn": [
                    "id": turn, "status": "completed", "startedAt": timestamp, "completedAt": timestamp + 1
                ]]], received: start)
                for item in 0..<activitiesPerTurn {
                    workspace.consume(["method": "item/completed", "params": [
                        "threadId": thread, "turnId": turn,
                        "item": ["id": "item-\(item)", "type": "commandExecution", "status": "completed",
                                 "command": "printf fixture", "exitCode": 0, "durationMs": 12]
                    ]], received: start)
                }
            }
        }

        func measure(_ label: String, _ operation: () -> Int) {
            let clock = ContinuousClock()
            let began = clock.now
            let check = operation()
            print("\(label): \(String(format: "%.2f", milliseconds(began.duration(to: clock.now)))) ms (check \(check))")
        }

        let visible = workspace.workbenchTasks.prefix(visibleCount).compactMap(\.turn)
        precondition(visible.count == visibleCount && visible.allSatisfy {
            $0.id.hasSuffix("-turn-39") && workspace.taskProgress($0) == "20 activities"
        })
        measure("Sidebar refresh (200 passes)") {
            var check = 0
            for _ in 0..<passes {
                let tasks = workspace.workbenchTasks
                check += tasks.count
                for task in tasks.prefix(visibleCount) {
                    check += task.turn.flatMap(workspace.taskProgress)?.utf8.count ?? 0
                }
            }
            return check
        }
        measure("Sidebar summaries (2,400 rows)") {
            var check = 0
            for _ in 0..<passes {
                for turn in visible { check += workspace.taskProgress(turn)?.utf8.count ?? 0 }
            }
            return check
        }
    }

    @MainActor
    private static func evaluationTurn(in directory: URL) async throws {
        let storeDirectory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: storeDirectory) }
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: nil)
        workspace.sessionEvaluation = SessionEvaluationCoordinator(workspace: workspace,
            store: OperationsStore(directory: storeDirectory))
        await workspace.startSessionEvaluation()
        let clock = ContinuousClock()
        func emit(_ method: String, _ params: JSONObject) {
            workspace.consume(["method": method, "params": params])
        }
        func childCPU() -> Double {
            var usage = rusage()
            precondition(getrusage(RUSAGE_CHILDREN, &usage) == 0)
            return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
                + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        }
        for name in ["normal", "deep"] {
            let repository = directory.appending(path: name)
            let file = repository.appending(path: "tracked.txt")
            let original = try Data(contentsOf: file)
            defer { try? original.write(to: file) }
            emit("thread/started", ["thread": ["id": name, "cwd": repository.path]])
            workspace.selectedSession = name
            for sample in 0..<7 {
                try original.write(to: file)
                let turn = "\(name)-\(sample)"
                let cpuBefore = childCPU()
                let begin = clock.now
                emit("turn/started", ["threadId": name, "turn": ["id": turn, "status": "inProgress"]])
                let startElapsed = begin.duration(to: clock.now).components
                let changed = "changed by the fixture"
                try Data((changed + "\n").utf8).write(to: file)
                emit("item/completed", ["threadId": name, "turnId": turn, "item": [
                    "type": "fileChange", "id": turn + "-edit", "status": "completed",
                    "changes": [["path": "tracked.txt", "diff": "@@ -1 +1 @@\n-before\n+\(changed)"]]]])
                emit("turn/completed", ["threadId": name, "turn": ["id": turn, "status": "completed"]])
                let elapsed = begin.duration(to: clock.now).components
                let cpu = childCPU() - cpuBefore
                let terminal = workspace.evaluationTerminal(session: name, turn: turn)
                precondition(terminal?.evidence.contains { $0.detail?.contains(changed) == true } == true)
                let startMS = Double(startElapsed.seconds) * 1_000 + Double(startElapsed.attoseconds) / 1e15
                let totalMS = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
                print(String(format: "%@ %d start_ms=%.3f total_ms=%.3f child_cpu_ms=%.3f",
                             name, sample, startMS, totalMS, cpu * 1_000))
            }
        }
    }

    static func usage() -> Never {
        print("Usage: benchmark [sidebar | render <png> | check <artifact-directory> | metric-ingest <artifact-directory> | storage <artifact-directory> | interactions <artifact-directory> | waterfall-scroll <artifact-directory> | session-tabs <artifact-directory> | session-switch <artifact-directory> | switch-tabs <artifact-directory> | switch-keys <artifact-directory> | evaluation-turn <fixture-directory>]")
        exit(2)
    }

    static func check(in path: String) {
        let output = URL(fileURLWithPath: path, isDirectory: true)
        let executable = URL(fileURLWithPath: CommandLine.arguments[0])
        let trials = 5
        do {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            var failed = false
            var overBudget = false
            var readings: [RenderReading] = []
            for trial in 1...trials {
                let trialLog = output.appending(path: "workflow-\(trial).log")
                let trialPNG = output.appending(path: "workflow-\(trial).png")
                try Data().write(to: trialLog)
                let log = try FileHandle(forWritingTo: trialLog)
                let child = Process()
                child.executableURL = executable
                child.arguments = ["render-checked", trialPNG.path]
                child.standardOutput = log
                child.standardError = log
                try child.run()
                child.waitUntilExit()
                try log.close()
                let result = try String(contentsOf: trialLog, encoding: .utf8)
                print("Trial \(trial)/\(trials)\n\(result)", terminator: "")
                if child.terminationReason != .exit || ![0, budgetExceededStatus].contains(child.terminationStatus) {
                    failed = true
                    print("Trial \(trial) failed (status \(child.terminationStatus)).")
                } else {
                    overBudget = overBudget || child.terminationStatus == budgetExceededStatus
                    let reading = try Data(contentsOf: trialPNG.appendingPathExtension("json"))
                    readings.append(try JSONDecoder().decode(RenderReading.self, from: reading))
                }
            }
            if failed { exit(1) }
            let times = readings.map(\.milliseconds).sorted()
            let median = times[times.count / 2]
            print("Workflow cold-render median: \(median) ms")
            if median > 350 {
                print("Workflow median budget exceeded. Required at or below 350 ms.")
                overBudget = true
            }
            if overBudget { exit(budgetExceededStatus) }
        } catch {
            print("Performance check failed: \(error.localizedDescription)")
            exit(1)
        }
    }

    @MainActor
    static func render(to path: String, enforceBudget: Bool = false) {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let workspace = makeRenderWorkspace()
        let host = NSHostingView(rootView: WorkView(workspace: workspace).frame(width: 1420, height: 850)
            .environment(\.colorScheme, .dark))
        host.frame = NSRect(x: 0, y: 0, width: 1420, height: 850)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: .darkAqua)
        let begin = ContinuousClock.now
        window.contentView = host
        let attached = ContinuousClock.now
        host.layoutSubtreeIfNeeded()
        let laidOut = ContinuousClock.now
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { exit(1) }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let rendered = ContinuousClock.now
        guard let data = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
        do { try data.write(to: URL(fileURLWithPath: path)) } catch { print(error); exit(1) }
        let renderTime = milliseconds(begin.duration(to: rendered))
        print("Offscreen Workflow render (3.6k items): \(renderTime) ms")
        print("Render stages (ms): mount \(milliseconds(begin.duration(to: attached))), "
              + "layout \(milliseconds(attached.duration(to: laidOut))), bitmap \(milliseconds(laidOut.duration(to: rendered)))")
        if enforceBudget {
            var usage = rusage()
            guard getrusage(RUSAGE_SELF, &usage) == 0, usage.ru_maxrss > 0 else {
                print("Could not measure peak resident memory.")
                exit(1)
            }
            let peakMiB = Double(usage.ru_maxrss) / (1024 * 1024)
            print("Peak RSS: \(peakMiB) MiB")
            let readingURL = URL(fileURLWithPath: path).appendingPathExtension("json")
            do {
                let reading = RenderReading(milliseconds: renderTime, peakMiB: peakMiB)
                try JSONEncoder().encode(reading).write(to: readingURL, options: .atomic)
            } catch {
                print("Could not save the render reading: \(error.localizedDescription)")
                exit(1)
            }
            guard renderTime < 500, peakMiB < 100 else {
                print("Workflow budget exceeded. Required under 500 ms and under 100 MiB.")
                exit(budgetExceededStatus)
            }
        }
    }

    @MainActor
    static func makeRenderWorkspace(in workspace: Workspace? = nil) -> Workspace {
        let workspace = workspace ?? Workspace(telemetry: TelemetryStore(persistence: false))
        let root = "render-session"
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        let agents = [root] + (1...5).map { "agent-\($0)" }
        for (index, thread) in agents.enumerated() {
            var session: JSONObject = ["id": thread, "name": index == 0 ? "Long session" : "Agent \(index)",
                                       "cwd": "/tmp/fixture", "status": ["type": "idle"]]
            if index > 0 { session["parentThreadId"] = root }
            workspace.consume(["method": "thread/started", "params": ["thread": session]], received: time)
        }
        for index in 0..<3600 {
            let thread = index % 3 == 0 ? agents[1 + index / 3 % 5] : root
            let at = time.addingTimeInterval(Double(index) * 30)
            let item: JSONObject = ["id": "fixture-\(index)", "type": "commandExecution", "status": "completed",
                                    "command": "Inspect source", "durationMs": 1800]
            workspace.consume(["method": "item/completed", "params": [
                "threadId": thread, "turnId": "turn-\(index / 40)",
                "completedAtMs": at.timeIntervalSince1970 * 1000, "item": item
            ]], received: at)
        }
        workspace.selectedSession = root
        return workspace
    }

    static func milliseconds(_ duration: Duration) -> Double {
        let elapsed = duration.components
        return Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
    }

    private enum StorageFailure: Error {
        case historyReadback, telemetryWrite, telemetryReadback, restoreBudget, telemetryBudget
    }

    @MainActor
    private static func metricIngest(in directory: URL) async throws {
        let run = directory.appending(path: "metrics-\(UUID().uuidString)", directoryHint: .isDirectory)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let records = (0..<12_000).map { index in
            TelemetryRecord(kind: .metric, name: "codex.fixture", at: date.addingTimeInterval(Double(index)),
                            attributes: ["token_type": index.isMultiple(of: 2) ? "input" : "output"],
                            count: 2, sum: index.isMultiple(of: 2) ? 120 : 60)
        }
        let store = TelemetryStore(directory: run)
        let start = ContinuousClock.now
        for offset in stride(from: 0, to: records.count, by: 1_000) {
            try await store.acceptExport(Array(records[offset..<offset + 1_000]))
        }
        let elapsed = milliseconds(start.duration(to: .now))
        let reopened = TelemetryStore(directory: run)
        await reopened.restore()
        guard reopened.error == nil, reopened.total("fixture", tokenType: "input") == 720_000,
              reopened.total("fixture", tokenType: "output") == 360_000, reopened.mean("fixture") == 45 else {
            throw StorageFailure.telemetryReadback
        }
        print("12,000 metrics in 12 committed exports: \(elapsed) ms")
    }

    @MainActor
    private static func checkStorage(in directory: URL) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let run = directory.appending(path: "storage-\(UUID().uuidString)", directoryHint: .isDirectory)
        let cache = SessionCache(directory: run.appending(path: "sessions", directoryHint: .isDirectory))
        let source = Workspace(telemetry: TelemetryStore(persistence: false), cache: cache)
        await source.restoreSavedData()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let root = "Selected"
        let children = (1...5).map { "child-\($0)" }
        for id in [root] + children {
            var thread: JSONObject = ["id": id, "name": id, "cwd": "/tmp/synthetic", "status": ["type": "idle"]]
            if id != root { thread["parentThreadId"] = root }
            source.consume(["method": "thread/started", "params": ["thread": thread]], received: date)
        }
        let fullOutput = String(repeating: "Fixture command output.\n", count: 125)
        let updated = Set((0..<10).map { $0 * 3 + 1 })
        for index in 0..<3_600 {
            let thread = index % 3 == 0 ? children[index / 3 % 5] : root
            let ended = date.addingTimeInterval(Double(index) * 30)
            source.consume(["method": "item/completed", "params": [
                "threadId": thread, "turnId": "\(thread)-turn-\(index / 40)",
                "completedAtMs": ended.timeIntervalSince1970 * 1000,
                "item": ["id": "item-\(index)", "type": "commandExecution", "status": "completed",
                         "command": "Inspect fixture", "durationMs": 1800,
                         "aggregatedOutput": updated.contains(index) ? "Updated output" : fullOutput]
            ]], received: ended)
        }
        source.selectedSession = root
        await source.flushCache()
        guard source.cacheError == nil else { throw StorageFailure.historyReadback }
        let expected = Dictionary(uniqueKeysWithValues: ([root] + children).flatMap { source.activities(in: $0) }
            .map { ($0.id, $0.commandOutput) })
        let historyBytes = try FileManager.default.contentsOfDirectory(
            at: run.appending(path: "sessions"), includingPropertiesForKeys: [.fileSizeKey]
        ).reduce(0) { try $0 + ($1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
        print("Saved sessions fixture: \(historyBytes) bytes, \(expected.count) activities")
        var restoreTimes: [Double] = []
        for _ in 0..<8 {
            let reopenedCache = SessionCache(directory: run.appending(path: "sessions"))
            let reopened = Workspace(telemetry: TelemetryStore(persistence: false), cache: reopenedCache)
            let start = ContinuousClock.now
            await reopened.restoreSavedData()
            restoreTimes.append(milliseconds(start.duration(to: .now)))
            let restored = ([root] + children).flatMap { reopened.activities(in: $0) }
            guard expected.count == 3_600, restored.count == expected.count,
                  reopened.selectedSession == root, reopened.cacheError == nil,
                  restored.allSatisfy({ expected[$0.id] == .some($0.commandOutput) }) else {
                throw StorageFailure.historyReadback
            }
        }
        print("Saved session restore (ms): \(restoreTimes)")
        let restoreP95 = percentile95(restoreTimes)
        print("Saved session restore p95: \(restoreP95) ms")
        let resumed = Workspace(telemetry: TelemetryStore(persistence: false),
                                cache: SessionCache(directory: run.appending(path: "sessions")))
        let child = children[0]
        let turn = "\(child)-turn-0"
        let liveOutput = "Output received during restore"
        resumed.consume(["method": "item/completed", "params": [
            "threadId": child, "turnId": turn,
            "item": ["id": "item-0", "type": "commandExecution", "aggregatedOutput": liveOutput]
        ]], received: date)
        await resumed.restoreSavedData()
        let liveID = "\(child)/\(turn)/item-0"
        let merged = ([root] + children).flatMap { resumed.activities(in: $0) }
        guard resumed.cacheError == nil, merged.count == expected.count,
              merged.allSatisfy({ $0.id == liveID ? $0.commandOutput == liveOutput : expected[$0.id] == .some($0.commandOutput) }),
              merged.contains(where: { $0.id == liveID }) else { throw StorageFailure.historyReadback }
        print("Saved session restore kept the live activity and all other saved outputs")
        try await checkSQLite(in: run.appending(path: "insights", directoryHint: .isDirectory), date: date)
        guard restoreP95 <= 150 else { throw StorageFailure.restoreBudget }
    }

    @MainActor
    private static func checkSQLite(in directory: URL, date: Date) async throws {
        let records = (0..<90_000).map { index in
            let metric = index.isMultiple(of: 30)
            let marker = index == 1 || index == 42_001 || index == 89_999 ? "sparse-marker" : "ordinary"
            return TelemetryRecord(kind: metric ? .metric : .event, name: metric ? "codex.fixture" : "codex.event",
                                   at: date.addingTimeInterval(Double(index)), session: "fixture-\(index % 30)",
                                   attributes: ["marker": marker], count: metric ? 2 : nil, sum: metric ? 120 : nil)
        }
        let store = TelemetryStore(directory: directory)
        let began = ContinuousClock.now
        for offset in stride(from: 0, to: records.count, by: 1_000) {
            store.append(Array(records[offset..<offset + 1_000]))
        }
        await store.flush()
        let ingestion = milliseconds(began.duration(to: .now))
        print("SQLite ingest and flush: \(ingestion) ms")
        guard store.error == nil else { throw StorageFailure.telemetryWrite }

        let reopened = TelemetryStore(directory: directory)
        let loadStart = ContinuousClock.now
        await reopened.restore()
        let reopen = milliseconds(loadStart.duration(to: .now))
        print("SQLite reopen and summary: \(reopen) ms")
        guard reopened.error == nil, reopened.total("fixture") == 360_000, reopened.mean("fixture") == 60 else {
            throw StorageFailure.telemetryReadback
        }
        let first = try await reopened.page(kind: nil, query: "", before: nil)
        let second = try await reopened.page(kind: nil, query: "", before: first.next)
        guard first.records.map(\.id) == records.suffix(100).reversed().map(\.id), first.next != nil,
              second.records.map(\.id) == records.dropLast(100).suffix(100).reversed().map(\.id) else {
            throw StorageFailure.telemetryReadback
        }

        var searchP95: [Double] = []
        for query in ["sparse-marker", "unmatched-marker"] {
            var times: [Double] = []
            let expected = query == "sparse-marker" ? [records[89_999].id, records[42_001].id, records[1].id] : []
            for _ in 0..<20 {
                let start = ContinuousClock.now
                let page = try await reopened.page(kind: .event, query: query, before: nil)
                times.append(milliseconds(start.duration(to: .now)))
                guard page.records.map(\.id) == expected, page.next == nil else {
                    throw StorageFailure.telemetryReadback
                }
            }
            print("SQLite search \(query) (ms): \(times)")
            let p95 = percentile95(times)
            print("SQLite search \(query) p95: \(p95) ms")
            searchP95.append(p95)
        }
        guard ingestion <= 5_000, reopen <= 25, searchP95.allSatisfy({ $0 <= 100 }) else {
            throw StorageFailure.telemetryBudget
        }
    }

    static func percentile95(_ readings: [Double]) -> Double {
        readings.sorted()[Int(ceil(Double(readings.count) * 0.95)) - 1]
    }
}
