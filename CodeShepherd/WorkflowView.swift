import AppKit
import CoreFoundation
import SwiftUI

struct WorkflowView: View {
    @MainActor static var measurement: ((Measurement) -> Void)?
    @MainActor static var filterTarget: ((CGPoint) -> Void)?
    @MainActor static var interactionTarget: (item: String, locate: (CGPoint) -> Void)?

    enum Measurement {
        case layout(Duration, detailIDs: [String])
        case filter(Set<WorkflowCategory>)
        case zoom(DateInterval?)
    }

    @ObservedObject var workspace: Workspace
    let root: String
    @State private var layoutCache = LayoutCache()
    @State private var zoom: DateInterval?
    @State private var hidden: Set<WorkflowCategory> = []
    @State private var showingFilters = false
    @State private var following = false
    @State private var frozen: DateInterval?
    @State private var agent: String?
    @State private var related: Set<String> = []
    @AppStorage(WorkflowPalette.key) private var colorData = Data()
    @GestureState private var pinch: MagnifyGesture.Value?
    private let recentDuration: TimeInterval = 240

    var body: some View {
        let layout = layoutCache.layout(workspace: workspace, root: root, build: buildLayout)
        if !layout.hasItems && layout.waits.isEmpty && layout.lanes.allSatisfy({ $0.turns.isEmpty }) {
            ContentUnavailableView("No activity yet", systemImage: "point.3.connected.trianglepath.dotted")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let colors = WorkflowPalette.colors(from: colorData)
            let live = layout.hasLiveActivity && workspace.runtimeConnected(for: root)
            let measuresFilter = Self.filterTarget != nil
            let latest = layout.last ?? .now
            let full = domain(layout.earliest, end: live ? max(latest, .now) : latest)
            let viewport = visibleRange(full, live: live)
            VStack(spacing: 0) {
                HStack {
                    if full.duration > viewport.duration || zoom != nil || (live && !following) {
                        navigation(full, viewport: viewport, live: live)
                    }
                    Spacer()
                    ViewThatFits(in: .horizontal) {
                        blockLegend(colors).fixedSize()
                        Color.clear.frame(width: 0, height: 0)
                    }
                    Button {
                        showingFilters.toggle()
                    } label: {
                        Label("Filters", systemImage: "line.3.horizontal.decrease")
                    }
                    .accessibilityIdentifier("workflow-filters")
                    .onGeometryChange(for: CGRect.self) { proxy in
                        measuresFilter ? proxy.frame(in: .global) : .zero
                    } action: { frame in
                        if !frame.isEmpty { Self.filterTarget?(CGPoint(x: frame.midX, y: frame.midY)) }
                    }
                    Toggle("Follow Live", isOn: $following)
                        .toggleStyle(.switch)
                        .fixedSize()
                        .disabled(!live)
                        .accessibilityIdentifier("workflow-follow")
                }
                .controlSize(.small)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                if showingFilters {
                    filters(colors)
                }
                Divider()
                timeline(layout, colors: colors)
            }
            .onChange(of: root) {
                zoom = nil
                frozen = defaultRange(in: full)
                agent = nil
                following = false
            }
            .onChange(of: workspace.selectedWorkflowAgent, initial: true) {
                if let thread = workspace.selectedWorkflowAgent {
                    agent = thread == root ? nil : thread
                }
                refreshRelations()
            }
            .onChange(of: workspace.selectedActivity, initial: true) { refreshRelations() }
            .onChange(of: workspace.workflowHandoffRevision) { refreshRelations() }
            .onChange(of: workspace.workflowReveal, initial: true) {
                guard workspace.workflowReveal != nil else { return }
                let thread = workspace.activity?.thread ?? workspace.request?.thread
                    ?? workspace.selectedTurn.flatMap { workspace.turns[$0]?.thread } ?? workspace.selectedWorkflowAgent
                if let thread, thread != root, agent != nil || workspace.selectedWorkflowAgent != nil { agent = thread }
                if thread == root, workspace.selectedWorkflowAgent != nil { agent = nil }
                if let item = workspace.activity, let session = workspace.sessions[item.thread] {
                    hidden.remove(WorkflowCategory(item: item, session: session))
                }
                if workspace.request != nil { hidden.remove(.requests) }
                if let id = workspace.selectedActivity ?? workspace.selectedRequest {
                    let spans = thread == root ? [layout.messages, layout.main] : [layout.agents]
                    if let span = spans.lazy.compactMap({ $0.first { $0.id == id } }).first {
                        let end = span.finish ?? (live && (span.current || span.waiting) ? full.end : span.start)
                        let target = DateInterval(start: span.start, end: max(span.start, end))
                        let next = WorkflowZoom.reveal(target, in: viewport, within: full)
                        if next != viewport { setRange(next, in: full, live: live) }
                    }
                } else {
                    zoom = nil
                    frozen = defaultRange(in: full)
                    following = false
                }
            }
        }
    }

    private func refreshRelations() {
        let agents: Set<String>
        if let handoff = workspace.activity?.delegation {
            agents = Set(handoff.recipients.map(\.thread))
        } else if let thread = workspace.selectedWorkflowAgent {
            agents = [thread]
        } else {
            agents = []
        }
        related = Set(workspace.workflowHandoffs(in: root, involving: agents).map(\.id))
    }

