import Charts
import CoreFoundation
import SwiftUI

struct SessionInsightStatistics {
    enum Panel: String, CaseIterable, Identifiable {
        case hooks = "Hook health"
        case recovery = "Command recovery"
        case skills = "Skill evidence"
        case outputs = "Workspace outputs"

        var id: Self { self }

        var decision: String {
            switch self {
            case .hooks:
                "Should I investigate hook failures now? Look for a repeated or concentrated failure pattern and use total invocations as context."
            case .recovery:
                "Which reported failures still warrant checking? Account for recorded recoveries and distinguish a missing matching retry from a known unresolved task."
            case .skills:
                "Can I verify the requested skill was used? Identify the missing observation that would most directly answer that question."
            case .outputs:
                "Which recorded output, if any, should I verify? Changed paths alone cannot establish that the intended deliverable is correct or that one is missing."
            }
        }

        var explanation: String {
            switch self {
            case .hooks:
                "One record per observed invocation. The chart groups runs by recorded time. Red dots mark buckets with at least one failed run."
            case .recovery:
                "A later success requires the same command text and agent, with a recorded exit 0 after the failure finished. A reported failure can be an expected command outcome."
            case .skills:
                "Requests are explicit skill inputs. Instruction reads are distinct SKILL.md paths read by a successful command. Session records do not independently verify preloading, loading or triggering."
            case .outputs:
                "Distinct paths from completed edits and confirmed image saves. A path can qualify under multiple kinds of change. Other generated artifacts are outside the recorded coverage."
            }
        }
    }

    struct Row: Identifiable {
        let activity: Activity
        private let explicitLabel: String?

        init(activity: Activity, label: String? = nil) {
            self.activity = activity
            explicitLabel = label
        }

        var label: String { explicitLabel ?? activity.diagnosticTitle }
        var id: String { explicitLabel.map { activity.id + "\u{0}" + $0 } ?? activity.id }
    }

    struct Series: Identifiable {
        let title: String
        let tint: Color
        let evidence: [Row]?
        var id: String { title }
        var count: Int? { evidence?.count }
    }

    struct Point: Identifiable {
        let time: Date
        let series: String
        let count: Int

        var id: String { "\(time.timeIntervalSince1970)/\(series)" }
    }

    let hooks: [Series]
    let recovery: [Series]
    let skills: [Series]
    let outputs: [Series]
    let hookTrend: [Point]

    init(hooks hookEvents: [Activity], commands: [Activity], skillEvents: [Activity],
         changes: [Activity], generated: [Activity], directories: [String: String]) {
        var hookRows: [String: [Row]] = [:]
        for hook in hookEvents {
            let status: String
            switch hook.result {
            case "completed": status = hook.exitCode.map { $0 != 0 } == true ? "Failed" : "Completed"
            case "failed", "errored": status = "Failed"
            case "blocked": status = "Blocked"
            case "stopped", "interrupted": status = "Stopped"
            default: status = "Outcome unknown"
            }
            hookRows[status, default: []].append(Row(activity: hook))
        }
        hooks = [
            Series(title: "Completed", tint: .green, evidence: hookRows["Completed", default: []]),
            Series(title: "Failed", tint: .red, evidence: hookRows["Failed", default: []]),
            Series(title: "Blocked", tint: .orange, evidence: hookRows["Blocked", default: []]),
            Series(title: "Stopped", tint: .purple, evidence: hookRows["Stopped", default: []]),
            Series(title: "Outcome unknown", tint: .secondary, evidence: hookRows["Outcome unknown", default: []])
        ]
        let dates = hookEvents.compactMap { $0.started ?? $0.finished }
        let span = (dates.max() ?? .distantPast).timeIntervalSince(dates.min() ?? .distantPast)
        let step = [60.0, 300, 900, 3600, 21_600, 86_400, 604_800].first { $0 * 30 >= span }
            ?? max(604_800, ceil(span / 30 / 604_800) * 604_800)
        hookTrend = hooks.flatMap { series in
            var counts: [Date: Int] = [:]
            for row in series.evidence ?? [] {
                guard let time = row.activity.started ?? row.activity.finished else { continue }
                let bucket = floor(time.timeIntervalSince1970 / step) * step
                counts[Date(timeIntervalSince1970: bucket), default: 0] += 1
            }
            return counts.map { Point(time: $0.key, series: series.title, count: $0.value) }
        }.sorted { ($0.time, $0.series) < ($1.time, $1.series) }

        let outcomes = SessionInsightCommandOutcomes(commands)
        let unmatched = Set(outcomes.unmatchedFailures.map(\.id))
        func commandRows(_ items: [Activity]) -> [Row] {
            items.map { Row(activity: $0, label: WorkflowOverviewLabel.commandLabel($0.command ?? $0.title)) }
        }
        recovery = [
            Series(title: "Failures recovered", tint: .green,
                   evidence: commandRows(outcomes.failures.filter { !unmatched.contains($0.id) })),
            Series(title: "No matched retry", tint: .orange, evidence: commandRows(outcomes.unmatchedFailures)),
            Series(title: "Successful retries", tint: .blue, evidence: commandRows(outcomes.laterSuccesses))
        ]
        var skillReadPaths: [String: Row] = [:]
        for item in skillEvents where item.readSkillInstructions {
            for path in item.skillReadPaths ?? [] {
                if skillReadPaths[path] == nil { skillReadPaths[path] = Row(activity: item, label: path) }
            }
        }
        skills = [
            Series(title: "Skill requests", tint: .blue, evidence: skillEvents.filter { $0.kind == "skillRequest" }
                .map { Row(activity: $0, label: $0.title) }),
            Series(title: "Instruction files read", tint: .teal,
                   evidence: skillReadPaths.values.sorted { $0.label < $1.label }),
            Series(title: "Preloaded", tint: .secondary, evidence: nil),
            Series(title: "Loaded", tint: .secondary, evidence: nil),
            Series(title: "Triggered", tint: .secondary, evidence: nil)
        ]

        var paths: [String: [String: Row]] = [:]
        func record(_ path: String, metric: String, item: Activity) {
            guard !path.isEmpty else { return }
            let absolute: String
            if (path as NSString).isAbsolutePath { absolute = path }
            else {
                let directory = directories[item.thread].flatMap { $0.isEmpty ? nil : $0 } ?? item.thread
                absolute = (directory as NSString).appendingPathComponent(path)
            }
            let key = (absolute as NSString).standardizingPath
            if paths[metric]?[key] == nil {
                paths[metric, default: [:]][key] = Row(activity: item, label: key)
            }
        }
        for item in changes where item.result == "completed" && !item.failed {
            for change in item.changes {
                guard let path = change.string("path") else { continue }
                let kind = change.object("kind")
                let metric: String
                switch kind?.string("type") {
                case "add": metric = "Files added"
                case "update": metric = "Files updated"
                case "delete": metric = "Files deleted"
                default: metric = "Other file changes"
                }
                record(path, metric: metric, item: item)
            }
        }
        for item in generated where item.result == "completed" && !item.failed {
            if let path = item.detail { record(path, metric: "Images saved", item: item) }
        }
        outputs = [("Files updated", Color.blue), ("Files added", .teal), ("Files deleted", .orange),
                   ("Other file changes", .secondary), ("Images saved", .purple)].map { title, tint in
            Series(title: title, tint: tint, evidence: (paths[title] ?? [:]).values.sorted { $0.label < $1.label })
        }
    }

