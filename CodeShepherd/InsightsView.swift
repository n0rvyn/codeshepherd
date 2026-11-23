import Charts
import SwiftUI

struct InsightsView: View {
    @MainActor static var findingTarget: (id: String, locate: (CGPoint) -> Void)?
    @ObservedObject var workspace: Workspace
    @ObservedObject var telemetry: TelemetryStore
    @State private var query = ""
    @State private var filter = "All"
    @State private var rows: [TelemetryRecord] = []
    @State private var nextPage: Int64?
    @State private var newestRecord: Int64?
    @State private var loadedFilter: SignalFilter?
    @State private var pageError: String?
    @State private var showingPropagation = false
    @State private var showingCollector = false
    @State private var showingLatency = false
    @State private var showingTelemetry = false
    @State private var sessionID: String?
    @State private var ranking: Ranking = .elapsed
    @State private var showingAgentActivity = false

    private enum Ranking: String, CaseIterable, Identifiable {
        case elapsed = "Turn time", tools = "Tool calls", approval = "Approval wait"
        var id: Self { self }

        func value(_ timing: WorkflowAgentTiming) -> Double? {
            switch self {
            case .elapsed: timing.elapsed
            case .tools: Double(timing.tools.count)
            case .approval: timing.approvalTime
            }
        }

        func display(_ timing: WorkflowAgentTiming) -> String {
            if self == .tools { return timing.tools.count.formatted() }
            return WorkflowAgentTiming.durationLabel(value(timing))
        }
    }

    private var codexSessions: [Session] {
        workspace.sessions.values.filter { $0.parent == nil && !ClaudeCode.contains($0.id) }.sorted {
            if ($0.status == "active") != ($1.status == "active") { return $0.status == "active" }
            return ($0.updated ?? .distantPast, $0.id) > ($1.updated ?? .distantPast, $1.id)
        }
    }

    private var observedSession: String? {
        let preferred = sessionID ?? workspace.selectedSession
        return codexSessions.first { $0.id == preferred }?.id ?? codexSessions.first?.id
    }

    private struct SignalFilter: Hashable {
        let kind: TelemetryRecord.Kind?
        let query: String
        let spans: TelemetrySpanFilter?
    }

    private struct Refresh: Hashable {
        let filter: SignalFilter
        let revision: Int
    }

    private var signalFilter: SignalFilter {
        SignalFilter(kind: ["Metrics": .metric, "Events": .event, "Traces": .span][filter], query: query,
                     spans: ["Retrieval": .retrieval, "Failed Spans": .failed][filter])
    }

    private struct Metric: Identifiable {
        let title: String
        let value: Double?
        let unit: String
        var outcomes: MetricOutcomes? = nil
        var id: String { title }

        init(title: String, value: Double?, unit: String) {
            self.title = title
            self.value = value
            self.unit = unit
        }

        init(title: String, outcomes: MetricOutcomes) {
            self.init(title: title, value: outcomes.hasClassifiedSamples ? outcomes.failed : nil, unit: "")
            self.outcomes = outcomes
        }
    }