    private func blockLegend(_ colors: [WorkflowCategory: Color]) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2).fill(.indigo)
                    .frame(width: 9, height: 9).accessibilityHidden(true)
                Text("Agent turns")
            }
            ForEach([WorkflowCategory.tools, .agents, .requests]) { category in
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2).fill(colors[category, default: category.defaultColor])
                        .frame(width: 9, height: 9).accessibilityHidden(true)
                    Text(category == .agents ? "Handoffs" : category.title)
                }
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    private func navigation(_ full: DateInterval, viewport: DateInterval, live: Bool) -> some View {
        HStack(spacing: 8) {
            Button {
                let start = max(full.start, viewport.start.addingTimeInterval(-viewport.duration))
                setRange(DateInterval(start: start, duration: viewport.duration), in: full, live: live)
            } label: {
                Label("Earlier", systemImage: "chevron.left")
            }
            .disabled(viewport.start <= full.start)
            Button("Latest") {
                if live {
                    zoom = nil
                    frozen = nil
                    following = true
                } else {
                    setRange(recentRange(in: full, duration: recentDuration), in: full, live: live)
                }
            }
            .disabled(viewport.end >= full.end && zoom == nil && (!live || following))
        }
    }

    private func filters(_ colors: [WorkflowCategory: Color]) -> some View {
        WorkflowFilters(colors: colors, hidden: hidden) { category, visible in
            if visible { hidden.remove(category) } else { hidden.insert(category) }
            Self.measurement?(.filter(hidden))
        }
    }

    private func timeline(_ layout: Layout, colors: [WorkflowCategory: Color]) -> some View {
        let live = layout.hasLiveActivity && workspace.runtimeConnected(for: root)
        let latest = layout.last ?? .now
        let history = domain(layout.earliest, end: live ? max(latest, .now) : latest)
        let agents = layout.lanes.filter { $0.depth > 0 }
        let rows = Rows(showsAgents: !agents.isEmpty)
        return VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                laneHeaders(layout, agents: agents, rows: rows)
                if live {
                    TimelineView(.periodic(from: .now, by: 1)) { clock in
                        let current = domain(layout.earliest, end: max(latest, clock.date))
                        plot(layout, rows: rows, domain: current, now: clock.date, colors: colors)
                    }
                } else {
                    plot(layout, rows: rows, domain: history, now: nil, colors: colors)
                }
            }
            .frame(height: rows.total + 30)
            if following && live {
                WorkflowLiveActivity(workspace: workspace, root: root, colors: colors)
                    .padding(.horizontal, 12).padding(.bottom, 8)
            }
            if let id = workspace.focusedWorkflowTurn, let turn = workspace.turns[id] {
                ScrollView {
                    if live, turn.finished == nil, workspace.liveTurns[turn.thread] == turn.id {
                        TimelineView(.periodic(from: .now, by: 1)) { clock in
                            WorkflowTurnPanel(workspace: workspace, detail: workspace.workflowTurnDetail(turn, liveEnd: clock.date), colors: colors)
                        }
                    } else {
                        WorkflowTurnPanel(workspace: workspace, detail: workspace.workflowTurnDetail(turn), colors: colors)
                    }
                }
                .padding(.horizontal, 12)
                .id(id)
            } else {
                Spacer(minLength: 0)
            }
            if live {
                TimelineView(.periodic(from: .now, by: 1)) { clock in
                    sessionNavigator(layout, full: domain(layout.earliest, end: max(latest, clock.date)), live: true)
                }
            } else {
                sessionNavigator(layout, full: history, live: false)
            }
        }
    }

    private func sessionNavigator(_ layout: Layout, full: DateInterval, live: Bool) -> some View {
        let viewport = visibleRange(full, live: live)
        let focused = workspace.focusedWorkflowTurn.flatMap { workspace.turns[$0] }
        func move(to fraction: Double) {
            let center = full.start.addingTimeInterval(full.duration * min(1, max(0, fraction)))
            let start = min(max(full.start, center.addingTimeInterval(-viewport.duration / 2)),
                            full.end.addingTimeInterval(-viewport.duration))
            setRange(DateInterval(start: start, duration: viewport.duration), in: full, live: live)
        }
        return HStack(spacing: 10) {
            Text("Full session").font(.caption.weight(.semibold))
            GeometryReader { geometry in
                let width = max(1, geometry.size.width)
                Canvas { context, _ in
                    func x(_ date: Date) -> CGFloat {
                        width * min(1, max(0, date.timeIntervalSince(full.start) / full.duration))
                    }
                    for lane in layout.lanes where !lane.isUser {
                        for turn in lane.turns {
                            guard let start = turn.started else { continue }
                            let end = turn.finished ?? (workspace.liveTurns[turn.thread] == turn.id && live ? full.end : start)
                            let rect = CGRect(x: x(start), y: lane.depth == 0 ? 5 : 12,
                                              width: max(2, x(end) - x(start)), height: 3)
                            context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(.indigo.opacity(0.65)))
                        }
                    }
                    if let focused, let start = focused.started {
                        let rect = CGRect(x: x(start), y: 2, width: max(3, x(focused.finished ?? full.end) - x(start)), height: 16)
                        context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(.indigo.opacity(0.9)))
                    }
                    let rect = CGRect(x: x(viewport.start), y: 1, width: max(5, x(viewport.end) - x(viewport.start)), height: 18)
                    let outline = Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 3)
                    context.fill(outline, with: .color(.primary.opacity(0.08)))
                    context.stroke(outline, with: .color(.secondary), lineWidth: 1)
                }
                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { move(to: $0.location.x / width) })
            }
            .frame(height: 20)
            .accessibilityLabel("Full session time range")
            .accessibilityValue(viewport.start.formatted(date: .omitted, time: .shortened) + " to " +
                                viewport.end.formatted(date: .omitted, time: .shortened))
            .accessibilityAdjustableAction { direction in
                let delta = direction == .increment ? viewport.duration : -viewport.duration
                move(to: (viewport.start.timeIntervalSince(full.start) + viewport.duration / 2 + delta) / full.duration)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.42))
        .overlay(alignment: .top) { Divider() }
    }

    private func laneHeaders(_ layout: Layout, agents: [Lane], rows: Rows) -> some View {
        let running = agents.count { workspace.runtimeConnected(for: $0.id) && workspace.liveTurns[$0.id] != nil }
        let failed = agents.count { lane in
            workspace.status(lane.session) == "Failed" || lane.turns.max(by: {
                ($0.finished ?? $0.started ?? .distantPast) < ($1.finished ?? $1.started ?? .distantPast)
            })?.status == "failed"
        }
        return VStack(alignment: .leading, spacing: 0) {
            laneHeader(rows.ruler) { Text("Time") }
            laneHeader(rows.height(0)) { Text("Your messages") }
            laneHeader(rows.height(1)) {
                Button {
                    workspace.showWorkflowAgent(root, reveal: false)
                } label: {
                    Label("Main agent", systemImage: "sidebar.right").lineLimit(1)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Show agent timing")
            }
            if !agents.isEmpty {
                laneHeader(rows.height(2)) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Subagents")
                        Menu {
                            Button("All Subagents") {
                                if workspace.selectedWorkflowAgent == agent { workspace.clearInspectorSelection() }
                                agent = nil
                            }
                            Divider()
                            ForEach(agents) { lane in
                                Button {
                                    workspace.showWorkflowAgent(lane.id)
                                } label: {
                                    Text((layout.agentTitles[lane.id] ?? lane.title) + " · " + workspace.status(lane.session))
                                }
                            }
                        } label: {
                            let title = agent.flatMap { layout.agentTitles[$0] }
                            Text(title ?? "\(agents.count) agents").lineLimit(1)
                        }
                        .menuStyle(.borderlessButton)
                        .tint(.primary)
                        .accessibilityLabel("Subagents")
                        if agent == nil, running > 0 || failed > 0 {
                            Text("\(running) running · \(failed) failed").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .frame(width: 152)
        .background(.quaternary.opacity(0.15))
    }

    private func laneHeader<Content: View>(_ height: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        content()
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: height)
            .overlay(alignment: .bottom) { Divider() }
    }

    private func domain(_ earliest: Date?, end: Date) -> DateInterval {
        DateInterval(start: min(earliest ?? end, end.addingTimeInterval(-12)), end: end)
    }

    private func defaultRange(in full: DateInterval) -> DateInterval {
        let recent = recentRange(in: full, duration: recentDuration)
        let activityDate = workspace.activity.flatMap { $0.started ?? $0.finished }
        let selectedTurn = workspace.selectedTurn.flatMap { workspace.turns[$0] }
        let turnDate = selectedTurn?.started ?? selectedTurn?.finished
        let agentDate: Date? = workspace.selectedWorkflowAgent.flatMap { thread in
            workspace.turns.values.lazy.filter { $0.thread == thread }.compactMap { $0.started ?? $0.finished }.max()
        }
        let selection = activityDate ?? workspace.request?.started ?? turnDate ?? agentDate
        guard let selection, full.contains(selection), selection < recent.start else { return recent }
        let start = max(full.start, selection.addingTimeInterval(-recent.duration / 3))
        return DateInterval(start: start, duration: recent.duration)
    }

    private func baseRange(_ full: DateInterval, live: Bool) -> DateInterval {
        if following && live { return recentRange(in: full, duration: zoom?.duration ?? recentDuration) }
        return zoom ?? frozen ?? defaultRange(in: full)
    }

    private func visibleRange(_ full: DateInterval, live: Bool, plotWidth: CGFloat? = nil) -> DateInterval {
        let base = baseRange(full, live: live)
        if let pinch {
            let anchor = plotWidth.map { timeAnchor(pinch.startAnchor.x, plotWidth: $0) } ?? pinch.startAnchor.x
            return WorkflowZoom.magnify(base, within: full, by: pinch.magnification, anchor: anchor)
        }
        return WorkflowZoom.magnify(base, within: full, by: 1, anchor: 0.5)
    }

    private func timeAnchor(_ normalizedX: CGFloat, plotWidth: CGFloat) -> CGFloat {
        (normalizedX * plotWidth - 10) / max(1, plotWidth - 20)
    }

    private func plot(_ layout: Layout, rows: Rows, domain: DateInterval, now: Date?,
                      colors: [WorkflowCategory: Color]) -> some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width - 20)
            let range = visibleRange(domain, live: now != nil, plotWidth: geometry.size.width)
            let tracks = projections(layout, range: range, width: width, now: now)
            let untimed = layout.untimed.filter {
                !hidden.contains($0.category) && (agent == nil || $0.source == nil || $0.thread == agent)
            }
            plotContent(tracks, untimed: untimed, rows: rows, range: range,
                        width: width, now: now, colors: colors)
            .contentShape(Rectangle())
            .background {
                WorkflowPanSurface { delta, _ in
                    guard pinch == nil, following || range.duration < domain.duration else { return false }
                    let next = WorkflowZoom.pan(range, within: domain, delta: delta, width: width)
                    setRange(next, in: domain, live: now != nil)
                    return true
                }
                .allowsHitTesting(false)
            }
            .simultaneousGesture(MagnifyGesture()
                .updating($pinch) { value, state, _ in state = value }
                .onEnded { value in
                    let base = baseRange(domain, live: now != nil)
                    let next = WorkflowZoom.magnify(base, within: domain,
                                                   by: value.magnification, anchor: timeAnchor(value.startAnchor.x, plotWidth: geometry.size.width))
                    setRange(next, in: domain, live: now != nil)
                    Self.measurement?(.zoom(zoom))
                })
            .contextMenu {
                Button("Zoom In") {
                    setRange(WorkflowZoom.magnify(range, within: domain, by: 2, anchor: 0.5),
                             in: domain, live: now != nil)
                }
                Button("Zoom Out") {
                    setRange(WorkflowZoom.magnify(range, within: domain, by: 0.5, anchor: 0.5),
                             in: domain, live: now != nil)
                }
                Button("Show Entire Session") { setRange(domain, in: domain, live: now != nil) }
            }
            .onChange(of: following) { wasFollowing, isFollowing in
                if wasFollowing, !isFollowing, now != nil, zoom == nil, frozen == nil {
                    frozen = recentRange(in: domain, duration: recentDuration)
                }
                if isFollowing { frozen = nil }
            }
            .onChange(of: now != nil, initial: true) { _, isLive in
                if !following, frozen == nil, zoom == nil {
                    frozen = defaultRange(in: domain)
                }
                if !isLive { following = false }
            }
            .onChange(of: geometry.size) { _, _ in locateInteractionTarget(tracks, rows: rows, width: width, geometry: geometry) }
            .onChange(of: range) { locateInteractionTarget(tracks, rows: rows, width: width, geometry: geometry) }
            .onAppear { locateInteractionTarget(tracks, rows: rows, width: width, geometry: geometry) }
        }
    }

    private func plotContent(_ tracks: [Projection], untimed: [Span], rows: Rows, range: DateInterval,
                             width: CGFloat, now: Date?, colors: [WorkflowCategory: Color]) -> some View {
        let hasVisible = tracks.contains { !$0.spans.isEmpty || !$0.turns.isEmpty }
        return ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                drawAxis(in: context, rows: rows, range: range, width: width, now: now)
                for track in tracks {
                    draw(track, in: context, rows: rows)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            ForEach(tracks) { track in
                ForEach(blocks(for: track, rows: rows, width: width)) { block in
                    blockControl(block, colors: colors)
                        .frame(width: block.rect.width, height: block.rect.height)
                        .offset(x: block.rect.minX, y: block.rect.minY)
                }
                ForEach(track.turns, id: \.id) { turn in
                    if let record = workspace.turns[turn.id] {
                        Button {
                            workspace.revealWorkflowTurn(record, reveal: false)
                        } label: {
                            Rectangle().fill(.clear).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .frame(width: max(8, turn.trailing - turn.leading), height: 18)
                        .offset(x: turn.leading, y: rows.turnRail(track.id) - 5)
                        .help(turn.label + " · " + duration(turn.elapsed))
                        .accessibilityLabel(turn.label + " turn")
                        .accessibilityValue(duration(turn.elapsed))
                    }
                }
            }
            if !hasVisible && untimed.isEmpty {
                ContentUnavailableView("No activity in this time range", systemImage: "clock")
                    .frame(maxWidth: .infinity).frame(height: rows.total - rows.ruler)
                    .offset(y: rows.ruler)
            }
            if !untimed.isEmpty {
                Button {
                    openBlock(untimed, preferred: untimed.first)
                } label: {
                    Label("Time not recorded (\(untimed.count))", systemImage: "clock.badge.questionmark")
                }
                .padding(.leading, 12)
                .offset(y: rows.total + 6)
            }
        }
    }

    private func recentRange(in full: DateInterval, duration: TimeInterval) -> DateInterval {
        DateInterval(start: max(full.start, full.end.addingTimeInterval(-duration)), end: full.end)
    }

    private func setRange(_ range: DateInterval, in domain: DateInterval, live: Bool) {
        zoom = range == defaultRange(in: domain) ? nil : range
        frozen = zoom == nil ? range : nil
        following = false
    }

    private struct Rows {
        let showsAgents: Bool
        let ruler: CGFloat = 32
        var total: CGFloat { origin(2) + (showsAgents ? height(2) : 0) }

        func origin(_ lane: Int) -> CGFloat {
            switch lane {
            case 0: ruler
            case 1: ruler + height(0)
            default: ruler + height(0) + height(1)
            }
        }

        func height(_ lane: Int) -> CGFloat { lane == 0 ? 54 : 112 }
        func turnRail(_ lane: Int) -> CGFloat { origin(lane) + height(lane) - 16 }
    }

    private struct Projection: Identifiable {
        let id: Int
        let spans: [PositionedSpan]
        let turns: [TurnMark]
        let groups: [ActivityGroup]
    }

    private struct PositionedSpan {
        let span: Span
        let leading: CGFloat
        let trailing: CGFloat
        let elapsed: TimeInterval?
        var isCompact: Bool { trailing - leading < 8 }
    }

    private struct TurnMark {
        let id: String
        let leading: CGFloat
        let trailing: CGFloat
        let elapsed: TimeInterval
        let label: String
        let running: Bool
    }

    private struct ActivityGroup {
        var entries: [PositionedSpan]
        let leading: CGFloat
    }

    private func projections(_ layout: Layout, range: DateInterval, width: CGFloat, now: Date?) -> [Projection] {
        func x(_ date: Date) -> CGFloat {
            10 + width * min(1, max(0, date.timeIntervalSince(range.start) / range.duration))
        }
        func project(_ plot: Int, spans: [Span], lanes: [Lane]) -> Projection {
            let visible = spans.prefix { $0.start <= range.end }.compactMap { span -> PositionedSpan? in
                guard !hidden.contains(span.category), plot != 2 || agent == nil || agent == span.thread else { return nil }
                let finish = span.finish ?? (span.current || span.waiting ? now : nil)
                guard (finish ?? span.start) >= range.start else { return nil }
                let elapsed = finish.flatMap { end in
                    span.item != nil && span.item?.started == nil ? nil : max(0, end.timeIntervalSince(span.start))
                }
                return PositionedSpan(span: span, leading: x(span.start), trailing: x(finish ?? span.start),
                                      elapsed: span.duration ?? elapsed)
            }
            let turns = lanes.flatMap { lane in
                lane.turns.compactMap { turn -> TurnMark? in
                    let running = now != nil && workspace.liveTurns[lane.id] == turn.id
                    guard let start = turn.started, let end = turn.finished ?? (running ? now : nil),
                          end >= start, start <= range.end, end >= range.start else { return nil }
                    return TurnMark(id: turn.id, leading: x(start), trailing: x(end), elapsed: end.timeIntervalSince(start),
                                    label: layout.agentTitles[lane.id] ?? lane.title, running: running)
                }
            }
            var groups: [ActivityGroup] = []
            for mark in visible {
                let gap: CGFloat = plot == 0 ? 100 : 12
                if let last = groups.indices.last, mark.leading - groups[last].leading < gap {
                    groups[last].entries.append(mark)
                } else {
                    groups.append(ActivityGroup(entries: [mark], leading: mark.leading))
                }
            }
            return Projection(id: plot, spans: visible, turns: turns, groups: groups)
        }
        let selectedAgents = layout.lanes.filter { $0.depth > 0 && $0.id == agent }
        return [
            project(0, spans: layout.messages, lanes: []),
            project(1, spans: layout.main, lanes: layout.lanes.filter { !$0.isUser && $0.depth == 0 }),
            project(2, spans: layout.agents, lanes: selectedAgents)
        ]
    }

    private func drawAxis(in context: GraphicsContext, rows: Rows, range: DateInterval, width: CGFloat,
                          now: Date?) {
        let lanes = rows.showsAgents ? 3 : 2
        for lane in 0..<lanes {
            let y = rows.origin(lane)
            if lane.isMultiple(of: 2) {
                context.fill(Path(CGRect(x: 0, y: y, width: width + 20, height: rows.height(lane))),
                             with: .color(.secondary.opacity(0.045)))
            }
            context.fill(Path(CGRect(x: 0, y: y, width: width + 20, height: 1)),
                         with: .color(.secondary.opacity(0.24)))
        }
        context.fill(Path(CGRect(x: 0, y: rows.total - 1, width: width + 20, height: 1)),
                     with: .color(.secondary.opacity(0.24)))
        let units: [Double] = [0.001, 0.002, 0.005, 0.01, 0.02, 0.05, 0.1, 0.25, 0.5,
                               1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 14400, 43200, 86400]
        let target = range.duration / max(1, Double(width / 96))
        let step = units.first { $0 >= target } ?? ceil(target / 86400) * 86400
        let start = range.start.timeIntervalSince1970
        let first = ceil(start / step) * step
        let end = range.end.timeIntervalSince1970
        let format: Date.FormatStyle = step < 1
            ? .dateTime.hour().minute().second().secondFraction(.fractional(3))
            : step < 60 ? .dateTime.hour().minute().second()
            : range.duration >= 86400 ? .dateTime.month().day().hour().minute() : .dateTime.hour().minute()
        func tick(_ at: Double, text: String, color: Color) {
            let x = 10 + width * (at - start) / range.duration
            context.fill(Path(CGRect(x: x, y: rows.ruler - 5, width: 1, height: rows.total - rows.ruler + 5)),
                         with: .color(color.opacity(color == .blue ? 0.75 : 0.18)))
            let label = context.resolve(Text(text).font(.system(size: step < 1 ? 9 : 11, design: .monospaced))
                .foregroundStyle(color))
            let half = label.measure(in: CGSize(width: 240, height: 20)).width / 2
            let labelX = min(width + 16 - half, max(4 + half, x))
            context.draw(label, at: CGPoint(x: labelX, y: rows.ruler / 2), anchor: .center)
        }
        let showsNow = now != nil && abs(end - (now?.timeIntervalSince1970 ?? 0)) < 1
        for at in stride(from: first, through: end, by: step) {
            if showsNow, (end - at) / range.duration * width < 72 { continue }
            tick(at, text: Date(timeIntervalSince1970: at).formatted(format), color: .secondary)
        }
        if showsNow { tick(end, text: "Now", color: .blue) }
    }

    private func draw(_ track: Projection, in context: GraphicsContext, rows: Rows) {
        let y = rows.turnRail(track.id)
        for turn in track.turns {
            let length = max(3, turn.trailing - turn.leading)
            let bar = CGRect(x: turn.leading, y: y, width: length, height: 4)
            let tint = workspace.focusedWorkflowTurn == turn.id ? Color.blue : Color.indigo.opacity(turn.running ? 0.94 : 0.72)
            context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(tint))
            let label = context.resolve(Text(duration(turn.elapsed)).font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary))
            if label.measure(in: CGSize(width: 128, height: 16)).width + 10 < length {
                context.draw(label, at: CGPoint(x: turn.trailing - 4, y: y + 10), anchor: .trailing)
            }
        }
    }

    private struct PlotBlock: Identifiable {
        let marks: [PositionedSpan]
        let nearby: [Span]
        let rect: CGRect
        let message: Bool
        let primary: PositionedSpan
        var id: String { primary.span.id }
    }

    private func blocks(for track: Projection, rows: Rows, width: CGFloat) -> [PlotBlock] {
        let origin = rows.origin(track.id)
        func slotY(_ mark: PositionedSpan) -> CGFloat {
            let slot = track.id == 2 && agent == nil ? mark.span.combinedTrack : mark.span.track
            return origin + 7 + CGFloat(min(slot, 3)) * 20
        }
        let blocks = track.groups.flatMap { group -> [PlotBlock] in
            let active = group.entries.filter { !$0.span.isRoutineHook || $0.span.id == workspace.selectedActivity }
            let visible = group.entries.allSatisfy { $0.span.isRoutineHook } ? group.entries : active
            let message = track.id == 0
            let compact = visible.filter { $0.isCompact || message }
            let nearby = group.entries.map(\.span)
            var results = visible.filter { !$0.isCompact && !message }.map { mark in
                PlotBlock(marks: [mark], nearby: nearby,
                    rect: CGRect(x: mark.leading, y: slotY(mark), width: mark.trailing - mark.leading, height: 16),
                    message: false, primary: mark)
            }
            if let first = compact.first {
                let chosen = compact.first { $0.span.failed || $0.span.waiting } ?? first
                let markerWidth = message ? max(8, min(94, width + 17 - first.leading)) : 8
                let rect = CGRect(x: first.leading - 3, y: message ? origin + 17 : slotY(chosen),
                                  width: markerWidth, height: message ? 20 : 16)
                results.append(PlotBlock(marks: compact, nearby: nearby, rect: rect,
                                         message: message, primary: chosen))
            }
            return results
        }
        var merged: [PlotBlock] = []
        for block in blocks.sorted(by: { ($0.rect.minY, $0.rect.minX) < ($1.rect.minY, $1.rect.minX) }) {
            guard let last = merged.last, last.rect.minY == block.rect.minY, last.rect.intersects(block.rect) else {
                merged.append(block)
                continue
            }
            let primary = block.primary.span.failed || block.primary.span.waiting ? block.primary : last.primary
            merged[merged.count - 1] = PlotBlock(marks: last.marks + block.marks, nearby: last.nearby + block.nearby,
                rect: last.rect.union(block.rect), message: block.message, primary: primary)
        }
        return merged
    }

    private func blockControl(_ block: PlotBlock, colors: [WorkflowCategory: Color]) -> some View {
        let span = block.primary.span
        let selected = block.marks.contains { $0.span.id == workspace.selectedActivity || $0.span.id == workspace.selectedRequest }
        let linked = block.marks.contains { related.contains($0.span.id) }
        let tint = span.failed ? Color.red : colors[span.category, default: span.category.defaultColor]
        let title = block.marks.count == 1 ? span.overviewName
            : WorkflowOverviewLabel.summarize(block.marks.map { $0.span.groupLabel })
        let sustained = !block.message && block.rect.width >= 24
        return Button {
            openBlock(block.nearby, preferred: span)
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 3).fill(tint.opacity(block.message ? 0.18 : sustained ? 0.15 : 0.80))
                if sustained {
                    VStack(spacing: 0) {
                        Capsule().fill(tint).frame(height: 2)
                        Spacer(minLength: 0)
                    }
                }
                if selected || linked {
                    RoundedRectangle(cornerRadius: 3).strokeBorder(selected ? Color.primary : Color.blue, lineWidth: 1.5)
                }
                if block.message {
                    Text(title).font(.caption).lineLimit(1)
                        .padding(.horizontal, 7).frame(maxWidth: .infinity, alignment: .leading)
                } else if sustained {
                    HStack(spacing: 4) {
                        Image(systemName: span.failed ? "exclamationmark.circle" : span.category.icon)
                        if block.marks.count == 1, block.rect.width >= 51, let elapsed = block.primary.elapsed {
                            Text(duration(elapsed)).monospacedDigit().lineLimit(1)
                        }
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                    .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(block.primary.elapsed.map(duration) ?? "")
        .accessibilityHint("Open in Inspector")
    }

    private func openBlock(_ spans: [Span], preferred: Span?) {
        func selection(_ span: Span) -> Workspace.WorkflowSelection? {
            if let request = span.request { return .request(request.id) }
            if let item = span.item { return .activity(item.id) }
            return nil
        }
        guard let preferred, let primary = selection(preferred) else { return }
        workspace.selectWorkflowBlock(primary, nearby: spans.compactMap(selection))
    }

    private func duration(_ seconds: TimeInterval) -> String {
        if seconds < 1 { return "\(Int((seconds * 1000).rounded())) ms" }
        if seconds < 60 { return seconds.formatted(.number.precision(.fractionLength(0...2))) + " s" }
        return Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds],
                                                          width: .narrow, maximumUnitCount: 2))
    }

    private func locateInteractionTarget(_ tracks: [Projection], rows: Rows, width: CGFloat, geometry: GeometryProxy) {
        guard let target = Self.interactionTarget else { return }
        for track in tracks {
            guard let block = blocks(for: track, rows: rows, width: width).first(where: { $0.primary.span.item?.item == target.item }) else { continue }
            let frame = geometry.frame(in: .global)
            target.locate(CGPoint(x: frame.minX + block.rect.midX, y: frame.minY + block.rect.midY))
            return
        }
    }

    private func buildLayout() -> Layout {
        let requests = Dictionary(grouping: workspace.requests.values, by: \.thread)
        let turns = Dictionary(grouping: workspace.turns.values, by: \.thread)
        var firstStart: Date?
        var firstFinish: Date?
        var last: Date?
        func include(start: Date?, finish: Date?) {
            if let start {
                firstStart = min(firstStart ?? start, start)
                last = max(last ?? start, start)
            }
            if let finish {
                firstFinish = min(firstFinish ?? finish, finish)
                last = max(last ?? finish, finish)
            }
        }
        var userMessages: [Activity] = []
        var lanes = workspace.lanes(root).map { lane in
            let id = lane.session.id
            let activities = workspace.activities(in: id)
            let isGuardian = WorkflowCategory.isGuardian(lane.session)
            var items: [Entry] = []
            items.reserveCapacity(activities.count)
            for item in activities {
                if item.kind == "userMessage" {
                    guard id == root else { continue }
                    userMessages.append(item)
                } else {
                    items.append(Entry(item: item, isGuardian: isGuardian))
                }
                include(start: item.started, finish: item.finished)
            }
            let waits = requests[id] ?? []
            let laneTurns = turns[id] ?? []
            for request in waits { include(start: request.started, finish: request.finished) }
            for turn in laneTurns { include(start: turn.started, finish: turn.finished) }
            let layout = spans(items, requests: waits, session: lane.session, child: lane.depth > 0)
            return Lane(session: lane.session, depth: lane.depth, items: items, requests: waits,
                        turns: laneTurns, spans: layout)
        }
        if !userMessages.isEmpty, let session = lanes.first?.session {
            let isGuardian = WorkflowCategory.isGuardian(session)
            let items = userMessages.map { Entry(item: $0, isGuardian: isGuardian) }
            let layout = spans(items, requests: [], session: session, child: false)
            lanes.insert(Lane(session: session, depth: 0, items: items, requests: [], turns: [],
                              spans: layout, isUser: true), at: 0)
        }
        let waits = lanes.flatMap(\.requests).sorted { $0.started > $1.started }
        return Layout(lanes: lanes, waits: waits, earliest: firstStart ?? firstFinish, last: last)
    }

    @MainActor private final class Layout {
        lazy var agentTitles = WorkflowAgentTiming.agentTitles(lanes.filter { !$0.isUser }.map(\.session))
        let lanes: [Lane]
        let waits: [HumanRequest]
        let earliest: Date?
        let last: Date?
        let hasLiveActivity: Bool

        var hasItems: Bool { lanes.contains { !$0.items.isEmpty } }
        let messages: [Span]
        let main: [Span]
        let agents: [Span]
        let untimed: [Span]
        lazy var detailItems = WorkflowView.orderByTime(lanes.flatMap(\.items), date: { $0.item.timelineDate }, by: >)

        init(lanes: [Lane], waits: [HumanRequest], earliest: Date?, last: Date?) {
            self.lanes = lanes
            self.waits = waits
            self.earliest = earliest
            self.last = last
            messages = lanes.first(where: \.isUser)?.spans.filter { $0.start != .distantPast } ?? []
            main = lanes.first { !$0.isUser && $0.depth == 0 }?.spans.filter { $0.start != .distantPast } ?? []
            let childSpans = lanes.filter { $0.depth > 0 }.flatMap(\.spans)
            agents = WorkflowView.orderByTime(childSpans.filter { $0.start != .distantPast }, date: \.start, by: <)
            var combinedTracks = WorkflowTracks()
            for span in agents {
                span.combinedTrack = combinedTracks.assign(start: span.start, finish: span.finish ?? .distantFuture)
            }
            untimed = lanes.flatMap(\.spans).filter { $0.start == .distantPast }
            hasLiveActivity = lanes.contains { $0.session.status == "active" } || waits.contains { $0.finished == nil }
        }
    }

    @MainActor
    private final class LayoutCache {
        private struct Member: Equatable {
            let session: Session
            let depth: Int
        }

        private struct RequestVersion: Equatable {
            let receipt: UUID
            let finished: Date?
        }

        private struct Structure: Equatable {
            let members: [Member]
            let turns: [String: TurnSpan]
            let requests: [String: RequestVersion]

            init(members: [Member], turns: some Sequence<TurnSpan>,
                 requests: some Sequence<HumanRequest>) {
                self.members = members
                self.turns = Dictionary(uniqueKeysWithValues: turns.map { ($0.id, $0) })
                self.requests = Dictionary(uniqueKeysWithValues: requests.map {
                    ($0.id, RequestVersion(receipt: $0.receipt, finished: $0.finished))
                })
            }
        }

        private weak var workspace: Workspace?
        private var root: String?
        private var structureRevision: UInt64?
        private var structure: Structure?
        private var activityRevisions: [String: UInt64] = [:]
        private var cached: Layout?

        func layout(workspace: Workspace, root: String, build: () -> Layout) -> Layout {
            if self.workspace === workspace, self.root == root,
               let cached, activityRevisions.allSatisfy({ workspace.workflowActivityRevision(for: $0.key) == $0.value }) {
                if structureRevision == workspace.workflowStructureRevision { return cached }
                let members = workspace.lanes(root).map { Member(session: $0.session, depth: $0.depth) }
                let ids = Set(members.map(\.session.id))
                let current = Structure(members: members,
                    turns: workspace.turns.values.lazy.filter { ids.contains($0.thread) },
                    requests: workspace.requests.values.lazy.filter { ids.contains($0.thread) })
                if current == structure {
                    structureRevision = workspace.workflowStructureRevision
                    return cached
                }
            }
            let measurement = WorkflowView.measurement
            let start = measurement.map { _ in ContinuousClock.now }
            let layout = build()
            self.workspace = workspace
            self.root = root
            structureRevision = workspace.workflowStructureRevision
            let members = layout.lanes.filter { !$0.isUser }.map { Member(session: $0.session, depth: $0.depth) }
            structure = Structure(members: members,
                                  turns: layout.lanes.lazy.flatMap(\.turns), requests: layout.waits)
            let threads = Set(members.map(\.session.id))
            activityRevisions = Dictionary(uniqueKeysWithValues: threads.map { ($0, workspace.workflowActivityRevision(for: $0)) })
            cached = layout
            if let start {
                // Include the full selectable history in the layout benchmark readback.
                let ordered = layout.detailItems
                let duration = start.duration(to: .now)
                measurement?(.layout(duration, detailIDs: ordered.map(\.id)))
            }
            return layout
        }
    }

    private struct Lane: Identifiable {
        let session: Session
        let depth: Int
        let items: [Entry]
        let requests: [HumanRequest]
        let turns: [TurnSpan]
        let spans: [Span]
        var isUser = false
        var id: String { isUser ? "user/" + session.id : session.id }
        var title: String { isUser ? "Your messages" : session.titleForLane }
    }

    private struct Entry: Identifiable {
        let item: Activity
        let category: WorkflowCategory
        var id: String { item.id }

        init(item: Activity, isGuardian: Bool) {
            self.item = item
            category = WorkflowCategory(item: item, isGuardian: isGuardian)
        }
    }

    private final class Span: Identifiable {
        let id: String
        let start: Date
        let finish: Date?
        let item: Activity?
        let request: HumanRequest?
        let current: Bool
        let category: WorkflowCategory
        let failed: Bool
        let source: String?
        var thread: String? { item?.thread ?? request?.thread }
        var duration: TimeInterval? { item?.reportedDuration }
        var waiting: Bool { request != nil && finish == nil }
        var track = 0
        var combinedTrack = 0

        init(id: String, start: Date, finish: Date?, item: Activity?, request: HumanRequest?, current: Bool,
             category: WorkflowCategory, source: String?) {
            self.id = id
            self.start = start
            self.finish = finish
            self.item = item
            self.request = request
            self.current = current
            self.category = category
            self.source = source
            failed = item?.failed == true || (item?.exitCode ?? 0) != 0
        }

        lazy var name: String = {
            let title: String
            if let request {
                title = request.finished == nil ? request.waitLabel : request.title
            } else if let item {
                let preview = item.detail?.split(whereSeparator: \.isNewline).first.map { String($0.prefix(160)) }
                switch item.kind {
                case "userMessage": title = preview ?? item.title
                case "agentMessage":
                    title = (item.messagePhase == "final_answer" ? "Final reply" : "Agent update")
                        + (preview.map { " · " + $0 } ?? "")
                case "mcpToolCall":
                    title = [item.toolServer, item.title].compactMap { $0 }.joined(separator: " / ")
                case "commandExecution" where item.title == item.command:
                    title = WorkflowOverviewLabel.commandLabel(item.title)
                default: title = item.title
                }
            } else {
                title = category.title
            }
            return source.map { $0 + " · " + title } ?? title
        }()
        lazy var overviewLabel: WorkflowOverviewLabel = {
            if let request {
                return request.finished == nil
                    ? WorkflowOverviewLabel(request.waitLabel, plural: "requests waiting")
                    : WorkflowOverviewLabel("Request closed", plural: "requests closed")
            }
            guard let item else { return WorkflowOverviewLabel(category.title, plural: category.title) }
            if item.skillReadPaths != nil { return WorkflowOverviewLabel("Read skill", plural: "skill reads") }
            switch item.kind {
            case "userMessage": return WorkflowOverviewLabel("Your message", plural: "messages from you")
            case "agentMessage":
                return item.messagePhase == "final_answer"
                    ? WorkflowOverviewLabel("Final reply", plural: "final replies")
                    : WorkflowOverviewLabel("Agent update", plural: "agent updates")
            case "commandExecution":
                return item.failed || (item.exitCode ?? 0) != 0
                    ? WorkflowOverviewLabel("Command failed", plural: "commands failed")
                    : WorkflowOverviewLabel("Run command", plural: "commands")
            case "mcpToolCall", "dynamicToolCall": return WorkflowOverviewLabel("Call tool", plural: "tool calls")
            case "fileChange": return WorkflowOverviewLabel("Edit files", plural: "file edits")
            case "hookRun": return WorkflowOverviewLabel("Run hook", plural: "hook runs")
            case "webSearch": return WorkflowOverviewLabel("Search the web", plural: "web searches")
            case "imageView": return WorkflowOverviewLabel("View image", plural: "images viewed")
            case "plan": return WorkflowOverviewLabel("Update plan", plural: "plan updates")
            default: return WorkflowOverviewLabel(item.title, plural: category.title.lowercased())
            }
        }()

        var isRoutineHook: Bool { item?.kind == "hookRun" && !failed }

        lazy var groupLabel: WorkflowOverviewLabel = {
            guard let item, item.kind == "commandExecution", item.title == item.command,
                  !failed, (item.exitCode ?? 0) == 0,
                  let executable = WorkflowOverviewLabel.executable(in: item.title) else { return overviewLabel }
            return WorkflowOverviewLabel("Run " + executable, plural: executable + " commands")
        }()

        lazy var overviewName: String = {
            guard let item, item.kind == "commandExecution", item.title == item.command else { return name }
            let action = overviewLabel.singular
            return WorkflowOverviewLabel.executable(in: item.title).map { action + " · " + $0 } ?? action
        }()

        lazy var help: String = {
            let status = failed ? " · Failed" : current ? " · Running" : ""
            return "\(name) · \(category.title)\(status)"
        }()
    }

    private func spans(_ items: [Entry], requests: [HumanRequest], session: Session, child: Bool) -> [Span] {
        let pending = Dictionary(requests.compactMap { request -> (String, Date)? in
            guard request.finished == nil, let item = request.item, let turn = request.turn else { return nil }
            return (turn + "/" + item, request.started)
        }, uniquingKeysWith: min)
        let source = child ? session.titleForLane : nil
        let work = items.map { entry -> Span in
            let item = entry.item
            let start = item.started ?? item.finished ?? .distantPast
            let current = item.isRunning && item.started != nil &&
                (workspace.liveTurns[item.thread] == item.turn ||
                 (item.kind == "hookRun" && item.turn.isEmpty && workspace.runtimeConnected(for: item.thread)))
            let finish = item.kind == "userMessage" || item.kind == "agentMessage" || item.started == nil || item.finishedWithTurn == true ? start
                : item.finished ?? pending[item.turn + "/" + item.item] ?? (current ? nil : start)
            return Span(id: item.id, start: start, finish: finish, item: item, request: nil, current: current,
                        category: entry.category, source: source)
        }
        let waits = requests.map {
            Span(id: $0.id, start: $0.started, finish: $0.finished, item: nil, request: $0, current: false,
                 category: .requests, source: source)
        }
        var tracks = WorkflowTracks()
        return Self.orderByTime(work + waits, date: \.start, by: <).map { value in
            // Open spans continue to occupy their slot until another event supplies an end.
            value.track = tracks.assign(start: value.start, finish: value.finish ?? .distantFuture)
            return value
        }
    }

    private static func orderByTime<Element>(_ items: [Element], date: (Element) -> Date,
                                             by areInOrder: (Date, Date) -> Bool) -> [Element] {
        // Keep large records stationary until their stable chronological order is known.
        let dates = items.map(date)
        return dates.indices.sorted { areInOrder(dates[$0], dates[$1]) }.map { items[$0] }
    }


}