    func series(_ panel: Panel) -> [Series] {
        switch panel {
        case .hooks: hooks
        case .recovery: recovery
        case .skills: skills
        case .outputs: outputs
        }
    }
}

struct SessionRepeatedActivity {
    enum Kind: String, CaseIterable, Identifiable {
        case commands = "Commands"
        case fileReads = "File reads"

        var id: Self { self }
        var tint: Color { self == .commands ? .teal : .blue }
    }

    enum Location: Hashable {
        case directory(String)
        case unrecorded(thread: String)
    }

    struct Key: Hashable {
        let kind: Kind
        let value: String
        let location: Location?
    }

    struct Group: Identifiable {
        let id: Key
        let series: SessionInsightStatistics.Series
        let subtitle: String?
        var count: Int { series.count ?? 0 }
    }

    let commands: [Group]
    let fileReads: [Group]
    let missingReadMetadata: Bool

    init(commands activities: [Activity]) {
        var occurrences: [Key: [Activity]] = [:]
        var missingReadMetadata = false
        for item in activities {
            let directory = item.commandWorkingDirectory.flatMap {
                ($0 as NSString).isAbsolutePath ? ($0 as NSString).standardizingPath : nil
            }
            let location = directory.map(Location.directory) ?? .unrecorded(thread: item.thread)
            if let command = item.command, !command.isEmpty {
                occurrences[Key(kind: .commands, value: command, location: location), default: []].append(item)
            }
            guard item.result == "completed", item.exitCode == 0 else { continue }
            if item.fileReadPaths == nil { missingReadMetadata = true }
            var seen: Set<Key> = []
            for path in item.fileReadPaths ?? item.skillReadPaths ?? [] {
                let key: Key
                if (path as NSString).isAbsolutePath {
                    key = Key(kind: .fileReads, value: (path as NSString).standardizingPath, location: nil)
                } else if let directory {
                    let absolute = (directory as NSString).appendingPathComponent(path)
                    key = Key(kind: .fileReads, value: (absolute as NSString).standardizingPath, location: nil)
                } else {
                    missingReadMetadata = true
                    continue
                }
                if seen.insert(key).inserted { occurrences[key, default: []].append(item) }
            }
        }
        var groups: [Kind: [Group]] = [:]
        for (key, items) in occurrences where items.count > 1 {
            let ordered = items.sorted { ($0.timelineDate, $0.id) > ($1.timelineDate, $1.id) }
            let title: String
            let subtitle: String?
            switch key.kind {
            case .commands:
                title = WorkflowOverviewLabel.commandLabel(key.value)
                switch key.location {
                case let .directory(directory): subtitle = directory
                case .unrecorded: subtitle = "Working directory unavailable"
                case nil: subtitle = nil
                }
            case .fileReads:
                title = (key.value as NSString).lastPathComponent
                subtitle = key.value
            }
            let rows = ordered.map { item in
                let label = key.kind == .commands ? key.value : item.command.map(WorkflowOverviewLabel.commandLabel)
                return SessionInsightStatistics.Row(activity: item, label: label)
            }
            let series = SessionInsightStatistics.Series(title: title, tint: key.kind.tint, evidence: rows)
            groups[key.kind, default: []].append(Group(id: key, series: series, subtitle: subtitle))
        }
        func ordered(_ kind: Kind) -> [Group] {
            groups[kind, default: []].sorted {
                (-$0.count, $0.series.title, $0.subtitle ?? "", $0.id.value, $0.series.evidence?.first?.id ?? "")
                    < (-$1.count, $1.series.title, $1.subtitle ?? "", $1.id.value, $1.series.evidence?.first?.id ?? "")
            }
        }
        commands = ordered(.commands)
        fileReads = ordered(.fileReads)
        self.missingReadMetadata = missingReadMetadata
    }
}

struct SessionRepeatedActivityCard: View {
    let statistics: SessionRepeatedActivity
    let open: (Activity) -> Void
    @State private var kind: SessionRepeatedActivity.Kind = .commands
    @State private var inspecting: SessionRepeatedActivity.Group?

