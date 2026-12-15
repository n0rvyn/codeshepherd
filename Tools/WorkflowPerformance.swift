import AppKit
import Combine
import SwiftUI

@MainActor
enum WorkflowPerformance {
    enum Failure: Error {
        case render, eventTarget, eventConstruction, selection, filter, zoom, rangeSelection, unrelatedLayout
        case relatedLayout(String)
        case layoutBudget, interactionBudget, incompleteActivityDetails
        case unrelatedActivityRefresh
        case sessionTabHit(Workspace.Pane)
        case sessionSwitch(String)
        case waterfallScroll(String)
    }

    static func waterfallScroll(in directory: URL) throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let workspace = makeWaterfallScrollWorkspace()
        let window = makeWindow(workspace)
        defer { window.close() }
        _ = try render(window)
        func wheelSurface(in view: NSView) -> WorkflowPanSurface.PlotView? {
            if let surface = view as? WorkflowPanSurface.PlotView, case .sharedVertical = surface.mode {
                return surface
            }
            return view.subviews.lazy.compactMap(wheelSurface).first
        }
        guard let host = window.contentView, let surface = wheelSurface(in: host),
              let clip = surface.enclosingScrollView?.contentView, clip.isFlipped,
              case .sharedVertical(let chartWidth) = surface.mode else {
            throw Failure.waterfallScroll("Missing flipped shared chart viewport")
        }
        func wheel(_ delta: Int32, onChart: Bool) throws {
            guard let input = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                      wheel1: delta, wheel2: 0, wheel3: 0),
                  let event = NSEvent(cgEvent: input) else { throw Failure.eventConstruction }
            let visible = surface.visibleRect
            let point = CGPoint(x: onChart ? chartWidth / 2 : (surface.bounds.width + chartWidth) / 2,
                                y: visible.midY)
            guard event.hasPreciseScrollingDeltas, surface.route(event, at: point) else {
                throw Failure.waterfallScroll("Precise wheel event did not reach the chart")
            }
        }
        func layout() {
            RunLoop.main.run(until: Date.now.addingTimeInterval(0.001))
            host.layoutSubtreeIfNeeded()
        }
        let steps = 24
        let stride: Int32 = 64
        let top = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: -clip.documentRect.height)).minY
        let bottom = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: clip.documentRect.height)).minY
        let startingY = top + 128
        guard bottom >= startingY + CGFloat(steps) * CGFloat(stride) + 128 else {
            throw Failure.waterfallScroll("Fixture did not expose enough vertical history")
        }
        try wheel(Int32((clip.bounds.minY - startingY).rounded()), onChart: true)
        layout()
        let start = clip.bounds.minY
        guard abs(start - startingY) < 2 else {
            throw Failure.waterfallScroll("Fixture did not reach its starting offset")
        }
        let startImage = try render(window)
        try save(startImage, to: directory.appending(path: "start.png"))
        print("Waterfall viewport capture \(startImage.pixelsWide) × \(startImage.pixelsHigh) pixels")
        var csv = ["trial,direction,step,offset,update_ms,paint_ms,total_ms"]
        for trial in 0...3 {
            for (direction, delta) in [("down", -stride), ("up", stride)] {
                var updates: [Double] = []
                var totals: [Double] = []
                for step in 1...steps {
                    let before = clip.bounds.minY
                    let began = ContinuousClock.now
                    try wheel(delta, onChart: step.isMultiple(of: 2))
                    layout()
                    let updated = ContinuousClock.now
                    let image = try render(window)
                    let finished = ContinuousClock.now
                    let after = clip.bounds.minY
                    guard abs(after - before + CGFloat(delta)) < 2 else {
                        throw Failure.waterfallScroll("Wrong offset walking \(direction) at step \(step): \(before) → \(after)")
                    }
                    if trial == 0, step == steps {
                        try save(image, to: directory.appending(path: "\(direction).png"))
                    }
                    guard trial > 0 else { continue }
                    let update = Benchmark.milliseconds(began.duration(to: updated))
                    let paint = Benchmark.milliseconds(updated.duration(to: finished))
                    let total = Benchmark.milliseconds(began.duration(to: finished))
                    updates.append(update)
                    totals.append(total)
                    csv.append("\(trial),\(direction),\(step),\(after),\(update),\(paint),\(total)")
                }
                if trial > 0 {
                    print(String(format: "%@[%d] update p95 %.2f ms, bitmap p95 %.2f ms",
                                 direction, trial,
                                 Benchmark.percentile95(updates), Benchmark.percentile95(totals)))
                }
            }
            guard abs(clip.bounds.minY - start) < 2 else {
                throw Failure.waterfallScroll("Reverse replay did not return to its starting offset")
            }
        }
        try (csv.joined(separator: "\n") + "\n").write(to: directory.appending(path: "scroll.csv"),
                                                      atomically: true, encoding: .utf8)
        let stationary = try (0..<steps).map { _ in
            let began = ContinuousClock.now
            _ = try render(window)
            return Benchmark.milliseconds(began.duration(to: .now))
        }
        print(String(format: "Stationary bitmap p95 %.2f ms", Benchmark.percentile95(stationary)))
    }

    private static func makeWaterfallScrollWorkspace() -> Workspace {
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        let root = "scroll-session"
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        let lanes = [root] + (1...5).map { "scroll-agent-\($0)" }
        for lane in lanes {
            var thread: JSONObject = ["id": lane, "name": lane, "status": ["type": "idle"]]
            if lane != root { thread["parentThreadId"] = root }
            workspace.consume(["method": "thread/started", "params": ["thread": thread]], received: time)
        }
        for index in 0..<3_600 {
            let id = "event-\(index)"
            let message = index.isMultiple(of: 4)
            let lane = message || !index.isMultiple(of: 3) ? root : lanes[1 + index / 3 % 5]
            let at = time.addingTimeInterval(Double(index))
            let item: JSONObject = message
                ? ["id": id, "type": "agentMessage", "text": "Read source and checked the result."]
                : ["id": id, "type": "commandExecution", "command": "Inspect source \(index)",
                   "status": "completed", "durationMs": index.isMultiple(of: 5) ? 18_000 : 450]
            workspace.consume(["method": "item/completed", "params": [
                "threadId": lane, "turnId": "turn-\(index / 40)",
                "completedAtMs": at.timeIntervalSince1970 * 1000, "item": item
            ]], received: at)
        }
        workspace.selectedSession = root
        return workspace
    }

    static func sessionSwitch(route: String, in directory: URL) async throws {
        setlinebuf(stdout)
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let history = directory.appending(path: "Sessions", directoryHint: .isDirectory)
        let source = Workspace(telemetry: TelemetryStore(persistence: false), cache: SessionCache(directory: history))
        await source.restoreSavedData()
        _ = Benchmark.makeRenderWorkspace(in: source)
        guard let dense = source.selectedSession else { throw Failure.sessionSwitch("missing long session") }
        let short = "short-session"
        source.consume(["method": "thread/started", "params": ["thread": ["id": short, "name": "Short session"]]])
        source.consume(["method": "item/completed", "params": ["threadId": short, "turnId": "short-turn",
                         "item": ["id": "short-item", "type": "agentMessage", "text": "Fixture ready."]]])
        source.selectedSession = short
        await source.flushCache()
        guard source.cacheError == nil else { throw Failure.sessionSwitch("fixture save") }
        defer {
            WorkView.sessionRowsTarget = nil
            WorkView.openTabTarget = nil
            WorkflowView.filterTarget = nil
            WorkflowView.liveActivityRead = nil
            WorkflowView.measurement = nil
        }

        for trial in 0..<5 {
            var rowLocations: [String: CGPoint] = [:]
            WorkView.sessionRowsTarget = { rowLocations[$0] = $1 }
            let saved = directory.appending(path: "trial-\(trial + 1)", directoryHint: .isDirectory)
            try FileManager.default.copyItem(at: history, to: saved)
            let workspace = Workspace(telemetry: TelemetryStore(persistence: false), cache: SessionCache(directory: saved))
            await workspace.restoreSavedData()
            let ids = workspace.lanes(dense).map(\.session.id)
            guard workspace.selectedSession == short,
                  ids.allSatisfy({ !workspace.hasActivities(in: $0) }) else {
                throw Failure.sessionSwitch("cold destination already loaded")
            }
            // Open both tabs without reading the long history until the first event.
            workspace.selectedSession = dense
            workspace.selectedSession = short
            var tabs: [String: CGRect] = [:]
            WorkView.openTabTarget = { tabs[$0] = $1 }
            for id in [short, dense] {
                SessionChatDraft.saved(in: workspace, thread: id).edit("Unsent " + id)
            }
            let window = makeWindow(workspace)
            defer { window.close() }
            window.setFrameOrigin(CGPoint(x: -10_000, y: -10_000))
            window.orderBack(nil)
            try await Task.sleep(for: .milliseconds(30))
            _ = try render(window)
            guard let host = window.contentView else { throw Failure.eventTarget }
            let inset = window.frame.height - host.bounds.height
            var captured = Set<String>()
            func select(_ target: String, phase: String, details: () -> Bool) async throws {
                guard let tab = tabs[target], let row = rowLocations[target] else {
                    throw Failure.sessionSwitch("missing target for " + phase)
                }
                let previous = workspace.selectedSession
                let start = ContinuousClock.now
                switch route {
                case "switch-tabs":
                    let point = CGPoint(x: tab.midX, y: window.frame.height - tab.midY)
                    guard let button = host.hitTest(point) as? NSButton,
                          button.sendAction(button.action, to: button.target) else { throw Failure.eventTarget }
                case "switch-keys":
                    guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                        modifierFlags: .control, timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, characters: "\t",
                        charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)
                    else { throw Failure.eventConstruction }
                    NSApp.sendEvent(event)
                default:
                    try mouseClick(window, at: CGPoint(x: row.x, y: row.y - inset))
                }
                func awaitState(_ predicate: () -> Bool) async throws -> Double {
                    while !predicate(), start.duration(to: .now) < .seconds(4) {
                        try await Task.sleep(for: .milliseconds(1))
                    }
                    guard predicate() else { throw Failure.sessionSwitch(phase) }
                    return Benchmark.milliseconds(start.duration(to: .now))
                }
                let selected = try await awaitState { workspace.selectedSession == target }
                // The selected tab replaces its native activation button with a title editor.
                // A synchronous model change alone can still capture the outgoing pane.
                _ = try await awaitState {
                    guard let previous, let frame = tabs[previous] else { return false }
                    return host.hitTest(CGPoint(x: frame.midX, y: window.frame.height - frame.midY)) is NSButton
                }
                host.layoutSubtreeIfNeeded()
                let laidOut = Benchmark.milliseconds(start.duration(to: .now))
                let strip = host.convert(CGRect(x: 0, y: window.frame.height - tab.maxY,
                                                width: host.bounds.width, height: tab.height), from: nil)
                guard let highlight = host.bitmapImageRepForCachingDisplay(in: strip) else { throw Failure.render }
                host.cacheDisplay(in: strip, to: highlight)
                let highlighted = Benchmark.milliseconds(start.duration(to: .now))
                let ready = try await awaitState(details)
                let image = try render(window)
                let usable = Benchmark.milliseconds(start.duration(to: .now))
                guard workspace.selected?.id == target, workspace.pane == .workflow,
                      SessionChatDraft.saved(in: workspace, thread: target).text == "Unsent " + target
                else { throw Failure.sessionSwitch("incorrect destination or draft") }
                print(String(format: "%@[%d] selected %.2f ms, layout %.2f ms, strip %.2f ms, data %.2f ms, bitmap %.2f ms",
                             phase, trial + 1, selected, laidOut, highlighted, ready, usable))
                if trial == 0, captured.insert(phase).inserted {
                    if phase == "first-long" {
                        print("Session switch bitmap \(image.pixelsWide)x\(image.pixelsHigh)")
                    }
                    try save(highlight, to: directory.appending(path: phase + "-strip.png"))
                    try save(image, to: directory.appending(path: phase + ".png"))
                }
            }
            func historyComplete() -> Bool {
                ids.reduce(0) { $0 + workspace.activities(in: $1).count } == 3_600
            }
            var temporaryHistoryReads = 0
            WorkflowView.liveActivityRead = {
                if workspace.selectedSession == dense, workspace.hasActivities(in: dense) {
                    temporaryHistoryReads += 1
                }
            }
            try await select(dense, phase: "first-long", details: historyComplete)
            WorkflowView.liveActivityRead = nil
            guard temporaryHistoryReads == 0 else {
                throw Failure.sessionSwitch("Vertical Workflow mounted a temporary activity list during restore")
            }
            for _ in 0..<4 {
                try await select(short, phase: "repeat-short") { workspace.hasActivities(in: short) }
                try await select(dense, phase: "repeat-long", details: historyComplete)
            }
            var toolbar: CGPoint?
            WorkflowView.filterTarget = { toolbar = $0 }
            workspace.objectWillChange.send()
            await Task.yield()
            _ = try render(window)
            guard let toolbarBefore = toolbar,
                  let activity = workspace.activities(in: dense).first else {
                throw Failure.sessionSwitch("missing inspector target")
            }
            workspace.select(activity)
            try await Task.sleep(for: .milliseconds(50))
            _ = try render(window)
            guard (toolbar?.x ?? toolbarBefore.x) < toolbarBefore.x - 200 else {
                throw Failure.sessionSwitch("inspector did not open")
            }
            try await select(short, phase: "repeat-short-from-inspector") { workspace.hasActivities(in: short) }
            try await select(dense, phase: "repeat-long-with-inspector", details: historyComplete)
            guard (toolbar?.x ?? toolbarBefore.x) < toolbarBefore.x - 200 else {
                throw Failure.sessionSwitch("inspector did not reopen")
            }
            WorkflowView.filterTarget = nil

            if trial == 4 {
                try await select(short, phase: "leave-before-history-update") { workspace.hasActivities(in: short) }
                let thread = ids.last ?? dense
                let itemID = "background-activity"
                let turn = "background-turn"
                let activityID = "\(thread)/\(turn)/\(itemID)"
                var layoutIDs: [String] = []
                WorkflowView.measurement = { if case .layout(_, let ids) = $0 { layoutIDs = ids } }
                workspace.consume(["method": "item/completed", "params": ["threadId": thread, "turnId": turn,
                    "item": ["id": itemID, "type": "agentMessage", "text": "Received while away."]]])
                try await select(dense, phase: "return-after-history-update") { workspace.workflowActivity(activityID) != nil }
                guard layoutIDs.count == 3_601, layoutIDs.contains(activityID) else {
                    throw Failure.sessionSwitch("returning Workflow did not include background activity")
                }
            }
        }
        print("\(route) complete")
    }

    static func sessionTabs(in directory: URL) throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let workspace = Benchmark.makeRenderWorkspace()
        var targets: [Workspace.Pane: CGRect] = [:]
        var workflowLayout: [Double] = []
        WorkView.sessionTabTarget = { targets[$0] = $1 }
        WorkflowView.measurement = {
            if case .layout(let duration, _) = $0 { workflowLayout.append(Benchmark.milliseconds(duration)) }
        }
        let window = makeWindow(workspace)
        defer {
            WorkView.sessionTabTarget = nil
            WorkflowView.measurement = nil
            window.close()
        }
        _ = try render(window)
        guard let host = window.contentView else { throw Failure.eventTarget }
        let inset = window.frame.height - host.bounds.height
        let order: [Workspace.Pane] = [.changes, .review, .insight, .workflow]
        var readings: [Workspace.Pane: [Double]] = [:]
        for trial in 0..<12 {
            for pane in order {
                guard let frame = targets[pane], !frame.isEmpty else { throw Failure.eventTarget }
                let hit = CGPoint(x: frame.midX, y: frame.minY + 8 - inset)
                let reading = try measure(window, perform: { try mouseClick(window, at: hit) },
                                          check: { workspace.pane == pane }, failure: .sessionTabHit(pane))
                readings[pane, default: []].append(reading.ms)
                if trial == 0 { try save(reading.image, to: directory.appending(path: "\(pane.rawValue).png")) }
            }
        }
        for pane in order {
            let times = readings[pane, default: []]
            print("\(pane.rawValue) click to bitmap (ms): \(times)")
            print("\(pane.rawValue) p95: \(Benchmark.percentile95(times)) ms")
        }
        print("Workflow layout builds and durations (ms): \(workflowLayout)")
        for pane in order {
            guard let frame = targets[pane], !frame.isEmpty else { throw Failure.eventTarget }
            let hit = CGPoint(x: frame.midX, y: frame.maxY - 5 - inset)
            try mouseClick(window, at: hit)
            _ = try render(window)
            guard workspace.pane == pane else { throw Failure.sessionTabHit(pane) }
        }
    }

    static func run(in directory: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var layoutTimes: [Double] = []
        var detailIDs: [String] = []
        var filter: Set<WorkflowCategory> = []
        var zoom: DateInterval?
        var selectedRange: DateInterval?
        var rangeDetailBuilds = 0
        WorkflowView.measurement = { measurement in
            switch measurement {
            case .layout(let duration, let ids):
                layoutTimes.append(Benchmark.milliseconds(duration))
                detailIDs = ids
            case .filter(let hidden): filter = hidden
            case .zoom(let range): zoom = range
            case .range(let range): selectedRange = range
            case .scrolledRange: break
            case .rangeDetail: rangeDetailBuilds += 1
            }
        }
        defer { WorkflowView.measurement = nil }

        let workspace = makeInteractionWorkspace()
        var marker: CGPoint?
        var filterTarget: CGPoint?
        var timeRuler: CGRect?
        WorkflowView.timeRulerTarget = { timeRuler = $0 }
        WorkflowView.filterTarget = { filterTarget = $0 }
        WorkflowView.interactionTarget = ("narrow", { marker = $0 })
        let fixture = makeWindow(workspace)
        defer {
            fixture.close()
            WorkflowView.interactionTarget = nil
            WorkflowView.filterTarget = nil
            WorkflowView.timeRulerTarget = nil
        }
        try save(render(fixture), to: directory.appending(path: "workflow-before.png"))
        guard let initialMarker = marker, let host = fixture.contentView else {
            throw Failure.eventTarget
        }
        let titlebarInset = fixture.frame.height - host.bounds.height
        let hit = CGPoint(x: initialMarker.x, y: initialMarker.y - titlebarInset)
        let plotHit = CGPoint(x: hit.x + 90, y: hit.y)
        var clickTimes: [Double] = []
        var filterTimes: [Double] = []
        var zoomTimes: [Double] = []
        for trial in 0..<12 {
            workspace.clearInspectorSelection()
            RunLoop.main.run(until: Date.now.addingTimeInterval(0.01))
            _ = try render(fixture)
            guard let marker else { throw Failure.eventTarget }
            let target = CGPoint(x: marker.x, y: marker.y - titlebarInset)
            let click = try measure(fixture, perform: { try mouseClick(fixture, at: target) },
                                    check: { workspace.activity?.item == "narrow" }, failure: .selection)
            clickTimes.append(click.ms)
            if trial == 0 { try save(click.image, to: directory.appending(path: "workflow-selected.png")) }
        }
        WorkflowView.interactionTarget = nil
        workspace.clearInspectorSelection()
        RunLoop.main.run(until: Date.now.addingTimeInterval(0.01))
        _ = try render(fixture)
        guard let filterTarget else { throw Failure.eventTarget }
        let filters = CGPoint(x: filterTarget.x, y: filterTarget.y - titlebarInset)
        try mouseClick(fixture, at: filters)
        _ = try render(fixture)
        guard let filterButton = findButton(in: host, label: WorkflowCategory.guardian.title) else {
            throw Failure.eventTarget
        }
        let filterCenter = filterButton.convert(CGPoint(x: filterButton.bounds.midX, y: filterButton.bounds.midY), to: host)
        let filterHit = CGPoint(x: filterCenter.x, y: host.isFlipped ? filterCenter.y : host.bounds.height - filterCenter.y)
        for trial in 0..<12 {
            let expected: Set<WorkflowCategory> = trial.isMultiple(of: 2) ? [.guardian] : []
            let toggled = try measure(fixture, perform: { try mouseClick(fixture, at: filterHit) },
                                      check: { filter == expected }, failure: .filter)
            filterTimes.append(toggled.ms)
            if trial == 0 { try save(toggled.image, to: directory.appending(path: "workflow-filtered.png")) }
        }
        try mouseClick(fixture, at: filters)
        _ = try render(fixture)
        for trial in 0..<12 {
            let pinched = try measure(fixture, perform: { try magnify(fixture, at: plotHit, by: 1) },
                                      check: { zoom.map { (110..<125).contains($0.duration) } ?? false }, failure: .zoom)
            zoomTimes.append(pinched.ms)
            if trial == 0 { try save(pinched.image, to: directory.appending(path: "workflow-zoomed.png")) }
            _ = try measure(fixture, perform: { try magnify(fixture, at: plotHit, by: -0.5) },
                            check: { zoom == nil }, failure: .zoom)
        }
        var exceedsInteractionBudget = false
        for (name, readings, budget) in [("click", clickTimes, 200.0), ("filter", filterTimes, 100.0), ("zoom", zoomTimes, 120.0)] {
            let p95 = Benchmark.percentile95(readings)
            print("Workflow \(name) to bitmap (ms): \(readings)")
            print("Workflow \(name) p95: \(p95) ms (budget \(budget) ms)")
            if p95 > budget { exceedsInteractionBudget = true }
        }

        guard let timeRuler else { throw Failure.eventTarget }
        let rangeStart = CGPoint(x: timeRuler.midX, y: timeRuler.minY + 45 - titlebarInset)
        WorkflowView.timeRulerTarget = nil
        let longHistory = Benchmark.makeRenderWorkspace()
        let root = longHistory.selectedSession!
        longHistory.consume(["method": "thread/started", "params": ["thread": ["id": "other", "name": "Other"]]])
        let window = makeWindow(longHistory)
        defer { window.close() }
        _ = try render(window)
        await Task.yield()
        _ = try render(window)
        let originalActivities = longHistory.lanes(root).flatMap { longHistory.activities(in: $0.session.id) }
        guard detailIDs.count == 3_600, originalActivities.count == 3_600,
              Set(detailIDs) == Set(originalActivities.map(\.id)) else {
            throw Failure.incompleteActivityDetails
        }
        layoutTimes.removeAll()
        var refreshes = 0
        let observer = longHistory.objectWillChange.sink { refreshes += 1 }
        defer { observer.cancel() }
        let date = Date(timeIntervalSince1970: 1_700_108_000)
        for count in 0..<20 {
            let prior = layoutTimes.count
            let newcomer = "new-session-\(count)"
            for id in ["other", newcomer, root] {
                let previousRefreshes = refreshes
                let wire: JSONObject = ["method": "item/completed", "params": [
                    "threadId": id, "turnId": "benchmark-turn",
                    "item": ["type": "commandExecution", "id": "update-\(count)", "command": "Inspect source"]
                ]]
                longHistory.consume(wire, received: date.addingTimeInterval(Double(count)))
                // Workspace publishes activity batches in a separate main-actor task.
                // A yield alone can resume this check before that task runs.
                if id == root {
                    let deadline = ContinuousClock.now + .milliseconds(200)
                    while refreshes == previousRefreshes, ContinuousClock.now < deadline {
                        try await Task.sleep(for: .milliseconds(1))
                    }
                    guard refreshes > previousRefreshes else {
                        throw Failure.relatedLayout("no selected-session refresh on update \(count)")
                    }
                } else {
                    try await Task.sleep(for: .milliseconds(2))
                }
                _ = try render(window)
                if id == root {
                    let deadline = ContinuousClock.now + .milliseconds(200)
                    while layoutTimes.count == prior, ContinuousClock.now < deadline {
                        try await Task.sleep(for: .milliseconds(1))
                        _ = try render(window)
                    }
                }
                if id == "other", refreshes != previousRefreshes { throw Failure.unrelatedActivityRefresh }
                if id != root, layoutTimes.count != prior { throw Failure.unrelatedLayout }
            }
            guard layoutTimes.count == prior + 1 else {
                throw Failure.relatedLayout("update \(count) produced \(layoutTimes.count - prior) layouts")
            }
            longHistory.consume(["method": "turn/completed", "params": [
                "threadId": newcomer, "turn": ["id": "turn-\(count)", "status": "completed"]
            ]], received: date.addingTimeInterval(Double(count)))
            await Task.yield()
            _ = try render(window)
            guard layoutTimes.count == prior + 1 else { throw Failure.unrelatedLayout }
        }
        let layoutP95 = Benchmark.percentile95(layoutTimes)
        print("Workflow unrelated updates: 60, rebuilds: 0")
        print("Workflow completions in an existing unrelated session: 20, refresh notifications: 0")
        print("Workflow selected-session rebuilds (ms): \(layoutTimes)")
        print("Workflow selected-session rebuild p95: \(layoutP95) ms")

        longHistory.consume(["method": "item/commandExecution/requestApproval", "id": 2, "params": [
            "threadId": root, "turnId": "benchmark-turn", "itemId": "approval", "reason": "Confirm scope"
        ]], received: date)
        await Task.yield()
        _ = try render(window)
        guard layoutTimes.count == 21, longHistory.pending.count == 1 else {
            throw Failure.relatedLayout("request start produced \(layoutTimes.count - 20) layouts")
        }
        longHistory.consume(["method": "serverRequest/resolved", "params": ["threadId": root, "requestId": 2]],
                            received: date.addingTimeInterval(1))
        await Task.yield()
        _ = try render(window)
        guard layoutTimes.count == 22, longHistory.pending.isEmpty else {
            throw Failure.relatedLayout("request resolution produced \(layoutTimes.count - 21) layouts")
        }
        // Waterfall activity buttons call the same Workspace selection action as this loop.
        for item in originalActivities {
            longHistory.select(item)
            guard longHistory.activity?.id == item.id else { throw Failure.selection }
        }
        print("Workflow activity history: all \(originalActivities.count) fixture items resolved by selection")
        try checkRangeDrag(fixture, from: rangeStart,
                           range: { selectedRange }, detailBuilds: { rangeDetailBuilds }, directory: directory)
        guard layoutP95 <= 16 else { throw Failure.layoutBudget }
        guard !exceedsInteractionBudget else { throw Failure.interactionBudget }
    }

    private static func checkRangeDrag(_ window: NSWindow, from start: CGPoint,
                                       range: () -> DateInterval?, detailBuilds: () -> Int, directory: URL) throws {
        guard let host = window.contentView else { throw Failure.eventTarget }
        let anchor = CGPoint(x: start.x, y: host.bounds.height - start.y)
        guard let target = host.hitTest(anchor), !(target is NSButton) else { throw Failure.eventTarget }
        func event(_ type: NSEvent.EventType, y: CGFloat) throws -> NSEvent {
            guard let value = NSEvent.mouseEvent(with: type, location: CGPoint(x: anchor.x, y: y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { throw Failure.eventConstruction }
            return value
        }
        let before = detailBuilds()
        target.mouseDown(with: try event(.leftMouseDown, y: anchor.y))
        let length: CGFloat = 220
        var readings: [Double] = []
        for index in 1...16 {
            let signal = try event(.leftMouseDragged, y: anchor.y - length * CGFloat(index) / 16)
            let start = ContinuousClock.now
            target.mouseDragged(with: signal)
            RunLoop.main.run(until: Date.now.addingTimeInterval(0.001))
            readings.append(Benchmark.milliseconds(start.duration(to: .now)))
        }
        guard range() == nil, detailBuilds() == before else { throw Failure.rangeSelection }
        let selected = try measure(window, perform: {
            target.mouseUp(with: try event(.leftMouseUp, y: anchor.y - length))
        }, check: {
            range().map { $0.duration > 0 && $0.duration < 235 } == true && detailBuilds() == before + 1
        }, failure: .rangeSelection)
        print("Workflow range pointer handling p95: \(Benchmark.percentile95(readings)) ms")
        print("Workflow range release to bitmap: \(selected.ms) ms")
        print("Workflow range detail rebuilds: 0 while dragging, 1 after release")
        try save(selected.image, to: directory.appending(path: "workflow-selected-range.png"))
    }

    private static func makeInteractionWorkspace() -> Workspace {
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false))
        let root = "preview"
        let guardian = "guardian"
        let agent = "agent"
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        func emit(_ method: String, _ params: JSONObject, at seconds: Double = 0, request: Int? = nil) {
            var message: JSONObject = ["method": method, "params": params]
            if let request { message["id"] = request }
            workspace.consume(message, received: time.addingTimeInterval(seconds))
        }
        func thread(_ id: String, name: String, parent: String? = nil) {
            var session: JSONObject = ["id": id, "name": name, "cwd": "/Projects/Checkout", "status": ["type": "idle"]]
            if let parent { session["parentThreadId"] = parent }
            emit("thread/started", ["thread": session])
            emit("turn/started", ["threadId": id, "turn": ["id": id + "-turn", "status": "inProgress"]])
        }
        func item(_ id: String, _ kind: String, thread: String, from start: Double, to end: Double,
                  fields: JSONObject = [:]) {
            var record = fields
            record["id"] = id
            record["type"] = kind
            let params: JSONObject = ["threadId": thread, "turnId": thread + "-turn", "item": record]
            emit("item/started", params, at: start)
            emit("item/completed", params, at: end)
        }
        thread(root, name: "Investigate checkout failures")
        thread(agent, name: "Test runner", parent: root)
        thread(guardian, name: "Guardian review", parent: root)
        item("prompt", "userMessage", thread: root, from: 1, to: 1,
             fields: ["content": [["type": "text", "text": "Investigate checkout failures"]]])
        // Keep the point marker inside the initial vertical viewport so the click reaches its control.
        item("narrow", "commandExecution", thread: root, from: 10, to: 10, fields: ["command": "Check status"])
        item("plan", "plan", thread: root, from: 15, to: 38, fields: ["text": "Trace checkout"])
        item("tool", "commandExecution", thread: root, from: 41, to: 65, fields: ["command": "Inspect checkout logs"])
        item("coordinate", "collabAgentToolCall", thread: root, from: 68, to: 87, fields: ["tool": "spawnAgent"])
        item("edit", "fileChange", thread: root, from: 89, to: 116, fields: ["changes": [["path": "Checkout.swift"]]])
        item("response", "agentMessage", thread: root, from: 151, to: 178, fields: ["text": "Found an invalid order state."])
        item("test", "commandExecution", thread: agent, from: 86, to: 130,
             fields: ["command": "Run checkout tests", "status": "failed"])
        item("review", "agentMessage", thread: guardian, from: 119, to: 149, fields: ["text": "Reviewed the operation"])
        item("other", "contextCompaction", thread: root, from: 181, to: 205)
        emit("item/commandExecution/requestApproval", [
            "threadId": root, "turnId": root + "-turn", "itemId": "approval",
            "reason": "Review the test command."
        ], at: 209, request: 1)
        emit("serverRequest/resolved", ["threadId": root, "requestId": 1], at: 234)
        for id in [root, agent, guardian] {
            emit("turn/completed", ["threadId": id, "turn": ["id": id + "-turn", "status": "completed"]], at: 235)
        }
        workspace.selectedSession = root
        return workspace
    }

    private static func makeWindow(_ workspace: Workspace) -> NSWindow {
        // The fixture reads defaults from its own domain for reproducible legend and palette.
        let defaults = UserDefaults(suiteName: "CodeShepherd.WorkflowPerformance." + UUID().uuidString)!
        let frame = NSRect(x: 0, y: 0, width: 1420, height: 850)
        let host = NSHostingView(rootView: WorkView(workspace: workspace)
            .frame(width: frame.width, height: frame.height)
            .defaultAppStorage(defaults)
            .environment(\.colorScheme, .dark))
        host.frame = frame
        let window = OffscreenWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        return window
    }

    private static func measure(_ window: NSWindow, perform: () throws -> Void, check: () -> Bool,
                                failure: Failure) throws -> (ms: Double, image: NSBitmapImageRep) {
        let start = ContinuousClock.now
        try perform()
        repeat {
            RunLoop.main.run(until: Date.now.addingTimeInterval(0.001))
            let image = try render(window)
            let elapsed = start.duration(to: .now)
            if check() { return (Benchmark.milliseconds(elapsed), image) }
        } while start.duration(to: .now) < .seconds(1)
        throw failure
    }

    private static func render(_ window: NSWindow) throws -> NSBitmapImageRep {
        guard let host = window.contentView else { throw Failure.render }
        host.layoutSubtreeIfNeeded()
        guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw Failure.render }
        host.cacheDisplay(in: host.bounds, to: image)
        return image
    }

    private static func save(_ image: NSBitmapImageRep, to url: URL) throws {
        guard let data = image.representation(using: .png, properties: [:]) else { throw Failure.render }
        try data.write(to: url)
    }

    private static func mouseClick(_ window: NSWindow, at topLeft: CGPoint) throws {
        guard let host = window.contentView else { throw Failure.eventTarget }
        let point = NSPoint(x: topLeft.x, y: host.bounds.height - topLeft.y)
        guard let target = host.hitTest(point) else { throw Failure.eventTarget }
        func mouseEvent(_ type: NSEvent.EventType) throws -> NSEvent {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { throw Failure.eventConstruction }
            return event
        }
        let down = try mouseEvent(.leftMouseDown)
        let up = try mouseEvent(.leftMouseUp)
        if target is NSButton {
            // Native buttons wait for mouse-up inside their tracking loop.
            NSApp.postEvent(up, atStart: true)
            target.mouseDown(with: down)
        } else {
            target.mouseDown(with: down)
            target.mouseUp(with: up)
        }
    }

    private static func findButton(in view: NSView, label: String) -> NSButton? {
        if let button = view as? NSButton, button.accessibilityLabel() == label { return button }
        return view.subviews.lazy.compactMap { findButton(in: $0, label: label) }.first
    }

    private static func magnify(_ window: NSWindow, at topLeft: CGPoint, by delta: CGFloat) throws {
        guard let host = window.contentView else { throw Failure.eventTarget }
        let point = NSPoint(x: topLeft.x, y: host.bounds.height - topLeft.y)
        guard let target = host.hitTest(point) else { throw Failure.eventTarget }
        let events: [(CGFloat, NSEvent.Phase)] = [(0, .began), (delta / 2, .changed), (delta / 2, .changed), (0, .ended)]
        for (amount, phase) in events {
            target.magnify(with: FixtureMagnificationEvent(window: window, at: point, amount: amount, phase: phase))
        }
    }
}

private final class OffscreenWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

private final class FixtureMagnificationEvent: NSEvent {
    let target: NSWindow
    let point: NSPoint
    let amount: CGFloat
    let gesturePhase: NSEvent.Phase

    init(window: NSWindow, at point: NSPoint, amount: CGFloat, phase: NSEvent.Phase) {
        target = window
        self.point = point
        self.amount = amount
        gesturePhase = phase
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    override var type: EventType { .magnify }
    override var phase: Phase { gesturePhase }
    override var window: NSWindow? { target }
    override var windowNumber: Int { target.windowNumber }
    override var locationInWindow: NSPoint { point }
    override var magnification: CGFloat { amount }
    override var timestamp: TimeInterval { ProcessInfo.processInfo.systemUptime }
    override var modifierFlags: ModifierFlags { [] }
}