enum WorkflowHitTest {
    static func matches<Mark>(_ marks: [Mark], rect: KeyPath<Mark, CGRect>, at point: CGPoint) -> [Mark] {
        let exact = marks.filter { $0[keyPath: rect].contains(point) }
        if !exact.isEmpty { return exact }

        let nearby = marks.filter { $0[keyPath: rect].insetBy(dx: -6, dy: -2).contains(point) }
        func distance(_ mark: Mark) -> CGFloat {
            let bounds = mark[keyPath: rect]
            let dx = max(bounds.minX - point.x, point.x - bounds.maxX, 0)
            let dy = max(bounds.minY - point.y, point.y - bounds.maxY, 0)
            return hypot(dx, dy)
        }
        guard let closest = nearby.map(distance).min() else { return [] }
        return nearby.filter { abs(distance($0) - closest) < 0.5 }
    }
}

enum WorkflowCategory: String, CaseIterable, Identifiable {
    case messages, tools, guardian, edits, agents, plans, requests, hooks, skills, other

    var id: Self { self }

    init(item: Activity, session: Session) {
        self.init(item: item, isGuardian: Self.isGuardian(session))
    }

    init(item: Activity, isGuardian: Bool) {
        if item.skillReadPaths != nil { self = .skills }
        else { self.init(kind: item.kind, isGuardian: isGuardian) }
    }

