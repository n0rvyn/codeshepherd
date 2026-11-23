import AppKit
import SwiftUI

struct WorkflowView: View {
    @MainActor static var measurement: ((Measurement) -> Void)?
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
    @State private var showingActivityDetails = false
    @State private var plotClockStart = Date.now
    @State private var plotWidth: CGFloat = 1_400
    @AppStorage(WorkflowPalette.key) private var colorData = Data()
    @GestureState private var pinch: MagnifyGesture.Value?
    private let labelWidth: CGFloat = 142
    private let axisCount = 3

    var body: some View {
        let layout = layoutCache.layout(workspace: workspace, root: root, build: buildLayout)
        if !layout.hasItems && layout.waits.isEmpty && layout.lanes.allSatisfy({ $0.turns.isEmpty }) {
            ContentUnavailableView("No activity yet", systemImage: "point.3.connected.trianglepath.dotted")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let colors = WorkflowPalette.colors(from: colorData)
            let lanes = hidden.isEmpty ? layout.lanes : layout.lanes.filter {
                !$0.categories.subtracting(hidden).isEmpty
            }
            let tickStart = Date.now
            VStack(spacing: 0) {
                filters(colors)
                Divider()
                if lanes.isEmpty {
                    ContentUnavailableView {
                        Label("No matching activity", systemImage: "line.3.horizontal.decrease")
                    } actions: {
                        Button("Show All") { hidden.removeAll() }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    timeline(layout, lanes: lanes, colors: colors, tickStart: tickStart)
                }
            }
            .onChange(of: root) { zoom = nil }
        }
    }

    private func filters(_ colors: [WorkflowCategory: Color]) -> some View {
        WorkflowFilters(colors: colors, hidden: hidden) { category, visible in
            if visible { hidden.remove(category) } else { hidden.insert(category) }
            Self.measurement?(.filter(hidden))
        }
    }

    private func timeline(_ layout: Layout, lanes: [Lane], colors: [WorkflowCategory: Color], tickStart: Date) -> some View {
        let live = layout.hasLiveActivity && workspace.runtimeConnected(for: root)
        let plotInterval = live
            ? WorkflowZoom.plotRefreshInterval(duration: visibleRange(domain(layout.earliest, end: tickStart)).duration,
                                               width: plotWidth)
            : 1
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if live {
                        TimelineView(.periodic(from: tickStart, by: 1)) { clock in
                            axis(domain: domain(layout.earliest, end: clock.date), live: true)
                        }
                    } else {
                        let end = layout.last ?? .now
                        axis(domain: domain(layout.earliest, end: end), live: false)
                    }
                    Divider()
                    ForEach(lanes) { lane in
                        Group {
                            if live {
                                TimelineView(.periodic(from: plotClockStart, by: plotInterval)) { clock in
                                    let end = max(clock.date, layout.last ?? clock.date)
                                    row(lane, domain: domain(layout.earliest, end: end), live: true, colors: colors)
                                }
                            } else {
                                let end = layout.last ?? .now
                                row(lane, domain: domain(layout.earliest, end: end), live: false, colors: colors)
                            }
                        }
                        Divider()
                    }
                }
                .onGeometryChange(for: CGFloat.self) { proxy in
                    live ? proxy.size.width : 0
                } action: { width in
                    if width > 0 { plotWidth = max(1, width - labelWidth) }
                }
                .background {
                    if zoom != nil {
                        WorkflowPanSurface { delta, width in
                            guard let zoom, pinch == nil else { return false }
                            let end = live ? .now : layout.last ?? .now
                            let fullRange = domain(layout.earliest, end: end)
                            let range = WorkflowZoom.pan(zoom, within: fullRange, delta: delta, width: width)
                            if range != zoom { self.zoom = range == fullRange ? nil : range }
                            return true
                        }
                        .padding(.leading, labelWidth)
                        .allowsHitTesting(false)
                    }
                }
                eventList(layout, colors: colors)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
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
            let layout = spans(items, requests: waits, session: lane.session)
            return Lane(session: lane.session, depth: lane.depth, items: items, requests: waits,
                        turns: laneTurns, spans: layout.spans, trackCount: layout.trackCount)
        }
        if !userMessages.isEmpty, let session = lanes.first?.session {
            let isGuardian = WorkflowCategory.isGuardian(session)
            let items = userMessages.map { Entry(item: $0, isGuardian: isGuardian) }
            let layout = spans(items, requests: [], session: session)
            lanes.insert(Lane(session: session, depth: 0, items: items, requests: [], turns: [],
                              spans: layout.spans, trackCount: layout.trackCount, isUser: true), at: 0)
        }
        let waits = lanes.flatMap(\.requests).sorted { $0.started > $1.started }
        return Layout(lanes: lanes, waits: waits, earliest: firstStart ?? firstFinish, last: last)
    }

    @MainActor private final class Layout {
        let lanes: [Lane]
        let waits: [HumanRequest]
        let earliest: Date?
        let last: Date?
        let hasLiveActivity: Bool

        var hasItems: Bool { lanes.contains { !$0.items.isEmpty } }
        lazy var detailItems = WorkflowView.orderByTime(lanes.flatMap(\.items), date: { $0.item.timelineDate }, by: >)

        init(lanes: [Lane], waits: [HumanRequest], earliest: Date?, last: Date?) {
            self.lanes = lanes
            self.waits = waits
            self.earliest = earliest
            self.last = last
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
                // Keep details ordering inside the measured layout rebuild even when the disclosure is closed.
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
        let trackCount: Int
        var isUser = false
        var categories: Set<WorkflowCategory> {
            let categories = Set(items.map(\.category))
            return requests.isEmpty ? categories : categories.union([.requests])
        }
        var id: String { isUser ? "user/" + session.id : session.id }
        var title: String { isUser ? "Your messages" : session.titleForLane }
    }

    private struct Entry: Identifiable {
        let item: Activity
        let category: WorkflowCategory
        var id: String { item.id }

        init(item: Activity, isGuardian: Bool) {
            self.item = item
            category = WorkflowCategory(kind: item.kind, isGuardian: isGuardian)
        }
    }

    private func domain(_ earliest: Date?, end: Date) -> DateInterval {
        DateInterval(start: min(earliest ?? end, end.addingTimeInterval(-12)), end: end)
    }

    private func visibleRange(_ domain: DateInterval) -> DateInterval {
        let current = zoom ?? domain
        if let pinch {
            return WorkflowZoom.magnify(current, within: domain, by: pinch.magnification, anchor: pinch.startAnchor.x)
        }
        return WorkflowZoom.magnify(current, within: domain, by: 1, anchor: 0.5)
    }

    private func zoomGesture(_ domain: DateInterval) -> some Gesture {
        MagnifyGesture()
            .updating($pinch) { value, state, _ in state = value }
            .onEnded { value in
                let range = WorkflowZoom.magnify(zoom ?? domain, within: domain,
                                                 by: value.magnification, anchor: value.startAnchor.x)
                zoom = range == domain ? nil : range
                Self.measurement?(.zoom(zoom))
            }
    }

    private func axis(domain: DateInterval, live: Bool) -> some View {
        let range = visibleRange(domain)
        let start = range.start
        let end = range.end
        let format: Date.FormatStyle = range.duration < 1 ? .dateTime.hour().minute().second().secondFraction(.fractional(3))
            : range.duration < 120 ? .dateTime.hour().minute().second() : .dateTime.hour().minute()
        return HStack(spacing: 0) {
            Spacer().frame(width: labelWidth)
            HStack {
                ForEach(0...axisCount, id: \.self) { index in
                    if index != 0 { Spacer(minLength: 0) }
                    let point = start.addingTimeInterval(end.timeIntervalSince(start) * Double(index) / Double(axisCount))
                    if index == axisCount && live && end == domain.end {
                        Text("Now")
                    } else {
                        Text(point, format: format)
                    }
                }
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .contentShape(Rectangle())
                .simultaneousGesture(zoomGesture(domain))
        }.padding(.bottom, 10)
    }

    private func row(_ lane: Lane, domain: DateInterval, live: Bool, colors: [WorkflowCategory: Color]) -> AnyView {
        let range = visibleRange(domain)
        let start = range.start
        let end = range.end
        let session = lane.session
        let trackCount = lane.trackCount
        let rowHeight = max(73, CGFloat(trackCount) * 24 + 20)
        return AnyView(HStack(spacing: 0) {
            HStack(spacing: 7) {
                if lane.depth > 0 {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.caption2).foregroundStyle(.tertiary)
                        .padding(.leading, CGFloat(lane.depth - 1) * 7)
                }
                Image(systemName: lane.isUser ? "person" : lane.depth == 0 ? "cpu" : "square.3.layers.3d")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(lane.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if !lane.isUser { Text(workspace.status(session)).font(.caption2).foregroundStyle(.secondary) }
                }
            }
            .frame(width: labelWidth, alignment: .leading)
            .help(lane.title)
            GeometryReader { geometry in
                let width = max(0, geometry.size.width - 1)
                let trackOrigin = (rowHeight - CGFloat(trackCount * 24)) / 2
                let marks = lane.spans.prefix { $0.start <= end }.compactMap { span -> Mark? in
                    guard !hidden.contains(span.category), (span.finish ?? domain.end) >= start else { return nil }
                    let left = min(x(span.start, from: start, to: end, width: width), max(0, width - 3))
                    let right = x(span.finish ?? domain.end, from: start, to: end, width: width)
                    return Mark(span: span, rect: CGRect(x: left, y: trackOrigin + CGFloat(span.track * 24),
                        width: min(max(1, width - left), max(3, right - left)), height: 20))
                }
                let compact = marks.filter { $0.rect.width <= 32 }
                let controls = marks.filter { $0.rect.width > 32 }
                let _ = locateInteractionTarget(in: compact, geometry: geometry)
                ZStack(alignment: .topLeading) {
                    Canvas { context, _ in
                        for index in 0...axisCount {
                            let x = width * CGFloat(index) / CGFloat(axisCount)
                            let grid = CGRect(x: x, y: 0, width: 1, height: rowHeight)
                            context.fill(Path(grid), with: .color(.secondary.opacity(index == axisCount ? 0.43 : 0.18)))
                        }
                        for turn in lane.turns where hidden.isEmpty {
                            guard let began = turn.started,
                                  let finish = turn.finished ?? (workspace.liveTurns[session.id] == turn.id ? domain.end : nil),
                                  began <= end, finish >= start else { continue }
                            let left = x(began, from: start, to: end, width: width)
                            let right = x(finish, from: start, to: end, width: width)
                            let color: Color = turn.status == "failed" ? .red
                                : turn.status == "inProgress" ? .teal : .secondary
                            let line = CGRect(x: left, y: rowHeight - 7, width: max(1, right - left), height: 3)
                            let opacity = turn.status == "failed" || turn.status == "inProgress" ? 0.38 : 0.22
                            context.fill(Path(roundedRect: line, cornerRadius: 1.5), with: .color(color.opacity(opacity)))
                        }
                        let selectedActivity = workspace.selectedActivity
                        let selectedRequest = workspace.selectedRequest
                        for mark in compact {
                            let selected = selectedActivity == mark.id || selectedRequest == mark.id
                            appearance(mark.span, colors: colors, selected: selected)
                                .draw(in: context, rect: mark.rect, compact: true)
                        }
                    }
                    .modifier(CompactMarkInteractions(marks: compact, select: select))
                    ForEach(controls) { mark in
                        spanButton(mark.span, width: mark.rect.width, end: domain.end, live: live, colors: colors)
                            .offset(x: mark.rect.minX, y: mark.rect.minY)
                    }
                }
                .contentShape(Rectangle())
                .simultaneousGesture(zoomGesture(domain))
            }
        }.frame(height: rowHeight))
    }

    private func locateInteractionTarget(in marks: [Mark], geometry: GeometryProxy) {
        guard let target = Self.interactionTarget,
              let mark = marks.first(where: { $0.span.item?.item == target.item }) else { return }
        let frame = geometry.frame(in: .global)
        target.locate(CGPoint(x: frame.minX + mark.rect.midX, y: frame.minY + mark.rect.midY))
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
        var track = 0

        init(id: String, start: Date, finish: Date?, item: Activity?, request: HumanRequest?, current: Bool,
             category: WorkflowCategory) {
            self.id = id
            self.start = start
            self.finish = finish
            self.item = item
            self.request = request
            self.current = current
            self.category = category
            failed = item?.failed == true
        }

        lazy var name: String = request?.waitLabel ?? item?.title ?? category.title
        lazy var help: String = {
            let status = failed ? " · Failed" : current ? " · Running" : ""
            return "\(name) · \(category.title)\(status)"
        }()
    }

    private struct Mark: Identifiable {
        let span: Span
        let rect: CGRect
        var id: String { span.id }
    }

    private struct CompactMarkInteractions: ViewModifier {
        let marks: [Mark]
        let select: (Span) -> Void
        @State private var tooltip: String?
        @State private var choices: [Mark] = []
        @State private var choosing = false

        func body(content: Content) -> some View {
            // Activity details provides accessible buttons for compact marks.
            // Duplicating them here makes SwiftUI build thousands of elements during live layout.
            content
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { event in
                    pick(at: event.location)
                })
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        let hits = WorkflowHitTest.matches(marks, rect: \.rect, at: location)
                        tooltip = hits.count > 1 ? "\(hits.count) activities · Click to choose" : hits.first?.span.help
                    case .ended: tooltip = nil
                    }
                }
                .help(tooltip ?? "")
                .popover(isPresented: $choosing) { choiceList }
        }

        private var choiceList: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(choices) { mark in
                        Button {
                            choosing = false
                            select(mark.span)
                        } label: {
                            LabeledContent(mark.span.name) {
                                Text(mark.span.start, format: .dateTime.hour().minute().second())
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(mark.span.help)
                    }
                }
                .padding(12)
            }
            .frame(width: 300)
            .frame(maxHeight: 240)
        }

        private func pick(at point: CGPoint) {
            let hits = WorkflowHitTest.matches(marks, rect: \.rect, at: point)
            if hits.count > 1 {
                choices = hits
                choosing = true
            } else if let hit = hits.first {
                select(hit.span)
            }
        }

    }

    private func spans(_ items: [Entry], requests: [HumanRequest], session: Session) -> (spans: [Span], trackCount: Int) {
        let pending = Dictionary(requests.compactMap { request -> (String, Date)? in
            guard request.finished == nil, let item = request.item, let turn = request.turn else { return nil }
            return (turn + "/" + item, request.started)
        }, uniquingKeysWith: min)
        let work = items.compactMap { entry -> Span? in
            let item = entry.item
            let turnStart = item.kind == "userMessage" ? workspace.turns[item.turn]?.started : nil
            guard let start = item.started ?? item.finished ?? turnStart else { return nil }
            let current = item.isRunning && session.status == "active"
            let finish = item.finished ?? pending[item.turn + "/" + item.item] ?? (current ? nil : start)
            return Span(id: item.id, start: start, finish: finish, item: item, request: nil, current: current,
                        category: entry.category)
        }
        let waits = requests.map {
            Span(id: $0.id, start: $0.started, finish: $0.finished, item: nil, request: $0, current: false,
                 category: .requests)
        }
        var tracks = WorkflowTracks()
        let spans = Self.orderByTime(work + waits, date: \.start, by: <).map { value in
            // Open spans continue to occupy their slot until another event supplies an end.
            value.track = tracks.assign(start: value.start, finish: value.finish ?? .distantFuture)
            return value
        }
        return (spans, max(1, tracks.count))
    }

    private static func orderByTime<Element>(_ items: [Element], date: (Element) -> Date,
                                             by areInOrder: (Date, Date) -> Bool) -> [Element] {
        // Keep large records stationary until their stable chronological order is known.
        let dates = items.map(date)
        return dates.indices.sorted { areInOrder(dates[$0], dates[$1]) }.map { items[$0] }
    }

    private func x(_ point: Date, from start: Date, to end: Date, width: CGFloat) -> CGFloat {
        let fraction = point.timeIntervalSince(start) / end.timeIntervalSince(start)
        return width * min(max(0, fraction), 1)
    }

    private func select(_ span: Span) {
        if let request = span.request { workspace.select(request) }
        if let item = span.item { workspace.select(item) }
    }

    private func appearance(_ span: Span, colors: [WorkflowCategory: Color], selected: Bool) -> WorkflowMarkAppearance {
        WorkflowMarkAppearance(
            color: colors[span.category, default: span.category.defaultColor],
            request: span.category == .requests, current: span.current, failed: span.failed,
            selected: selected
        )
    }

    private func spanButton(_ span: Span, width: CGFloat, end: Date, live: Bool,
                            colors: [WorkflowCategory: Color]) -> some View {
        let selected = workspace.selectedActivity == span.id || workspace.selectedRequest == span.id
        let style = appearance(span, colors: colors, selected: selected)
        return Button { select(span) } label: {
            ZStack(alignment: .leading) {
                Canvas { context, size in
                    style.draw(in: context, rect: CGRect(origin: .zero, size: size), compact: false)
                }
                HStack(spacing: 4) {
                    if style.failed {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
                    } else if style.current {
                        Image(systemName: "record.circle").foregroundStyle(style.color)
                    }
                    Text(span.name)
                    if let request = span.request, width > 120 {
                        Spacer(minLength: 4)
                        if live, request.finished == nil {
                            TimelineView(.periodic(from: request.started, by: 1)) { clock in
                                elapsedTime(since: request.started, through: max(clock.date, end))
                            }
                        } else {
                            elapsedTime(since: request.started, through: request.finished ?? end)
                        }
                    }
                }
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1).padding(.horizontal, 7)
            }
            .frame(width: width, height: 20)
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help(span.help).accessibilityLabel(span.help)
    }

    private func elapsedTime(since start: Date, through end: Date) -> some View {
        let elapsed = max(0, end.timeIntervalSince(start))
        return Text(Duration.seconds(elapsed).formatted(.units(allowed: [.minutes, .seconds], width: .narrow)))
            .monospacedDigit()
    }

    private func eventList(_ layout: Layout, colors: [WorkflowCategory: Color]) -> some View {
        let hasItems = hidden.isEmpty ? layout.hasItems : layout.lanes.contains { lane in
            lane.items.contains { !hidden.contains($0.category) }
        }
        let requestColor = colors[.requests, default: WorkflowCategory.requests.defaultColor]
        return LazyVStack(alignment: .leading, spacing: 6) {
            ForEach(hidden.contains(.requests) ? [] : layout.waits) { request in
                Button {
                    workspace.select(request)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: WorkflowCategory.requests.icon).foregroundStyle(requestColor)
                        Text(request.title).fontWeight(.semibold)
                        Spacer()
                        Text(request.started, format: .dateTime.hour().minute().second())
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                    .padding(9)
                    .background(workspace.selectedRequest == request.id ? requestColor.opacity(0.18) : .clear,
                                in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if hasItems {
                DisclosureGroup("Activity details", isExpanded: $showingActivityDetails) {
                    if showingActivityDetails {
                        let ordered = layout.detailItems
                        let items = hidden.isEmpty ? ordered : ordered.filter { !hidden.contains($0.category) }
                        activityDetails(items, colors: colors)
                    }
                }.font(.subheadline).padding(.top, 7)
            }
        }.padding(.vertical, 16)
    }

    private func activityDetails(_ items: [Entry], colors: [WorkflowCategory: Color]) -> AnyView {
        AnyView(LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(items) { entry in
                let item = entry.item
                Button {
                    workspace.select(item)
                } label: {
                    HStack {
                        Image(systemName: entry.category.icon)
                            .foregroundStyle(colors[entry.category, default: entry.category.defaultColor])
                            .frame(width: 18)
                            .accessibilityHidden(true)
                        Text(item.title).lineLimit(1)
                        Spacer()
                        Text(item.kind == "userMessage" ? "You" : workspace.sessions[item.thread]?.titleForLane ?? "")
                            .foregroundStyle(.secondary).lineLimit(1)
                    }.padding(7).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(entry.category.title)
                .accessibilityHint(entry.category.title)
            }
        })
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
    case messages, tools, guardian, edits, agents, plans, requests, other

    var id: Self { self }

    init(item: Activity, session: Session) {
        self.init(kind: item.kind, isGuardian: Self.isGuardian(session))
    }

    static func isGuardian(_ session: Session) -> Bool {
        session.parent != nil && (
            session.titleForLane.caseInsensitiveCompare("Guardian review") == .orderedSame ||
            session.title.caseInsensitiveCompare("Guardian review") == .orderedSame
        )
    }

    init(kind: String, isGuardian: Bool) {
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

private struct WorkflowMarkAppearance {
    let color: Color
    var request = false
    var current = false
    var failed = false
    var selected = false

    func draw(in context: GraphicsContext, rect: CGRect, compact: Bool) {
        let radius = min(4, rect.width / 2)
        let shape = Path(roundedRect: rect, cornerRadius: radius)
        if compact && !request {
            context.fill(shape, with: .color(color.opacity(current ? 0.34 : 0.9)))
        } else {
            context.fill(shape, with: .color(color.opacity(current || selected ? 0.34 : 0.22)))
            if !request {
                let stripe = CGRect(x: rect.minX + 1, y: rect.minY + 3, width: 2, height: rect.height - 6)
                context.fill(Path(roundedRect: stripe, cornerRadius: 1), with: .color(color))
            }
        }
        if rect.width > 1 && (request || selected || current) {
            let outline = Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: max(0, radius - 0.5))
            context.stroke(outline, with: .color(selected ? .primary : color),
                           style: StrokeStyle(lineWidth: 1, dash: request ? [3, 2] : []))
        }
        if failed {
            let edge = CGRect(x: rect.minX, y: rect.maxY - 2, width: rect.width, height: 2)
            context.fill(Path(roundedRect: edge, cornerRadius: 1), with: .color(.red))
        }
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
                            Canvas { context, size in
                                WorkflowMarkAppearance(color: color, request: category == .requests)
                                    .draw(in: context, rect: CGRect(origin: .zero, size: size), compact: true)
                            }
                            .frame(width: 12, height: 16)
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
            return onPan?(event.scrollingDeltaX, bounds.width - 1) ?? false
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
    @ObservedObject var workspace: Workspace

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                if let request = workspace.request {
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
                } else if let item = workspace.activity {
                    activityDetails(item)
                } else if let id = workspace.selectedTurn, let turn = workspace.turns[id] {
                    Text("Turn").font(.title2.bold())
                    LabeledContent("Status", value: workspace.turnStatus(id, thread: turn.thread) ?? turn.status)
                    LabeledContent("Turn ID", value: id).textSelection(.enabled)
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
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.45))
    }

    private func activityDetails(_ item: Activity) -> some View {
        VStack(alignment: .leading, spacing: 17) {
            VStack(alignment: .leading, spacing: 6) {
                Text(item.kind == "commandExecution" ? "Shell command" : item.title)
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
                        LabeledContent("Started", value: start.formatted(date: .omitted, time: .standard))
                    }
                    if let end = item.finished {
                        LabeledContent("Ended", value: end.formatted(date: .omitted, time: .standard))
                    }
                }.font(.callout)
            }
            if item.kind == "commandExecution" {
                commandDetails(item)
            } else if let value = item.detail, !value.isEmpty {
                if item.kind == "agentMessage" || item.kind == "plan" {
                    let formatted = try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
                    Text(formatted ?? AttributedString(value))
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                } else if item.kind == "userMessage" {
                    Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                } else {
                    code(value, wrap: true)
                }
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
            codeSection("Output", value: output)
        }
        if let saved = item.detail, !saved.isEmpty {
            let prefix = item.title + "\n\n"
            if saved == item.title || saved.hasPrefix(prefix) {
                codeSection("Command", value: item.title)
                if saved.hasPrefix(prefix) {
                    codeSection("Output", value: String(saved.dropFirst(prefix.count)))
                }
            } else {
                codeSection("Command and output", value: saved)
            }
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
            if let details = request.details, !details.isEmpty { code(details, wrap: true) }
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
                code(schema.formattedJSON)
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
