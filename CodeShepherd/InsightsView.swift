import Charts
import SwiftUI

struct InsightsView: View {
    @MainActor static var findingTarget: (id: String, locate: (CGPoint) -> Void)?
    @MainActor static var waitTarget: (date: Date, locate: (CGPoint) -> Void)?
    @MainActor static var evidenceReadback: (([String]) -> Void)?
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
    @Binding var section: InsightSection
    @Binding var period: InsightPeriod
    @Binding var project: String?
    @State private var saved = [SessionInsightSignal]()
    @State private var readingHistory = true
    @State private var incompleteHistory = false
    @State private var showingCoverage = false
    @State private var evidence: FindingEvidence?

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
                sessionInsights
                if section == .explore {
                    Divider()
                    telemetryOverview
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(26)
        }
    }

    private var sessionInsights: some View {
        let sessions = workspace.sessions
        let roots = sessions.values.filter { session in
            session.parent.map { sessions[$0] == nil || $0 == session.id } ?? true
        }
        let projects = Set(roots.lazy.map(\.cwd).filter { !$0.isEmpty }).sorted {
            let comparison = ($0 as NSString).lastPathComponent.localizedStandardCompare(($1 as NSString).lastPathComponent)
            return comparison == .orderedSame ? $0 < $1 : comparison == .orderedAscending
        }
        let threads = sessions.keys.sorted()
        let now = Date.now
        let report = SessionInsightReport(
            signals: workspace.insightSignals(merging: saved),
            sessions: sessions, root: workspace.root(for:), project: project,
            since: period.start(at: now), now: now)
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Insights").font(.largeTitle.bold())
                Spacer(minLength: 12)
                InsightProjectPicker(projects: projects, selected: $project)
                Picker("Time range", selection: $period) {
                    ForEach(InsightPeriod.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().accessibilityLabel("Time range")
                .frame(width: 124)
            }
            HStack(spacing: 16) {
                ForEach(InsightSection.allCases, id: \.self) { view in
                    Button { section = view } label: {
                        Text(view.rawValue)
                            .font(.callout.weight(section == view ? .semibold : .regular))
                            .padding(.bottom, 9)
                            .overlay(alignment: .bottom) {
                                if section == view { Rectangle().fill(Color.accentColor).frame(height: 2) }
                            }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(section == view ? .primary : .secondary)
                    .accessibilityAddTraits(section == view ? .isSelected : [])
                }
                Spacer()
            }
            .overlay(alignment: .bottom) { Divider().allowsHitTesting(false) }
            HStack {
                if readingHistory {
                    ProgressView().controlSize(.small)
                    Text("Reading saved activity…")
                } else {
                    Text(report.observedSessions.count == 1 ? "1 observed session" : "\(report.observedSessions.count) observed sessions")
                    if incompleteHistory { Label("Partial history", systemImage: "exclamationmark.circle") }
                }
                Spacer()
                Button("Data coverage", systemImage: "info.circle") { showingCoverage = true }
                    .buttonStyle(.borderless)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            if section == .overview {
                InsightPanel { approvals(report.approvals, sessions: sessions) }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        InsightPanel { repeatedFailures(report, sessions: sessions) }.frame(minWidth: 320)
                        InsightPanel { waits(report.waits, sessions: sessions) }.frame(minWidth: 320)
                    }
                    VStack(spacing: 16) {
                        InsightPanel { repeatedFailures(report, sessions: sessions) }
                        InsightPanel { waits(report.waits, sessions: sessions) }
                    }
                }
            } else {
                explore(report)
            }
        }
        .sheet(isPresented: $showingCoverage) {
            coverage(report)
        }
        .sheet(item: $evidence) { finding in
            evidenceSheet(finding, sessions: sessions)
        }
        .task(id: threads) {
            if let project, !projects.contains(project) { self.project = nil }
            let result = await workspace.savedInsightSignals(for: threads)
            guard !Task.isCancelled else { return }
            saved = result.signals
            incompleteHistory = result.incomplete
            readingHistory = false
        }
    }

    private struct FindingEvidence: Identifiable {
        let id = UUID()
        let title: String
        let entries: [SessionInsightReport.Entry]
    }

    private func approvals(_ records: [SessionInsightReport.Entry], sessions: [String: Session]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Pending approvals", systemImage: "hand.raised").font(.headline)
                Spacer()
                Text("Live · all dates").font(.caption).foregroundStyle(.secondary)
            }
            if records.isEmpty {
                Text("No pending approvals in this project scope.").font(.callout).foregroundStyle(.secondary)
            } else {
                TimelineView(.periodic(from: .now, by: 30)) { clock in
                    let longest = max(1, records.first.map { clock.date.timeIntervalSince($0.signal.date) } ?? 0)
                    ForEach(records) { entry in
                        let age = max(0, clock.date.timeIntervalSince(entry.signal.date))
                        Divider()
                        Button {
                            Task { await workspace.openInsightEvidence(entry.signal) }
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.signal.label).font(.callout.weight(.semibold))
                                    Text(sessions[entry.root]?.title ?? "Session").font(.caption)
                                        .foregroundStyle(.secondary).lineLimit(1)
                                }
                                .frame(idealWidth: 230, maxWidth: 230, alignment: .leading)
                                GeometryReader { space in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(.quaternary)
                                        Capsule().fill(.orange)
                                            .frame(width: space.size.width * min(1, age / longest))
                                    }
                                }
                                .frame(height: 5).accessibilityHidden(true)
                                Text(WorkflowAgentTiming.durationLabel(age)).font(.callout.monospacedDigit())
                                    .foregroundStyle(.orange).fixedSize()
                                Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary).accessibilityHidden(true)
                            }
                            .padding(.vertical, 2).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityHint("Open original approval")
                    }
                }
            }
        }
    }

    private func repeatedFailures(_ report: SessionInsightReport, sessions: [String: Session]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Repeated failures", systemImage: "arrow.clockwise").font(.headline)
                Spacer()
                Text("One dot per session").font(.caption).foregroundStyle(.secondary)
            }
            if let top = report.failures.first {
                Text("\(top.sessionCount) of \(report.observedSessions.count) sessions affected by the top failure")
                    .font(.callout.weight(.semibold))
            } else if !readingHistory {
                Text("No repeated failures in the selected period.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(report.failures) { group in
                Divider()
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(group.entries[0].signal.label).font(.callout.weight(.semibold)).lineLimit(1)
                        Text("\(group.sessionCount) sessions").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 3) {
                            ForEach(group.representatives) { entry in
                                failureDot(entry, title: sessions[entry.root]?.title ?? "Session")
                            }
                        }
                    }
                    .frame(width: 106, height: 23)
                    Text("\(group.entries.count) failures").font(.caption).foregroundStyle(.secondary).fixedSize()
                    Button("Show failure occurrences", systemImage: "arrow.up.right") {
                        evidence = FindingEvidence(title: group.entries[0].signal.label, entries: group.entries)
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .help("Show failure occurrences")
                }
            }
        }
    }

    private func failureDot(_ entry: SessionInsightReport.Entry, title: String) -> some View {
        let captureLocation = Self.findingTarget?.id == entry.id
        return Button {
            Task { await workspace.openInsightEvidence(entry.signal) }
        } label: {
            Circle().fill(.red).frame(width: 8, height: 8)
                .frame(width: 21, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel("Open failure in " + title)
        .onGeometryChange(for: CGRect.self) { proxy in
            captureLocation ? proxy.frame(in: .global) : .zero
        } action: { frame in
            if !frame.isEmpty { Self.findingTarget?.locate(CGPoint(x: frame.midX, y: frame.midY)) }
        }
    }

    private func waits(_ buckets: [SessionInsightReport.WaitDay], sessions: [String: Session]) -> some View {
        let byDay = Dictionary(grouping: buckets, by: \.day)
        let dates = byDay.keys.sorted()
        let peak = dates.map { date in (date, byDay[date, default: []].reduce(0) { $0 + $1.seconds }) }
            .max { ($0.1, $0.0) < ($1.1, $1.0) }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Recorded waits", systemImage: "clock").font(.headline)
                Spacer()
                if !buckets.isEmpty {
                    Menu("Wait evidence", systemImage: "list.bullet") {
                        ForEach(dates.reversed(), id: \.self) { date in
                            Button(date.formatted(.dateTime.month(.abbreviated).day().year())) {
                                showWaitEvidence(date, buckets: byDay[date, default: []])
                            }
                        }
                    }
                    .labelStyle(.iconOnly).menuStyle(.borderlessButton).fixedSize()
                    .help("Browse recorded days")
                }
            }
            if let peak {
                Text(peak.0.formatted(.dateTime.month(.abbreviated).day()) + " · " +
                     WorkflowAgentTiming.durationLabel(peak.1) + " total")
                    .font(.callout.weight(.semibold))
                waitChart(buckets, byDay: byDay, maxSeconds: peak.1)
            } else if !readingHistory {
                Text("No closed waits with recorded timing.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func waitChart(_ buckets: [SessionInsightReport.WaitDay],
                           byDay: [Date: [SessionInsightReport.WaitDay]], maxSeconds: TimeInterval) -> some View {
        let daySpan = daysInChart(buckets)
        let showMinutes = maxSeconds >= 60
        let unit = showMinutes ? "Minutes" : "Seconds"
        return Chart(buckets) { bucket in
            BarMark(x: .value("Completion day", bucket.day, unit: .day),
                    y: .value(unit, showMinutes ? bucket.seconds / 60 : bucket.seconds),
                    width: daySpan <= 12 ? .fixed(16) : .automatic)
                .foregroundStyle(by: .value("Wait", bucket.kind.rawValue))
        }
        .chartForegroundStyleScale(["Approval": Color.orange, "Subagent": Color.teal])
        .chartYAxisLabel(unit)
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: max(1, daySpan / 4))) {
                AxisGridLine()
                AxisValueLabel(format: .dateTime.month(.abbreviated).day())
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let plot = proxy.plotFrame {
                    let frame = geometry[plot]
                    ForEach(byDay.keys.sorted(), id: \.self) { day in
                        if let next = Calendar.current.date(byAdding: .day, value: 1, to: day),
                           let x = proxy.position(forX: day.addingTimeInterval(next.timeIntervalSince(day) / 2)) {
                            let dayBuckets = byDay[day, default: []]
                            let total = dayBuckets.reduce(0) { $0 + $1.seconds }
                            let title = day.formatted(.dateTime.month(.abbreviated).day())
                            let capture = Self.waitTarget.map { Calendar.current.isDate($0.date, inSameDayAs: day) } ?? false
                            Button { showWaitEvidence(day, buckets: dayBuckets) } label: {
                                Rectangle().fill(.clear).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .frame(width: frame.width / CGFloat(max(1, daySpan)), height: frame.height)
                            .accessibilityLabel(title + " recorded waits")
                            .accessibilityValue(WorkflowAgentTiming.durationLabel(total))
                            .help(title + " · " + WorkflowAgentTiming.durationLabel(total))
                            .onGeometryChange(for: CGRect.self) { proxy in
                                capture ? proxy.frame(in: .global) : .zero
                            } action: { rect in
                                if !rect.isEmpty { Self.waitTarget?.locate(CGPoint(x: rect.midX, y: rect.midY)) }
                            }
                            .position(x: frame.minX + x, y: frame.midY)
                        }
                    }
                }
            }
        }
        .frame(height: 160)
    }

    private func showWaitEvidence(_ date: Date, buckets: [SessionInsightReport.WaitDay]) {
        let entries = buckets.flatMap(\.entries).sorted {
            ($0.signal.seconds, $0.id) > ($1.signal.seconds, $1.id)
        }
        evidence = FindingEvidence(title: "Recorded waits · " + date.formatted(.dateTime.month(.abbreviated).day()), entries: entries)
    }

    private func daysInChart(_ buckets: [SessionInsightReport.WaitDay]) -> Int {
        guard let start = buckets.first?.day, let end = buckets.last?.day else { return 1 }
        return (Calendar.current.dateComponents([.day], from: start, to: end).day ?? 0) + 1
    }

    private func evidenceSheet(_ finding: FindingEvidence, sessions: [String: Session]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(finding.title).font(.headline).lineLimit(2)
                Spacer()
                Button("Done") { evidence = nil }.keyboardShortcut(.cancelAction)
            }
            if finding.entries.contains(where: { $0.signal.approvalClosure != nil }) {
                Text("Approval time measures how long the request was open.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 7) {
                    ForEach(finding.entries) { entry in
                        evidenceRow(entry, sessions: sessions)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 490, height: 335)
        .onAppear { Self.evidenceReadback?(finding.entries.map(\.id)) }
    }

    private func evidenceRow(_ entry: SessionInsightReport.Entry, sessions: [String: Session]) -> some View {
        let wait: String? = if case .wait = entry.signal.kind {
            WorkflowAgentTiming.durationLabel(entry.signal.seconds)
        } else { nil }
        let details = [wait, entry.signal.approvalClosure?.rawValue, sessions[entry.root]?.title,
                       entry.signal.date.formatted(date: .abbreviated, time: .shortened)]
            .compactMap { $0 }.joined(separator: " · ")
        return Button {
            evidence = nil
            Task { await workspace.openInsightEvidence(entry.signal) }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.signal.label).font(.callout.weight(.semibold)).lineLimit(2)
                    Text(details).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.vertical, 5).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityHint("Open original record in Sessions")
    }

    private func coverage(_ report: SessionInsightReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Data coverage").font(.headline)
                Spacer()
                Button("Done") { showingCoverage = false }.keyboardShortcut(.cancelAction)
            }
            LabeledContent("Observed root sessions", value: report.observedSessions.count.formatted())
            LabeledContent("Recorded approval lifetimes", value: report.waits.lazy.filter { $0.kind == .approval }
                .reduce(0) { $0 + $1.entries.count }.formatted())
            LabeledContent("Recorded subagent waits", value: report.waits.lazy.filter { $0.kind == .agent }
                .reduce(0) { $0 + $1.entries.count }.formatted())
            if readingHistory { Text("Saved activity is still loading.") }
            if incompleteHistory { Text("Some saved activity could not be read.") }
            Text("Recorded waits add measured intervals, including overlaps. Active approvals include all dates for the selected project. Exported telemetry has its own source scope.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(20).frame(width: 460)
    }

    private func explore(_ report: SessionInsightReport) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 235), spacing: 14)], alignment: .leading, spacing: 14) {
            exploreCard("Attention", detail: "\(report.approvals.count) open approvals", link: "Approvals", page: .approvals)
            exploreCard("Reliability", detail: "\(report.failures.count) repeated failure signatures", link: "Sessions", page: .work)
            exploreCard("Time", detail: "\(report.waits.reduce(0) { $0 + $1.entries.count }) recorded waits",
                        link: "Sessions", page: .work)
            exploreCard("Usage", detail: "Tokens, cache and cost estimates", link: "FinOps", page: .finops)
            exploreCard("Outcomes", detail: "Scores and verification evidence", link: "Evaluation", page: .evals)
            exploreCard("Risk", detail: "Approval receipts and tool integrity", link: "Security", page: .security)
        }
    }

    private func exploreCard(_ title: String, detail: String, link: String, page: Workspace.Page) -> some View {
        InsightPanel {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
                Button(link, systemImage: "arrow.up.right") { workspace.page = page }
                    .buttonStyle(.borderless)
            }
        }
    }

    private var telemetryOverview: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Exported telemetry").font(.title2.bold())
                    Text(workspace.telemetryStatus).font(.callout).foregroundStyle(.secondary)
                    Text("All archived exporters").font(.caption).foregroundStyle(.secondary)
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