    static func isGuardian(_ session: Session) -> Bool {
        session.parent != nil && (
            session.titleForLane.caseInsensitiveCompare("Guardian review") == .orderedSame ||
            session.title.caseInsensitiveCompare("Guardian review") == .orderedSame
        )
    }

    init(kind: String, isGuardian: Bool) {
        if kind == "hookRun" {
            self = .hooks
            return
        }
        if isGuardian {
            self = .guardian
            return
        }
        switch kind {
        case "userMessage", "agentMessage": self = .messages
        case "commandExecution", "mcpToolCall", "dynamicToolCall", "webSearch", "functionCallOutput",
             "imageView", "imageGeneration": self = .tools
        case "fileChange": self = .edits
        case "collabAgentToolCall", "collabToolCall", "subAgentActivity": self = .agents
        case "plan": self = .plans
        default: self = .other
        }
    }

    var title: String {
        switch self {
        case .messages: "Messages"
        case .tools: "Tool Calls"
        case .guardian: "Guardian Review"
        case .edits: "File Edits"
        case .agents: "Agent Coordination"
        case .plans: "Plans"
        case .requests: "Requests"
        case .hooks: "Hooks"
        case .skills: "Skill Reads"
        case .other: "Other Activity"
        }
    }

    var icon: String {
        switch self {
        case .messages: "bubble.left"
        case .tools: "terminal"
        case .guardian: "shield"
        case .edits: "pencil"
        case .agents: "person.2"
        case .plans: "list.bullet.clipboard"
        case .requests: "hand.raised"
        case .hooks: "bolt.horizontal.circle"
        case .skills: "book.closed"
        case .other: "ellipsis"
        }
    }

    var defaultColor: Color {
        let rgb: UInt32 = switch self {
        case .messages: 0x519BFA
        case .tools: 0x22B99F
        case .guardian: 0xAB79F5
        case .edits: 0xE970A8
        case .agents: 0x52BD65
        case .plans: 0xD2AD42
        case .requests: 0xF38E42
        case .hooks: 0xF9C278
        case .skills: 0x69B5D4
        case .other: 0x929EAE
        }
        return WorkflowPalette.color(rgb)
    }
}

enum WorkflowPalette {
    static let key = "workflow.activityColors"

    static func overrides(from data: Data) -> [String: UInt32] {
        (try? JSONDecoder().decode([String: UInt32].self, from: data)) ?? [:]
    }

    static func colors(from data: Data) -> [WorkflowCategory: Color] {
        let values = overrides(from: data)
        return Dictionary(uniqueKeysWithValues: WorkflowCategory.allCases.map { category in
            (category, values[category.rawValue].map(color) ?? category.defaultColor)
        })
    }

    static func color(_ rgb: UInt32) -> Color {
        Color(.sRGB, red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255,
              blue: Double(rgb & 255) / 255)
    }

    static func updating(_ data: Data, category: WorkflowCategory, to color: Color) -> Data {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return data }
        func byte(_ value: CGFloat) -> UInt32 { UInt32((min(1, max(0, value)) * 255).rounded()) }
        var values = overrides(from: data)
        values[category.rawValue] = (byte(rgb.redComponent) << 16) | (byte(rgb.greenComponent) << 8) | byte(rgb.blueComponent)
        return (try? JSONEncoder().encode(values)) ?? data
    }
}

private struct WorkflowFilters: NSViewRepresentable {
    let colors: [WorkflowCategory: Color]
    let hidden: Set<WorkflowCategory>
    let changed: (WorkflowCategory, Bool) -> Void

    func makeNSView(context: Context) -> FilterBar { FilterBar() }

    func updateNSView(_ view: FilterBar, context: Context) {
        view.changed = changed
        view.update(colors: colors, hidden: hidden)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FilterBar, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        return CGSize(width: width, height: FilterBar.height(for: width))
    }

    final class FilterBar: NSView {
        private static let categories = WorkflowCategory.allCases
        private let buttons = categories.map { category in
            let cell = FilterCell(textCell: category.title)
            cell.setButtonType(.switch)
            let button = NSButton(frame: .zero)
            button.cell = cell
            return button
        }
        private var previousColors: [WorkflowCategory: Color] = [:]
        var changed: ((WorkflowCategory, Bool) -> Void)?
        override var isFlipped: Bool { true }

        init() {
            super.init(frame: .zero)
            setAccessibilityElement(true)
            setAccessibilityRole(.group)
            setAccessibilityLabel("Activity filters")
            for (index, button) in buttons.enumerated() {
                button.controlSize = .small
                button.font = .systemFont(ofSize: 11)
                button.target = self
                button.action = #selector(changeFilter(_:))
                button.tag = index
                button.cell?.lineBreakMode = .byTruncatingTail
                button.setAccessibilityLabel(Self.categories[index].title)
                addSubview(button)
            }
        }

        required init?(coder: NSCoder) { nil }

        func update(colors: [WorkflowCategory: Color], hidden: Set<WorkflowCategory>) {
            for (category, button) in zip(Self.categories, buttons) {
                button.state = hidden.contains(category) ? .off : .on
                let color = colors[category, default: category.defaultColor]
                if previousColors[category] != color {
                    (button.cell as? FilterCell)?.icon = Self.icon(for: category, color: color)
                    button.needsDisplay = true
                    previousColors[category] = color
                }
            }
        }

        private static func icon(for category: WorkflowCategory, color: Color) -> NSImage? {
            let symbol = NSImage(systemSymbolName: category.icon, accessibilityDescription: nil)
            let size = NSImage.SymbolConfiguration(pointSize: 10, weight: .regular)
            return symbol?.withSymbolConfiguration(size.applying(.init(paletteColors: [NSColor(color)])))
        }

        private static func columns(for width: CGFloat) -> Int {
            max(1, Int((width - 40 + 8) / (135 + 8)))
        }

        static func height(for width: CGFloat) -> CGFloat {
            let columns = columns(for: width)
            let rows = (categories.count + columns - 1) / columns
            return 20 + CGFloat(rows * 14 + (rows - 1) * 7)
        }

        override func layout() {
            super.layout()
            let columns = Self.columns(for: bounds.width)
            let width = max(0, (bounds.width - 40 + 8) / CGFloat(columns) - 8)
            for (index, button) in buttons.enumerated() {
                button.frame = CGRect(x: 20 + CGFloat(index % columns) * (width + 8),
                                      y: 10 + CGFloat(index / columns) * 21,
                                      width: width, height: 14)
            }
        }