    var body: some View {
        if let focus = workspace.traceFocus {
            TraceExplorer(traceID: focus.traceID, focusedSpan: focus.spanID, telemetry: telemetry, workspace: workspace) {
                workspace.returnToInsights()
            } openTrace: { workspace.openTrace(TraceFocus(traceID: $0)) }
            .id(focus)
        } else {
            overview
                .sheet(isPresented: $showingPropagation) {
                    PropagationProbeView(workspace: workspace, telemetry: telemetry) { focus in
                        showingPropagation = false
                        workspace.openTrace(focus)
                    }
                }
                .sheet(isPresented: $showingCollector) {
                    LocalCollectorView(workspace: workspace)
                }
                .sheet(isPresented: $showingLatency) {
                    LatencyDistributionView(telemetry: telemetry) { metric in
                        filter = "Metrics"
                        query = metric.rawValue
                        showingLatency = false
                    }
                }
        }
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                sessionOverview
                Divider()
                telemetryOverview
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(26)
        }
    }

    private var sessionOverview: some View {
        let session = observedSession
        return VStack(alignment: .leading, spacing: 15) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Session Insights").font(.largeTitle.bold())
                }
                Spacer()
                if let session {
                    Picker("Session", selection: Binding(get: { session }, set: { sessionID = $0 })) {
                        ForEach(codexSessions) { row in
                            Text(row.title).tag(row.id)
                        }
                    }
                    .labelsHidden()
                    .accessibilityLabel("Session")
                    .frame(maxWidth: 270)
                }
            }
            if let session {
                if workspace.lanes(session).contains(where: {
                    workspace.runtimeConnected(for: $0.session.id) && workspace.liveTurns[$0.session.id] != nil
                }) {
                    TimelineView(.periodic(from: .now, by: 1)) { clock in
                        sessionActivity(workspace.workflowTimings(in: session, now: clock.date), root: session, now: clock.date)
                    }
                } else {
                    sessionActivity(workspace.workflowTimings(in: session), root: session, now: .now)
                }
            } else {
                ContentUnavailableView("No Codex sessions", systemImage: "rectangle.split.3x1")
            }
        }
        .task(id: session) {
            if let session { await workspace.loadInsightsSession(session) }
        }
    }

    private func sessionActivity(_ agents: [WorkflowAgentTiming], root: String, now: Date) -> some View {
        let connected = Set(agents.filter { workspace.runtimeConnected(for: $0.id) }.map(\.id))
        let pending = workspace.pending.filter { connected.contains($0.thread) }
        let findings = SessionFinding.summarize(agents: agents, pending: pending,
            handoffs: workspace.workflowHandoffs(in: root, involving: Set(agents.map(\.id))), now: now)
        return VStack(alignment: .leading, spacing: 16) {
            if findings.isEmpty {
                Label("No findings from the recorded activity yet", systemImage: "magnifyingglass")
                    .foregroundStyle(.secondary).padding(.vertical, 16)
            } else {
                InsightPanel {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(findings) { finding in
                            if finding.id != findings.first?.id { Divider().padding(.leading, 44) }
                            findingRow(finding)
                        }
                    }
                }
            }
            if !agents.isEmpty {
                DisclosureGroup("Agent activity", isExpanded: $showingAgentActivity) {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("Rank by", selection: $ranking) {
                            ForEach(Ranking.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented).fixedSize()
                        agentRanking(agents)
                        if agents.contains(where: \.hasIncompleteTiming) {
                            Text("Timing is partial where Codex did not report both endpoints.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(.top, 8)
                }
            }
        }
    }

    private func findingRow(_ finding: SessionFinding) -> some View {
        let captureLocation = Self.findingTarget?.id == finding.id
        return Button {
            switch finding.evidence {
            case .activity(let activity): workspace.revealWorkflowActivity(activity)
            case .turn(let turn): workspace.revealWorkflowTurn(turn)
            case .request(let request): workspace.revealWorkflowRequest(request)
            }
        } label: {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: finding.icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(finding.tint)
                    .frame(width: 32, height: 32)
                    .background(finding.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(finding.title).font(.headline)
                    Text(finding.detail).font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Open evidence in Workflow")
        .onGeometryChange(for: CGRect.self) { proxy in
            captureLocation ? proxy.frame(in: .global) : .zero
        } action: { frame in
            if !frame.isEmpty { Self.findingTarget?.locate(CGPoint(x: frame.midX, y: frame.midY)) }
        }
    }

    private func agentRanking(_ agents: [WorkflowAgentTiming]) -> some View {
        let ranked = agents.sorted {
            let lhs = ranking.value($0) ?? -1
            let rhs = ranking.value($1) ?? -1
            return lhs == rhs ? $0.title.localizedStandardCompare($1.title) == .orderedAscending : lhs > rhs
        }
        let maximum = ranked.first.flatMap(ranking.value) ?? 0
        return ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(ranked) { timing in
                    Button {
                        workspace.showWorkflowAgent(timing.id)
                    } label: {
                        HStack(spacing: 12) {
                            Text(timing.title)
                                .frame(width: 116, alignment: .leading).lineLimit(1)
                            GeometryReader { space in
                                let fraction = maximum > 0 ? (ranking.value(timing) ?? 0) / maximum : 0
                                ZStack(alignment: .leading) {
                                    Capsule().fill(.quaternary)
                                    if fraction > 0 {
                                        Capsule().fill(.blue)
                                            .frame(width: max(2, space.size.width * fraction))
                                    }
                                }
                            }
                            .frame(height: 6).accessibilityHidden(true)
                            Text(ranking.display(timing)).monospacedDigit()
                                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                                .frame(minWidth: 100, alignment: .trailing)
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                        }
                        .font(.callout).frame(minHeight: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Open agent in Workflow")

                }
            }
        }
        .frame(height: min(230, CGFloat(agents.count) * 26))
    }

    private var telemetryOverview: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Exported telemetry").font(.title2.bold())
                    Text(workspace.telemetryStatus).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Local Collector…", systemImage: "tray.and.arrow.down") { showingCollector = true }
                Button("Check Propagation…", systemImage: "point.3.connected.trianglepath.dotted") {
                    showingPropagation = true
                }
            }
            if let error = telemetry.error { Text(error).foregroundStyle(.red) }
            if let latest = telemetry.lastArchivedSignal {
                LabeledContent("Last archived signal", value: latest.formatted(date: .abbreviated, time: .shortened))
                    .font(.callout)
            }
            let measured = telemetryMetrics.count { $0.value != nil }
            Text(telemetry.hasRecords ? "\(measured) of \(telemetryMetrics.count) summary metrics available" : "No telemetry received")
                .font(.callout).foregroundStyle(.secondary)
            DisclosureGroup("Metrics, traces and records", isExpanded: $showingTelemetry) {
                VStack(alignment: .leading, spacing: 16) {
                    if telemetry.hasRecords {
                        metrics
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top, spacing: 16) {
                                latencyPanel.frame(minWidth: 330)
                                tokenPanel.frame(minWidth: 280)
                            }
                            VStack(spacing: 16) {
                                latencyPanel
                                tokenPanel
                            }
                        }
                    }
                    ActiveTracesView(workspace: workspace, telemetry: telemetry)
                    ManagedProcessUsageView(root: workspace.managedProcessIdentity, mode: workspace.mode)
                    if telemetry.hasRecords { records }
                }.padding(.top, 12)
            }
        }
    }

    private var latencyPanel: some View {
        InsightPanel {
            LatencyOverview(telemetry: telemetry) { showingLatency = true }
        }
    }

    private var tokenPanel: some View {
        InsightPanel {
            TokenUsageView(telemetry: telemetry)
        }
    }

    private var telemetryMetrics: [Metric] {
        [
            Metric(title: "Average turn", value: telemetry.mean("turn.e2e_duration_ms"), unit: "ms"),
            Metric(title: "First token", value: telemetry.mean("turn.ttft.duration_ms"), unit: "ms"),
            Metric(title: "API errors", outcomes: telemetry.outcomes("api_request")),
            Metric(title: "Tool failures", outcomes: telemetry.outcomes("tool.call")),
            Metric(title: "MCP failures", outcomes: telemetry.outcomes("mcp.call")),
            Metric(title: "Hook failures", outcomes: telemetry.outcomes("hooks.run"))
        ]
    }

    private var metrics: some View {
        let tiles = telemetryMetrics
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(tiles) { tile in metricTile(tile).frame(minWidth: 126) }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 12) {
                ForEach(tiles) { metricTile($0) }
            }
        }
    }

    private func metricTile(_ tile: Metric) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(tile.title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            if let value = tile.value {
                Text(value.formatted(.number.precision(.fractionLength(0))) + (tile.unit.isEmpty ? "" : " " + tile.unit))
                    .font(.title2.monospacedDigit().bold())
            } else {
                Text("No data").font(.title3.weight(.medium)).foregroundStyle(.secondary)
            }
            if let outcomes = tile.outcomes {
                VStack(alignment: .leading, spacing: 3) {
                    if let rate = outcomes.failureRate {
                        Text("\(rate.formatted(.percent.precision(.fractionLength(0...1)))) of \(outcomes.classified.formatted()) classified")
                    }
                    if outcomes.other > 0 {
                        Text("\(outcomes.other.formatted()) unclassified")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 80, alignment: .topLeading)
        .padding(14)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 9))
    }

    private var records: some View {
        InsightPanel {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Telemetry").font(.title2.bold())
                    Spacer()
                    Picker("Type", selection: $filter) {
                        ForEach(["All", "Metrics", "Events", "Traces", "Retrieval", "Failed Spans"], id: \.self) { Text($0) }
                    }.labelsHidden().fixedSize()
                    TextField("Find signals", text: $query)
                        .textFieldStyle(.roundedBorder).frame(width: 185)
                }
                Divider()
                if let pageError { Text(pageError).foregroundStyle(.red) }
                if rows.isEmpty, loadedFilter == signalFilter, pageError == nil {
                    Text("No matching telemetry").foregroundStyle(.secondary)
                }
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(rows) { record in
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 5) {
                                if let value = record.sum { LabeledContent("Value", value: value.formatted() + (record.unit.map { " " + $0 } ?? "")) }
                                if let count = record.count { LabeledContent("Samples", value: count.formatted()) }
                                if let histogram = record.histogram {
                                    ForEach([50, 95, 99], id: \.self) { percentile in
                                        if let interval = histogram.interval(forQuantile: Double(percentile) / 100) {
                                            LabeledContent("p\(percentile) bucket", value: bucketLabel(interval, unit: record.unit))
                                        }
                                    }
                                }
                                ForEach(record.attributes.keys.sorted(), id: \.self) { key in
                                    LabeledContent(key, value: record.attributes[key] ?? "")
                                }
                            }.font(.caption).textSelection(.enabled).padding(8)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(record.name).font(.subheadline.weight(.medium)).lineLimit(1)
                                    if signalFilter.spans != nil {
                                        spanDetails(record)
                                    }
                                }
                                Spacer()
                                Text(record.kind.rawValue.capitalized)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let trace = record.trace {
                                    Button("Open Trace", systemImage: "point.3.connected.trianglepath.dotted") {
                                        workspace.openTrace(record.spanFocus ?? TraceFocus(traceID: trace.traceID))
                                    }.buttonStyle(.link)
                                }
                                if record.session != nil {
                                    Button("Open session", systemImage: "arrow.up.right") {
                                        Task { await workspace.openTelemetrySession(for: record) }
                                    }.buttonStyle(.link)
                                }
                                Text(record.at, format: .dateTime.month().day().hour().minute())
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Divider()
                    }
                    if let nextPage {
                        ProgressView().controlSize(.small)
                            .task(id: nextPage) { await loadPage(filter: signalFilter, before: nextPage) }
                    }
                }
            }
            .task(id: Refresh(filter: signalFilter, revision: telemetry.revision)) {
                await loadPage(filter: signalFilter, before: nil)
            }
        }
    }

    private func spanDetails(_ record: TelemetryRecord) -> some View {
        HStack(spacing: 10) {
            if record.spanFailed {
                Label(record.attributes["error.type"] ?? "Failed", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
            } else if record.trace?.status == .ok {
                Label("Succeeded", systemImage: "checkmark.circle")
            } else {
                Text("Status unreported")
            }
            if let source = record.attributes["gen_ai.provider.name"] ?? record.attributes["service.name"] {
                Text(source).lineLimit(1)
            }
            if let duration = record.sum {
                Text(duration.formatted(.number.precision(.fractionLength(0...2))) + " ms")
            }
            if let topK = record.attributes["gen_ai.retrieval.top_k"] {
                Text("Requested up to \(topK)")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func loadPage(filter: SignalFilter, before: Int64?) async {
        do {
            let after = before == nil && loadedFilter == filter ? newestRecord : nil
            let page = try await telemetry.page(kind: filter.kind, query: filter.query, before: before, after: after,
                                                spanFilter: filter.spans)
            guard !Task.isCancelled, signalFilter == filter else { return }
            if before != nil {
                guard loadedFilter == filter, nextPage == before else { return }
                rows.append(contentsOf: page.records)
                nextPage = page.next
            } else if let after {
                var arrivals = page.records
                var cursor = page.next
                while let start = cursor {
                    let more = try await telemetry.page(kind: filter.kind, query: filter.query, before: start, after: after,
                                                        spanFilter: filter.spans)
                    guard !Task.isCancelled, signalFilter == filter else { return }
                    arrivals.append(contentsOf: more.records)
                    cursor = more.next
                }
                if let newest = page.newest {
                    rows.insert(contentsOf: arrivals, at: 0)
                    newestRecord = newest
                }
            } else {
                rows = page.records
                nextPage = page.next
                newestRecord = page.newest
                loadedFilter = filter
            }
            pageError = nil
        } catch {
            guard !Task.isCancelled, signalFilter == filter else { return }
            pageError = error.localizedDescription
        }
    }

    private func bucketLabel(_ interval: MetricHistogram.Interval, unit: String?) -> String {
        let lower = interval.lowerExclusive.map { "> " + $0.formatted() }
        let upper = interval.upperInclusive.map { "≤ " + $0.formatted() }
        let bounds = [lower, upper].compactMap { $0 }.joined(separator: ", ")
        return bounds + (unit.map { " " + $0 } ?? "")
    }
}

struct SessionFinding: Identifiable {
    enum Evidence {
        case activity(Activity), turn(TurnSpan), request(HumanRequest)
    }

    let id: String
    let title: String
    let detail: String
    let icon: String
    let tint: Color
    let evidence: Evidence

    static func summarize(agents: [WorkflowAgentTiming], pending: [HumanRequest],
                          handoffs: [Activity], now: Date) -> [Self] {
        let names = Dictionary(uniqueKeysWithValues: agents.map { ($0.id, $0.title) })
        let turns = agents.flatMap(\.turns)
        let tools = agents.flatMap(\.tools)
        let failures = (tools + agents.flatMap(\.hooks)).filter { $0.failed || ($0.exitCode ?? 0) != 0 }
        let time = Date.FormatStyle.dateTime.hour().minute().second()
        var findings: [Self] = []

        for request in pending.sorted(by: { $0.started < $1.started }) {
            let duration = WorkflowAgentTiming.durationLabel(max(0, now.timeIntervalSince(request.started)))
            findings.append(Self(id: request.id, title: request.waitLabel,
                detail: "\(names[request.thread] ?? "Agent") · \(request.title) · Waiting \(duration)",
                icon: "hand.raised", tint: .orange, evidence: .request(request)))
        }

        if let failed = failures.max(by: { ($0.timelineDate, $0.id) < ($1.timelineDate, $1.id) }) {
            let turnFailures = failures.count { $0.thread == failed.thread && $0.turn == failed.turn }
            let retry = completedRetry(after: failed, in: tools)
            let kind = failed.kind == "hookRun" ? "Hook" : failed.kind == "commandExecution" ? "Command" : "Tool call"
            let outcome: String
            if let retry, let finished = retry.finished {
                outcome = "Succeeded at " + finished.formatted(time)
            } else if let code = failed.exitCode {
                outcome = "Exit code " + code.formatted()
            } else {
                outcome = failed.result?.capitalized ?? "Failed"
            }
            let context = [
                names[failed.thread],
                failed.title == failed.command ? failed.command.flatMap(WorkflowOverviewLabel.executable) : failed.title,
                (failed.started ?? failed.finished)?.formatted(time),
                outcome,
                turnFailures > 1 ? "\(turnFailures) failures in this turn" : nil
            ].compactMap { $0 }.joined(separator: " · ")
            findings.append(Self(id: failed.id, title: retry == nil ? "\(kind) failed" : "Command succeeded on a later attempt",
                                 detail: context, icon: retry == nil ? "exclamationmark.circle" : "arrow.clockwise",
                                 tint: retry == nil ? .red : .green, evidence: .activity(failed)))
        } else if let failed = turns.filter({ $0.status == "failed" }).max(by: {
            ($0.finished ?? $0.started ?? .distantPast) < ($1.finished ?? $1.started ?? .distantPast)
        }) {
            let context = [names[failed.thread], (failed.started ?? failed.finished)?.formatted(time)]
                .compactMap { $0 }.joined(separator: " · ")
            findings.append(Self(id: failed.id, title: "A turn failed", detail: context,
                                 icon: "exclamationmark.circle", tint: .red, evidence: .turn(failed)))
        }

        if let wait = handoffs.filter({ $0.delegation?.tool == .wait && measuredDuration($0) != nil })
            .max(by: { (measuredDuration($0) ?? 0, $0.id) < (measuredDuration($1) ?? 0, $1.id) }),
           let handoff = wait.delegation {
            let recipients = handoff.recipients.compactMap { names[$0.thread] }
            let detail = [names[wait.thread], recipients.isEmpty ? nil : recipients.formatted(.list(type: .and)),
                          wait.started?.formatted(time)].compactMap { $0 }.joined(separator: " · ")
            findings.append(Self(id: wait.id, title: "Longest subagent wait lasted " + WorkflowAgentTiming.durationLabel(measuredDuration(wait)),
                                 detail: detail, icon: "arrow.triangle.branch", tint: .blue, evidence: .activity(wait)))
        }

        let rootTurns = agents.first(where: { $0.session.parent == nil })?.turns ?? []
        let timedTurns = rootTurns.compactMap { turn -> (TurnSpan, DateInterval)? in
            guard turn.status == "completed", let start = turn.started, let end = turn.finished, end > start else { return nil }
            return (turn, DateInterval(start: start, end: end))
        }
        if timedTurns.count > 1,
           let (turn, interval) = timedTurns.max(by: { ($0.1.duration, $0.0.id) < ($1.1.duration, $1.0.id) }),
           let total = WorkflowAgentTiming.coveredTime(timedTurns.map(\.1)), total > 0 {
            let share = interval.duration / total
            let calls = tools.filter { $0.thread == turn.thread && $0.turn == turn.id }
            let slowest = calls.compactMap { call in measuredDuration(call).map { (call, $0) } }
                .max { ($0.1, $0.0.id) < ($1.1, $1.0.id) }
            let toolContext = slowest.map { call, seconds in
                "Longest call: " + (call.command.flatMap(WorkflowOverviewLabel.executable) ?? call.title) +
                    " (" + WorkflowAgentTiming.durationLabel(seconds) + ")"
            }
            let duration = WorkflowAgentTiming.durationLabel(interval.duration)
            let title = share >= 0.5
                ? "One turn took " + share.formatted(.percent.precision(.fractionLength(0))) + " of recorded main-agent turn time"
                : "The longest completed main-agent turn took " + duration
            let durationLabel = share >= 0.5 ? " · " + duration : ""
            findings.append(Self(id: turn.id, title: title,
                detail: [interval.start.formatted(time) + durationLabel,
                         toolContext ?? "\(calls.count) recorded tool calls"].joined(separator: " · "),
                icon: "clock", tint: .blue, evidence: .turn(turn)))
        }
        return findings
    }

    private static func measuredDuration(_ item: Activity) -> TimeInterval? {
        guard item.finishedWithTurn != true, let finish = item.finished else { return nil }
        if let duration = item.reportedDuration { return duration }
        guard let start = item.started, finish >= start else { return nil }
        return finish.timeIntervalSince(start)
    }

    private static func completedRetry(after failure: Activity, in tools: [Activity]) -> Activity? {
        guard failure.kind == "commandExecution", let command = failure.command, !command.isEmpty,
              failure.finishedWithTurn != true, let end = failure.finished else { return nil }
        return tools.filter {
            $0.thread == failure.thread && $0.turn == failure.turn && $0.kind == "commandExecution" &&
                $0.command == command && $0.result == "completed" && $0.exitCode == 0 &&
                $0.finishedWithTurn != true && ($0.started ?? .distantPast) >= end &&
                ($0.finished ?? .distantPast) > end
        }.min { ($0.finished ?? .distantFuture) < ($1.finished ?? .distantFuture) }
    }
}

private struct InsightPanel<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(16)
            .background(.quaternary.opacity(0.38), in: RoundedRectangle(cornerRadius: 9))
    }
}

private struct LatencyOverview: View {
    @ObservedObject var telemetry: TelemetryStore
    let showDetails: () -> Void
    @State private var report: LatencyReport?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Latency Distributions").font(.title2.bold())
                Spacer()
                Button("Details…", action: showDetails)
            }
            if let report {
                if let histogram = MetricHistogram.combine(report.distributions.map(\.histogram)) {
                    chart(histogram, metric: report.metric)
                } else if let series = report.distributions.first {
                    Text(series.title + " · Most recent series").font(.caption).foregroundStyle(.secondary)
                    chart(series.histogram, metric: report.metric)
                } else {
                    Text("No histogram data").foregroundStyle(.secondary)
                }
            } else if let problem {
                Text(problem).foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(minHeight: 166, alignment: .topLeading)
        .task(id: telemetry.latencyRevision) {
            do {
                let updated = try await telemetry.latencyReport(.turn)
                guard !Task.isCancelled else { return }
                report = updated
                problem = nil
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }

    private func chart(_ histogram: MetricHistogram, metric: LatencyMetric) -> some View {
        let positions = histogram.counts.indices.map(String.init)
        let spacing = max(1, (positions.count + 5) / 6)
        let ticks = histogram.counts.indices.filter { $0.isMultiple(of: spacing) }.map(String.init)
        return Chart(histogram.counts.indices, id: \.self) { index in
            BarMark(x: .value("Bucket", positions[index]),
                    y: .value("Observations", Double(histogram.counts[index])))
                .foregroundStyle(Color.blue)
                .accessibilityLabel(bucketLabel(index, histogram: histogram, metric: metric))
                .accessibilityValue("\(histogram.counts[index]) observations")
        }
        .chartXScale(domain: positions)
        .chartXAxisLabel("Latency bucket upper bound")
        .chartXAxis {
            AxisMarks(values: ticks) { value in
                AxisValueLabel {
                    if let text = value.as(String.self), let index = Int(text) {
                        Text(label(index, histogram: histogram, metric: metric))
                    }
                }
            }
        }
        .frame(height: 132)
    }

    private func label(_ index: Int, histogram: MetricHistogram, metric: LatencyMetric) -> String {
        let bound = histogram.bounds[min(index, histogram.bounds.count - 1)] * metric.displayScale
        let value = bound >= 1000
            ? (bound / 1000).formatted(.number.precision(.fractionLength(0...2))) + " s"
            : bound.formatted(.number.precision(.fractionLength(0...2))) + " ms"
        return index == histogram.bounds.count ? "> " + value : value
    }

    private func bucketLabel(_ index: Int, histogram: MetricHistogram, metric: LatencyMetric) -> String {
        let upper = label(index, histogram: histogram, metric: metric)
        if index == 0 { return "Up to " + upper }
        if index == histogram.bounds.count { return upper }
        return "Over " + label(index - 1, histogram: histogram, metric: metric) + " through " + upper
    }
}

private struct ActiveTracesView: View {
    @ObservedObject var workspace: Workspace
    let telemetry: TelemetryStore
    @State private var expanded = false
    @State private var loadedTurns: Set<TelemetryTurnScope>?
    @State private var traces: [TelemetryRecord] = []
    @State private var queryFailed = false
    @State private var revision = 0

    private struct Refresh: Hashable {
        let turns: Set<TelemetryTurnScope>?
        let revision: Int
    }

    var body: some View {
        let turns = workspace.activeTraceTurns
        GroupBox {
            DisclosureGroup(isExpanded: $expanded) {
                if turns == nil {
                    Text("Connect to Codex to see active turns.").foregroundStyle(.secondary).padding(.vertical, 6)
                } else if turns?.isEmpty == true {
                    Text("No active Codex turns.").foregroundStyle(.secondary).padding(.vertical, 6)
                } else if loadedTurns == turns {
                    if queryFailed {
                        Text("Trace history is unavailable.").foregroundStyle(.secondary).padding(.vertical, 6)
                    } else if traces.isEmpty {
                        Text("No trace exports linked to active turns.").foregroundStyle(.secondary).padding(.vertical, 6)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 9) {
                            ForEach(traces) { record in
                                if let focus = record.spanFocus {
                                    Button {
                                        workspace.openTrace(focus)
                                    } label: {
                                        HStack {
                                            Text(record.name).lineLimit(1)
                                            Text(focus.traceID).font(.caption.monospaced()).foregroundStyle(.secondary)
                                        }
                                    }.buttonStyle(.link)
                                }
                            }
                        }.padding(.vertical, 6)
                    }
                } else {
                    ProgressView().controlSize(.small).padding(.vertical, 6)
                }
            } label: {
                HStack {
                    Text("Active Traces")
                    Spacer()
                    if turns?.isEmpty == true {
                        Text("0 linked").foregroundStyle(.secondary)
                    } else if turns != nil, loadedTurns == turns, !queryFailed {
                        Text("\(traces.count.formatted()) linked").foregroundStyle(.secondary)
                    }
                }
            }.padding(4)
        }
        .onReceive(telemetry.traceChanges) { _ in
            if workspace.activeTraceTurns?.isEmpty == false { revision &+= 1 }
        }
        .task(id: Refresh(turns: turns, revision: revision)) {
            guard let turns, !turns.isEmpty else {
                loadedTurns = turns
                traces = []
                queryFailed = false
                return
            }
            do {
                let loaded = try await telemetry.traces(on: turns)
                guard !Task.isCancelled, turns == workspace.activeTraceTurns else { return }
                traces = loaded
                queryFailed = false
                loadedTurns = turns
            } catch {
                guard !Task.isCancelled, turns == workspace.activeTraceTurns else { return }
                queryFailed = true
                loadedTurns = turns
            }
        }
    }
}

struct LatencyDistributionView: View {
    @ObservedObject var telemetry: TelemetryStore
    let showSignals: (LatencyMetric) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var metric: LatencyMetric = .turn
    @State private var report: LatencyReport?
    @State private var problem: String?
    @State private var display = Display.histogram

    private enum Display: String, CaseIterable, Identifiable {
        case histogram = "Histogram", heatmap = "Heatmap"
        var id: Self { self }
    }

    private struct Refresh: Hashable {
        let metric: LatencyMetric
        let revision: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Latency Distributions").font(.title2.bold())
                Spacer()
                Picker("Display", selection: $display) {
                    ForEach(Display.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            Picker("Measurement", selection: $metric) {
                ForEach(LatencyMetric.allCases) { Text($0.title).tag($0) }
            }
            Divider()
            Group {
                if let report {
                    if display == .heatmap, !report.distributions.isEmpty {
                        heatmap(report)
                    } else {
                        reportBody(report)
                    }
                } else if let problem {
                    ContentUnavailableView("Latency Unavailable", systemImage: "exclamationmark.triangle",
                                           description: Text(problem))
                } else {
                    ProgressView()
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Button("View Signals", systemImage: "arrow.up.right") { showSignals(metric) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 750, height: 520)
        .onChange(of: metric) { report = nil; problem = nil }
        .task(id: Refresh(metric: metric, revision: telemetry.latencyRevision)) {
            let requested = metric
            do {
                let updated = try await telemetry.latencyReport(requested)
                guard !Task.isCancelled, metric == requested else { return }
                report = updated
                problem = nil
            } catch {
                if !Task.isCancelled, metric == requested { problem = error.localizedDescription }
            }
        }
    }

    private func heatmap(_ report: LatencyReport) -> some View {
        let groups = LatencyHeatmap(report: report).groups
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Share of observations in each row").font(.callout).foregroundStyle(.secondary)
                Spacer()
                if report.incompatibleSeries > 0 {
                    Text("\(report.incompatibleSeries) incompatible series")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            GeometryReader { geometry in
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(groups) { group in
                            heatmapGroup(group)
                        }
                    }
                    .frame(minWidth: geometry.size.width, minHeight: geometry.size.height, alignment: .topLeading)
                }
            }
        }
    }

    private func heatmapGroup(_ group: LatencyHeatmap.Group) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            let intervals = group.intervals
            HStack(spacing: 6) {
                Text(metric == .tool || metric == .mcp ? "Tool" : "Series")
                    .font(.caption.bold()).frame(width: 176, alignment: .leading)
                ForEach(intervals.indices, id: \.self) { index in
                    Text(rangeLabel(intervals[index])).font(.caption).multilineTextAlignment(.center)
                        .frame(width: 106)
                }
            }
            ForEach(group.rows) { row in
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.title).font(.callout.weight(.medium)).lineLimit(2)
                        let context = heatmapContext(row)
                        if !context.isEmpty {
                            Text(context).font(.caption).lineLimit(1)
                        }
                        Text("\(row.distribution.histogram.observations.formatted()) observations").font(.caption)
                    }
                    .frame(width: 176, alignment: .leading)
                    .help(row.distribution.source)
                    ForEach(intervals.indices, id: \.self) { index in
                        heatmapCell(row, index: index, interval: intervals[index])
                    }
                }
            }
        }
    }

    private func heatmapContext(_ row: LatencyHeatmap.Row) -> String {
        if metric == .mcp || metric == .tool {
            let attributes = row.distribution.attributes
            return [attributes["model"], attributes["error.type"] ?? attributes["status"]]
                .compactMap { $0 }.filter { $0 != row.title }.joined(separator: " · ")
        }
        return row.distribution.detail
    }

    private func heatmapCell(_ row: LatencyHeatmap.Row, index: Int, interval: MetricHistogram.Interval) -> some View {
        let value = row.share(in: index)
        let share = value.map { $0.formatted(.percent.precision(.fractionLength(0...1))) } ?? "—"
        let observations = row.distribution.histogram.counts[index]
        let description = "\(row.title), \(rangeLabel(interval)), \(observations.formatted()) observations, \(share)"
        return Text(share)
            .font(.caption.monospacedDigit())
            .frame(width: 106, height: 40)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
            .background(Color.blue.opacity(value.map { $0 * 0.72 } ?? 0), in: RoundedRectangle(cornerRadius: 5))
            .help(description)
            .accessibilityLabel(description)
    }

    @ViewBuilder
    private func reportBody(_ report: LatencyReport) -> some View {
        if report.distributions.isEmpty {
            ContentUnavailableView(report.incompatibleSeries > 0 ? "No Compatible Distributions" : "No Histogram Data",
                                   systemImage: "chart.bar.xaxis")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if report.incompatibleSeries > 0 {
                        Text("\(report.incompatibleSeries) incompatible series")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(report.distributions) { series in
                        DisclosureGroup {
                            buckets(series.histogram)
                        } label: {
                            VStack(alignment: .leading, spacing: 7) {
                                Text(series.title).font(.headline)
                                Text(series.source).font(.caption).foregroundStyle(.secondary)
                                if !series.detail.isEmpty {
                                    Text(series.detail).font(.caption).foregroundStyle(.secondary)
                                }
                                HStack(spacing: 12) {
                                    ForEach([50, 95, 99], id: \.self) { percentile in
                                        if let range = series.histogram.interval(forQuantile: Double(percentile) / 100) {
                                            LabeledContent("p\(percentile)", value: rangeLabel(range))
                                                .frame(maxWidth: .infinity)
                                        }
                                    }
                                }.font(.callout.monospacedDigit())
                                if report.metric == .perToken,
                                   let interval = series.histogram.interval(forQuantile: 0.5),
                                   let rate = OutputTokenRate(secondsPerToken: interval) {
                                    LabeledContent("Median Decode Rate", value: rateLabel(rate))
                                        .font(.callout.monospacedDigit())
                                        .help("Estimated from the server's median time per output token after the first token.")
                                }
                                Text("\(series.histogram.observations.formatted()) observations")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(10)
                            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }

    private func rateLabel(_ rate: OutputTokenRate) -> String {
        let format = FloatingPointFormatStyle<Double>.number.precision(.significantDigits(1...4))
        return switch (rate.lowerInclusive, rate.upperExclusive) {
        case let (lower?, upper?): "[\(lower.formatted(format)), \(upper.formatted(format))) tokens/s"
        case (let lower?, nil): "≥\(lower.formatted(format)) tokens/s"
        case (nil, let upper?): "<\(upper.formatted(format)) tokens/s"
        case (nil, nil): "Unavailable"
        }
    }

    private func buckets(_ histogram: MetricHistogram) -> some View {
        let positions = histogram.counts.indices.map(String.init)
        return Chart {
            ForEach(histogram.counts.indices, id: \.self) { position in
                BarMark(x: .value("Observations", Double(histogram.counts[position])),
                        y: .value("Latency bucket", positions[position]))
            }
        }
        .chartYScale(domain: Array(positions.reversed()))
        .chartYAxis {
            AxisMarks(position: .leading, values: positions) { value in
                AxisValueLabel {
                    if let key = value.as(String.self), let index = Int(key) {
                        let interval = MetricHistogram.Interval(
                            lowerExclusive: index > 0 ? histogram.bounds[index - 1] : nil,
                            upperInclusive: index < histogram.bounds.count ? histogram.bounds[index] : nil)
                        Text(rangeLabel(interval))
                    }
                }
            }
        }
        .frame(height: max(170, CGFloat(positions.count) * 20 + 30))
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private func rangeLabel(_ range: MetricHistogram.Interval) -> String {
        func milliseconds(_ number: Double) -> String {
            (number * metric.displayScale).formatted(.number.precision(.fractionLength(0...3)))
        }
        switch (range.lowerExclusive, range.upperInclusive) {
        case let (low?, high?): return "(\(milliseconds(low)), \(milliseconds(high))] ms"
        case let (nil, high?): return "≤ \(milliseconds(high)) ms"
        case let (low?, nil): return "> \(milliseconds(low)) ms"
        case (nil, nil): return "All observations"
        }
    }
}

struct LocalCollectorView: View {
    @ObservedObject var workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Local Collector").font(.title2.bold())
            GroupBox("OTLP/HTTP") {
                if let http = workspace.httpCollector {
                    collector("http://127.0.0.1:\(http.port)") {
                        Menu("Copy Exporter Settings") {
                            Button("HTTP Protobuf") { copy(protocolName: "http/protobuf", port: Int(http.port), token: http.token) }
                            Button("HTTP JSON") { copy(protocolName: "http/json", port: Int(http.port), token: http.token) }
                        }
                    }
                } else {
                    Button("Start HTTP Collector") {
                        perform {
                            if await workspace.preparePropagationCollector() == nil { error = workspace.telemetryStatus }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(5)
                }
            }
            GroupBox("OTLP/gRPC") {
                if let grpc = workspace.grpcCollector {
                    collector("127.0.0.1:\(grpc.port)") {
                        Button("Copy Exporter Settings") { copy(protocolName: "grpc", port: grpc.port, token: grpc.token) }
                        Button("Stop gRPC Collector") { perform { await workspace.stopGRPCCollector() } }
                    }
                } else {
                    Button("Start gRPC Collector") { perform { try await workspace.startGRPCCollector() } }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(5)
                }
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 530)
        .disabled(working)
    }

    private func collector(_ address: String, @ViewBuilder buttons: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Loopback Endpoint", value: address).textSelection(.enabled)
            HStack(content: buttons)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(5)
    }

    private func copy(protocolName: String, port: Int, token: String) {
        let settings = """
        OTEL_EXPORTER_OTLP_PROTOCOL=\(protocolName)
        OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:\(port)
        OTEL_EXPORTER_OTLP_HEADERS=authorization=Bearer%20\(token)
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(settings, forType: .string)
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        working = true
        error = nil
        Task {
            defer { working = false }
            do { try await action() }
            catch is CancellationError { }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct TokenUsageView: View {
    @ObservedObject var telemetry: TelemetryStore

    private struct Point: Identifiable {
        let title: String
        let value: Double
        var id: String { title }
    }

    var body: some View {
        let classes = [("Input", "input"), ("Cached input", "cached_input"),
                       ("Output", "output"), ("Reasoning output", "reasoning_output")]
        let values = classes.compactMap { label, category in
            telemetry.total("turn.token_usage", tokenType: category)
                .map { Point(title: label, value: $0) }
        }
        return VStack(alignment: .leading, spacing: 12) {
            Text("Token usage").font(.title2.bold())
            if values.isEmpty {
                Text("No token metrics received").foregroundStyle(.secondary)
            } else {
                Chart(values) { point in
                    BarMark(x: .value("Tokens", point.value), y: .value("Type", point.title))
                        .foregroundStyle(Color.teal)
                }.frame(height: 132)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TraceExplorer: View {
    let traceID: String
    var focusedSpan: String? = nil
    let telemetry: TelemetryStore
    let workspace: Workspace
    let goBack: () -> Void
    let openTrace: (String) -> Void
    @State private var timeline: TraceTimeline?
    @State private var selection: UUID?
    @State private var error: String?
    @State private var refresh = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Button("Insights", systemImage: "chevron.left", action: goBack)
                Text("Trace Waterfall").font(.title2.bold())
                Text(traceID).font(.caption.monospaced()).textSelection(.enabled)
                Spacer()
            }.padding(16)
            Divider()
            if let timeline {
                HSplitView {
                    waterfall(timeline).frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
                    inspector(timeline).frame(minWidth: 205, idealWidth: 250, maxWidth: 350, maxHeight: .infinity)
                }
            } else if let error {
                ContentUnavailableView("Trace unavailable", systemImage: "exclamationmark.triangle",
                                       description: Text(error))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onReceive(telemetry.traceChanges) { changed in
            if changed.contains(traceID) { refresh &+= 1 }
        }
        .task(id: refresh) {
            do {
                let loaded = try await telemetry.traceTimeline(traceID)
                guard !Task.isCancelled else { return }
                timeline = loaded
                if selection == nil, let focusedSpan {
                    selection = loaded.rows.first(where: { $0.record.trace?.spanID == focusedSpan })?.id
                }
                error = nil
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
        }
    }

    private func waterfall(_ timeline: TraceTimeline) -> some View {
        let focusRow = focusedSpan.flatMap { spanID in
            timeline.rows.first(where: { $0.record.trace?.spanID == spanID })?.id
        }
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if timeline.rows.isEmpty {
                        Text("No spans received").font(.headline).padding(10)
                    }
                    ForEach(timeline.rows) { row in
                        Button {
                            selection = row.id
                        } label: {
                            HStack(spacing: 12) {
                                HStack(spacing: 5) {
                                    if row.relationship == .missingParent || row.relationship == .cycle {
                                        Image(systemName: "exclamationmark.circle")
                                            .foregroundStyle(.orange)
                                    }
                                    Text(row.record.name).lineLimit(1).help(row.record.name)
                                }
                                .padding(.leading, min(CGFloat(row.depth) * 12, 80))
                                .frame(width: 188, alignment: .leading)
                                timingBar(row.record, in: timeline)
                                Text(duration(row.record)).monospacedDigit().font(.caption)
                                    .frame(width: 76, alignment: .trailing)
                            }
                            .padding(6)
                            .background(selection == row.id ? Theme.accent.opacity(0.20) : .clear,
                                        in: RoundedRectangle(cornerRadius: 5))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(row.record.name + ", " + duration(row.record))
                        .accessibilityAddTraits(selection == row.id ? .isSelected : [])
                    }
                    if !timeline.events.isEmpty {
                        Divider().padding(.vertical, 8)
                        Text("Events").font(.headline)
                        ForEach(timeline.events) { event in
                            Button {
                                selection = event.id
                            } label: {
                                Label(event.name, systemImage: "text.alignleft").frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(.plain).accessibilityAddTraits(selection == event.id ? .isSelected : [])
                        }
                    }
                }.padding(14)
            }
            .task(id: focusRow) {
                if let focusRow { proxy.scrollTo(focusRow, anchor: .center) }
            }
        }
    }

    private func timingBar(_ record: TelemetryRecord, in timeline: TraceTimeline) -> some View {
        Canvas { context, size in
            guard let first = timeline.begin, let last = timeline.end,
                  let start = record.trace?.startedAt, let end = record.trace?.endedAt else { return }
            let range = last.timeIntervalSince(first)
            let x = range > 0 ? size.width * start.timeIntervalSince(first) / range : 0
            let width = range > 0 ? size.width * end.timeIntervalSince(start) / range : 0
            let rect = CGRect(x: min(x, size.width - 2), y: 5, width: max(width, 2), height: size.height - 10)
            context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(record.trace?.status == .error ? .red : .teal))
        }.frame(minWidth: 90, maxWidth: .infinity, minHeight: 24).accessibilityHidden(true)
    }

    private func inspector(_ timeline: TraceTimeline) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Inspector").font(.headline)
                let row = timeline.rows.first { $0.id == selection }
                if let record = row?.record ?? timeline.events.first(where: { $0.id == selection }) {
                    Text(record.name).font(.title3.bold()).textSelection(.enabled)
                    if let score = record.evaluation { EvaluationScoreDetails(score: score) }
                    if let completion = record.completionID { LabeledContent("Response ID", value: completion) }
                    if let exchange = record.exchange {
                        TraceExchangeInspector(record: record, exchange: exchange, telemetry: telemetry,
                                               openPeer: workspace.openTrace)
                            .id(record.id)
                    }
                    if let trace = record.trace {
                        if let span = trace.spanID { LabeledContent("Span ID", value: span) }
                        if let parent = trace.parentID { LabeledContent("Parent span", value: parent) }
                        if row?.relationship == .missingParent { Text("Parent span not received").foregroundStyle(.secondary) }
                        if row?.relationship == .cycle { Text("Cyclic parent references").foregroundStyle(.secondary) }
                        LabeledContent("Duration", value: duration(record))
                        if let status = trace.status {
                            LabeledContent("Status", value: status == .error ? "Error" : status == .ok ? "OK" : "Unset")
                        }
                        if let focus = record.spanFocus {
                            TraceActivityAction(focus: focus, record: record,
                                                revision: refresh, workspace: workspace)
                                .id(record.id)
                        } else if record.session != nil {
                            Button("Open Session") { Task { await workspace.openTelemetrySession(for: record) } }
                        }
                        ForEach(trace.links, id: \.self) { link in
                            if link.traceID != traceID {
                                Button("Open linked trace \(link.traceID)") { openTrace(link.traceID) }
                            }
                        }
                    }
                    ForEach(record.attributes.keys.sorted(), id: \.self) { key in
                        if let value = record.attributes[key] { LabeledContent(key, value: value) }
                    }
                } else {
                    Text("Select a span or event.").foregroundStyle(.secondary)
                }
            }.font(.callout).textSelection(.enabled).padding(15).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func duration(_ record: TelemetryRecord) -> String {
        guard let milliseconds = record.sum, record.kind == .span else { return "No data" }
        return milliseconds.formatted(.number.precision(.fractionLength(0...2))) + " ms"
    }
}

private struct TraceActivityAction: View {
    let focus: TraceFocus
    let record: TelemetryRecord
    let revision: Int
    let workspace: Workspace
    @State private var activityID: String?
    @State private var unavailable = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let activityID {
                Button("Open Activity") {
                    Task {
                        if (try? await workspace.openTraceActivity(focus, expectedID: activityID)) != true {
                            self.activityID = nil
                            unavailable = true
                        }
                    }
                }
            } else if record.session != nil {
                Button("Open Session") { Task { await workspace.openTelemetrySession(for: record) } }
            }
            if unavailable {
                Text("Activity unavailable").foregroundStyle(.secondary)
            }
        }
        .task(id: revision) {
            unavailable = false
            let match = try? await workspace.activity(inTrace: focus)
            if !Task.isCancelled { activityID = match?.id }
        }
    }
}

struct ProjectSetupView: View {
    @ObservedObject var workspace: Workspace
    @State private var directory = ""
    @State private var loading = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 21) {
                Text("Agent Configuration").font(.largeTitle.bold())
                GroupBox("Codex connection") {
                    VStack(alignment: .leading, spacing: 11) {
                        LabeledContent("Status", value: workspace.connecting ? "Connecting" : workspace.mode?.rawValue ?? "Offline")
                        TextField("Codex executable", text: $workspace.executable).textFieldStyle(.roundedBorder)
                        if let date = workspace.lastRefreshed {
                            LabeledContent("Last updated", value: date.formatted(.dateTime.month().day().hour().minute()))
                        }
                        if let detail = workspace.attachmentMessage { Text(detail).foregroundStyle(.secondary).textSelection(.enabled) }
                        if let detail = workspace.cacheError { Text(detail).foregroundStyle(.secondary).textSelection(.enabled) }
                    }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
                }
                AgentRuntimeConfigurationView(workspace: workspace)
                AgentLaunchProfilesView(operations: workspace.operations, workspace: workspace)
                MCPManagementView(workspace: workspace)
                GroupBox("Project") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            TextField("Project folder", text: $directory).textFieldStyle(.roundedBorder)
                            Button("Inspect") {
                                loading = true
                                let cwd = (directory as NSString).expandingTildeInPath
                                Task { await workspace.inspectProject(cwd: cwd); loading = false }
                            }.disabled(directory.isEmpty || !workspace.connected || loading)
                        }
                        if loading { ProgressView().controlSize(.small) }
                        ForEach(["Skills", "Hooks", "MCP connections"], id: \.self) { category in
                            DisclosureGroup(category) {
                                if let result = workspace.setup[category] {
                                    VStack(alignment: .leading, spacing: 8) {
                                        if category == "MCP connections" {
                                            Text(workspace.mcpSetupScope).font(.caption).foregroundStyle(.secondary)
                                        }
                                        if result.entries.isEmpty && result.issues.isEmpty {
                                            Text("None found").foregroundStyle(.secondary)
                                        }
                                        ForEach(Array(result.entries.enumerated()), id: \.offset) { _, entry in
                                            VStack(alignment: .leading, spacing: 3) {
                                                LabeledContent(entry.title, value: entry.status ?? "")
                                                if let detail = entry.detail {
                                                    Text(detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                                }
                                            }
                                        }
                                        ForEach(Array(result.issues.enumerated()), id: \.offset) { _, issue in
                                            Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                                        }
                                    }.padding(.vertical, 6)
                                } else {
                                    Text("Inspect this project to load \(category.lowercased()).").foregroundStyle(.secondary)
                                }
                            }
                        }
                    }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.frame(maxWidth: 770, alignment: .topLeading).padding(25)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }.onAppear { if directory.isEmpty { directory = workspace.selected?.cwd ?? FileManager.default.homeDirectoryForCurrentUser.path } }
    }
}

private struct TraceExchangeInspector: View {
    let record: TelemetryRecord
    let exchange: TraceExchange
    @ObservedObject var telemetry: TelemetryStore
    let openPeer: (TraceFocus) -> Void

    @State private var result: TraceContinuity?
    @State private var error: String?

    var body: some View {
        GroupBox(exchange.transport.rawValue + " Trace Continuity") {
            VStack(alignment: .leading, spacing: 7) {
                if let result {
                    Text(result.status.rawValue)
                        .foregroundStyle(result.status == .missing || result.status == .ambiguous ? Color.orange : Color.primary)
                    if let peer = result.peer {
                        Button("Open Peer Span", systemImage: "arrow.up.right") { openPeer(peer) }
                    }
                } else if let error {
                    Text(error).foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
        .task(id: telemetry.propagationRevision) {
            do {
                let match = try await telemetry.traceContinuity(for: record)
                guard !Task.isCancelled else { return }
                result = match
                error = match == nil ? "Span identity unavailable" : nil
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct PropagationProbeView: View {
    let workspace: Workspace
    let telemetry: TelemetryStore
    let openTrace: (TraceFocus) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var endpoint = ""
    @State private var transport: TraceExchange.Transport = .mcp
    @State private var running = false
    @State private var startingCollector = false
    @State private var collector: TelemetryReceiver.Endpoint?
    @State private var observation: TracePropagationProbe.Observation?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Check Propagation").font(.title2.bold())
            Form {
                Picker("Protocol", selection: $transport) {
                    Text("MCP 2026-07-28").tag(TraceExchange.Transport.mcp)
                    Text("A2A 1.0").tag(TraceExchange.Transport.a2a)
                }
                TextField("Endpoint", text: $endpoint, prompt: Text("https://…"))
            }
            .formStyle(.columns)
            .disabled(running)
            HStack {
                Button("Run Check") { run() }
                    .buttonStyle(.borderedProminent)
                    .disabled(running || TracePropagationProbe.endpoint(endpoint) == nil)
                if running { ProgressView().controlSize(.small) }
                if let observation {
                    Text(observation.outcome).foregroundStyle(.secondary)
                    Button("Open Client Span") { openTrace(observation.focus) }
                }
            }
            Text("The check sends a read-only request. The target must export a peer span to verify propagation.")
                .font(.callout).foregroundStyle(.secondary)
            Divider()
            if let collector {
                let url = "http://127.0.0.1:\(collector.port)/v1/traces"
                LabeledContent("Local OTLP Traces", value: url).textSelection(.enabled)
                Button("Copy OTLP Authorization Header") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("Authorization: Bearer " + collector.token, forType: .string)
                }
            } else {
                Button("Start Local Collector") {
                    startingCollector = true
                    Task {
                        defer { startingCollector = false }
                        collector = await workspace.preparePropagationCollector()
                        if collector == nil { error = workspace.telemetryStatus }
                    }
                }
                .disabled(startingCollector)
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.disabled(running || startingCollector)
            }
        }
        .padding(22)
        .frame(minWidth: 550)
        .onChange(of: endpoint) { observation = nil }
        .onChange(of: transport) { observation = nil }
    }

    private func run() {
        running = true
        observation = nil
        error = nil
        Task {
            defer { running = false }
            do {
                observation = try await TracePropagationProbe.run(endpoint: endpoint, transport: transport, telemetry: telemetry)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