enum InsightSection: String, CaseIterable { case overview = "Overview", explore = "Explore" }

enum InsightPeriod: String, CaseIterable, Identifiable {
    case all = "All time", day = "Last 24 hours", week = "Last 7 days", month = "Last 30 days"
    var id: Self { self }

    func start(at now: Date) -> Date? {
        switch self {
        case .all: nil
        case .day: now.addingTimeInterval(-86_400)
        case .week: Calendar.current.date(byAdding: .day, value: -7, to: now)
        case .month: Calendar.current.date(byAdding: .day, value: -30, to: now)
        }
    }
}

private struct InsightProjectPicker: View {
    let projects: [String]
    @Binding var selected: String?
    @State private var showing = false
    @State private var query = ""

    var body: some View {
        Button {
            showing.toggle()
        } label: {
            HStack(spacing: 9) {
                Text(selected.map(name) ?? "All projects").lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }
            .frame(maxWidth: 200)
        }
        .accessibilityLabel("Project")
        .accessibilityValue(selected.map(name) ?? "All projects")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Find projects", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal, 10)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if query.isEmpty { option(nil) }
                        ForEach(projects.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }, id: \.self) {
                            option($0)
                        }
                    }.padding(.horizontal, 8)
                }
            }
            .padding(.vertical, 10)
            .frame(width: 300, height: 300)
            .onDisappear { query = "" }
        }
    }

    private func name(_ path: String) -> String { (path as NSString).lastPathComponent }

    private func option(_ path: String?) -> some View {
        Button {
            selected = path
            showing = false
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").opacity(path == selected ? 1 : 0)
                    .font(.caption.weight(.semibold)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(path.map(name) ?? "All projects").lineLimit(1)
                    if let path, projects.contains(where: { $0 != path && name($0) == name(path) }) {
                        Text((path as NSString).deletingLastPathComponent)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(path == selected ? .isSelected : [])
        .help(path ?? "All projects")
    }
}

struct SessionInsightSignal: Sendable, Equatable {
    enum Evidence: String, Sendable { case activity, request, turn }
    enum WaitKind: String, CaseIterable, Sendable { case approval = "Approval", agent = "Subagent" }
    enum Kind: Sendable, Equatable {
        case failure([String]), pending, wait(WaitKind), observed
    }
    enum ApprovalClosure: String, Sendable {
        case confirmed = "Runtime confirmed closure"
        case turnEnded = "Closed when the turn ended"
        case unknown = "Closure reason unavailable"
    }

    let id: String
    let thread: String
    let date: Date
    let label: String
    let evidence: Evidence
    let kind: Kind
    var seconds: TimeInterval = 0
    var approvalClosure: ApprovalClosure?

    static func observation(thread: String, at date: Date) -> Self {
        .init(id: thread, thread: thread, date: date, label: "", evidence: .activity, kind: .observed)
    }

    static func turn(_ turn: TurnSpan) -> Self? {
        guard turn.status == "failed", let date = turn.finished ?? turn.started,
              let error = turn.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines), !error.isEmpty else { return nil }
        let title = error.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Turn failed"
        return .init(id: turn.id, thread: turn.thread, date: date, label: title,
                     evidence: .turn, kind: .failure(["turn", error]))
    }

    static func request(_ request: HumanRequest) -> Self? {
        switch request.method {
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval", "item/permissions/requestApproval": break
        default: return nil
        }
        if let end = request.finished {
            guard end >= request.started else { return nil }
            return .init(id: request.id, thread: request.thread, date: end, label: request.title, evidence: .request,
                         kind: .wait(.approval), seconds: end.timeIntervalSince(request.started),
                         approvalClosure: request.resolvedByServer ? .confirmed : request.endedWithTurn == true ? .turnEnded : .unknown)
        }
        return .init(id: request.id, thread: request.thread, date: request.started, label: request.title,
                     evidence: .request, kind: .pending)
    }

    struct ActivityFields: Decodable {
        let id: String
        let thread: String
        let kind: String
        let title: String
        let detail: String?
        let hookHandler: String?
        let command: String?
        let exitCode: Int?
        let reportedDuration: TimeInterval?
        let toolServer: String?
        let started: Date?
        let finished: Date?
        let finishedWithTurn: Bool?
        let result: String?
        let delegation: AgentHandoff?

        private enum CodingKeys: String, CodingKey {
            case id, thread, kind, title, detail, item, diagnostics, command, exitCode, reportedDuration, toolServer
            case started, finished, finishedWithTurn, result, delegation
        }

        private enum HookKeys: String, CodingKey { case handler, label }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = try values.decode(String.self, forKey: .id)
            thread = try values.decode(String.self, forKey: .thread)
            kind = try values.decode(String.self, forKey: .kind)
            let activityTitle = try values.decode(String.self, forKey: .title)
            detail = kind == "hookRun" ? try values.decodeIfPresent(String.self, forKey: .detail) : nil
            if kind == "hookRun" {
                let source = detail ?? ""
                let saved = values.contains(.diagnostics) && (try? values.decodeNil(forKey: .diagnostics)) == false
                    ? try values.nestedContainer(keyedBy: HookKeys.self, forKey: .diagnostics) : nil
                let item = try values.decodeIfPresent(String.self, forKey: .item)
                hookHandler = try saved?.decodeIfPresent(String.self, forKey: .handler)
                    ?? item.flatMap { raw in
                        let id = raw.hasPrefix("hook:") ? String(raw.dropFirst(5)) : raw
                        return ActivityDiagnostics.hook(["sourcePath": source], id: id).handler
                    }
                title = try ActivityDiagnostics.hookTitle(activityTitle, source: source,
                    label: saved?.decodeIfPresent(String.self, forKey: .label), handler: hookHandler)
            } else {
                hookHandler = nil
                title = activityTitle
            }
            command = try values.decodeIfPresent(String.self, forKey: .command)
            exitCode = try values.decodeIfPresent(Int.self, forKey: .exitCode)
            reportedDuration = try values.decodeIfPresent(TimeInterval.self, forKey: .reportedDuration)
            toolServer = try values.decodeIfPresent(String.self, forKey: .toolServer)
            started = try values.decodeIfPresent(Date.self, forKey: .started)
            finished = try values.decodeIfPresent(Date.self, forKey: .finished)
            finishedWithTurn = try values.decodeIfPresent(Bool.self, forKey: .finishedWithTurn)
            result = try values.decodeIfPresent(String.self, forKey: .result)
            delegation = try values.decodeIfPresent(AgentHandoff.self, forKey: .delegation)
        }

        init(_ item: Activity) {
            id = item.id
            thread = item.thread
            kind = item.kind
            title = item.kind == "hookRun" ? item.diagnosticTitle : item.title
            detail = kind == "hookRun" ? item.detail : nil
            hookHandler = item.diagnostics?.handler
            command = item.command
            exitCode = item.exitCode
            reportedDuration = item.reportedDuration
            toolServer = item.toolServer
            started = item.started
            finished = item.finished
            finishedWithTurn = item.finishedWithTurn
            result = item.result
            delegation = item.delegation
        }

        static func isFailure(_ result: String?, exitCode: Int?) -> Bool {
            (exitCode ?? 0) != 0 || result == "failed" || result == "errored" || result == "blocked"
        }

        var signals: [SessionInsightSignal] {
            var signals: [SessionInsightSignal] = []
            if let end = finished, finishedWithTurn != true, delegation?.tool == .wait,
               let duration = reportedDuration ?? started.map({ end.timeIntervalSince($0) }),
               duration.isFinite, duration >= 0 {
                signals.append(.init(id: id, thread: thread, date: end, label: title, evidence: .activity,
                                     kind: .wait(.agent), seconds: duration))
            }
            guard Self.isFailure(result, exitCode: exitCode),
                  let date = (finishedWithTurn == true ? nil : finished) ?? started else { return signals }
            let outcome = exitCode.map { "Exit \($0)" } ?? (result?.capitalized ?? "Failed")
            let operation: String
            let label: String
            switch kind {
            case "commandExecution":
                guard let command, !command.isEmpty else { return signals }
                let executable = WorkflowOverviewLabel.executable(in: command)
                operation = executable ?? command
                label = executable.map { "Run " + $0 } ?? "Command failed"
            case "hookRun":
                operation = hookHandler ?? detail ?? ""
                label = title
            case "mcpToolCall", "dynamicToolCall", "webSearch", "imageView", "imageGeneration", "runtimeIssue":
                operation = toolServer ?? ""
                label = [toolServer, title].compactMap { $0 }.joined(separator: " / ")
            default: return signals
            }
            let key = [kind, kind == "commandExecution" || kind == "hookRun" && hookHandler != nil ? "" : title, operation, outcome]
            signals.append(.init(id: id, thread: thread, date: date, label: label + " · " + outcome,
                                 evidence: .activity, kind: .failure(key)))
            return signals
        }
    }
}