        @objc private func changeFilter(_ sender: NSButton) {
            changed?(Self.categories[sender.tag], sender.state == .on)
        }
    }
}


private final class FilterCell: NSButtonCell {
    var icon: NSImage?

    override func drawTitle(_ title: NSAttributedString, withFrame frame: NSRect, in controlView: NSView) -> NSRect {
        guard let icon else { return super.drawTitle(title, withFrame: frame, in: controlView) }
        let iconFrame = CGRect(x: frame.minX, y: frame.midY - icon.size.height / 2,
                               width: icon.size.width, height: icon.size.height)
        icon.draw(in: iconFrame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let inset = icon.size.width + 8
        let textFrame = CGRect(x: frame.minX + inset, y: frame.minY,
                               width: max(0, frame.width - inset), height: frame.height)
        return super.drawTitle(title, withFrame: textFrame, in: controlView)
    }
}

struct WorkflowSettingsView: View {
    @AppStorage(WorkflowPalette.key) private var colorData = Data()

    var body: some View {
        let colors = WorkflowPalette.colors(from: colorData)
        Form {
            Section("Activity Colors") {
                ForEach(WorkflowCategory.allCases) { category in
                    let color = colors[category, default: category.defaultColor]
                    ColorPicker(selection: Binding(
                        get: { colors[category, default: category.defaultColor] },
                        set: { colorData = WorkflowPalette.updating(colorData, category: category, to: $0) }
                    ), supportsOpacity: false) {
                        HStack(spacing: 8) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(color)
                                .frame(width: 4, height: 16)
                                .frame(width: 12)
                                .accessibilityHidden(true)
                            Label(category.title, systemImage: category.icon)
                        }
                    }
                }
            }
            Button("Reset to Defaults") { colorData = Data() }
                .disabled(colorData.isEmpty)
        }
        .formStyle(.grouped)
    }
}

enum WorkflowZoom {
    static func reveal(_ target: DateInterval, in current: DateInterval, within domain: DateInterval) -> DateInterval {
        if current.start <= target.start, current.end >= target.end { return current }
        let span = min(domain.duration, max(current.duration, target.duration))
        let center = target.start.addingTimeInterval(target.duration / 2)
        return clamped(start: center.addingTimeInterval(-span / 2), duration: span, within: domain)
    }

    static func plotRefreshInterval(duration: TimeInterval, width: CGFloat) -> TimeInterval {
        // On long sessions, a one-second tick only moves the plot by a fraction of a point.
        max(1, min(60, floor(duration / (2 * Double(max(1, width))))))
    }

    static func magnify(_ current: DateInterval, within domain: DateInterval, by magnification: CGFloat,
                        anchor position: CGFloat) -> DateInterval {
        guard magnification.isFinite, magnification > 0 else { return current }
        let anchor = Double(min(1, max(0, position)))
        // The App Server history reports item timestamps in milliseconds.
        let duration = min(domain.duration, max(0.001, current.duration / Double(magnification)))
        guard duration < domain.duration else { return domain }
        let focus = current.start.addingTimeInterval(current.duration * anchor)
        return clamped(start: focus.addingTimeInterval(-duration * anchor), duration: duration, within: domain)
    }

    static func pan(_ current: DateInterval, within domain: DateInterval, delta: CGFloat, width: CGFloat) -> DateInterval {
        guard current.duration < domain.duration else { return domain }
        guard width > 0, delta.isFinite else { return current }
        let offset = -Double(delta / width) * current.duration
        return clamped(start: current.start.addingTimeInterval(offset), duration: current.duration, within: domain)
    }

    private static func clamped(start: Date, duration: TimeInterval, within domain: DateInterval) -> DateInterval {
        let start = min(max(start, domain.start), domain.end.addingTimeInterval(-duration))
        return DateInterval(start: start, duration: duration)
    }
}

private struct WorkflowPanSurface: NSViewRepresentable {
    let onPan: (CGFloat, CGFloat) -> Bool

    func makeNSView(context: Context) -> PlotView { PlotView() }

    func updateNSView(_ view: PlotView, context: Context) {
        view.onPan = onPan
    }

    final class PlotView: NSView {
        var onPan: ((CGFloat, CGFloat) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, window === event.window else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                return self.route(event, at: point) ? nil : event
            }
        }

        func route(_ event: NSEvent, at point: CGPoint) -> Bool {
            guard bounds.contains(point), visibleRect.contains(point),
                  abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return false }
            return onPan?(event.scrollingDeltaX, bounds.width - 20) ?? false
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }

    static func dismantleNSView(_ view: PlotView, coordinator: ()) {
        view.stopMonitoring()
    }
}

struct WorkflowTracks {
    private var capacity = 1
    private var earliestFinish = [Double.infinity, Double.infinity]
    private(set) var count = 0

    mutating func assign(start: Date, finish: Date) -> Int {
        let startTime = start.timeIntervalSinceReferenceDate
        var leaf: Int
        if earliestFinish[1] <= startTime {
            // A subtree is eligible if any track in it has finished. Prefer its
            // left branch so reuse always picks the lowest available track.
            leaf = 1
            while leaf < capacity {
                leaf *= 2
                if earliestFinish[leaf] > startTime { leaf += 1 }
            }
        } else {
            if count == capacity { grow() }
            leaf = capacity + count
            count += 1
        }
        earliestFinish[leaf] = finish.timeIntervalSinceReferenceDate
        let track = leaf - capacity
        while leaf > 1 {
            leaf /= 2
            earliestFinish[leaf] = min(earliestFinish[2 * leaf], earliestFinish[2 * leaf + 1])
        }
        return track
    }

    private mutating func grow() {
        let previous = earliestFinish
        let oldCapacity = capacity
        capacity *= 2
        earliestFinish = Array(repeating: .infinity, count: capacity * 2)
        earliestFinish.replaceSubrange(capacity..<(capacity + count), with: previous[oldCapacity...])
        for node in (1..<capacity).reversed() {
            earliestFinish[node] = min(earliestFinish[2 * node], earliestFinish[2 * node + 1])
        }
    }
}

struct InspectorView: View {
    @MainActor static var locateTarget: ((CGPoint) -> Void)?
    @ObservedObject var workspace: Workspace
    var close: (() -> Void)? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                if let request = workspace.request {
                    if close != nil { locateButton(.request(request.id)) }
                    RequestDetails(workspace: workspace, request: request)
                        .id(request.receipt)
                } else if let hit = workspace.selectedRuleHit {
                    Text(hit.rule.name).font(.title2.bold())
                    LabeledContent("Rule", value: hit.rule.metric.title)
                    LabeledContent("Observed", value: (hit.lowerBound ? "≥ " : "") + hit.measured.formatted())
                    LabeledContent("Result", value: hit.outcome.title)
                    LabeledContent("Triggered at", value: hit.at.formatted(date: .abbreviated, time: .standard))
                    LabeledContent("Turn", value: hit.turn).textSelection(.enabled)
                    if let status = workspace.turnStatus(hit.turn, thread: hit.thread) {
                        LabeledContent("Turn status", value: status)
                    }
                    if let detail = hit.detail { Text(detail).foregroundStyle(.secondary) }
                    if workspace.attentionRuleHits.contains(where: { $0.id == hit.id }) {
                        Button("Dismiss from Needs you") { workspace.dismissRuleAttention(hit.id) }
                    }
                } else if let thread = workspace.selectedWorkflowAgent, let session = workspace.sessions[thread] {
                    if workspace.liveTurns[thread] != nil, workspace.runtimeConnected(for: thread) {
                        TimelineView(.periodic(from: .now, by: 1)) { clock in
                            agentDetails(workspace.workflowTiming(for: session, now: clock.date))
                        }
                    } else {
                        agentDetails(workspace.workflowTiming(for: session))
                    }
                } else if let item = workspace.activity {
                    if close != nil, item.started != nil || item.finished != nil {
                        locateButton(.activity(item.id))
                    }
                    activityDetails(item)
                } else if let id = workspace.selectedTurn, let turn = workspace.turns[id] {
                    Text("Turn").font(.title2.bold())
                    LabeledContent("Status", value: workspace.turnStatus(id, thread: turn.thread) ?? turn.status)
                    LabeledContent("Turn ID", value: id).textSelection(.enabled)
                    if let start = turn.started {
                        LabeledContent("Started", value: start.formatted(date: .omitted, time: .standard))
                        if let end = turn.finished, end >= start {
                            LabeledContent("Ended", value: end.formatted(date: .omitted, time: .standard))
                            LabeledContent("Turn time", value: WorkflowAgentTiming.durationLabel(end.timeIntervalSince(start)))
                        }
                    }
                    if workspace.focusedWorkflowTurn != id {
                        let activities = workspace.activities(in: turn.thread).filter { $0.turn == id }
                        activityList("Tool calls", items: activities.filter(\.isToolCall))
                        activityList("Hooks", items: activities.filter { $0.kind == "hookRun" })
                    }
                    if let message = turn.errorMessage, !message.isEmpty {
                        Text(message).font(.callout).textSelection(.enabled)
                    }
                } else {
                    ContentUnavailableView {
                        Label("Inspector", systemImage: "sidebar.right")
                    } description: {
                        Text("Select an activity or request.")
                    }
                }
                if !workspace.workflowSelection.isEmpty {
                    nearbyActivity
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .id(workspace.selectedActivity ?? workspace.selectedRequest ?? workspace.selectedTurn ?? workspace.selectedWorkflowAgent)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let close {
                HStack {
                    Spacer()
                    Button("Close Inspector", systemImage: "xmark", action: close)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.45))
    }