    var body: some View {
        let groups = kind == .commands ? statistics.commands : statistics.fileReads
        let maximum = groups.first?.count ?? 1
        VStack(alignment: .leading, spacing: Theme.Insight.sectionSpacing) {
            HStack {
                Text("Repeated activity").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Picker("Repeated activity type", selection: $kind) {
                    ForEach(SessionRepeatedActivity.Kind.allCases) { kind in
                        Text(kind.rawValue).tag(kind)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .fixedSize()
                .background { WorkView.sessionInsightProbe("repeat-picker") }
            }
            if groups.isEmpty {
                Text(kind == .commands ? "No repeated commands recorded" : "No repeated file reads recorded")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                LazyVStack(spacing: Theme.Insight.rowSpacing) {
                    ForEach(groups) { group in
                        Button { inspecting = group } label: {
                            VStack(alignment: .leading, spacing: Theme.Insight.titleSpacing) {
                                HStack(spacing: Theme.Insight.rowSpacing) {
                                    VStack(alignment: .leading, spacing: Theme.Insight.titleSpacing) {
                                        Text(group.series.title).font(.callout).lineLimit(1)
                                        if let subtitle = group.subtitle {
                                            Text(subtitle).font(.caption).foregroundStyle(.secondary)
                                                .lineLimit(1).truncationMode(.middle)
                                        }
                                    }
                                    Spacer()
                                    Text(group.count.formatted()).monospacedDigit()
                                    Image(systemName: "chevron.right")
                                        .font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
                                }
                                SessionInsightBar(count: group.count, maximum: maximum, tint: kind.tint)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .sessionControlHover()
                        .help(group.id.value)
                        .accessibilityElement(children: .combine)
                        .accessibilityHint("Open contributing events")
                        .background { WorkView.sessionInsightProbe("repeat:" + group.id.value) }
                    }
                }
            }
            if kind == .fileReads {
                Text(statistics.missingReadMetadata
                     ? "Some commands lack file-action data. Counts cover recorded reads."
                     : "Counts use file actions reported for successful commands.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .sessionInsightCard()
        .sheet(item: $inspecting) { group in
            SessionInsightEvidenceSheet(metric: group.series, context: group.subtitle, showsOccurrences: true) { activity in
                inspecting = nil
                open(activity)
            }
        }
    }
}

struct SessionElapsedTiming {
    enum Order: String, CaseIterable, Identifiable {
        case longestFirst = "Longest first"
        case shortestFirst = "Shortest first"

        var id: Self { self }
    }

    enum Segment: String, CaseIterable, Identifiable {
        case tools = "Tools only"
        case waits = "Human wait only"
        case overlap = "Tools and human wait"
        case unattributed = "Unattributed in turns"
        case between = "Between turns"

        var id: Self { self }
        var tint: Color {
            switch self {
            case .tools: .teal
            case .waits: .orange
            case .overlap: Theme.Insight.timingOverlapTint
            case .unattributed: .secondary
            case .between: Theme.Insight.timingGapTint
            }
        }

        var hasEvidence: Bool { self == .tools || self == .waits || self == .overlap }
    }

    struct Evidence: Identifiable {
        let source: SessionInsightTurnTiming.Source
        let start: Date
        let seconds: TimeInterval
        var id: String { source.id }
    }

    private enum Track: Int { case turn, tool, wait }
    private struct Boundary {
        let date: Date
        let track: Track
        let delta: Int
    }

    let elapsed: TimeInterval
    let incompleteTurns: Int
    let seconds: [Segment: TimeInterval]
    private let periods: [Segment: [DateInterval]]
    private let sources: [(source: SessionInsightTurnTiming.Source, interval: DateInterval)]

    init?(turns: [TurnSpan], activities: [Activity], requests: [HumanRequest]) {
        var bounds: [SessionInsightTurn: DateInterval] = [:]
        var missing = 0
        for turn in turns {
            guard let start = turn.started, let end = turn.finished, end >= start else {
                missing += 1
                continue
            }
            bounds[SessionInsightTurn(thread: turn.thread, turn: turn.id)] = DateInterval(start: start, end: end)
        }
        guard let first = bounds.values.map(\.start).min(), let last = bounds.values.map(\.end).max(),
              last > first else { return nil }
        elapsed = last.timeIntervalSince(first)
        incompleteTurns = missing

        var boundaries: [Boundary] = []
        func record(_ interval: DateInterval, on track: Track) {
            boundaries.append(Boundary(date: interval.start, track: track, delta: 1))
            boundaries.append(Boundary(date: interval.end, track: track, delta: -1))
        }
        for interval in bounds.values { record(interval, on: .turn) }
        var recorded: [(source: SessionInsightTurnTiming.Source, interval: DateInterval)] = []
        for activity in activities where activity.isToolCall {
            guard let interval = activity.workflowToolInterval(),
                  let turn = bounds[SessionInsightTurn(activity)],
                  let clipped = interval.intersection(with: turn), clipped.duration > 0 else { continue }
            record(clipped, on: .tool)
            recorded.append((.tool(activity), clipped))
        }
        for request in requests {
            guard request.resolvedByServer, request.endedWithTurn != true, let end = request.finished,
                  end > request.started, let id = request.turn,
                  let turn = bounds[SessionInsightTurn(thread: request.thread, turn: id)],
                  let clipped = DateInterval(start: request.started, end: end).intersection(with: turn),
                  clipped.duration > 0 else { continue }
            record(clipped, on: .wait)
            recorded.append((.request(request), clipped))
        }
        sources = recorded

        var active = [0, 0, 0]
        var cursor = first
        var totals: [Segment: TimeInterval] = [:]
        var slices: [Segment: [DateInterval]] = [:]
        for boundary in boundaries.sorted(by: { $0.date < $1.date }) {
            if boundary.date > cursor {
                let segment: Segment
                let tool = active[Track.tool.rawValue] > 0
                let wait = active[Track.wait.rawValue] > 0
                switch (active[Track.turn.rawValue] > 0, tool, wait) {
                case (false, _, _): segment = .between
                case (true, true, true): segment = .overlap
                case (true, true, false): segment = .tools
                case (true, false, true): segment = .waits
                case (true, false, false): segment = .unattributed
                }
                totals[segment, default: 0] += boundary.date.timeIntervalSince(cursor)
                if segment.hasEvidence {
                    slices[segment, default: []].append(DateInterval(start: cursor, end: boundary.date))
                }
                cursor = boundary.date
            }
            active[boundary.track.rawValue] += boundary.delta
        }
        seconds = totals
        periods = slices
    }

    func title(for segment: Segment) -> String {
        segment == .between && incompleteTurns > 0 ? "Outside timed turns" : segment.rawValue
    }

    func segments(orderedBy order: Order) -> [Segment] {
        Segment.allCases.sorted { left, right in
            let first = seconds[left, default: 0]
            let second = seconds[right, default: 0]
            return order == .longestFirst ? first > second : first < second
        }
    }

    func share(for segment: Segment) -> Double {
        seconds[segment, default: 0] / elapsed
    }

    func help(for segment: Segment) -> String {
        let duration = WorkflowAgentTiming.durationLabel(seconds[segment, default: 0])
        let percentage = share(for: segment).formatted(.percent.precision(.fractionLength(0...1)))
        return "\(title(for: segment)) · \(duration) · \(percentage)"
    }

    func evidence(for segment: Segment) -> [Evidence] {
        guard let slices = periods[segment] else { return [] }
        return sources.compactMap { source, interval -> Evidence? in
            var lower = 0
            var upper = slices.count
            while lower < upper {
                let middle = (lower + upper) / 2
                if slices[middle].end <= interval.start { lower = middle + 1 }
                else { upper = middle }
            }
            var start: Date?
            var seconds: TimeInterval = 0
            for slice in slices.dropFirst(lower) {
                guard slice.start < interval.end else { break }
                if let overlap = slice.intersection(with: interval) {
                    start = start ?? overlap.start
                    seconds += overlap.duration
                }
            }
            return start.map { Evidence(source: source, start: $0, seconds: seconds) }
        }.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
    }
}

struct SessionElapsedTimingCard: View {
    private typealias Style = Theme.Insight
    private typealias Segment = SessionElapsedTiming.Segment
    private struct Selection: Identifiable {
        let id: Segment
        let evidence: [SessionElapsedTiming.Evidence]
    }

    let timing: SessionElapsedTiming?
    let open: (SessionInsightTurnTiming.Source) -> Void
    @State private var selection: Selection?
    @State private var order = SessionElapsedTiming.Order.longestFirst

    var body: some View {
        VStack(alignment: .leading, spacing: Style.sectionSpacing) {
            HStack {
                VStack(alignment: .leading, spacing: Style.titleSpacing) {
                    Text("Where time went").font(.headline).accessibilityAddTraits(.isHeader)
                    if timing != nil {
                        Text("First recorded turn start to last recorded turn end")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if let timing {
                    VStack(alignment: .trailing, spacing: Style.titleSpacing) {
                        Text("Session elapsed").font(.caption).foregroundStyle(.secondary)
                        Text(WorkflowAgentTiming.durationLabel(timing.elapsed))
                            .font(.title2.weight(.semibold).monospacedDigit())
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            if let timing {
                chart(timing)
                if timing.incompleteTurns > 0 {
                    Text("Some turns have no recorded start or end. The chart covers timed turns.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("No timed turns recorded").font(.callout).foregroundStyle(.secondary)
            }
        }
        .sessionInsightCard()
        .sheet(item: $selection) { selected in
            evidenceSheet(selected)
        }
    }

    private func chart(_ timing: SessionElapsedTiming) -> some View {
        let segments = timing.segments(orderedBy: order)
        return VStack(alignment: .leading, spacing: Style.rowSpacing) {
            SessionElapsedTimingBar(timing: timing, segments: segments.filter { timing.share(for: $0) > 0 })
                .zIndex(1)

            VStack(spacing: 0) {
                HStack(spacing: Style.rowSpacing) {
                    Picker("Sort by duration", selection: $order) {
                        ForEach(SessionElapsedTiming.Order.allCases) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                    .background { WorkView.sessionInsightProbe("session-time-sort") }
                    Spacer()
                    Text("Elapsed time").frame(width: Style.timingValueWidth, alignment: .trailing)
                    Text("Share").frame(width: Style.timingShareWidth, alignment: .trailing)
                    rowChevron(false)
                }
                .padding(.horizontal, Style.rowSpacing)
                .font(.caption).foregroundStyle(.secondary)
                ForEach(segments) { segment in
                    let seconds = timing.seconds[segment, default: 0]
                    let enabled = segment.hasEvidence && seconds > 0
                    let label = timingRow(segment, timing: timing, seconds: seconds, canInspect: enabled)
                    if enabled {
                        Button {
                            selection = Selection(id: segment, evidence: timing.evidence(for: segment))
                        } label: {
                            label
                        }
                        .buttonStyle(.plain)
                        .sessionControlHover()
                        .accessibilityHint("Show recorded events")
                        .background { WorkView.sessionInsightProbe("session-time:" + segment.rawValue) }
                    } else {
                        label.accessibilityElement(children: .combine)
                    }
                }
            }
            Text("Concurrent activity shares the same elapsed time. Unattributed time has no matching recorded tool or wait.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func timingRow(_ segment: Segment, timing: SessionElapsedTiming, seconds: TimeInterval,
                           canInspect: Bool) -> some View {
        HStack(spacing: Style.rowSpacing) {
            HStack(spacing: Style.rowSpacing) {
                RoundedRectangle(cornerRadius: Style.minimumBarWidth)
                    .fill(segment.tint).frame(width: Style.timingMarkerSize, height: Style.timingMarkerSize)
                    .accessibilityHidden(true)
                Text(timing.title(for: segment)).lineLimit(1)
                if segment == .overlap && canInspect {
                    Text("Counted once").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(WorkflowAgentTiming.durationLabel(seconds)).monospacedDigit()
                .frame(width: Style.timingValueWidth, alignment: .trailing)
            Text(timing.share(for: segment), format: .percent.precision(.fractionLength(0...1)))
                .foregroundStyle(.secondary).monospacedDigit()
                .frame(width: Style.timingShareWidth, alignment: .trailing)
            rowChevron(canInspect)
        }
        .padding(Style.rowSpacing)
        .font(.callout)
        .background(segment == .overlap && canInspect
            ? segment.tint.opacity(Style.timingOverlapOpacity) : .clear,
            in: RoundedRectangle(cornerRadius: Style.cardRadius))
        .contentShape(Rectangle())
    }

    private func rowChevron(_ visible: Bool) -> some View {
        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
            .opacity(visible ? 1 : 0).accessibilityHidden(true)
    }

    private func evidenceSheet(_ selected: Selection) -> some View {
        VStack(alignment: .leading, spacing: Style.sectionSpacing) {
            Text(selected.id.rawValue).font(.title2.bold())
            Text("Events can share the same seconds.").font(.caption).foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(selected.evidence) { row in
                        Button {
                            selection = nil
                            open(row.source)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: Style.titleSpacing) {
                                    Text(row.source.title).lineLimit(2)
                                    Text(row.start, format: .dateTime.month(.abbreviated).day().hour().minute().second())
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(WorkflowAgentTiming.durationLabel(row.seconds)).monospacedDigit()
                                Image(systemName: "arrow.up.right").foregroundStyle(.secondary)
                            }
                            .padding(.vertical, Style.rowSpacing).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                }
            }
            HStack {
                Spacer()
                Button("Done") { selection = nil }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(Style.evidenceInset)
        .frame(width: Style.evidenceWidth, height: Style.evidenceHeight)
    }
}

private struct SessionElapsedTimingBar: View {
    private typealias Style = Theme.Insight
    private typealias Segment = SessionElapsedTiming.Segment

    let timing: SessionElapsedTiming
    let segments: [SessionElapsedTiming.Segment]
    @State private var hovered: Segment?
    @State private var anchorX: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            HStack(spacing: 0) {
                ForEach(segments) { segment in
                    Rectangle().fill(segment.tint)
                        .frame(width: width * timing.share(for: segment))
                }
            }
            .clipShape(Capsule())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    guard width > 0 else { return }
                    var edge: CGFloat = 0
                    let segment = segments.first { segment in
                        edge += width * timing.share(for: segment)
                        return location.x < edge
                    } ?? segments.last
                    if segment != hovered {
                        anchorX = location.x
                        hovered = segment
                    }
                case .ended:
                    hovered = nil
                }
            }
            .overlay(alignment: .topLeading) {
                if let hovered {
                    let tooltipWidth = min(width, Style.timingHoverWidth)
                    Text(timing.help(for: hovered))
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, Style.rowSpacing)
                        .padding(.vertical, Style.titleSpacing)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Style.timingHoverRadius))
                        .overlay {
                            RoundedRectangle(cornerRadius: Style.timingHoverRadius)
                                .strokeBorder(Color(nsColor: .separatorColor))
                        }
                        .frame(width: tooltipWidth, alignment: .leading)
                        .offset(x: min(max(0, anchorX), width - tooltipWidth),
                                y: Style.timingBarHeight + Style.titleSpacing)
                        .allowsHitTesting(false)
                }
            }
            .onChange(of: segments) { hovered = nil }
        }
        .frame(height: Style.timingBarHeight)
        .accessibilityHidden(true)
    }
}

private extension View {
    func sessionInsightCard(minHeight: CGFloat? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Insight.cardRadius)
        return padding(Theme.Insight.cardInset)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
            .background(.quaternary.opacity(Theme.Insight.cardOpacity), in: shape)
            .overlay { shape.strokeBorder(.quaternary) }
    }
}

struct SessionTokenUsage {
    enum Category: String, CaseIterable {
        case cached = "Cached input"
        case uncached = "Uncached input"
        case output = "Output"

        var tint: Color {
            switch self {
            case .cached: .blue
            case .uncached: .mint
            case .output: .orange
            }
        }
    }

    let total: UInt64?
    let breakdown: [Category: UInt64]?

    var cacheHitRate: Double? {
        guard let cached = breakdown?[.cached], let uncached = breakdown?[.uncached],
              cached + uncached > 0 else { return nil }
        return Double(cached) / Double(cached + uncached)
    }

    init(_ snapshot: JSONObject?) {
        let fields = snapshot?.object("total")
        func count(_ key: String) -> UInt64? {
            guard let value = fields?[key] else { return nil }
            if let number = value as? NSNumber {
                guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
                return UInt64(number.stringValue) ?? UInt64(exactly: number.doubleValue)
            }
            return (value as? String).flatMap { UInt64($0) }
        }
        total = count("totalTokens")
        if let cached = count("cachedInputTokens"), let input = count("inputTokens"),
           let output = count("outputTokens"), let total, cached <= input,
           input <= total, output == total - input {
            breakdown = [.cached: cached, .uncached: input - cached, .output: output]
        } else {
            breakdown = nil
        }
    }
}

struct SessionTokenBreakdown: View {
    let lanes: [Session]
    let root: String
    let usage: [String: JSONObject]
    @State private var selectedThread: String?

    var body: some View {
        let available = lanes.filter { $0.id == root || SessionTokenUsage(usage[$0.id]).total != nil }
        let thread = available.first { $0.id == selectedThread } ?? available.first
        let tokens = SessionTokenUsage(usage[thread?.id ?? root])
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Token breakdown").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if available.count > 1 {
                    Picker("Thread", selection: Binding(get: { thread?.id ?? root }, set: { selectedThread = $0 })) {
                        ForEach(available) { Text($0.titleForLane).tag($0.id) }
                    }
                    .labelsHidden()
                    .fixedSize()
                } else {
                    Text(thread?.titleForLane ?? "Main agent")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let total = tokens.total {
                Text("\(total.formatted()) cumulative tokens")
                    .font(.title3.weight(.semibold)).monospacedDigit()
            }
            if let breakdown = tokens.breakdown, let total = tokens.total {
                let categories = SessionTokenUsage.Category.allCases
                if total > 0 {
                    GeometryReader { geometry in
                        HStack(spacing: 0) {
                            ForEach(categories, id: \.self) { category in
                                let count = breakdown[category, default: 0]
                                category.tint.frame(width: geometry.size.width * (Double(count) / Double(total)))
                            }
                        }
                        .clipShape(Capsule())
                    }
                    .frame(height: 8)
                    .accessibilityHidden(true)
                }
                HStack(alignment: .top, spacing: 12) {
                    ForEach(categories, id: \.self) { category in
                        HStack(alignment: .top, spacing: 6) {
                            Circle().fill(category.tint).frame(width: 7, height: 7).padding(.top, 4)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(category.rawValue).foregroundStyle(.secondary)
                                HStack(spacing: 4) {
                                    Text(breakdown[category, default: 0].formatted()).monospacedDigit()
                                    if category == .cached, let rate = tokens.cacheHitRate {
                                        Text("· \(rate, format: .percent.precision(.fractionLength(0...2))) cache hit")
                                            .foregroundStyle(.secondary)
                                            .help("Cached input tokens ÷ all input tokens")
                                            .accessibilityLabel("Cache hit rate \(rate, format: .percent.precision(.fractionLength(0...2)))")
                                    }
                                }
                            }
                        }
                        .font(.caption)
                        .accessibilityElement(children: .combine)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                Text(tokens.total == nil ? "Token usage unavailable" : "Token breakdown unavailable")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .sessionInsightCard()
    }
}

struct SessionInsightDashboard: View {
    let workspace: Workspace
    let statistics: SessionInsightStatistics
    let open: (Activity) -> Void
    @State private var explaining: SessionChartExplanationRequest?
    @State private var inspecting: SessionInsightStatistics.Series?

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 2),
                  spacing: 12) {
            ForEach(SessionInsightStatistics.Panel.allCases) { panel in
                let series = statistics.series(panel)
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(panel.rawValue).font(.headline)
                        Spacer()
                        Button("Explain", systemImage: "sparkles") {
                            explaining = SessionChartExplanationRequest(panel: panel, statistics: statistics)
                        }
                            .controlSize(.small)
                            .help("Ask the model to explain the chart’s aggregate data")
                            .accessibilityLabel("Explain \(panel.rawValue)")
                            .background { WorkView.sessionInsightProbe("chart:" + panel.rawValue) }
                    }
                    switch panel {
                    case .hooks: hookChart(series)
                    case .recovery: recoveryChart(series)
                    case .skills:
                        SessionInsightMetricBars(series: series.filter { $0.count != nil }) { inspecting = $0 }
                        Label("Preload, load, and trigger unobserved", systemImage: "eye.slash")
                            .font(.caption).foregroundStyle(.secondary)
                    case .outputs:
                        SessionInsightMetricBars(series: series) { inspecting = $0 }
                    }
                }
                .sessionInsightCard(minHeight: panel == .hooks || panel == .recovery ? 224 : 164)
            }
        }
        .sheet(item: $explaining) { request in
            SessionInsightChartExplanation(workspace: workspace, request: request) { activity in
                explaining = nil
                open(activity)
            }
        }
        .sheet(item: $inspecting) { metric in
            SessionInsightEvidenceSheet(metric: metric) { activity in
                inspecting = nil
                open(activity)
            }
        }
    }

    @ViewBuilder private func hookChart(_ series: [SessionInsightStatistics.Series]) -> some View {
        let count = series.compactMap(\.count).reduce(0, +)
        HStack(spacing: 10) {
            Text("\(count.formatted()) \(count == 1 ? "run" : "runs")").font(.title3.weight(.semibold)).monospacedDigit()
            if let failed = series.first(where: { $0.title == "Failed" }), let failures = failed.count, count > 0 {
                let rate = (Double(failures) / Double(count)).formatted(.percent.precision(.fractionLength(0...2)))
                metricLink(failed) {
                    Text("\(failures.formatted()) failed · \(rate)")
                        .foregroundStyle(failures == 0 ? Color.secondary : .red).font(.callout)
                }
            }
        }
        if statistics.hookTrend.isEmpty {
            Label(count == 0 ? "No recorded runs" : "Run times unavailable", systemImage: "chart.bar")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 80)
        } else {
            let trend = statistics.hookTrend
            let byTime = Dictionary(grouping: trend, by: \.time)
            let failures = trend.filter { $0.series == "Failed" }
            let times = byTime.keys.sorted()
            let ticks = Set((0..<4).map { times[$0 * (times.count - 1) / 3] }).sorted()
            Chart {
                ForEach(trend) { point in
                    BarMark(x: .value("Time", point.time), y: .value("Runs", point.count), width: .fixed(8))
                        .foregroundStyle(by: .value("Outcome", point.series))
                }
                ForEach(failures) { point in
                    let total = byTime[point.time, default: []].reduce(0) { $0 + $1.count }
                    PointMark(x: .value("Time", point.time), y: .value("Runs", total))
                        .foregroundStyle(.red)
                        .symbolSize(42)
                        .accessibilityLabel("\(point.count.formatted()) failed runs")
                }
            }
            .chartForegroundStyleScale(domain: series.map(\.title), range: series.map(\.tint))
            .chartLegend(.hidden)
            .chartXScale(range: .plotDimension(padding: 8))
            .chartXAxis {
                AxisMarks(values: ticks) {
                    AxisGridLine()
                    if let first = trend.first?.time, let last = trend.last?.time,
                       last.timeIntervalSince(first) >= 86_400 {
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day().hour())
                    } else {
                        AxisValueLabel(format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                    }
                }
            }
            .frame(height: 105)
        }
        HStack(spacing: 8) {
            ForEach(series.filter { ($0.count ?? 0) > 0 }) { item in
                metricLink(item) {
                    HStack(spacing: 3) {
                        Circle().fill(item.tint).frame(width: 6, height: 6)
                        Text(item.title).lineLimit(1)
                    }
                }
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }

    private func recoveryChart(_ series: [SessionInsightStatistics.Series]) -> some View {
        let outcomes = Array(series.prefix(2))
        let total = outcomes.compactMap(\.count).reduce(0, +)
        return VStack(alignment: .leading, spacing: 12) {
            Text("\(total.formatted()) \(total == 1 ? "reported failure" : "reported failures")").font(.title3.weight(.semibold))
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    ForEach(outcomes.filter { ($0.count ?? 0) > 0 }) { item in
                        metricLink(item) {
                            Rectangle().fill(item.tint)
                        }
                        .frame(width: proxy.size.width * CGFloat(item.count ?? 0) / CGFloat(max(total, 1)))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(.quaternary)
                .clipShape(Capsule())
            }
            .frame(height: 10)
            ForEach(outcomes) { item in
                metricLink(item) {
                    HStack(spacing: 6) {
                        Circle().fill(item.tint).frame(width: 7, height: 7)
                        Text(item.title == "Failures recovered" ? "Recovered" : item.title)
                        Spacer()
                        Text((item.count ?? 0).formatted()).monospacedDigit()
                    }
                    .font(.callout)
                }
            }
            if let retries = series.last {
                metricLink(retries) {
                    let count = retries.count ?? 0
                    Text("\(count.formatted()) \(count == 1 ? "successful retry" : "successful retries")")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func metricLink<Content: View>(_ series: SessionInsightStatistics.Series,
                                           @ViewBuilder content: () -> Content) -> some View {
        Button { inspecting = series } label: {
            // Composite the label once before the native style applies disabled opacity.
            content().contentShape(Rectangle()).compositingGroup()
        }
            .buttonStyle(.plain)
            .disabled((series.count ?? 0) == 0)
            .accessibilityLabel("\(series.title), \((series.count ?? 0).formatted())")
            .accessibilityHint("Open contributing events")
    }
}

struct SessionInsightMetricBars: View {
    let series: [SessionInsightStatistics.Series]
    let inspect: (SessionInsightStatistics.Series) -> Void

    var body: some View {
        let maximum = max(series.compactMap(\.count).max() ?? 0, 1)
        VStack(spacing: 8) {
            ForEach(series) { item in
                Button { inspect(item) } label: {
                    HStack(spacing: 8) {
                        Text(item.title).font(.callout)
                            .frame(width: 132, alignment: .leading)
                        SessionInsightBar(count: item.count ?? 0, maximum: maximum, tint: item.tint)
                        Text(item.count?.formatted() ?? "Unobserved")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(item.count == nil ? .secondary : .primary)
                            .frame(minWidth: 54, alignment: .trailing)
                        Image(systemName: "chevron.right")
                            .font(.caption2).foregroundStyle(.secondary)
                            .opacity((item.count ?? 0) > 0 ? 1 : 0)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                    .compositingGroup()
                }
                .buttonStyle(.plain)
                .disabled((item.count ?? 0) == 0)
                .accessibilityElement(children: .combine)
                .accessibilityHint("Open contributing events")
            }
        }
        .padding(.top, 5)
    }
}

private struct SessionInsightBar: View {
    let count: Int
    let maximum: Int
    let tint: Color

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(.quaternary)
            if count > 0 {
                let width = proxy.size.width * CGFloat(count) / CGFloat(maximum)
                Capsule().fill(tint)
                    .frame(width: min(proxy.size.width, max(Theme.Insight.minimumBarWidth, width)))
            }
        }
        .frame(height: Theme.Insight.barHeight)
        .accessibilityHidden(true)
    }
}

struct SessionInsightEvidenceSheet: View {
    let metric: SessionInsightStatistics.Series
    var context: String? = nil
    var showsOccurrences = false
    let open: (Activity) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: Theme.Insight.titleSpacing) {
                Text(metric.title).font(.title2.bold())
                if let context {
                    Text(context).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if showsOccurrences, let count = metric.count {
                    Text("\(count, format: .number) occurrences").font(.callout).foregroundStyle(.secondary)
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(metric.evidence ?? []) { row in
                        Button { open(row.activity) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(row.label).lineLimit(2)
                                    if let time = row.activity.started ?? row.activity.finished {
                                        Text(time, format: .dateTime.month(.abbreviated).day().hour().minute().second())
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if showsOccurrences {
                                    Text(row.activity.statusLabel ?? "Status unavailable")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Image(systemName: "arrow.up.right").foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 8).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .background {
                            if showsOccurrences { WorkView.sessionInsightProbe("repeat-event:" + row.activity.id) }
                        }
                        Divider()
                    }
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(Theme.Insight.evidenceInset)
        .frame(width: Theme.Insight.evidenceWidth, height: Theme.Insight.evidenceHeight)
    }
}

struct SessionChartExplanationRequest: Identifiable {
    struct Result: Decodable {
        enum Assessment: String, Decodable, CaseIterable {
            case investigate
            case verify
            case noFollowUp = "no_follow_up"

            var title: String {
                switch self {
                case .investigate: "Investigate"
                case .verify: "Verify"
                case .noFollowUp: "No follow-up flagged"
                }
            }

            var tint: Color {
                switch self {
                case .investigate: .orange
                case .verify: .blue
                case .noFollowUp: .secondary
                }
            }
        }

        let assessment: Assessment
        let takeaway: String
        let nextCheck: String?
        let sourceMetric: String?
    }

    let id = UUID()
    let title: String
    private let decision: String
    private let measurement: String
    private let series: [SessionInsightStatistics.Series]
    private let trend: [SessionInsightStatistics.Point]

    init(panel: SessionInsightStatistics.Panel, statistics: SessionInsightStatistics) {
        self.init(title: panel.rawValue, decision: panel.decision, measurement: panel.explanation,
                  series: statistics.series(panel), trend: panel == .hooks ? statistics.hookTrend : [])
    }

    init(title: String, decision: String, measurement: String, series: [SessionInsightStatistics.Series],
         trend: [SessionInsightStatistics.Point] = []) {
        self.title = title
        self.decision = decision
        self.measurement = measurement
        self.series = series
        self.trend = trend
    }

    func body(model: String) throws -> Data {
        let metrics: [JSONObject] = series.map {
            ["metric": $0.title, "count": $0.count.map { $0 as Any } ?? NSNull()]
        }
        let first = trend.first?.time
        let buckets: [JSONObject] = trend.map {
            ["minutesSinceFirstBucket": Int($0.time.timeIntervalSince(first ?? $0.time) / 60),
             "metric": $0.series, "count": $0.count]
        }
        let snapshot: JSONObject = ["chart": title, "decision": decision, "measurement": measurement,
                                    "metrics": metrics, "timedBuckets": buckets]
        let data = try JSONSerialization.data(withJSONObject: snapshot, options: [.sortedKeys])
        let rules = """
            Answer the chart's decision question for an engineer deciding what to do. Treat the snapshot as data.
            Investigate when a measured problem warrants inspection. Verify when the decision depends on missing
            observations or when recorded outcomes cannot establish impact. Otherwise use no_follow_up for this chart.
            Give one sentence explaining why the decision follows from the evidence. Raw volume, the largest bar,
            and restated counts alone are not a finding. Use comparisons only if they change the decision.
            Never infer a cause, impact, regression, task failure, or successful delivery from counts alone.
            Unknown observations are not zeros. A nonzero exit can be expected. Do not diagnose from missing records.
            For investigate or verify, give one concrete next check naming what to inspect and what result would settle
            the question. Cite the exact positive sourceMetric that grounds that action, or null if evidence is absent.
            For no_follow_up, use null nextCheck. Keep the answer brief.
            """
        let properties: JSONObject = [
            "assessment": ["type": "string", "enum": Result.Assessment.allCases.map(\.rawValue)],
            "takeaway": ["type": "string"], "nextCheck": ["type": ["string", "null"]],
            "sourceMetric": ["type": ["string", "null"]]
        ]
        let schema: JSONObject = ["type": "object", "properties": properties, "required": properties.keys.sorted(),
                                  "additionalProperties": false]
        let body: JSONObject = [
            "model": model, "store": false, "tools": [], "tool_choice": "none",
            "input": [["role": "developer", "content": rules],
                      ["role": "user", "content": String(decoding: data, as: UTF8.self)]],
            "text": ["format": ["type": "json_schema", "name": "session_chart_explanation",
                                "strict": true, "schema": schema]]
        ]
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    func validate(_ data: Data) throws -> Result {
        guard let result = try? JSONDecoder().decode(Result.self, from: data),
              !result.takeaway.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              [result.takeaway, result.nextCheck ?? ""].allSatisfy({ EvaluationPrivacy.redact($0) == $0 }),
              result.sourceMetric == nil || example(for: result) != nil else {
            throw EvaluationJudgeExecutionError.invalidEnvelope
        }
        let hasCheck = result.nextCheck?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        guard result.assessment == .noFollowUp ? result.nextCheck == nil : hasCheck,
              result.assessment != .investigate || result.sourceMetric != nil else {
            throw EvaluationJudgeExecutionError.invalidEnvelope
        }
        return result
    }

    func example(for result: Result) -> Activity? {
        guard let metric = result.sourceMetric else { return nil }
        return series.first { $0.title == metric }?.evidence?.first?.activity
    }

    @MainActor
    func explain(in workspace: Workspace) async throws -> (result: Result, chat: SessionInsightChatContext) {
        guard let route = SessionTurnJudgeRoute.selected else { throw SessionTurnJudgeError.unconfigured }
        let target = try await route.target(in: workspace)
        try Task.checkCancellation()
        guard SessionTurnJudgeRoute.selected == route else { throw EvaluationJudgeExecutionError.routeChanged }
        let payload = try body(model: route.model)
        let data = try await EvaluationJudgeExecutor.requestInsight(body: payload, model: route.model, target: target)
        try Task.checkCancellation()
        return (try validate(data), try SessionInsightChatContext(body: payload, result: data, route: route, target: target))
    }
}

struct WorkflowEventExplanationSheet: View {
    let workspace: Workspace
    let request: WorkflowEventExplanation
    let open: (Workspace.WorkflowSelection) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var result: WorkflowEventExplanation.Result?
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Insight.sectionSpacing) {
            Label("Explain", systemImage: "sparkles").font(.title2.weight(.semibold))
            Text(request.title).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            if let result {
                answer(result)
            } else if let error {
                Text(error).foregroundStyle(.secondary)
                HStack {
                    SettingsLink { Text("Open Settings") }
                    Button("Try Again") { attempt += 1 }
                }
            } else {
                ProgressView("Explaining activity…").controlSize(.small)
            }
            Divider()
            HStack {
                Spacer()
                Button(result == nil && error == nil ? "Cancel" : "Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(Theme.Insight.evidenceInset)
        .frame(width: Theme.Insight.evidenceWidth, alignment: .leading)
        .task(id: attempt) {
            error = nil
            do {
                result = try await request.explain(in: workspace)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func answer(_ result: WorkflowEventExplanation.Result) -> some View {
        VStack(alignment: .leading, spacing: Theme.Insight.sectionSpacing) {
            Text(result.summary).textSelection(.enabled)
                .accessibilityIdentifier("workflow-explanation-summary")
                .background { WorkView.sessionInsightProbe("event-explain-result") }
            if let attention = result.attention {
                VStack(alignment: .leading, spacing: Theme.Insight.titleSpacing) {
                    Label("Needs attention", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.weight(.semibold)).foregroundStyle(.orange)
                    Text(attention.message).font(.callout).textSelection(.enabled)
                }
                .padding(Theme.Insight.rowSpacing)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.orange.opacity(Theme.Insight.timingOverlapOpacity),
                            in: RoundedRectangle(cornerRadius: Theme.Insight.cardRadius))
            }
            let cited = Set(result.evidence + [result.attention?.evidence].compactMap { $0 })
            ForEach(request.evidence.filter { cited.contains($0.id) }) { record in
                Button {
                    open(record.selection)
                } label: {
                    Label {
                        HStack(spacing: Theme.Insight.titleSpacing) {
                            Text(record.title).lineLimit(1)
                            if let status = record.facts.string("status") {
                                Text(status).font(.caption).foregroundStyle(.secondary).fixedSize()
                            }
                        }
                    } icon: {
                        Image(systemName: "arrow.up.right")
                    }
                }
                .buttonStyle(.link)
            }
        }
    }
}

struct SessionInsightChartExplanation: View {
    let workspace: Workspace
    let request: SessionChartExplanationRequest
    let open: (Activity) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var report: (result: SessionChartExplanationRequest.Result, chat: SessionInsightChatContext)?
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(request.title, systemImage: "sparkles")
                .font(.title2.weight(.semibold))
            if let report {
                SessionInsightChartTakeaway(result: report.result, example: request.example(for: report.result), open: open)
                Divider()
                SessionInsightConversation(workspace: workspace, context: report.chat)
            } else if let error {
                Text(error).foregroundStyle(.secondary)
                HStack {
                    SettingsLink { Text("Open Settings") }
                    Button("Try Again") { retry += 1 }
                }
            } else {
                ProgressView("Explaining chart…").controlSize(.small)
            }
            Divider()
            HStack {
                Spacer()
                Button(report == nil && error == nil ? "Cancel" : "Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(width: 460, alignment: .leading)
        .task(id: retry) {
            error = nil
            do {
                report = try await request.explain(in: workspace)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

struct SessionInsightChartTakeaway: View {
    let result: SessionChartExplanationRequest.Result
    let example: Activity?
    let open: (Activity) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StatusBadge(title: result.assessment.title, tint: result.assessment.tint)
            SessionInsightMarkdown(source: result.takeaway).font(.callout)
            if let next = result.nextCheck, !next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Label {
                    SessionInsightMarkdown(source: next)
                } icon: {
                    Image(systemName: "arrow.right.circle")
                }
                .foregroundStyle(.secondary)
            }
            if let example {
                Button(result.sourceMetric ?? "Open evidence", systemImage: "arrow.up.right") { open(example) }
                    .buttonStyle(.link)
                    .accessibilityHint("Open the cited example in Workflow")
            }
        }
    }
}