struct SessionInsightReport {
    struct Entry: Identifiable {
        let root: String
        let signal: SessionInsightSignal
        var id: String { signal.id }
    }

    struct Failure: Identifiable {
        let id: [String]
        let entries: [Entry]
        let representatives: [Entry]
        var sessionCount: Int { representatives.count }
    }

    struct WaitDay: Identifiable {
        struct Key: Hashable { let day: Date; let kind: SessionInsightSignal.WaitKind }
        let id: Key
        var day: Date { id.day }
        var kind: SessionInsightSignal.WaitKind { id.kind }
        var seconds: TimeInterval = 0
        var entries: [Entry] = []
    }

    var approvals: [Entry] = []
    var failures: [Failure] = []
    var waits: [WaitDay] = []
    private(set) var observedSessions: Set<String> = []

    init(signals: [SessionInsightSignal], sessions: [String: Session], root: (String) -> String,
         project: String?, since: Date?, now: Date) {
        var groupedFailures: [[String]: [Entry]] = [:]
        var days: [WaitDay.Key: WaitDay] = [:]
        var roots: [String: String] = [:]
        let calendar = Calendar.current
        for signal in signals {
            guard signal.date <= now else { continue }
            let inWindow = since.map { signal.date >= $0 } ?? true
            guard inWindow || signal.kind == .pending else { continue }
            let parent = roots[signal.thread] ?? root(signal.thread)
            roots[signal.thread] = parent
            guard let session = sessions[parent], project.map({ session.cwd == $0 }) ?? true else { continue }
            if inWindow { observedSessions.insert(parent) }
            let entry = Entry(root: parent, signal: signal)
            switch signal.kind {
            case .failure(let key): groupedFailures[key, default: []].append(entry)
            case .pending: approvals.append(entry)
            case .observed: break
            case .wait(let kind):
                let key = WaitDay.Key(day: calendar.startOfDay(for: signal.date), kind: kind)
                var day = days[key] ?? WaitDay(id: key)
                day.seconds += signal.seconds
                day.entries.append(entry)
                days[key] = day
            }
        }
        approvals.sort { ($0.signal.date, $0.id) < ($1.signal.date, $1.id) }
        failures = groupedFailures.compactMap { key, entries in
            let ordered = entries.sorted {
                ($0.signal.date, $0.id) > ($1.signal.date, $1.id)
            }
            var seen = Set<String>()
            let representatives = ordered.filter { seen.insert($0.root).inserted }
            guard ordered.count > 1 else { return nil }
            return Failure(id: key, entries: ordered, representatives: representatives)
        }.sorted {
            ($0.sessionCount, $0.entries.count, $0.entries[0].signal.date, $0.entries[0].id) >
            ($1.sessionCount, $1.entries.count, $1.entries[0].signal.date, $1.entries[0].id)
        }
        waits = days.values.sorted { ($0.day, $0.kind.rawValue) < ($1.day, $1.kind.rawValue) }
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
                        ForEach(workspace.configurationWarnings.keys.sorted(), id: \.self) { key in
                            Label(workspace.configurationWarnings[key] ?? key, systemImage: "exclamationmark.triangle")
                                .textSelection(.enabled)
                        }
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
                                if category == "MCP connections" {
                                    ForEach(workspace.mcpStartupErrors.keys.sorted(), id: \.self) { server in
                                        Label(server + " · " + (workspace.mcpStartupErrors[server] ?? ""),
                                              systemImage: "exclamationmark.triangle").textSelection(.enabled)
                                    }
                                }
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