    @ViewBuilder
    private var nearbyActivity: some View {
        let items = workspace.workflowSelection
        let hooks = items.compactMap { entry -> Activity? in
            guard case .activity(let id) = entry, let activity = workspace.workflowActivity(id),
                  activity.kind == "hookRun", !activity.failed else { return nil }
            return activity
        }
        let hookIDs = Set(hooks.map(\.id))
        let remaining = items.filter {
            guard case .activity(let id) = $0 else { return true }
            return !hookIDs.contains(id)
        }
        Divider()
        if !remaining.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Nearby activity").font(.headline)
                ForEach(remaining, id: \.self) { entry in
                    nearbyRow(entry)
                }
            }
        }
        if !hooks.isEmpty {
            DisclosureGroup("Hooks (\(hooks.count))") {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(hooks) { nearbyRow(.activity($0.id)) }
                }.padding(.top, 8)
            }
            .id(workspace.selectedActivity ?? workspace.selectedRequest)
        }
    }

    @ViewBuilder
    private func nearbyRow(_ entry: Workspace.WorkflowSelection) -> some View {
        switch entry {
        case .activity(let id):
            if let item = workspace.workflowActivity(id) {
                workflowActivityLink(item, icon: item.failed ? "exclamationmark.circle" : "scope")
            }
        case .request(let id):
            if let request = workspace.requests[id] {
                Button {
                    workspace.locateWorkflowEntry(entry)
                } label: {
                    detailLink(request.title, at: request.started, icon: "hand.raised")
                }.buttonStyle(.plain)
            }
        }
    }

    private func locateButton(_ entry: Workspace.WorkflowSelection) -> some View {
        Button("Locate in timeline", systemImage: "scope") { workspace.locateWorkflowEntry(entry) }
            .accessibilityIdentifier("workflow-locate")
            .onGeometryChange(for: CGRect.self) {
                Self.locateTarget == nil ? .zero : $0.frame(in: .global)
            } action: { frame in
                if !frame.isEmpty { Self.locateTarget?(CGPoint(x: frame.midX, y: frame.midY)) }
            }
    }

    private func agentDetails(_ timing: WorkflowAgentTiming) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(timing.title)
                    .font(.title2.bold())
                Text(workspace.status(timing.session)).foregroundStyle(.secondary)
                if let parent = timing.session.parent, let session = workspace.sessions[parent] {
                    Button {
                        workspace.showWorkflowAgent(parent)
                    } label: {
                        Label(workspace.workflowAgentTitle(session),
                              systemImage: "arrow.turn.left.up")
                    }
                }
            }
            VStack(spacing: 9) {
                LabeledContent("Turn time", value: WorkflowAgentTiming.durationLabel(timing.elapsed))
                LabeledContent("Tool time", value: WorkflowAgentTiming.durationLabel(timing.toolTime))
                LabeledContent("Approval wait", value: WorkflowAgentTiming.durationLabel(timing.approvalTime))
            }
            .monospacedDigit()
            Text(timing.hasIncompleteTiming
                 ? "Some timestamps are missing. Tool time and approval wait can overlap."
                 : "Tool time and approval wait can overlap.")
                .font(.caption).foregroundStyle(.secondary)
            relatedHandoffs(workspace.workflowHandoffs(in: workspace.root(for: timing.id), involving: [timing.id]))
            if !timing.turns.isEmpty {
                DisclosureGroup("Turns (\(timing.turns.count))") {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(timing.turns.reversed()) { turn in
                            Button {
                                workspace.revealWorkflowTurn(turn)
                            } label: {
                                detailLink(workspace.turnStatus(turn.id, thread: turn.thread) ?? turn.status,
                                           at: turn.started ?? turn.finished, icon: "arrow.up.right")
                            }.buttonStyle(.plain)
                        }
                    }.padding(.top, 8)
                }
            }
            activityList("Tool calls", items: timing.tools)
            if !timing.approvals.isEmpty {
                DisclosureGroup("Approvals (\(timing.approvals.count))") {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(timing.approvals) { request in
                            Button {
                                workspace.revealWorkflowRequest(request)
                            } label: {
                                detailLink(request.title, at: request.started, icon: "hand.raised")
                            }.buttonStyle(.plain)
                        }
                    }.padding(.top, 8)
                }
            }
            activityList("Hooks", items: timing.hooks)
            activityList("Skill reads", items: timing.skillReads)
        }
    }

    @ViewBuilder
    private func relatedHandoffs(_ items: [Activity]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                Text("Related handoffs").font(.headline)
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(items) { item in workflowActivityLink(item, icon: "arrow.triangle.branch") }
                }
            }
        }
    }

    @ViewBuilder
    private func activityList(_ label: String, items: [Activity]) -> some View {
        if !items.isEmpty {
            DisclosureGroup("\(label) (\(items.count))") {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(items.sorted { ($0.timelineDate, $0.id) > ($1.timelineDate, $1.id) }) {
                        workflowActivityLink($0)
                    }
                }.padding(.top, 8)
            }
        }
    }

    private func workflowActivityLink(_ item: Activity, icon: String = "arrow.up.right") -> some View {
        Button {
            workspace.locateWorkflowEntry(.activity(item.id))
        } label: {
            if item.kind == "hookRun" {
                VStack(alignment: .leading, spacing: 3) {
                    detailLink(item.title, at: item.started ?? item.finished, icon: icon, precise: true)
                    let source = item.detail.map { URL(fileURLWithPath: $0).lastPathComponent }
                    let timing = item.reportedDuration.map { WorkflowAgentTiming.durationLabel($0) }
                    let context = [timing, source].compactMap { $0 }.joined(separator: " · ")
                    if !context.isEmpty {
                        Text(context).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            .padding(.leading, 22).help(item.detail ?? context)
                    }
                }.contentShape(Rectangle())
            } else {
                detailLink(item.title, at: item.started ?? item.finished, icon: icon)
            }
        }.buttonStyle(.plain)
    }

    private func detailLink(_ title: String, at date: Date?, icon: String, precise: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundStyle(.blue)
            Text(title).lineLimit(1)
            Spacer(minLength: 2)
            if let date {
                Text(date.formatted(date: .omitted, time: precise ? .standard : .shortened))
                    .monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .contentShape(Rectangle())
        .help(title)
    }

    @ViewBuilder
    private func handoffDetails(_ handoff: AgentHandoff, item: Activity) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Agents").font(.headline)
            HStack(alignment: .firstTextBaseline) {
                Text("From").foregroundStyle(.secondary)
                agentLink(handoff.sender)
            }
            ForEach(handoff.recipients) { recipient in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("To").foregroundStyle(.secondary)
                        agentLink(recipient.thread)
                        Spacer(minLength: 0)
                        if let status = recipient.status {
                            Text(status.capitalized).foregroundStyle(.secondary)
                        }
                    }
                    if let message = recipient.message, !message.isEmpty {
                        Text(message).font(.callout).textSelection(.enabled)
                    }
                }
            }
        }
        relatedHandoffs(workspace.workflowHandoffs(in: workspace.root(for: item.thread),
                                                  involving: Set(handoff.recipients.map(\.thread)))
            .filter { $0.id != item.id })
    }

    @ViewBuilder
    private func agentLink(_ thread: String) -> some View {
        if let session = workspace.sessions[thread] {
            Button(workspace.workflowAgentTitle(session)) {
                workspace.showWorkflowAgent(thread)
            }
            .buttonStyle(.link)
        } else {
            Text(thread).textSelection(.enabled)
        }
    }

    private func activityDetails(_ item: Activity) -> some View {
        let endpointFormat: Date.FormatStyle = item.kind == "hookRun" && (item.reportedDuration ?? 1) < 1
            ? .dateTime.hour().minute().second().secondFraction(.fractional(3))
            : .dateTime.hour().minute().second()
        return VStack(alignment: .leading, spacing: 17) {
            VStack(alignment: .leading, spacing: 6) {
                Text(item.kind == "commandExecution" && item.skillReadPaths == nil ? "Shell command" : item.title)
                    .font(.title2.bold()).textSelection(.enabled)
                if item.kind != "userMessage" {
                    Text(workspace.sessions[item.thread]?.titleForLane ?? "Codex agent")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if item.kind == "userMessage" {
                if let sent = item.started ?? item.finished ?? workspace.turns[item.turn]?.started {
                    LabeledContent("Sent", value: sent.formatted(date: .omitted, time: .standard))
                }
            } else if item.started != nil || item.finished != nil {
                VStack(spacing: 7) {
                    if let start = item.started {
                        LabeledContent("Started", value: start.formatted(endpointFormat))
                    }
                    if let end = item.finished {
                        LabeledContent(item.finishedWithTurn == true ? "Turn ended" : "Ended", value: end.formatted(endpointFormat))
                    }
                }.font(.callout)
            }
            if let status = item.result {
                LabeledContent("Status", value: status == "inProgress" ? "Running" : status.capitalized)
            }
            let observedDuration = item.started.flatMap { start -> TimeInterval? in
                guard item.finishedWithTurn != true else { return nil }
                return item.finished.map { max(0, $0.timeIntervalSince(start)) }
            }
            if let seconds = item.reportedDuration ?? observedDuration, item.kind != "userMessage" {
                LabeledContent("Duration", value: seconds < 1
                    ? "\(Int((seconds * 1000).rounded())) ms"
                    : seconds.formatted(.number.precision(.fractionLength(0...3))) + " s")
            }
            if let exitCode = item.exitCode {
                LabeledContent("Exit code", value: exitCode.formatted())
            }
            if let paths = item.skillReadPaths {
                codeSection("Files read", value: paths.joined(separator: "\n"))
            }
            if item.kind == "hookRun" {
                if let source = item.detail, !source.isEmpty {
                    codeSection("Hook source", value: source)
                }
                if let turn = workspace.turns[item.turn] {
                    Button("View turn") { workspace.revealWorkflowTurn(turn) }
                } else if !item.turn.isEmpty {
                    LabeledContent("Turn ID", value: item.turn).textSelection(.enabled)
                }
            } else if item.kind == "commandExecution" {
                commandDetails(item)
            } else if let value = item.detail, !value.isEmpty {
                InspectorContent(raw: value, markdown: item.kind == "agentMessage" || item.kind == "plan")
            }
            if let handoff = item.delegation, !handoff.recipients.isEmpty {
                handoffDetails(handoff, item: item)
            }
            let requests = workspace.requests.values.filter {
                $0.thread == item.thread && $0.turn == item.turn && $0.item == item.item
            }.sorted { $0.started < $1.started }
            if !requests.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Linked requests").font(.headline)
                    ForEach(requests) { request in
                        Button {
                            workspace.revealWorkflowRequest(request)
                        } label: {
                            detailLink(request.title, at: request.started, icon: "hand.raised")
                        }.buttonStyle(.plain)
                    }
                }
            }
            if let server = item.toolServer, !server.isEmpty {
                LabeledContent("MCP server", value: server)
            }
            if !item.changes.isEmpty {
                Button("View changes") { workspace.pane = .changes }
            }
        }
    }

    @ViewBuilder
    private func commandDetails(_ item: Activity) -> some View {
        if let command = item.command, !command.isEmpty {
            codeSection("Command", value: command)
        }
        if let output = item.commandOutput, !output.isEmpty {
            contentSection("Output", value: output)
        }
        if let saved = item.detail, !saved.isEmpty {
            let prefix = item.title + "\n\n"
            if saved == item.title || saved.hasPrefix(prefix) {
                codeSection("Command", value: item.title)
                if saved.hasPrefix(prefix) {
                    contentSection("Output", value: String(saved.dropFirst(prefix.count)))
                }
            } else {
                contentSection("Command and output", value: saved)
            }
        }
    }

    private func contentSection(_ title: LocalizedStringKey, value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            InspectorContent(raw: value, markdown: false, monospaced: true)
        }
    }

    private func codeSection(_ title: LocalizedStringKey, value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            code(value, wrap: true)
        }
    }
}

struct RequestDetails: View {
    @ObservedObject var workspace: Workspace
    let request: HumanRequest
    @State private var selected: [String: String] = [:]
    @State private var multiple: [String: Set<String>] = [:]
    @State private var custom: [String: String] = [:]
    @State private var elicitationJSON = "{}"
    @State private var showingGuidance = false
    @State private var guidance = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(request.title, systemImage: request.host == nil ? "person.crop.circle.badge.questionmark" : "globe")
                .font(.title2.bold())
            Text(workspace.sessions[request.thread]?.titleForLane ?? "Codex agent")
                .foregroundStyle(.secondary)
            TimelineView(.periodic(from: .now, by: 1)) { time in
                let duration = max(0, (request.finished ?? time.date).timeIntervalSince(request.started))
                let elapsed = Duration.seconds(duration).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated))
                let state = request.finished == nil ? "Waiting " : request.resolvedByServer ? "Resolved after " : "Closed after "
                StatusBadge(title: state + elapsed,
                            tint: request.finished == nil ? .orange : .gray)
            }
            if let turn = request.turn, let status = workspace.turnStatus(turn, thread: request.thread) {
                LabeledContent("Turn status", value: status)
            }
            if let activity = workspace.activity(for: request) {
                Button("Open activity", systemImage: "arrow.up.right") { workspace.revealWorkflowActivity(activity) }
            }
            if request.finished != nil {
                Button("Open Session") { Task { await workspace.select(request.thread) } }
            }
            Divider()
            if let host = request.host {
                LabeledContent("Host") { Text(host).font(.system(.callout, design: .monospaced)).textSelection(.enabled) }
            }
            if request.questions.isEmpty {
                LabeledContent("Scope", value: request.method == "item/permissions/requestApproval" ? "This turn" : "This request")
            }
            if let reason = request.data.string("reason"), !reason.isEmpty {
                Text("Request reason").font(.subheadline).foregroundStyle(.secondary)
                Text(reason).textSelection(.enabled)
            }
            if let details = request.details, !details.isEmpty { InspectorContent(raw: details, markdown: false, monospaced: true) }
            if request.method == "item/fileChange/requestApproval" {
                let changes = workspace.activity(for: request)?.changes ?? []
                if changes.isEmpty {
                    Label("Change details unavailable", systemImage: "doc.badge.ellipsis").foregroundStyle(.secondary)
                }
                ForEach(Array(changes.enumerated()), id: \.offset) { _, change in
                    VStack(alignment: .leading, spacing: 5) {
                        if let path = change.string("path") {
                            Text(path).font(.headline).textSelection(.enabled)
                        }
                        if let diff = change.string("diff"), !diff.isEmpty { code(diff, wrap: true) }
                    }
                }
            }
            if let turn = request.turn {
                let messages = workspace.activities(in: request.thread)
                    .filter { $0.turn == turn && ["userMessage", "plan"].contains($0.kind) }
                    .sorted { $0.timelineDate < $1.timelineDate }
                if !messages.isEmpty {
                    DisclosureGroup("Turn Context") {
                        ForEach(messages) { message in
                            if let detail = message.detail, !detail.isEmpty {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(message.title).font(.caption.bold()).foregroundStyle(.secondary)
                                    Text(EvaluationPrivacy.redact(detail)).textSelection(.enabled)
                                }.padding(.vertical, 5)
                            }
                        }
                    }
                }
            }
            if !request.questions.isEmpty {
                questions
            } else if request.method == "mcpServer/elicitation/request" {
                elicitation
            } else if request.finished == nil {
                approvalButtons
            }
            if workspace.awaitingAcknowledgement.contains(request.id) {
                Label(ClaudeCode.contains(request.thread) ? "Waiting for Claude Code to confirm" : "Waiting for Codex to confirm",
                      systemImage: "clock").font(.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(request.finished == nil && !workspace.canReply(to: request))
        .sheet(isPresented: $showingGuidance) { guidanceSheet }
    }

    private var approvalButtons: some View {
        let decisions = request.approvalDecisions
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                if decisions.contains("decline") || decisions.contains("cancel") {
                    let decline = decisions.contains("decline")
                    Button {
                        workspace.reply(request, result: decline ? request.decision(accept: false) : ["decision": "cancel"])
                    } label: {
                        Text(decline ? "Decline" : "Cancel").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                if decisions.contains("accept") {
                    Button { workspace.reply(request, result: request.decision(accept: true)) } label: {
                        Text(request.method == "item/permissions/requestApproval" ? "Grant for this turn" : "Approve once")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
            if !ClaudeCode.contains(request.thread), decisions.contains("decline"), let turn = request.turn,
               workspace.liveTurns[request.thread] == turn {
                Button("Decline with Guidance…") { showingGuidance = true }
                    .keyboardShortcut(.delete, modifiers: .command)
            }
        }.controlSize(.large)
    }

    private var guidanceSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Decline with Guidance").font(.title2.bold())
            TextField("Guidance for the current turn", text: $guidance, axis: .vertical)
                .lineLimit(3...6).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { showingGuidance = false }.keyboardShortcut(.cancelAction)
                Button("Decline and Send") {
                    let text = guidance
                    Task {
                        if await workspace.decline(request, guidance: text) { showingGuidance = false }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(guidance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          !workspace.canReply(to: request) || workspace.liveTurns[request.thread] != request.turn)
            }
        }.padding(20).frame(width: 430)
    }

    private var questions: some View {
        VStack(alignment: .leading, spacing: 13) {
            ForEach(request.questions, id: \.formattedJSON) { question in
                if let id = question.string("id") {
                    Text(question.string("question") ?? "Question").font(.headline)
                    let options = question.objects("options")
                    if isMultiple(question), !options.isEmpty {
                        ForEach(options, id: \.formattedJSON) { option in
                            if let label = option.string("label") {
                                Toggle(label, isOn: Binding(
                                    get: { multiple[id]?.contains(label) == true },
                                    set: { enabled in
                                        if enabled { multiple[id, default: []].insert(label) }
                                        else { multiple[id]?.remove(label) }
                                    }
                                )).toggleStyle(.checkbox)
                            }
                        }
                    } else if !options.isEmpty {
                        Picker("Answer", selection: Binding(
                            get: { selected[id] ?? "" }, set: { selected[id] = $0 }
                        )) {
                            Text("Select an option").tag("")
                            ForEach(options, id: \.formattedJSON) { option in
                                if let label = option.string("label") {
                                    Text(label).tag(label)
                                }
                            }
                            if question["isOther"] as? Bool == true { Text("Other").tag("__custom__") }
                        }.labelsHidden()
                        if let description = options.first(where: { $0.string("label") == selected[id] })?.string("description") {
                            Text(description).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    if options.isEmpty || selected[id] == "__custom__" {
                        let binding = Binding(get: { custom[id] ?? "" }, set: { custom[id] = $0 })
                        if question["isSecret"] as? Bool == true {
                            SecureField("Your answer", text: binding).textFieldStyle(.roundedBorder)
                        } else {
                            TextField("Your answer", text: binding).textFieldStyle(.roundedBorder)
                        }
                    }
                }
            }
            if request.finished == nil {
                Button("Send answer") { workspace.reply(request, result: request.response(selections: answers)) }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(answers.count != request.questions.count)
            }
        }.disabled(request.finished != nil)
    }

    private func isMultiple(_ question: JSONObject) -> Bool {
        ClaudeCode.contains(request.thread) && question["multiSelect"] as? Bool == true
    }

    private var answers: [String: [String]] {
        var result: [String: [String]] = [:]
        for question in request.questions {
            guard let id = question.string("id") else { continue }
            let options = question.objects("options")
            if isMultiple(question), !options.isEmpty {
                let values = options.compactMap { $0.string("label") }.filter { multiple[id]?.contains($0) == true }
                if !values.isEmpty { result[id] = values }
            } else {
                let value = selected[id] == "__custom__" || options.isEmpty ? custom[id] : selected[id]
                if let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result[id] = [value] }
            }
        }
        return result
    }

    private var elicitation: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let message = request.data.string("message") { Text(message).textSelection(.enabled) }
            if let address = request.data.string("url"), let url = URL(string: address),
               ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                Link("Open request", destination: url)
                Text(address).font(.caption).textSelection(.enabled)
            } else if let schema = request.data.object("requestedSchema") {
                InspectorContent(raw: schema.formattedJSON, markdown: false, monospaced: true)
                TextField("Form response (JSON)", text: $elicitationJSON).textFieldStyle(.roundedBorder)
            }
            if request.finished == nil {
                HStack {
                    Button("Decline") { workspace.reply(request, result: request.decision(accept: false)) }
                    Button("Submit") {
                        let content = (try? JSONSerialization.jsonObject(with: Data(elicitationJSON.utf8))) as? JSONObject
                        workspace.reply(request, result: ["action": "accept", "content": request.data.string("url") != nil ? NSNull() : content as Any])
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(request.data.string("url") == nil &&
                              ((try? JSONSerialization.jsonObject(with: Data(elicitationJSON.utf8))) as? JSONObject) == nil)
                }
            }
        }
    }
}


struct WorkflowOverviewLabel: Hashable {
    let singular: String
    let plural: String

    init(_ singular: String, plural: String) {
        self.singular = singular
        self.plural = plural
    }

    static func commandLabel(_ command: String) -> String {
        let line = command.split(whereSeparator: \.isNewline).first.map(String.init) ?? command
        let words = line.split(separator: " ", maxSplits: 2)
        guard words.count == 3 else { return line }
        let shell = words[0].split(separator: "/").last ?? words[0]
        if ["sh", "bash", "zsh", "fish"].contains(shell), ["-c", "-lc", "-ic"].contains(words[1]) {
            return String(words[2].drop(while: { $0 == "'" || $0 == "\"" }))
        }
        return line
    }

    static func executable(in command: String) -> String? {
        guard let token = commandLabel(command).split(whereSeparator: \.isWhitespace).first,
              !token.contains(where: { "=$<>|&;".contains($0) }),
              let executable = token.split(separator: "/").last?
            .trimmingCharacters(in: CharacterSet(charactersIn: "'\"")),
              !executable.isEmpty, executable.count <= 32,
              executable.allSatisfy({ $0.isLetter || $0.isNumber || ".-_".contains($0) }) else { return nil }
        return executable
    }

    static func summarize(_ labels: [Self]) -> String {
        var groups: [(label: Self, count: Int)] = []
        for label in labels {
            if let last = groups.indices.last, groups[last].label == label {
                groups[last].count += 1
            } else {
                groups.append((label, 1))
            }
        }
        if groups.count <= 3 {
            return groups.map(format).joined(separator: " → ")
        }
        var totals: [Self: Int] = [:]
        for (label, count) in groups { totals[label, default: 0] += count }
        var seen: Set<Self> = []
        let outcomes = groups.filter { $0.label.singular == "Final reply" || $0.label.singular == "Command failed" }
        return (outcomes + groups).compactMap { group -> String? in
            guard seen.insert(group.label).inserted else { return nil }
            return format((group.label, totals[group.label, default: 1]))
        }.joined(separator: " · ")
    }

    private static func format(_ group: (label: Self, count: Int)) -> String {
        group.count == 1 ? group.label.singular : "\(group.count.formatted()) \(group.label.plural)"
    }
}

private struct WorkflowTurnPanel: View {
    @ObservedObject var workspace: Workspace
    let detail: WorkflowTurnDetail
    let colors: [WorkflowCategory: Color]
    @State private var selectedHooks: Date?
    @State private var hookWindow: Date?
    @State private var graphWidth: CGFloat = 520

    private struct Mark: Identifiable {
        let id: String
        let start: Date
        let end: Date
        let tint: Color
        let label: String
        var badge: String? = nil
        var members: Set<String> = []
        let action: () -> Void
    }

    private var format: Date.FormatStyle { .dateTime.hour().minute().second() }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Selected turn").font(.headline)
                    if let interval = detail.interval {
                        Text(interval.start.formatted(format) + " – " + interval.end.formatted(format))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if hookWindow != nil {
                    Button("Show whole turn") { hookWindow = nil }
                }
                Button("Close selected turn", systemImage: "xmark") { workspace.closeWorkflowTurn() }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            .padding(12)
            Divider()
            if let interval = detail.interval, interval.duration > 0 {
                let viewport = hookWindow.map { DateInterval(start: $0, duration: 1) } ?? interval
                VStack(spacing: 0) {
                    HStack {
                        Spacer().frame(width: 103)
                        ruler(viewport)
                    }.padding(.trailing, 10)
                    if !detail.tools.isEmpty {
                        lane("Tool calls", marks: detail.tools.compactMap { mark($0) }, viewport: viewport)
                    }
                    if !detail.handoffs.isEmpty {
                        lane("Handoffs", marks: detail.handoffs.compactMap { mark($0) }, viewport: viewport)
                    }
                    if !detail.requests.isEmpty {
                        lane("Requests", marks: detail.requests.map { request in
                            Mark(id: request.id, start: request.started, end: request.finished ?? request.started,
                                tint: colors[.requests, default: .orange], label: request.title) {
                                workspace.selectWorkflowRequest(request)
                            }
                        }, viewport: viewport)
                    }
                    if !detail.hooks.isEmpty {
                        lane("Hooks", marks: hookMarks, viewport: viewport)
                    }
                }
                if let selectedHooks { hookDetails(selectedHooks) }
            } else {
                Text("Turn timing unavailable").font(.callout).foregroundStyle(.secondary).padding(12)
            }
            untimedEvents
            Divider()
            turnSummary.padding(12)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { graphWidth = max(1, $0 - 113) }
        .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.quaternary) }
        .padding(.bottom, 8)
    }

    private func mark(_ activity: Activity) -> Mark? {
        let interval = activity.workflowToolInterval(liveEnd: detail.turn.finished == nil ? detail.interval?.end : nil)
        guard let start = interval?.start ?? activity.started ?? activity.finished else { return nil }
        let end = interval?.end ?? (activity.finishedWithTurn == true ? start : activity.finished ?? start)
        let category = WorkflowCategory(kind: activity.kind, isGuardian: false)
        return Mark(id: activity.id, start: start, end: max(start, end),
                    tint: activity.failed || (activity.exitCode ?? 0) != 0 ? .red : colors[category, default: category.defaultColor],
                    label: eventTitle(activity)) { workspace.select(activity) }
    }

    private var hookGroups: [(key: Date, value: [Activity])] {
        Dictionary(grouping: detail.hooks.filter { $0.started != nil }) {
            Date(timeIntervalSince1970: floor($0.started?.timeIntervalSince1970 ?? 0))
        }.sorted { $0.key < $1.key }
    }

    private var hookMarks: [Mark] {
        hookGroups.map { group in
            let label = group.value.count == 1 ? eventTitle(group.value[0]) : "\(group.value.count) hooks"
            return Mark(id: group.value[0].id, start: group.key, end: group.key,
                        tint: group.value.contains(where: \.failed) ? .red : colors[.hooks, default: .orange], label: label,
                        badge: group.value.count == 1 ? nil : group.value.count.formatted(),
                        members: Set(group.value.map(\.id))) {
                if group.value.count == 1 {
                    workspace.select(group.value[0])
                    selectedHooks = nil
                } else {
                    selectedHooks = group.key
                }
            }
        }
    }

    private func hookDetails(_ second: Date) -> some View {
        let hooks = hookGroups.first { $0.key == second }?.value ?? []
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("\(hooks.count) hooks · \(second.formatted(format))").font(.subheadline.weight(.semibold))
                Spacer()
                if hookWindow != second {
                    Button("Zoom to second") { hookWindow = second }
                }
                Button("Close hook group", systemImage: "xmark") { selectedHooks = nil }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            Text("Order within this second is unavailable.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(hooks) { hook in
                evidenceLink(hook, title: eventTitle(hook) + " · " + WorkflowAgentTiming.durationLabel(hook.reportedDuration),
                             icon: "bolt.horizontal.circle")
            }
        }
        .padding(12)
        .overlay(alignment: .top) { Divider() }
    }

    private func ruler(_ interval: DateInterval) -> some View {
        Canvas { context, size in
            for tick in 0...4 {
                let fraction = Double(tick) / 4
                let point = interval.start.addingTimeInterval(interval.duration * fraction)
                let x = size.width * fraction
                let style: Date.FormatStyle = interval.duration <= 2
                    ? format.secondFraction(.fractional(3)) : format
                let resolved = context.resolve(Text(point.formatted(style)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary))
                let half = resolved.measure(in: CGSize(width: 144, height: 20)).width / 2
                context.draw(resolved, at: CGPoint(x: min(max(x, half), max(half, size.width - half)),
                                                   y: size.height / 2), anchor: .center)
            }
        }
        .accessibilityHidden(true).frame(height: 21)
    }

    private struct Placed: Identifiable {
        let mark: Mark
        let x: CGFloat
        let width: CGFloat
        let slot: Int
        var id: String { mark.id }
    }

    private func lane(_ title: String, marks: [Mark], viewport: DateInterval) -> some View {
        func x(_ date: Date) -> CGFloat {
            graphWidth * min(1, max(0, date.timeIntervalSince(viewport.start) / viewport.duration))
        }
        var tracks = WorkflowTracks()
        let placed = marks.filter { $0.start <= viewport.end && $0.end >= viewport.start }
            .sorted { ($0.start, $0.id) < ($1.start, $1.id) }.map { mark in
                let start = x(mark.start)
                let minimumWidth: CGFloat = mark.badge == nil ? 7 : 21
                let width = min(graphWidth, max(minimumWidth, x(mark.end) - start))
                let leading = min(start, max(0, graphWidth - width))
                let left = Date(timeIntervalSinceReferenceDate: Double(leading))
                let right = left.addingTimeInterval(Double(width) + 2)
                let slot = tracks.assign(start: left, finish: right)
                return Placed(mark: mark, x: leading, width: width, slot: slot)
            }
        let height = CGFloat(max(1, tracks.count)) * 14 + 8
        return HStack(spacing: 0) {
            Text(title).font(.caption.weight(.semibold)).padding(.leading, 12)
                .frame(width: 103, alignment: .leading)
            ZStack(alignment: .topLeading) {
                ForEach(placed) { entry in
                    plotMark(entry)
                }
            }
            .frame(width: graphWidth, height: height, alignment: .topLeading)
        }
        .overlay(alignment: .top) { Divider() }
    }

    private func plotMark(_ entry: Placed) -> some View {
        let selected = workspace.selectedActivity.map { $0 == entry.id || entry.mark.members.contains($0) } == true
            || workspace.selectedRequest == entry.id
        return Button(action: entry.mark.action) {
            RoundedRectangle(cornerRadius: 2).fill(entry.mark.tint.opacity(0.84))
                .overlay {
                    if let badge = entry.mark.badge {
                        Text(badge).font(.system(size: 8, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.black)
                    }
                }
                .overlay {
                    if selected { RoundedRectangle(cornerRadius: 2).strokeBorder(Color.primary, lineWidth: 1) }
                }
        }
        .buttonStyle(.plain)
        .frame(width: entry.width, height: 10)
        .offset(x: entry.x, y: 4 + CGFloat(entry.slot) * 14)
        .help(entry.mark.label).accessibilityLabel(entry.mark.label)
    }

    @ViewBuilder
    private var untimedEvents: some View {
        let items = (detail.tools + detail.handoffs + detail.hooks).filter { $0.started == nil && $0.finished == nil }
        if !items.isEmpty {
            DisclosureGroup("Time not recorded (\(items.count))") {
                ForEach(items) { evidenceLink($0, title: eventTitle($0), icon: "clock.badge.questionmark") }
            }.padding(12)
        }
    }

    private var timeBreakdown: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Time breakdown").font(.subheadline.weight(.semibold))
            if let elapsed = detail.interval?.duration, elapsed > 0, let recorded = detail.recordedToolTime {
                GeometryReader { geometry in
                    Capsule().fill(.quaternary)
                        .overlay(alignment: .leading) {
                            Capsule().fill(.teal).frame(width: geometry.size.width * min(1, recorded / elapsed))
                        }
                }.frame(height: 8).accessibilityHidden(true)
                LabeledContent("Recorded tools", value: WorkflowAgentTiming.durationLabel(recorded))
                LabeledContent("Outside tool calls", value: WorkflowAgentTiming.durationLabel(max(0, elapsed - recorded)))
                if detail.timedTools < detail.tools.count {
                    Text("\(detail.timedTools) of \(detail.tools.count) calls timed").foregroundStyle(.secondary)
                }
            } else {
                Text("Tool timing unavailable").foregroundStyle(.secondary)
            }
            if let longest = detail.longestCalls.first {
                evidenceLink(longest.activity,
                             title: "Longest: " + eventTitle(longest.activity) + " · " + WorkflowAgentTiming.durationLabel(longest.duration),
                             icon: "clock")
                if detail.longestCalls.count > 1 {
                    DisclosureGroup("Other timed calls") {
                        ForEach(detail.longestCalls.dropFirst(), id: \.activity.id) { call in
                            evidenceLink(call.activity, title: eventTitle(call.activity) + " · " +
                                         WorkflowAgentTiming.durationLabel(call.duration), icon: "terminal")
                        }
                    }
                }
            }
        }.font(.caption)
    }

    @ViewBuilder
    private var turnSummary: some View {
        if graphWidth >= 400 {
            HStack(alignment: .top, spacing: 14) {
                timeBreakdown.frame(maxWidth: .infinity, alignment: .leading)
                Divider()
                requestToResult.frame(maxWidth: .infinity, alignment: .leading)
            }.fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                timeBreakdown
                Divider()
                requestToResult
            }
        }
    }

    private var requestToResult: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Request to result").font(.subheadline.weight(.semibold))
            message(detail.prompt, label: "Request")
            message(detail.reply, label: "Final reply")
            ForEach(detail.evidence) { entry in
                evidenceLink(entry.activity, title: entry.title, icon: "checkmark.circle")
            }
        }.font(.caption)
    }

    @ViewBuilder
    private func message(_ item: Activity?, label: String) -> some View {
        if let item, let text = item.detail, !text.isEmpty {
            Button {
                workspace.select(item)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(label).foregroundStyle(.secondary)
                    let summary = InspectorDocument.preview(text)
                    let markdown = try? AttributedString(markdown: summary, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
                    Text(markdown ?? AttributedString(summary)).lineLimit(2).multilineTextAlignment(.leading)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain).help("Open " + label.lowercased())
        } else {
            Text(label + " unavailable").foregroundStyle(.secondary)
        }
    }

    private func evidenceLink(_ item: Activity, title: String, icon: String) -> some View {
        Button {
            workspace.select(item)
        } label: {
            Label(title, systemImage: icon).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(.blue)
        }.buttonStyle(.plain).help(title)
    }

    private func eventTitle(_ item: Activity) -> String {
        if let command = item.command, item.title == command {
            return WorkflowOverviewLabel.executable(in: command).map { "Run " + $0 } ?? "Shell command"
        }
        return item.title
    }
}

private struct WorkflowLiveActivity: View {
    @ObservedObject var workspace: Workspace
    let root: String
    let colors: [WorkflowCategory: Color]
    @State private var started = Date.now

    private struct Entry: Identifiable {
        let id: String
        let date: Date
        let title: String
        let category: WorkflowCategory
        let failed: Bool
        let action: () -> Void
    }

    private var entries: [Entry] {
        let sessions = workspace.lanes(root).map(\.session)
        let byThread = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
        let activities = sessions.flatMap { session in
            workspace.activities(in: session.id).compactMap { item -> Entry? in
                guard let date = item.finished ?? item.started, date >= started,
                      item.kind != "hookRun" || item.failed else { return nil }
                let category = WorkflowCategory(item: item, session: session)
                let text = item.command.flatMap(WorkflowOverviewLabel.executable).map { "Run " + $0 }
                    ?? item.detail.flatMap { detail in
                        item.kind == "agentMessage" || item.kind == "userMessage"
                            ? detail.split(whereSeparator: \.isNewline).first.map(String.init) : nil
                    } ?? item.title
                let failed = item.failed || (item.exitCode ?? 0) != 0
                let state = failed ? " · Failed" : item.isRunning ? " · Running" : ""
                return Entry(id: item.id, date: date, title: session.titleForLane + " · " + text + state,
                             category: category, failed: failed) { workspace.select(item) }
            }
        }
        let requests = workspace.requests.values.compactMap { request -> Entry? in
            let date = request.finished ?? request.started
            guard let session = byThread[request.thread], date >= started else { return nil }
            let state = request.finished == nil ? request.waitLabel : request.resolvedByServer ? "Resolved" : "Closed"
            return Entry(id: request.id, date: date, title: session.titleForLane + " · " + state + " · " + request.title,
                         category: .requests, failed: false) { workspace.selectWorkflowRequest(request) }
        }
        return (activities + requests).sorted { ($0.date, $0.id) < ($1.date, $1.id) }
    }

    var body: some View {
        let entries = entries
        VStack(alignment: .leading, spacing: 5) {
            Label("Live activity", systemImage: "dot.radiowaves.left.and.right").font(.caption.weight(.semibold))
            if entries.isEmpty {
                Text("Waiting for activity").font(.caption).foregroundStyle(.secondary)
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(entries) { entry in
                                Button(action: entry.action) {
                                    HStack(spacing: 9) {
                                        Text(entry.date, format: .dateTime.hour().minute().second())
                                            .monospacedDigit().foregroundStyle(.secondary)
                                        Image(systemName: entry.category.icon)
                                            .foregroundStyle(entry.failed ? .red : colors[entry.category, default: entry.category.defaultColor])
                                        Text(entry.title).lineLimit(1)
                                        Spacer(minLength: 0)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain).id(entry.id)
                            }
                        }
                    }
                    .onChange(of: entries.last?.id, initial: true) {
                        if let id = entries.last?.id { scroll.scrollTo(id, anchor: .bottom) }
                    }
                    .frame(height: min(92, CGFloat(entries.count) * 20))
                }
            }
        }
        .font(.caption)
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityIdentifier("workflow-live-activity")
    }
}

enum InspectorDocument {
    indirect enum Node {
        case fields([Field])
        case list([Node])
        case value(String)
    }
    struct Field: Identifiable {
        let id: String
        let label: String
        let node: Node
    }
    enum Section {
        case text(String)
        case data(Node)
    }

    static func sections(_ original: String) -> [Section]? {
        if let value = decode(original) { return [.data(value)] }
        let lines = original.split(separator: "\n", omittingEmptySubsequences: false)
        let values = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map { decode(String($0)) }
        if !values.isEmpty, values.allSatisfy({ $0 != nil }) { return values.compactMap { $0.map(Section.data) } }

        let fenced = /(?ms)^\x60\x60\x60(?:[Jj][Ss][Oo][Nn])?[ \t]*\r?\n(.*?)^\x60\x60\x60[ \t]*$/
        var parts: [Section] = []
        var cursor = original.startIndex
        for match in original.matches(of: fenced) {
            guard let node = decode(String(match.1)) else { continue }
            if cursor < match.range.lowerBound { parts.append(.text(String(original[cursor..<match.range.lowerBound]))) }
            parts.append(.data(node))
            cursor = match.range.upperBound
        }
        if !parts.isEmpty {
            if cursor < original.endIndex { parts.append(.text(String(original[cursor...]))) }
            return parts
        }

        let blocks = original.components(separatedBy: "\n\n")
        let mapped = blocks.map { block in decode(block).map(Section.data) ?? .text(block) }
        return mapped.contains { if case .data = $0 { true } else { false } } ? mapped : nil
    }

    private static func decode(_ text: String) -> Node? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let wrapper = trimmed.wholeMatch(of: /(?s)<([a-zA-Z_][a-zA-Z0-9_:-]*)>\s*(.*?)\s*<\/([a-zA-Z_][a-zA-Z0-9_:-]*)>/),
           wrapper.1 == wrapper.3 {
            return decode(String(wrapper.2))
        }
        guard trimmed.hasPrefix("{") || trimmed.hasPrefix("["),
              let value = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) else { return nil }
        return node(value)
    }

    private static func node(_ value: Any) -> Node {
        if let object = value as? [String: Any] {
            let primary = ["risk_level", "user_authorization", "outcome", "rationale"]
            let keys = primary.filter { object[$0] != nil } + object.keys.filter { !primary.contains($0) }.sorted()
            return .fields(keys.compactMap { key in
                guard let value = object[key] else { return nil }
                let normalized: Any
                if primary.dropLast().contains(key), let string = value as? String {
                    normalized = label(string)
                } else {
                    normalized = value
                }
                return Field(id: key, label: key == "risk_level" ? "Risk" : label(key), node: node(normalized))
            })
        }
        if let list = value as? [Any] { return .list(list.map(node)) }
        if let value = value as? String { return decode(value) ?? .value(value) }
        if value is NSNull { return .value("—") }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .value(number.boolValue ? "Yes" : "No") }
            return .value(number.stringValue)
        }
        return .value(String(describing: value))
    }

    static func preview(_ raw: String) -> String {
        guard let sections = sections(raw) else { return raw }
        let parts = sections.compactMap { section -> String? in
            switch section {
            case .text(let text): text.trimmingCharacters(in: .whitespacesAndNewlines)
            case .data(let value): preview(value)
            }
        }.filter { !$0.isEmpty }
        return parts.isEmpty ? "No fields" : parts.joined(separator: " · ")
    }

    private static func preview(_ node: Node) -> String? {
        switch node {
        case .value(let text): return text == "—" ? nil : text
        case .list(let entries): return entries.lazy.compactMap(preview).first
        case .fields(let fields):
            func value(_ id: String) -> String? {
                fields.first { $0.id == id }.flatMap { preview($0.node) }
            }
            if let outcome = value("outcome") {
                return [outcome, value("rationale")].compactMap { $0 }.joined(separator: " · ")
            }
            if let answer = value("answer") { return answer }
            let values = fields.lazy.compactMap { field in
                preview(field.node).map { field.label + " · " + $0 }
            }
            return Array(values.prefix(2)).joined(separator: " · ")
        }
    }

    static func label(_ key: String) -> String {
        let value = key.replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: "[_-]+", with: " ", options: .regularExpression)
        let words = value.split(separator: " ").map { word in
            word == word.uppercased() ? String(word) : word.lowercased()
        }.joined(separator: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}

private struct InspectorContent: View {
    let raw: String
    let markdown: Bool
    var monospaced = false

    var body: some View {
        if let sections = InspectorDocument.sections(raw) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(sections.indices, id: \.self) { index in
                    switch sections[index] {
                    case .data(let node): InspectorFields(node: node)
                    case .text(let text):
                        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { plain(text) }
                    }
                }
                DisclosureGroup("Raw output") {
                    code(raw, wrap: true).padding(.top, 6)
                }.font(.caption)
            }
        } else {
            plain(raw)
        }
    }

    @ViewBuilder
    private func plain(_ text: String) -> some View {
        if markdown {
            let attributed = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            Text(attributed ?? AttributedString(text)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        } else if monospaced {
            code(text, wrap: true)
        } else {
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct InspectorFields: View {
    let node: InspectorDocument.Node

    var body: some View {
        switch node {
        case .fields(let fields):
            if fields.isEmpty {
                Text("Empty object").foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(fields) { field in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(field.label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            InspectorFields(node: field.node)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        case .list(let nodes):
            if nodes.isEmpty {
                Text("No entries").foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(nodes.indices, id: \.self) { index in
                        HStack(alignment: .top, spacing: 8) {
                            Text((index + 1).formatted()).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            InspectorFields(node: nodes[index])
                        }
                    }
                }
            }
        case .value(let text):
            Text(text).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}
