import AppKit
import CoreFoundation
import SwiftUI

struct WorkflowView: View {
    @MainActor static var measurement: ((Measurement) -> Void)?
    @MainActor static var layoutPickerTarget: ((CGRect) -> Void)?
    @MainActor static var filterTarget: ((CGPoint) -> Void)?
    @MainActor static var followTarget: ((CGPoint) -> Void)?
    @MainActor static var interactionTarget: (item: String, locate: (CGPoint) -> Void)?
    @MainActor static var feedControlTarget: ((String, CGRect) -> Void)?
    @MainActor static var verticalCardLayoutTarget: (([String: CGRect], CGRect) -> Void)?
    @MainActor static var verticalRenderedCardTarget: (ids: Set<String>, locate: (String, CGRect) -> Void)?
    @MainActor static var verticalCardReturnFinished: ((String) -> Void)?
    @MainActor static var connectorMotionTarget: ((CGFloat?) -> Void)?
    @MainActor static var connectorEndpointsTarget: (([(id: String, source: CGPoint, end: CGPoint)]) -> Void)?
    @MainActor static var messageDisclosureTarget: (id: String, locate: (CGRect) -> Void)?
    @MainActor static var expandedMessageTarget: (id: String, locate: (CGRect) -> Void)?
    @MainActor static var deliveryCheckTarget: ((CGRect, Bool) -> Void)?
    @MainActor static var groupDisclosureTarget: (id: String, locate: (CGRect) -> Void)?
    @MainActor static var cardTarget: (id: String, locate: (CGRect, CGFloat) -> Void)?
    @MainActor static var connectorTarget: (id: String, locate: (CGPoint, CGPoint, CGFloat) -> Void)?
    @MainActor static var plotBlockFrames: (([String: CGRect]) -> Void)?
    @MainActor static var renderedInspectorFocus: ((Workspace.WorkflowInspectorDestination?) -> Void)?
    @MainActor static var navigatorRange: ((DateInterval, Bool) -> Void)?
    @MainActor static var arrivalAnimation: ((CGFloat) -> Void)?
    @MainActor static var timeRulerTarget: ((CGRect) -> Void)?
    @MainActor static var questionTarget: ((String, CGRect) -> Void)?
    @MainActor static var messageFilterTarget: ((CGRect) -> Void)?
    @MainActor static var jumpToLatestTarget: ((CGRect) -> Void)?
    @MainActor static var latestActivityTarget: ((CGRect) -> Void)?
    @MainActor static var liveActivityRead: (() -> Void)?
    @MainActor static var liveActivityTarget: (id: String, locate: (CGPoint) -> Void)?
    @MainActor static var liveActivityFrameTarget: (id: String, locate: (CGRect) -> Void)?
    @MainActor static var subagentsTarget: ((Bool, CGPoint) -> Void)?

    enum Measurement {
        case layout(Duration, detailIDs: [String])
        case filter(Set<WorkflowCategory>)
        case zoom(DateInterval?)
        case range(DateInterval)
        case scrolledRange(DateInterval)
        case rangeDetail
    }

    static let orientationKey = "workflow.orientation"

    enum Orientation: String, CaseIterable {
        case horizontal
        case vertical

        var title: LocalizedStringKey { self == .horizontal ? "Horizontal" : "Vertical" }
    }

    @AppStorage(WorkflowView.orientationKey) private var orientation = Orientation.vertical
    // Keep the toolbar mounted, but give each visit its own gesture and scroll state.
    // Capture the box during update so a departing view cannot mutate the new visit.
    @propertyWrapper
    private struct VisitState<Value>: DynamicProperty {
        private final class Storage {
            weak var session: SessionViewState?
            var box: SessionViewState.Value<Value>?
        }

        @Environment(\.sessionViewState) private var session
        @State private var storage = Storage()
        private let initial: () -> Value
        private var current: SessionViewState.Value<Value>!

        init(wrappedValue: @autoclosure @escaping () -> Value) {
            initial = wrappedValue
        }

        mutating func update() {
            if storage.box == nil || storage.session !== session {
                storage.session = session
                storage.box = SessionViewState.Value(initial())
            }
            current = storage.box
        }

        var wrappedValue: Value {
            get { current.current }
            nonmutating set { current.current = newValue }
        }
    }

    @VisitState private var presentation = UUID()
    @VisitState private var hover = WorkflowBlockHover()
    @ObservedObject var workspace: Workspace
    @ObservedObject var deliveryHistory: SessionEvaluationCoordinator.DeliveryHistory
    @Environment(\.sessionViewState) private var sessionViewState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let root: String
    let layoutCache: LayoutCache
    var composer: SessionChatComposer?
    var inspectedShellID: UUID?
    var openShell: ((SessionShellCommand) -> Void)?
    var explain: ((Workspace.WorkflowSelection) -> Void)?
    @Binding var cardToLocate: String?
    var submittedMessage: UUID? = nil
    private typealias Feed = Theme.LiveActivity
    private enum FeedKind: String, CaseIterable {
        case all = "All", output = "Agent output", tools = "Tools", requests = "Requests"
    }

    private struct FeedFilter: Equatable {
        var kind = FeedKind.all
        var agent: String?
        var search = ""

        func includes(_ span: Span) -> Bool {
            if let agent, agent != span.thread { return false }
            switch kind {
            case .all: break
            case .output: guard span.item?.kind == "agentMessage" else { return false }
            case .tools: guard span.toolKind != nil || span.category == .tools || span.category == .hooks else { return false }
            case .requests: guard span.request != nil else { return false }
            }
            guard !search.isEmpty else { return true }
            if span.name.localizedStandardContains(search) { return true }
            if let request = span.request {
                return request.questions.contains { $0.string("question")?.localizedStandardContains(search) == true }
            }
            guard let item = span.item else { return false }
            return [item.title, item.command, item.detail, item.commandOutput].contains {
                $0?.localizedStandardContains(search) == true
            }
        }

        func includes(_ command: SessionShellCommand, root: String) -> Bool {
            (agent == nil || agent == root) && (kind == .all || kind == .tools) &&
                (search.isEmpty || command.command.localizedStandardContains(search)
                    || command.result?.output.localizedStandardContains(search) == true)
        }
    }

    @SessionRemembered("workflow.vertical.filter") private var feedFilter = FeedFilter()
    @SessionRemembered("workflow.vertical.searchOpen") private var searchOpen = false

    #if DEBUG
    static func setVerificationSearch(_ query: String, in state: SessionViewState) {
        state.value("/workflow.vertical.searchOpen", initial: false).current = true
        state.value("/workflow.vertical.filter", initial: FeedFilter()).current.search = query
    }
    #endif
    @SessionRemembered("workflow.vertical.command") private var expandedCommand: String? = nil
    @VisitState private var questionHeights: [UUID: CGFloat] = [:]
    @SessionRemembered("workflow.zoom") private var zoom: DateInterval? = nil
    @SessionRemembered("workflow.hiddenCategories") private var hidden: Set<WorkflowCategory> = []
    @SessionRemembered("workflow.filtersOpen") private var showingFilters = false
    @SessionRemembered("workflow.follow") private var followOverride: Bool? = nil
    @SessionRemembered("workflow.activity.myMessages") private var showsMyMessages = true
    @SessionRemembered("workflow.vertical.expandedBubble") private var expandedBubble: String? = nil
    @SessionRemembered("workflow.expandedDeliveryCheck") private var expandedDeliveryCheck: String? = nil
    @SessionRemembered("workflow.vertical.expandedGroup") private var expandedGroup: String? = nil
    @SessionRemembered("workflow.vertical.atLatest") private var verticalAtLatest = true
    @VisitState private var verticalLaneOffset: CGFloat = 0
    @VisitState private var connectorGeometry = VerticalConnectorGeometry()
    @VisitState private var navigationState = VerticalNavigationState()
    @VisitState private var verticalJump: VerticalJump? = nil
    @VisitState private var terminalScroll: UUID? = nil
    @VisitState private var verticalRevealRange: DateInterval? = nil
    @VisitState private var trackedSubmission: UUID? = nil
    @VisitState private var followAfterJump = false
    @VisitState private var liveFollowHeld = false
    @VisitState private var pinnedCard: VerticalCardSelection? = nil
    @VisitState private var returningCard: VerticalCardReturn? = nil
    @SessionRemembered("workflow.subagentsExpanded") private var subagentsExpanded = false
    @SessionRemembered("workflow.frozen") private var frozenRange = FrozenWorkflowRange()
    @VisitState private var related: Set<String> = []
    @VisitState private var rangeBrush = WorkflowRangeBrush()
    @SessionRemembered("workflow.inspectedRange") private var inspectedRange: DateInterval? = nil
    @SessionRemembered("workflow.lastReveal") private var lastReveal: UUID? = nil
    @AppStorage(WorkflowPalette.key) private var colorData = Data()
    @AppStorage(WorkflowSettingsView.followLiveKey) private var followLiveByDefault = true
    @VisitState private var pinch: MagnifyGesture.Value? = nil
    @AppStorage("workflow.waterfallHeight") private var waterfallHeight = 150.0
    @State private var resizingFrom: Double?
    @VisitState private var hoveredRow: String? = nil
    @VisitState private var feedJump: FeedJump? = nil
    @SessionRemembered("workflow.pendingFocus") private var pendingFocus: String? = nil

    private struct FeedJump: Equatable {
        let nonce = UUID()
        let id: String?
    }

    private let recentDuration: TimeInterval = 240

    private var frozen: DateInterval? {
        get { frozenRange.current }
        nonmutating set { frozenRange.current = newValue }
    }

    private var following: Bool {
        followOverride ?? followLiveByDefault
    }

    private func setFollowing(_ value: Bool) {
        followOverride = value
        if value { liveFollowHeld = false }
    }

    var body: some View {
        layoutCache.content(for: self)
    }

    private func presentedContent(_ layout: Layout) -> some View {
        content(layout)
            .background {
                Color.clear
                    .onChange(of: submittedMessage) {
                        terminalScroll = nil
                        guard orientation == .vertical else { return }
                        trackedSubmission = visibleSubmission(submittedMessage, in: layout)?.item?.workflowMessageID
                        if let trackedSubmission {
                            liveFollowHeld = true
                            verticalJump = VerticalJump(.submitted(trackedSubmission))
                        } else if case .submitted = verticalJump?.destination {
                            verticalJump = nil
                        }
                    }
                    .id(root)
            }
    }

    @ViewBuilder
    private func content(_ layout: Layout) -> some View {
        if !layout.hasItems && layout.waits.isEmpty && layout.lanes.allSatisfy({ $0.turns.isEmpty }) {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                if orientation == .horizontal {
                    horizontalFeed(layout, colors: WorkflowPalette.colors(from: colorData), live: false)
                }
                liveActivity(colors: WorkflowPalette.colors(from: colorData)).id(root)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let colors = WorkflowPalette.colors(from: colorData)
            let live = hasLiveActivity(layout)
            let measuresFilter = Self.filterTarget != nil
            let measuresFollow = Self.followTarget != nil
            let bounds = historyBounds(layout)
            let full = domain(bounds.start, end: bounds.latest)
            let viewport = visibleRange(full, live: live)
            VStack(spacing: 0) {
                HStack {
                    Group {
                        VerticalNavigationReader(state: navigationState) { visibility in
                            navigation(full, viewport: viewport, live: live, visibility: visibility)
                        }
                    }
                    Spacer()
                    ViewThatFits(in: .horizontal) {
                        blockLegend(colors).fixedSize()
                        Color.clear.frame(width: 0, height: 0)
                    }
                    layoutPicker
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
                    Toggle("Follow Live", isOn: Binding(get: { live && following }, set: setFollowing))
                        .toggleStyle(.switch)
                        .fixedSize()
                        .disabled(!live)
                        // Bound AppKit's transparency layer while leaving room for the native focus ring.
                        .padding(3).clipped().padding(-3)
                        .accessibilityIdentifier("workflow-follow")
                        .onGeometryChange(for: CGRect.self) { measuresFollow ? $0.frame(in: .global) : .zero }
                        action: { frame in
                            if !frame.isEmpty { Self.followTarget?(CGPoint(x: frame.maxX - 12, y: frame.midY)) }
                        }
                }
                .controlSize(.small)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                if showingFilters {
                    filters(colors)
                }
                Divider()
                timeline(layout, full: full, latest: bounds.latest, live: live, colors: colors)
                    .onChange(of: live && following, initial: true) { wasFollowing, isFollowing in
                        if isFollowing {
                            frozen = nil
                        } else if orientation == .vertical, wasFollowing, !live, following {
                            // Completion can arrive in the same update as the last message.
                            setRange(recentRange(in: full, duration: zoom?.duration ?? recentDuration), in: full, live: false)
                            if verticalJump == nil || verticalJump?.destination == .follow {
                                verticalJump = nil
                                terminalScroll = UUID()
                            }
                        } else if frozen == nil, zoom == nil {
                            // The plotted range already uses this default. Remember it
                            // without invalidating the first layout.
                            frozenRange.seed(defaultRange(in: full))
                        }
                    }
                    .onChange(of: bounds.latest) { previous, latest in
                        // A local command adds activity without starting a live agent turn.
                        // With a single timestamp there is no earlier history to preserve.
                        // The scroll view can still report an offset for its bottom padding.
                        guard orientation == .vertical, !live, following, zoom == nil,
                              verticalAtLatest || bounds.start == previous,
                              let frozen, frozen.end >= previous, latest > frozen.end,
                              workspace.chatShellCommands[root]?.last?.started == latest else { return }
                        self.frozen = recentRange(in: full, duration: recentDuration)
                    }
                    .onChange(of: workspace.focusedWorkflowTurn) {
                        if workspace.focusedWorkflowTurn != nil {
                            inspectedRange = nil
                        }
                    }
                    .onChange(of: workspace.selectedWorkflowAgent, initial: true) { refreshRelations() }
                    .onChange(of: workspace.selectedActivity, initial: true) { refreshRelations() }
                    .onChange(of: workspace.workflowHandoffRevision) { refreshRelations() }
                    .onChange(of: workspace.workflowReveal, initial: true) {
                        guard let reveal = workspace.workflowReveal, lastReveal != reveal else { return }
                        lastReveal = reveal
                        feedFilter = FeedFilter()
                        let thread = workspace.activity?.thread ?? workspace.request?.thread
                            ?? workspace.selectedTurn.flatMap { workspace.turns[$0]?.thread } ?? workspace.selectedWorkflowAgent
                        if let item = workspace.activity, let session = workspace.sessions[item.thread] {
                            hidden.remove(WorkflowCategory(item: item, session: session))
                        }
                        if workspace.request != nil { hidden.remove(.requests) }
                        if let id = workspace.selectedActivity ?? workspace.selectedRequest {
                            let spans = thread == root ? [layout.messages, layout.main] : [thread.flatMap { layout.agentSpans[$0] } ?? []]
                            if let span = spans.lazy.compactMap({ $0.first { $0.id == id } }).first {
                                let end = span.finish ?? (live && (span.current || span.waiting) ? full.end : span.start)
                                let target = DateInterval(start: span.start, end: max(span.start, end))
                                let next = WorkflowZoom.reveal(target, in: viewport, within: full)
                                if next != viewport { setRange(next, in: full, live: live) }
                            }
                        } else if case .turn(let id) = workspace.workflowInspectorDestination,
                                  let turn = workspace.turns[id], let start = turn.started ?? turn.finished {
                            let running = live && workspace.liveTurns[turn.thread] == id && workspace.runtimeConnected(for: turn.thread)
                            let end = turn.finished ?? (running ? full.end : start)
                            let target = DateInterval(start: start, end: max(start, end))
                            let next = WorkflowZoom.reveal(target, in: viewport, within: full)
                            if next != viewport { setRange(next, in: full, live: live) }
                        } else if let thread = workspace.selectedWorkflowAgent, thread != root {
                            let date = workspace.turns.values.lazy.filter { $0.thread == thread }
                                .compactMap { $0.started ?? $0.finished }.max() ?? layout.agentSpans[thread]?.last?.start
                            if let date {
                                let next = WorkflowZoom.reveal(DateInterval(start: date, duration: 0), in: viewport, within: full)
                                if next != viewport { setRange(next, in: full, live: live) }
                            }
                        } else {
                            zoom = nil
                            frozen = defaultRange(in: full)
                        }
                    }
                    .id(root)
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
            ForEach(WorkflowToolKind.allCases, id: \.self) { kind in
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2).fill(kind.tint(colors))
                        .frame(width: 9, height: 9).accessibilityHidden(true)
                    Text(kind.legendTitle)
                }
            }
            ForEach([WorkflowCategory.agents, .requests]) { category in
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2).fill(colors[category, default: category.defaultColor])
                        .frame(width: 9, height: 9).accessibilityHidden(true)
                    Text(category == .agents ? "Handoffs" : category.title)
                }
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    private func navigation(_ full: DateInterval, viewport: DateInterval, live: Bool,
                            visibility: VerticalNavigation) -> some View {
        let measuresLatest = Self.latestActivityTarget != nil
        let measuresJump = Self.jumpToLatestTarget != nil
        let jumpEnabled = visibility.hasMessage && !visibility.messageVisible
        let latestDisabled = orientation == .vertical
            ? !visibility.hasActivity || (visibility.activityVisible && (!live || following) && zoom == nil)
            : false
        return HStack(spacing: 8) {
            Button {
                let start = max(full.start, viewport.start.addingTimeInterval(-viewport.duration))
                setRange(DateInterval(start: start, duration: viewport.duration), in: full, live: live)
            } label: {
                Label("Earlier", systemImage: "chevron.left")
            }
            .disabled(viewport.start <= full.start)
            Button("Latest") {
                if orientation == .horizontal { feedJump = FeedJump(id: nil) }
                if orientation == .vertical {
                    verticalRevealRange = nil
                    trackedSubmission = nil
                    if live {
                        verticalJump = VerticalJump(.activity)
                    } else {
                        verticalJump = nil
                        connectorGeometry.scrollToBottom()
                        connectorGeometry.correctScrollToBottom()
                        if viewport != recentRange(in: full, duration: recentDuration) { terminalScroll = UUID() }
                    }
                }
                if live {
                    zoom = nil
                    frozen = nil
                    setFollowing(true)
                } else {
                    setRange(recentRange(in: full, duration: recentDuration), in: full, live: live)
                }
            }
            .disabled(latestDisabled)
            .onGeometryChange(for: CGRect.self) { proxy in
                measuresLatest && !latestDisabled ? proxy.frame(in: .global) : .zero
            } action: { frame in
                if measuresLatest { Self.latestActivityTarget?(frame) }
            }
            if orientation == .vertical {
                Button("Jump to latest message", systemImage: "arrow.down") {
                    terminalScroll = nil
                    trackedSubmission = nil
                    liveFollowHeld = true
                    verticalJump = VerticalJump(.message)
                }
                .fixedSize()
                .disabled(!jumpEnabled)
                .onGeometryChange(for: CGRect.self) { proxy in
                    measuresJump && jumpEnabled ? proxy.frame(in: .global) : .zero
                } action: { frame in
                    if measuresJump { Self.jumpToLatestTarget?(frame) }
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var layoutPicker: some View {
        let measure = Self.layoutPickerTarget != nil
        return Picker("Timeline layout", selection: $orientation) {
            ForEach(Orientation.allCases, id: \.self) { item in
                Text(item.title).tag(item)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .accessibilityIdentifier("workflow-layout-picker")
        .onGeometryChange(for: CGRect.self) { measure ? $0.frame(in: .global) : .zero } action: {
            if !$0.isEmpty { Self.layoutPickerTarget?($0) }
        }
        .onChange(of: orientation) {
            rangeBrush.clear()
            hover.label = nil
        }
    }

    private func filters(_ colors: [WorkflowCategory: Color]) -> some View {
        WorkflowFilters(colors: colors, readHidden: { hidden }) { category, visible in
            if visible { hidden.remove(category) } else { hidden.insert(category) }
            Self.measurement?(.filter(hidden))
        }
    }

    private func hasLiveActivity(_ layout: Layout) -> Bool {
        layout.lanes.contains { lane in
            guard !lane.isUser else { return false }
            let turn = workspace.liveTurns[lane.id].flatMap { workspace.turns[$0] }
            return WorkflowClock.isLive(connected: workspace.runtimeConnected(for: lane.id),
                                        status: lane.session.status, turn: turn,
                                        hasPendingRequest: layout.pendingThreads.contains(lane.id))
        }
    }

    private func historyBounds(_ layout: Layout) -> (start: Date?, latest: Date) {
        let commands = workspace.chatShellCommands[root, default: []]
        let start = [layout.earliest, commands.lazy.map(\.started).min()].compactMap { $0 }.min()
        let latest = [layout.last, commands.lazy.map(\.started).max()].compactMap { $0 }.max()
        return (start, latest ?? workspace.sessions[root]?.updated ?? .distantPast)
    }

    private func timeline(_ layout: Layout, full: DateInterval, latest: Date, live: Bool,
                          colors: [WorkflowCategory: Color]) -> some View {
        GeometryReader { geometry in
            timelineContent(layout, size: geometry.size, full: full, latest: latest, live: live, colors: colors)
        }
    }

    private var inspectedAgentThread: String? {
        workspace.activity?.thread ?? workspace.request?.thread
            ?? workspace.selectedTurn.flatMap { workspace.turns[$0]?.thread } ?? workspace.selectedWorkflowAgent
    }

    private func timelineContent(_ layout: Layout, size: CGSize,
                                 full: DateInterval, latest: Date, live: Bool,
                                 colors: [WorkflowCategory: Color]) -> some View {
        let stack = orientation == .vertical
            ? AnyLayout(VerticalWorkflowLayout())
            : AnyLayout(VStackLayout(spacing: 0))
        return stack {
            if orientation == .horizontal {
                let height = min(CGFloat(waterfallHeight), max(28, size.height - 210))
                sessionNavigator(layout, full: full, live: live)
                if height >= 128 {
                    horizontalChart(layout, size: CGSize(width: size.width, height: height - 28),
                                    domain: full, now: live ? latest : nil, colors: colors)
                }
                chartDivider
                horizontalFeed(layout, colors: colors, live: live).id(root)
            } else {
                AnyView(GeometryReader { geometry in
                    timelineChart(layout, size: geometry.size, domain: full, now: live ? latest : nil,
                                  latestRecorded: latest, colors: colors)
                })
            }
            if orientation == .vertical { liveActivity(colors: colors) }
            if inspectedRange != nil || workspace.focusedWorkflowTurn != nil {
                AnyView(ScrollView {
                    Group {
                        if let interval = inspectedRange {
                            let detail = layout.rangeDetail(interval, liveTurns: workspace.liveTurns.filter {
                                layout.threads.contains($0.key) && workspace.runtimeConnected(for: $0.key)
                            })
                            WorkflowTurnPanel(workspace: workspace, scope: .range(detail), colors: colors) { inspectedRange = nil }
                                .environment(\.sessionViewScope, "workflow/range/" + String(describing: interval))
                                .id(interval)
                        } else if let id = workspace.focusedWorkflowTurn, let turn = workspace.turns[id] {
                            let detail = workspace.workflowTurnDetail(turn)
                            if live, turn.finished == nil, workspace.liveTurns[turn.thread] == turn.id,
                               workspace.runtimeConnected(for: turn.thread) {
                                TimelineView(.periodic(from: .now, by: 1)) { clock in
                                    WorkflowTurnPanel(workspace: workspace, scope: .turn(detail.updatingLiveEnd(clock.date)),
                                                      colors: colors, close: workspace.closeWorkflowTurn)
                                        .environment(\.sessionViewScope, "workflow/turn/" + id)
                                }
                                .id(id)
                            } else {
                                WorkflowTurnPanel(workspace: workspace, scope: .turn(detail),
                                                  colors: colors, close: workspace.closeWorkflowTurn)
                                    .environment(\.sessionViewScope, "workflow/turn/" + id)
                                    .id(id)
                            }
                        }
                    }
                    .rememberSessionScroll("workflow-turn-detail")
                }
                .frame(height: max(100, min(236, size.height * 0.25)))
                .padding(.horizontal, 12))
            }
            if orientation == .vertical {
                sessionNavigator(layout, full: full, live: live)
            } else { liveActivity(colors: colors) }
        }
    }

    private func liveActivity(colors: [WorkflowCategory: Color]) -> AnyView {
        AnyView(WorkflowFooter(workspace: workspace, root: root, colors: colors,
                               composer: composer, showQuestions: orientation == .vertical)
            .padding(.horizontal, 12).padding(.bottom, 8))
    }

    private var chartDivider: some View {
        ZStack {
            Divider()
            Capsule().fill(.secondary.opacity(0.65)).frame(width: 40, height: 3)
        }
        .frame(height: 9).contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global).onChanged { value in
            let start = resizingFrom ?? waterfallHeight
            resizingFrom = start
            let height = start + Double(value.translation.height)
            waterfallHeight = height < 82 ? 28 : min(456, max(136, height.rounded()))
        }.onEnded { _ in resizingFrom = nil })
        .onTapGesture(count: 2) { waterfallHeight = 150 }
        .onHover { inside in if inside { NSCursor.resizeUpDown.set() } else { NSCursor.arrow.set() } }
        .help("Drag to resize the waterfall. Double-click to reset.")
        .accessibilityElement().accessibilityLabel("Waterfall height")
        .accessibilityAdjustableAction { direction in
            waterfallHeight = direction == .increment ? (waterfallHeight < 150 ? 150 : 320)
                : (waterfallHeight > 150 ? 150 : 28)
        }
    }

    private enum VerticalDimensions {
        static let ruler: CGFloat = 68
        static let connector: CGFloat = 46
        static let header: CGFloat = 29
        static let previewFontSize: CGFloat = 11
        static let previewLines = 4
        static let previewInset: CGFloat = 38
        static let scrollbarGutter: CGFloat = 16
    }

    private struct ConnectorProbe: Equatable {
        let midpoint: CGPoint
        let endpoint: CGPoint
        let sourceY: CGFloat
    }

    @Observable fileprivate final class VerticalConnectorGeometry {
        var viewport: CGRect = .zero
        var viewportTop: CGFloat = 0
        var contentHeight: CGFloat = 0
        @ObservationIgnored var scrollPosition: Binding<ScrollPosition>?
        @ObservationIgnored weak var nativeScrollView: NSScrollView?
        @ObservationIgnored private var jumpResolution: VerticalJumpResolution?

        func recordJumpResolution(_ resolution: VerticalJumpResolution?) {
            jumpResolution = resolution
        }

        func stillResolving(_ resolution: VerticalJumpResolution) -> Bool {
            jumpResolution == resolution
        }

        func scrollTo(y: CGFloat) {
            scrollPosition?.wrappedValue.scrollTo(y: y)
        }

        func scrollToBottom() {
            scrollPosition?.wrappedValue.scrollTo(edge: .bottom)
        }

        func correctScrollToBottom() {
            guard let scroll = nativeScrollView, let document = scroll.documentView else { return }
            correctScrollOffset(to: document.bounds.maxY - scroll.contentView.bounds.height)
        }

        func correctScrollOffset(to y: CGFloat) {
            guard let scroll = nativeScrollView, scroll.contentView.isFlipped else { return }
            let clip = scroll.contentView
            var proposed = clip.bounds
            proposed.origin.y = y
            let target = clip.constrainBoundsRect(proposed).origin
            if abs(clip.bounds.minY - target.y) > 1 {
                clip.scroll(to: target)
                scroll.reflectScrolledClipView(clip)
            }
            // Programmatic scrolling has already moved the native clip view.
            updateViewport(clip.bounds)
        }

        var hasNativeViewport: Bool {
            nativeScrollView?.window != nil && nativeScrollView?.contentView.isFlipped == true
        }

        func updateViewport(_ rect: CGRect) {
            if viewport != rect { viewport = rect }
        }
    }

    private struct VerticalScrollBinding: ViewModifier {
        let geometry: VerticalConnectorGeometry
        @State private var position = ScrollPosition()

        func body(content: Content) -> some View {
            // ScrollView writes its position during layout. Keep those writes in local
            // SwiftUI state so they do not invalidate the observable viewport geometry.
            content.scrollPosition($position)
                .onAppear { geometry.scrollPosition = $position }
                .onDisappear { geometry.scrollPosition = nil }
        }
    }

    private struct VerticalCardSelection {
        let card: Bubble
        var windowY: CGFloat?
        let latestActivity: Date
    }

    private struct VerticalCardReturn: Identifiable {
        let id = UUID()
        let card: Bubble
        let steps: [CGFloat]
        var step: CGFloat
    }

    struct OffscreenCard: PreferenceKey {
        static let defaultValue: String? = nil

        static func reduce(value: inout String?, nextValue: () -> String?) {
            value = nextValue() ?? value
        }
    }

    private struct VerticalCardFrames: Equatable {
        let frames: [String: CGRect]
        let viewport: CGRect
    }

    fileprivate struct VerticalNavigation: Equatable {
        var hasActivity = false
        var activityVisible = false
        var hasMessage = false
        var messageVisible = false
    }

    @Observable fileprivate final class VerticalNavigationState {
        private(set) var visibility = VerticalNavigation()

        func update(_ visibility: VerticalNavigation) {
            if self.visibility != visibility { self.visibility = visibility }
        }
    }

    private struct VerticalNavigationReader<Content: View>: View {
        let state: VerticalNavigationState
        @ViewBuilder let content: (VerticalNavigation) -> Content

        var body: some View { content(state.visibility) }
    }

    @MainActor @Observable fileprivate final class FrozenWorkflowRange {
        @ObservationIgnored private var range: DateInterval?

        var current: DateInterval? {
            get {
                access(keyPath: \.current)
                return range
            }
            set {
                withMutation(keyPath: \.current) { range = newValue }
            }
        }

        func seed(_ value: DateInterval) {
            if range == nil { range = value }
        }
    }

    private struct VerticalScrollSnapshot: Equatable {
        let geometry: ScrollGeometry
        let latestCard: String?
    }

    private struct VerticalJump: Equatable {
        enum Destination: Equatable { case activity, follow, message, submitted(UUID) }

        let destination: Destination
        let id = UUID()

        init(_ destination: Destination) { self.destination = destination }
    }

    fileprivate struct VerticalJumpResolution: Equatable {
        enum Action: Equatable { case expand(String), scroll(CGFloat, contentHeight: CGFloat), finish }

        let id: UUID
        let action: Action
        let revealedRange: DateInterval?
    }

    private struct VerticalDestination: Equatable {
        let card: String
        let date: Date

        init(card: String, date: Date) { self.card = card; self.date = date }
        init(_ span: Span) { self.init(card: span.id, date: span.start) }
    }

    private var inspectedCardID: String? {
        switch workspace.workflowInspectorDestination {
        case .activity(let id), .request(let id): id
        case nil: inspectedShellID?.uuidString
        default: nil
        }
    }

    private struct VerticalConnectorReader<Content: View>: View {
        let geometry: VerticalConnectorGeometry
        @ViewBuilder let content: (CGRect) -> Content

        var body: some View { content(geometry.viewport) }
    }

    private struct ConnectorRoute {
        let block: PlotBlock
        let source: CGPoint
        let end: CGPoint
        let bendX: CGFloat

        var middleY: CGFloat { (source.y + end.y) / 2 }
        var middleX: CGFloat { (bendX + end.x) / 2 }
    }

    private struct ConnectorShape: Shape {
        let sourceX: CGFloat
        let bendX: CGFloat
        let middleX: CGFloat
        let endX: CGFloat
        var endY: CGFloat
        let animatesEnd: Bool
        var deflection: CGFloat
        let sourceY: CGFloat

        init(route: ConnectorRoute, deflection: CGFloat, animatesEnd: Bool = false) {
            sourceX = route.source.x
            bendX = route.bendX
            middleX = route.middleX
            endX = route.end.x
            endY = route.end.y
            self.animatesEnd = animatesEnd
            self.deflection = deflection
            sourceY = route.source.y
        }

        var animatableData: AnimatablePair<CGFloat, CGFloat> {
            get { AnimatablePair(deflection, animatesEnd ? endY : 0) }
            set {
                deflection = newValue.first
                if animatesEnd { endY = newValue.second }
            }
        }

        func path(in rect: CGRect) -> Path {
            let end = CGPoint(x: endX, y: endY)
            var path = Path()
            path.move(to: CGPoint(x: sourceX, y: sourceY))
            path.addLine(to: CGPoint(x: bendX, y: sourceY))
            path.addCurve(to: end,
                control1: CGPoint(x: middleX, y: sourceY + deflection),
                control2: CGPoint(x: middleX, y: end.y + deflection))
            return path
        }
    }

    private struct Bubble: Identifiable {
        indirect enum Entry {
            case block(PlotBlock)
            case shell(SessionShellCommand)
            case group(id: String, children: [Bubble], title: String, expanded: Bool)

            var id: String {
                switch self {
                case .block(let block): block.id
                case .shell(let command): command.id.uuidString
                case .group(let id, _, _, _): id
                }
            }

            var type: GroupType {
                switch self {
                case .block(let block):
                    let span = block.primary.span
                    let kind = span.request?.method ?? span.item?.kind ?? span.id
                    return .activity(span.category, kind, span.item?.messagePhase)
                case .shell: return .shell
                case .group(let id, _, _, _): return .summary(id)
                }
            }

            var groupTitle: String {
                switch self {
                case .block(let block):
                    let span = block.primary.span
                    switch span.item?.kind {
                    case "hookRun": return "Hooks"
                    case "commandExecution": return "Commands"
                    default: return span.overviewLabel.plural.capitalized
                    }
                case .shell: return "Shell Commands"
                case .group(_, _, let title, _): return title
                }
            }
        }

        enum GroupType: Equatable {
            case activity(WorkflowCategory, String, String?)
            case shell
            case summary(String)
        }

        let entry: Entry
        var id: String { entry.id }
        var activityIdentity: String {
            if case .block(let block) = entry { return block.activityIdentity }
            return id
        }
        func arrival(in arrivals: WorkflowArrivals) -> ContinuousClock.Instant? {
            if case .group(_, let children, _, _) = entry {
                return children.lazy.compactMap { $0.arrival(in: arrivals) }.first
            }
            return arrivals[activityIdentity]
        }

        let anchor: CGFloat
        let top: CGFloat
        let height: CGFloat
        let headerHeight: CGFloat

        func placed(at top: CGFloat) -> Self {
            Self(entry: entry, anchor: anchor, top: top, height: height, headerHeight: headerHeight)
        }

        var block: PlotBlock? {
            if case .block(let block) = entry { return block }
            return nil
        }

        var items: [Self] {
            if case .group(_, let children, _, _) = entry { return children }
            return [self]
        }
    }

    private func timelineChart(_ layout: Layout, size: CGSize, domain: DateInterval, now: Date?,
                               latestRecorded: Date, colors: [WorkflowCategory: Color]) -> AnyView {
        let baseRows = subagentsExpanded ? layout.expandedRows : layout.collapsedRows
        let chartWidth = min(baseRows.total + VerticalDimensions.ruler, max(150, size.width * 0.45))
        let connector = VerticalDimensions.connector
        let cardWidth = max(1, size.width - chartWidth - connector - 18 - VerticalDimensions.scrollbarGutter)
        let filter = feedFilter
        let filtering = filter != FeedFilter()
        let untimed = layout.untimed.filter { !hidden.contains($0.category) && filter.includes($0) }
        let chromeHeight: CGFloat = untimed.isEmpty ? 75 : 95
        let viewportLength = max(1, size.height - chromeHeight)
        let commands = workspace.chatShellCommands[root, default: []].filter { filter.includes($0, root: root) }
        let eligible = filtering ? layout.lanes.flatMap(\.spans).filter {
            $0.start != .distantPast && verticalEligible($0) && filter.includes($0)
        } : nil
        let latestMessage = (eligible?.filter { $0.isChatMessage } ?? layout.latestChatMessages.filter(verticalEligible))
            .max { ($0.start, $0.id) < ($1.start, $1.id) }.map(VerticalDestination.init)
        let activities = (eligible ?? layout.latestCards.filter(verticalEligible)).map(VerticalDestination.init)
        let latestShell = hidden.contains(.tools) ? nil : commands.max { $0.started < $1.started }
        let latestActivity = (activities + (latestShell.map {
            [VerticalDestination(card: $0.id.uuidString, date: $0.started)]
        } ?? [])).max { ($0.date, $0.card) < ($1.date, $1.card) }
        let submittedCard = visibleSubmission(trackedSubmission, in: layout)
        let jumpDestination: VerticalDestination? = switch verticalJump?.destination {
        case .activity, .follow: latestActivity
        case .message: latestMessage
        case .submitted: submittedCard.map(VerticalDestination.init)
        case nil: nil
        }
        let base = visibleRange(domain, live: now != nil, plotWidth: viewportLength + 20)
        let revealedRange = jumpDestination.flatMap { target -> DateInterval? in
            guard !base.contains(target.date) else { return nil }
            let point = DateInterval(start: target.date, duration: 0)
            return WorkflowZoom.reveal(point, in: base, within: domain)
        }
        let range = revealedRange ?? base
        let nominalTracks = projections(layout, rows: baseRows, range: range, width: viewportLength, now: now)
        let placements = nominalTracks.map { blocks(for: $0, rows: baseRows, width: viewportLength) }
        let extraTracks = placements.map { $0.overflow }
        let rows = extraTracks.contains { $0 > 0 }
            ? Rows(agents: layout.agentLanes, spans: layout.agentSpans, expanded: baseRows.expanded, extraTracks: extraTracks)
            : baseRows
        let nominalBlocks: [[PlotBlock]] = placements.enumerated().map { plot, placement in
            placement.blocks.map { $0.offsetBy(dy: rows.trackOrigin(plot)) }
        }
        let shell = commands.filter { range.contains($0.started) && !hidden.contains(.tools) }
        let recovery = workspace.activity.flatMap(workspace.workflowCommandRecovery)
        let orderedNominalBlocks = orderedBlocks(nominalBlocks)
        let initialBubbles = positionBubbles(orderedNominalBlocks, shell: shell, range: range,
                                            length: viewportLength, width: cardWidth)
        // Keep grouping tied to the viewport. Stretch the shared time scale only
        // when the cards need extra room, without growing point markers.
        let packedHeight = initialBubbles.reduce(CGFloat(0)) { $0 + $1.height + 5 }
        let length = max(viewportLength, packedHeight + 8)
        let scale = length / viewportLength
        let chartBlocks = scale == 1 ? nominalBlocks : nominalBlocks.map { $0.map { $0.stretched(by: scale) } }
        let tracks = scale == 1 ? nominalTracks : nominalTracks.map { $0.stretched(by: scale) }
        let allBlocks = scale == 1 ? orderedNominalBlocks : orderedBlocks(chartBlocks)
        let bubbles = scale == 1 ? initialBubbles : positionBubbles(allBlocks, shell: shell, range: range,
                                                                     length: length, width: cardWidth)
        let bottom = max(length + 20, bubbles.last.map { $0.top + $0.height + 4 } ?? 0)
        let maximumHeight = viewportLength + chromeHeight
        let locateTarget = cardToLocate == inspectedCardID ? cardToLocate : nil
        let mainTurnID = workspace.selectedTurn
        let destination = workspace.workflowInspectorDestination
        let reveal = workspace.workflowReveal
        let revealsLane = inspectedAgentThread.map { $0 != root } ?? false
        if let report = Self.plotBlockFrames {
            report(Dictionary(allBlocks.compactMap { block in
                block.primary.span.item.map { ($0.item, verticalRect(block.rect)) }
            }, uniquingKeysWith: { first, _ in first }))
        }
        if let report = Self.renderedInspectorFocus {
            switch destination {
            case .activity(let id), .request(let id):
                report(allBlocks.contains { $0.marks.contains { $0.span.id == id } } || untimed.contains { $0.id == id } ? destination : nil)
            default: report(destination)
            }
        }
        let laneBoard = verticalLaneBoard(layout, tracks: tracks, chartBlocks: chartBlocks, rows: rows,
                                          length: length, chartWidth: chartWidth, domain: domain, range: range,
                                          now: now, colors: colors, recovery: recovery, untimed: untimed)
            .frame(width: chartWidth, alignment: .topLeading)
            .frame(minHeight: bottom, alignment: .topLeading)
        return AnyView(Group {
            VStack(spacing: 0) {
                activityHeader(layout)
                    .onChange(of: filter) {
                        pinnedCard = nil
                        returningCard = nil
                        verticalJump = nil
                        trackedSubmission = nil
                        liveFollowHeld = false
                        if now != nil, following, latestActivity != nil { followVerticalActivity() }
                    }
                HStack(spacing: 0) {
                    pinnedLaneHeaders(layout, rows: rows, width: chartWidth, colors: colors)
                    Spacer(minLength: 0)
                }
                ScrollView(.vertical) {
                    VerticalConnectorReader(geometry: connectorGeometry) { viewport in
                        let natural = cardRows(reorderBubbles(bubbles, viewport: viewport, length: length))
                        let arranged = arrangeVerticalCards(natural, viewport: viewport, width: cardWidth,
                                                           latestActivity: latestRecorded,
                                                           followedCard: now != nil && following && !liveFollowHeld
                                                               ? latestActivity?.card : nil)
                        let height = max(bottom, (arranged.last.map { $0.top + $0.height } ?? 0) + 4)
                        let activityRow = latestActivity.flatMap { cardRow($0.card, in: arranged) }
                        let latestRow = now == nil && activityRow != nil ? arranged.last : activityRow
                        let navigation = VerticalNavigation(
                            hasActivity: latestActivity != nil,
                            activityVisible: latestRow.map { verticalRowVisible($0, viewport: viewport) } ?? false,
                            hasMessage: latestMessage != nil,
                            messageVisible: verticalDestinationVisible(latestMessage, in: arranged, viewport: viewport,
                                                                       exactCard: true))
                        let latestIsTail = latestRow.map { $0.id == arranged.last?.id } ?? false
                        let shouldResumeFollowing = now != nil && following && !liveFollowHeld
                            && (verticalJump == nil || (verticalJump?.destination == .follow && latestIsTail))
                            && navigation.hasActivity && !navigation.activityVisible
                        let resolution = verticalJump.flatMap { jump -> VerticalJumpResolution? in
                            guard let target = jumpDestination, !viewport.isEmpty else { return nil }
                            let exactCard = jump.destination != .activity && jump.destination != .follow
                            let destinationRow = exactCard ? cardRow(target.card, in: arranged) : latestRow
                            guard let row = destinationRow else { return nil }
                            if exactCard, case .group(let group, _, _, false) = row.entry {
                                return VerticalJumpResolution(id: jump.id, action: .expand(group), revealedRange: revealedRange)
                            }
                            let centersMessage = jump.destination == .message && row.height < viewport.height
                            let trailing = row.id == arranged.last?.id ? height + 5 : row.top + row.height + 4
                            let offset = centersMessage
                                ? min(row.top + (row.height - viewport.height) / 2, height + 5 - viewport.height)
                                : min(row.top, trailing - viewport.height)
                            let y = max(0, offset)
                            if (!exactCard || row.id == target.card) && verticalRowVisible(row, viewport: viewport),
                               !centersMessage || abs(viewport.minY - y) <= 1 {
                                return VerticalJumpResolution(id: jump.id, action: .finish, revealedRange: revealedRange)
                            }
                            // Reapply the position if the document resizes before it reaches the requested card.
                            return VerticalJumpResolution(id: jump.id, action: .scroll(y, contentHeight: connectorGeometry.contentHeight),
                                                          revealedRange: revealedRange)
                        }
                        let inspected = inspectedCardID.flatMap { cardRow($0, in: arranged) }
                        let offscreen = !viewport.isEmpty && inspectedCardID != nil && !(inspected.map {
                            $0.id == inspectedCardID && $0.top < viewport.maxY && $0.top + $0.height > viewport.minY
                        } ?? false)
                        let locateRow = locateTarget.flatMap { cardRow($0, in: arranged) }
                        let locateGroup: String? = if case .group(let group, _, _, false) = locateRow?.entry {
                            group
                        } else { nil }
                        let locateY = locateGroup == nil ? locateRow.map {
                            max(0, $0.top + $0.height / 2 - viewport.height / 2)
                        } : nil
                        let visible = visibleBubbles(arranged, viewport: viewport, fallback: viewportLength)
                        let probe = Self.verticalCardLayoutTarget.map { _ in
                            verticalCardFrames(visible, viewport: viewport, x: chartWidth + VerticalDimensions.connector,
                                               width: cardWidth)
                        }
                        AnyView(VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .top, spacing: 0) {
                                laneBoard
                                Group {
                                    if arranged.isEmpty {
                                        Text("No activity in this time range").font(.caption).foregroundStyle(.secondary)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    } else {
                                        verticalBubbleList(visible, width: cardWidth, height: height,
                                                           colors: colors, recovery: recovery, arrivals: layout.arrivals) { card in
                                            inspectVerticalCard(card, natural: natural, viewport: viewport,
                                                                arranged: arranged, latestActivity: latestRecorded)
                                        }
                                    }
                                }
                                .frame(width: cardWidth + VerticalDimensions.connector, alignment: .topLeading)
                                .background(.quaternary.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
                            }
                            .overlay { verticalConnectors(visible, chartWidth: chartWidth, colors: colors,
                                                           viewport: viewport, arrivals: layout.arrivals) }
                            .contentShape(Rectangle())
                            .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                                selectConnector(at: tap.location, bubbles: visible, plot: allBlocks, chartWidth: chartWidth)
                            })
                            Color.clear.frame(height: 1)
                        }
                        .onChange(of: probe, initial: true) {
                            if let probe { Self.verticalCardLayoutTarget?(probe.frames, probe.viewport) }
                        }
                        .onChange(of: navigation, initial: true) {
                            navigationState.update(navigation)
                        }
                        .task(id: shouldResumeFollowing) {
                            guard shouldResumeFollowing else { return }
                            // New activity can move a card while the scroll layout settles.
                            await Task.yield()
                            guard !Task.isCancelled, following, !liveFollowHeld,
                                  verticalJump == nil || verticalJump?.destination == .follow else { return }
                            if latestIsTail { connectorGeometry.correctScrollToBottom() }
                            if verticalJump == nil { followVerticalActivity() }
                        }
                        .onChange(of: resolution, initial: true) {
                            connectorGeometry.recordJumpResolution(resolution)
                            guard let resolution, verticalJump?.id == resolution.id else { return }
                            // A deliberate jump releases the position held during the Inspector resize.
                            if verticalJump?.destination != .follow { pinnedCard?.windowY = nil }
                            if let target = resolution.revealedRange {
                                if now != nil && following { verticalRevealRange = target }
                                else { setRange(target, in: domain, live: false) }
                            }
                            switch resolution.action {
                            case .expand(let id): expandedGroup = id
                            case .scroll(let y, _):
                                connectorGeometry.scrollTo(y: y)
                                if verticalJump?.destination != .follow {
                                    connectorGeometry.correctScrollOffset(to: y)
                                }
                                Task { @MainActor in
                                    try? await Task.sleep(for: .milliseconds(30))
                                    guard verticalJump?.id == resolution.id,
                                          connectorGeometry.stillResolving(resolution),
                                          verticalJump?.destination != .follow || following else { return }
                                    if verticalJump?.destination == .follow, latestIsTail {
                                        connectorGeometry.correctScrollToBottom()
                                    } else {
                                        connectorGeometry.correctScrollOffset(to: y)
                                    }
                                }
                            case .finish:
                                if verticalJump?.destination == .follow {
                                    verticalJump = nil
                                } else {
                                    Task { @MainActor in
                                        // Keep the deliberate jump active through the scroll view's layout update.
                                        try? await Task.sleep(for: .milliseconds(50))
                                        guard verticalJump?.id == resolution.id,
                                              connectorGeometry.stillResolving(resolution) else { return }
                                        if case .submitted = verticalJump?.destination, submittedCard?.item?.result != "pending" {
                                            trackedSubmission = nil
                                        }
                                        verticalJump = nil
                                    }
                                }
                            }
                        }
                        .preference(key: OffscreenCard.self, value: offscreen ? inspectedCardID : nil)
                        .onChange(of: locateGroup) {
                            if let locateGroup { expandedGroup = locateGroup }
                        }
                        .onChange(of: locateY) {
                            guard let locateY, let locateTarget, cardToLocate == locateTarget, !viewport.isEmpty else { return }
                            withAnimation(.smooth(duration: 0.28)) {
                                connectorGeometry.scrollTo(y: locateY)
                            }
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(300))
                                if cardToLocate == locateTarget {
                                    connectorGeometry.correctScrollOffset(to: locateY)
                                }
                            }
                        }
                        .onChange(of: offscreen) {
                            if !offscreen, cardToLocate == inspectedCardID { cardToLocate = nil }
                        }
                        .onChange(of: inspectedCardID) {
                            if let pending = cardToLocate, pending != inspectedCardID { cardToLocate = nil }
                            if let pin = pinnedCard, pin.card.id != inspectedCardID {
                                if let shown = cardRow(pin.card.id, in: arranged) {
                                    returnVerticalCard(shown, natural: natural, viewport: viewport)
                                }
                                pinnedCard = nil
                            }
                        })
                    }
                    .padding(.trailing, VerticalDimensions.scrollbarGutter)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        WorkflowPanSurface(mode: .sharedVertical(chartWidth: chartWidth),
                                           onScrollTowardHistory: {
                            verticalJump = nil
                            terminalScroll = nil
                            trackedSubmission = nil
                            followAfterJump = false
                            pinnedCard = nil
                            if verticalAtLatest { verticalAtLatest = false }
                            if now != nil && following {
                                setRange(range, in: domain, live: true)
                            }
                        }, onSharedScrollOffset: { offset in
                            guard !connectorGeometry.viewport.isEmpty else { return }
                            // Replace the pending SwiftUI target after the native wheel has moved the document.
                            connectorGeometry.scrollTo(y: offset)
                        }, onScrollView: { scroll in
                            connectorGeometry.nativeScrollView = scroll
                        }, onNativeViewportChange: { rect in
                            connectorGeometry.updateViewport(rect)
                        }) { delta in
                            guard pinch == nil else { return false }
                            guard let next = adjacentActivityRange(layout, shell: commands, range: range,
                                                                  domain: domain, delta: delta, length: length)
                            else { return false }
                            setRange(next, in: domain, live: now != nil)
                            Self.measurement?(.scrolledRange(next))
                            return true
                        }
                        .allowsHitTesting(false)
                    }
                    .modifier(VerticalHistoryScrollMemory(atLatest: { verticalAtLatest }))
                }
                .frame(height: viewportLength + (untimed.isEmpty ? 20 : 40))
                    .scrollIndicators((now != nil && following) || verticalJump != nil || terminalScroll != nil
                                      ? .hidden : .automatic,
                                      axes: .vertical)
                    .modifier(VerticalScrollBinding(geometry: connectorGeometry))
                    .accessibilityIdentifier("workflow-activity-scroll")
                    .modifier(VerticalHistoryInitialAnchor(atLatest: { verticalAtLatest }))
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: {
                        connectorGeometry.viewportTop = $0
                    }
                    .onScrollGeometryChange(for: VerticalScrollSnapshot.self) { scroll in
                        VerticalScrollSnapshot(geometry: scroll, latestCard: latestActivity?.card)
                    } action: { previous, current in
                        if !connectorGeometry.hasNativeViewport {
                            connectorGeometry.updateViewport(current.geometry.visibleRect)
                        }
                        let old = ActivityScrollMetrics(previous.geometry)
                        let new = ActivityScrollMetrics(current.geometry)
                        guard old != new || previous.latestCard != current.latestCard else { return }
                        if connectorGeometry.contentHeight != new.contentHeight {
                            connectorGeometry.contentHeight = new.contentHeight
                        }
                        if verticalJump == nil, terminalScroll == nil, cardToLocate == nil, now == nil || !following,
                           previous.latestCard == current.latestCard,
                           old.viewport == new.viewport, new.contentHeight != old.contentHeight,
                           abs(new.offset - old.offset) > 1 {
                            // Relaying out older cards must not move the current reading position.
                            connectorGeometry.scrollTo(y: max(0, old.offset))
                        } else if now != nil, following, verticalJump == nil, old.viewport != new.viewport,
                                  old.isAtBottom, !new.isAtBottom {
                            connectorGeometry.scrollToBottom()
                        } else if verticalAtLatest != new.isAtBottom {
                            verticalAtLatest = new.isAtBottom
                        }
                    }
                    .task(id: terminalScroll) {
                        guard now == nil, let request = terminalScroll else { return }
                        connectorGeometry.scrollToBottom()
                        // Allow the completed chart to install its new scroll document before correcting the offset.
                        try? await Task.sleep(for: .milliseconds(80))
                        guard !Task.isCancelled, terminalScroll == request else { return }
                        connectorGeometry.correctScrollToBottom()
                        terminalScroll = nil
                    }
                    .task(id: latestActivity) {
                        guard now != nil, latestActivity != nil else { return }
                        // Let the preceding card's arrival finish before issuing the next scroll.
                        await Task.yield()
                        if !Task.isCancelled, following { followVerticalActivity() }
                    }
                    .onChange(of: submittedCard?.id) {
                        if let id = trackedSubmission, let submittedCard, submittedCard.item?.result != "pending" {
                            verticalJump = VerticalJump(.submitted(id))
                        }
                    }
                    .onChange(of: now != nil && following) { _, tracksActivity in
                        if tracksActivity, latestActivity != nil { followVerticalActivity() }
                        else { followAfterJump = false }
                    }
                    .onChange(of: verticalJump?.id) {
                        guard verticalJump == nil, followAfterJump else { return }
                        followAfterJump = false
                        if now != nil, following, latestActivity != nil { followVerticalActivity() }
                    }
                    .onChange(of: reveal) {
                        if revealsLane && !rows.expanded { subagentsExpanded = true }
                        if let id = workspace.selectedActivity ?? workspace.selectedRequest,
                           let bubble = reorderBubbles(bubbles, viewport: connectorGeometry.viewport, length: length)
                            .first(where: { $0.items.contains { $0.id == id } }) {
                            connectorGeometry.scrollTo(y: max(0, bubble.top + bubble.height / 2 - viewportLength / 2))
                        }
                    }
                    .onChange(of: locateTarget) {
                        guard let locateTarget, cardRow(locateTarget, in: bubbles) == nil else { return }
                        feedFilter = FeedFilter()
                        let date: Date?
                        if let command = commands.first(where: { $0.id.uuidString == locateTarget }) {
                            hidden.remove(.tools)
                            date = command.started
                        } else if let item = workspace.workflowActivity(locateTarget),
                                  let session = workspace.sessions[item.thread] {
                            hidden.remove(WorkflowCategory(item: item, session: session))
                            if item.kind == "userMessage" { showsMyMessages = true }
                            if item.thread != root { subagentsExpanded = true }
                            date = item.started ?? item.finished
                        } else if let request = workspace.requests[locateTarget] {
                            hidden.remove(.requests)
                            if request.thread != root { subagentsExpanded = true }
                            date = request.started
                        } else {
                            date = nil
                        }
                        if let date, !range.contains(date) {
                            setRange(WorkflowZoom.reveal(DateInterval(start: date, duration: 0), in: range, within: domain),
                                     in: domain, live: now != nil)
                        }
                    }
                    .task(id: returningCard?.id) { await animateVerticalReturn() }
            }
            .onChange(of: mainTurnID) { if mainTurnID != nil { expandedBubble = nil } }
        }
        .padding(.horizontal, 9)
        .frame(height: maximumHeight))
    }

    private func cardRows(_ bubbles: [Bubble]) -> [Bubble] {
        bubbles.flatMap { bubble in
            guard case .group(_, let children, _, true) = bubble.entry else { return [bubble] }
            let header = Bubble(entry: bubble.entry, anchor: bubble.anchor, top: bubble.top,
                                height: bubble.headerHeight, headerHeight: bubble.headerHeight)
            return [header] + children.map { $0.placed(at: bubble.top + $0.top) }
        }
    }

    private func verticalCardFrames(_ cards: ArraySlice<Bubble>, viewport: CGRect, x: CGFloat,
                                    width: CGFloat) -> VerticalCardFrames {
        var frames: [String: CGRect] = [:]
        for card in cards {
            let frame = CGRect(x: x, y: card.top, width: width, height: card.height)
            frames[card.id] = frame
            if case .group(_, let children, _, false) = card.entry {
                for child in children { frames[child.id] = frame }
            }
        }
        return VerticalCardFrames(frames: frames, viewport: viewport)
    }

    private func cardRow(_ id: String, in rows: [Bubble]) -> Bubble? {
        rows.first { $0.id == id } ?? rows.first { $0.items.contains { $0.id == id } }
    }

    private func visibleSubmission(_ id: UUID?, in layout: Layout) -> Span? {
        guard let id, let message = layout.messages.last(where: { $0.item?.workflowMessageID == id }),
              verticalEligible(message), feedFilter.includes(message) else { return nil }
        return message
    }

    private func verticalEligible(_ span: Span) -> Bool {
        !hidden.contains(span.category) && (showsMyMessages || span.item?.kind != "userMessage")
    }

    private func followVerticalActivity() {
        liveFollowHeld = false
        if let verticalJump, verticalJump.destination != .activity, verticalJump.destination != .follow {
            followAfterJump = true
        } else {
            followAfterJump = false
            verticalRevealRange = nil
            verticalJump = VerticalJump(.follow)
        }
    }

    private func verticalDestinationVisible(_ destination: VerticalDestination?, in rows: [Bubble], viewport: CGRect,
                                            exactCard: Bool = false) -> Bool {
        guard let destination, let row = cardRow(destination.card, in: rows), !viewport.isEmpty else { return false }
        if exactCard && row.id != destination.card { return false }
        return verticalRowVisible(row, viewport: viewport)
    }

    private func verticalRowVisible(_ row: Bubble, viewport: CGRect) -> Bool {
        guard !viewport.isEmpty else { return false }
        let end = min(row.top + row.height, row.top + viewport.height)
        return row.top >= viewport.minY - 1 && end <= viewport.maxY + 1
    }

    private func arrangeVerticalCards(_ natural: [Bubble], viewport: CGRect, width: CGFloat,
                                      latestActivity: Date, followedCard: String?) -> [Bubble] {
        var rows = natural
        if let returning = returningCard {
            let card = natural.first { $0.id == returning.card.id }
                ?? measuredBubble(returning.card.entry, anchor: returning.card.anchor, width: width)
            if !rows.contains(where: { $0.id == card.id }) { extractCard(card.id, from: &rows) }
            rows = placeVerticalCard(card.placed(at: returning.step), among: rows)
        }
        if let pin = pinnedCard, !viewport.isEmpty {
            let row = cardRow(pin.card.id, in: rows)
            let naturalTop = max(viewport.minY, row?.top ?? viewport.minY)
            var top = naturalTop
            if let windowY = pin.windowY {
                let heldTop = max(viewport.minY, viewport.minY + windowY - connectorGeometry.viewportTop)
                // Keep the position through the resize and let incoming activity move it toward the top.
                top = pin.latestActivity == latestActivity && verticalJump == nil ? heldTop : min(heldTop, naturalTop)
                // The Inspector anchor follows the viewport. Scrolling alone cannot reveal
                // the bottom when the selected live tail grows below that anchor.
                if pin.card.id == followedCard, let row, row.height <= viewport.height {
                    top = min(top, viewport.maxY - row.height)
                }
            }
            if row?.top != top {
                let card = rows.first { $0.id == pin.card.id }
                    ?? measuredBubble(pin.card.entry, anchor: pin.card.anchor, width: width)
                extractCard(card.id, from: &rows)
                rows = placeVerticalCard(card.placed(at: top), among: rows, pinsToTop: top == viewport.minY)
            }
        }
        return rows
    }

    private func extractCard(_ cardID: String, from rows: inout [Bubble]) {
        if let index = rows.firstIndex(where: { $0.id == cardID }) {
            rows.remove(at: index)
            return
        }
        for index in rows.indices {
            let row = rows[index]
            guard case .group(let id, let children, let title, false) = row.entry,
                  children.contains(where: { $0.id == cardID }) else { continue }
            let remaining = children.filter { $0.id != cardID }
            guard !remaining.isEmpty else { rows.remove(at: index); return }
            let entry = Bubble.Entry.group(id: id, children: remaining, title: title, expanded: false)
            rows[index] = Bubble(entry: entry, anchor: row.anchor, top: row.top,
                                 height: row.height, headerHeight: row.headerHeight)
            return
        }
    }

    private func placeVerticalCard(_ fixed: Bubble, among input: [Bubble], pinsToTop: Bool = false) -> [Bubble] {
        let gap: CGFloat = 5
        var rows = input
        let origin = rows.firstIndex { $0.id == fixed.id }.map { rows.remove(at: $0) }
        let middle = fixed.top + fixed.height / 2
        // A card scrolling under the top pin must disappear above it. Moving
        // those cards downward changes the tail every time the viewport moves.
        let split = rows.firstIndex {
            pinsToTop ? $0.top >= fixed.top + fixed.height + gap : $0.top + $0.height / 2 >= middle
        } ?? rows.endIndex
        var above = fixed.top - gap
        for index in (0..<split).reversed() {
            let row = rows[index]
            let fill = origin.map { $0.top < row.top && row.top < fixed.top ? $0.height + gap : 0 } ?? 0
            let top = min(row.top - fill, above - row.height)
            rows[index] = row.placed(at: top)
            above = top - gap
        }
        var below = fixed.top + fixed.height + gap
        for index in split..<rows.endIndex {
            let row = rows[index]
            let fill = origin.map { $0.top > row.top && row.top > fixed.top ? $0.height + gap : 0 } ?? 0
            let top = max(row.top + fill, below)
            rows[index] = row.placed(at: top)
            below = top + row.height + gap
        }
        rows.insert(fixed, at: split)
        return rows
    }

    private func inspectVerticalCard(_ card: Bubble, natural: [Bubble], viewport: CGRect,
                                     arranged: [Bubble], latestActivity: Date) {
        if inspectedCardID != card.id {
            if let id = pinnedCard?.card.id, let previous = cardRow(id, in: arranged) {
                returnVerticalCard(previous, natural: natural, viewport: viewport)
            }
            if returningCard?.card.id == card.id { returningCard = nil }
            pinnedCard = VerticalCardSelection(card: card,
                                               windowY: connectorGeometry.viewportTop + card.top - viewport.minY,
                                               latestActivity: latestActivity)
        }
        switch card.entry {
        case .block(let block): selectVerticalBlock(block)
        case .shell(let command): openShell?(command)
        case .group: break
        }
    }

    private func returnVerticalCard(_ card: Bubble, natural: [Bubble], viewport: CGRect) {
        let row = cardRow(card.id, in: natural)
        let start = card.top
        let aboveViewport = viewport.minY - card.height
        let destination = row?.top ?? aboveViewport
        let finish = min(viewport.maxY, max(aboveViewport, destination))
        guard start <= viewport.minY + 1, abs(finish - start) > 1 else {
            Self.verticalCardReturnFinished?(card.id)
            return
        }
        let interval = min(start, finish)...max(start, finish)
        let neighbors = natural.lazy.filter { $0.id != row?.id && interval.contains($0.top) }
            .map(\.top).filter { $0 != start && $0 != finish }
        var steps = Array(neighbors)
        if finish < start { steps.reverse() }
        steps.append(finish)
        returningCard = VerticalCardReturn(card: card, steps: steps, step: start)
    }

    private func animateVerticalReturn() async {
        guard let returning = returningCard else { return }
        for step in returning.steps {
            guard !Task.isCancelled, returningCard?.id == returning.id else { return }
            withAnimation(.easeInOut(duration: 0.12)) { returningCard?.step = step }
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
        }
        if returningCard?.id == returning.id {
            returningCard = nil
            Self.verticalCardReturnFinished?(returning.card.id)
        }
    }

    private func orderedBlocks(_ blocks: [[PlotBlock]]) -> [PlotBlock] {
        blocks.joined().sorted {
            ($0.primary.leading, $0.rect.minY, $0.id) < ($1.primary.leading, $1.rect.minY, $1.id)
        }
    }

    private func pinnedLaneHeaders(_ layout: Layout, rows: Rows, width: CGFloat,
                                   colors: [WorkflowCategory: Color]) -> some View {
        verticalHeaders(layout, rows: rows, colors: colors)
            .offset(x: -verticalLaneOffset)
            .frame(width: width, height: VerticalDimensions.header, alignment: .leading)
            .clipped()
            .overlay(alignment: .leading) {
                Text("Time").font(.caption2.weight(.semibold)).padding(.leading, 5)
                    .frame(width: VerticalDimensions.ruler, height: VerticalDimensions.header, alignment: .leading)
                    .background(Color(nsColor: .windowBackgroundColor))
            }
    }

    private func activityHeader(_ layout: Layout, pending: [HumanRequest] = []) -> some View {
        HStack(spacing: 10) {
            ViewThatFits {
                Label("Live activity", systemImage: "waveform").font(.caption.weight(.semibold))
                Image(systemName: "waveform").accessibilityLabel("Live activity")
            }
            if orientation == .horizontal, let first = pending.first {
                Button {
                    let next = pending.firstIndex { $0.id == pendingFocus }.map { pending[($0 + 1) % pending.count] } ?? first
                    pendingFocus = next.id
                    workspace.selectWorkflowRequest(next)
                    feedJump = FeedJump(id: next.id)
                } label: {
                    Text("Needs you · \(pending.count)").foregroundStyle(.orange).font(Feed.metadata.bold())
                }.buttonStyle(.plain).fixedSize()
                .help("Go to next pending request")
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    Self.questionTarget?(first.id, frame)
                    Self.feedControlTarget?("needs", frame)
                }.id(first.id)
            } else if !layout.pendingThreads.isEmpty {
                Label("Needs you", systemImage: "clock").foregroundStyle(.orange).font(Feed.metadata)
            }
            Spacer(minLength: 0)
            if searchOpen {
                TextField("Find activity", text: $feedFilter.search)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 170)
            }
            ViewThatFits {
                Picker("Activity", selection: $feedFilter.kind) {
                    ForEach(FeedKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Menu(feedFilter.kind.rawValue) {
                    Picker("Activity", selection: $feedFilter.kind) {
                        ForEach(FeedKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }.fixedSize()
            }
            Menu {
                Picker("Agent", selection: $feedFilter.agent) {
                    Text("All agents").tag(String?.none)
                    Text("Main agent").tag(Optional(root))
                    ForEach(layout.agentLanes, id: \.id) { lane in
                        Text(layout.agentTitles[lane.id] ?? lane.title).tag(Optional(lane.id))
                    }
                }
                if orientation == .vertical {
                    Divider()
                    WorkflowMessageFilter(isOn: $showsMyMessages)
                }
            } label: {
                Text(feedFilter.agent.map { $0 == root ? "Main agent" : layout.agentTitles[$0] ?? $0 } ?? "All agents")
                    .lineLimit(1)
            }.frame(maxWidth: 126)
            Button {
                searchOpen.toggle()
                if !searchOpen { feedFilter.search = "" }
            } label: {
                Image(systemName: searchOpen ? "xmark.circle" : "magnifyingglass").frame(width: 24, height: 24)
            }.buttonStyle(.plain).help(searchOpen ? "Clear search" : "Find activity")
        }
        .controlSize(.small)
        .padding(.horizontal, 8)
        .frame(height: 24)
        .onChange(of: layout.threads) {
            if let id = feedFilter.agent, !layout.threads.contains(id) { feedFilter.agent = nil }
        }
    }

    private func verticalLaneBoard(_ layout: Layout, tracks: [Projection], chartBlocks: [[PlotBlock]], rows: Rows,
                                   length: CGFloat, chartWidth: CGFloat, domain: DateInterval, range: DateInterval,
                                   now: Date?, colors: [WorkflowCategory: Color], recovery: WorkflowCommandRecovery?,
                                   untimed: [Span]) -> AnyView {
        let selectedThread = inspectedAgentThread
        let revealsLane = selectedThread.map { $0 != root } ?? false
        let reveal = workspace.workflowReveal
        let lanesOverflow = rows.total + VerticalDimensions.ruler > chartWidth
        // A category toggle can free the last overlapping track. Once this
        // layout has needed a horizontal viewport, keep its plot mounted.
        if lanesOverflow { layout.hasUsedLaneScroll = true }
        let plot = AnyView(verticalPlot(tracks, blocks: chartBlocks, rows: rows, length: length,
                                        domain: domain, range: range, now: now, colors: colors, recovery: recovery, layout: layout))
        return AnyView(VStack(alignment: .leading, spacing: 1) {
            Group {
                if layout.hasUsedLaneScroll {
                    ScrollViewReader { laneScroll in
                        ScrollView(.horizontal) {
                            plot
                                .overlay(alignment: .topLeading) {
                                    HStack(spacing: 0) {
                                        Color.clear.frame(width: rows.origin(2) + VerticalDimensions.ruler).id(root)
                                        if rows.expanded {
                                            Color.clear.frame(width: Rows.subagentHeading)
                                            ForEach(layout.agentLanes) { lane in
                                                Color.clear.frame(width: rows.height(for: lane.id)).id(lane.id)
                                            }
                                        }
                                    }
                                    .frame(height: 1)
                                    .allowsHitTesting(false)
                                }
                        }
                        .scrollDisabled(!lanesOverflow)
                        .scrollClipDisabled(!lanesOverflow)
                        .onScrollGeometryChange(for: CGFloat.self) {
                            max(0, $0.contentOffset.x + $0.contentInsets.leading)
                        } action: { _, offset in verticalLaneOffset = lanesOverflow ? offset : 0 }
                        .onChange(of: reveal) {
                            if lanesOverflow, let selectedThread, !revealsLane || rows.expanded { laneScroll.scrollTo(selectedThread, anchor: .center) }
                        }
                        .onChange(of: lanesOverflow && subagentsExpanded, initial: true) {
                            if lanesOverflow, let selectedThread, subagentsExpanded { laneScroll.scrollTo(selectedThread, anchor: .center) }
                        }
                    }
                } else {
                    plot
                }
            }
            .frame(width: chartWidth, height: length + 20, alignment: .topLeading)
            .onChange(of: lanesOverflow) {
                if !lanesOverflow, verticalLaneOffset != 0 { verticalLaneOffset = 0 }
            }
            .overlay(alignment: .topLeading) {
                verticalRuler(length: length, domain: domain, range: range, now: now)
            }
            if !untimed.isEmpty {
                Button {
                    openBlock(untimed, preferred: untimed.first)
                } label: {
                    Label("Time not recorded (\(untimed.count))", systemImage: "clock.badge.questionmark")
                }
                .controlSize(.small)
            }
        })
    }

    private func adjacentActivityRange(_ layout: Layout, shell: [SessionShellCommand], range: DateInterval,
                                       domain: DateInterval, delta: CGFloat, length: CGFloat) -> DateInterval? {
        let earlier = delta > 0
        let filter = feedFilter
        let spans = layout.lanes.lazy.flatMap(\.spans).filter {
            filter.includes($0) && $0.start != .distantPast && !hidden.contains($0.category) &&
                (showsMyMessages || $0.item?.kind != "userMessage" || $0.isReviewInput)
        }
        func nearest<S: Sequence>(_ dates: S, to candidate: Date? = nil) -> Date? where S.Element == Date {
            dates.reduce(candidate) { current, date in
                if earlier {
                    return date < range.start && (current.map { date > $0 } ?? true) ? date : current
                }
                return date > range.end && (current.map { date < $0 } ?? true) ? date : current
            }
        }
        let activity = nearest(spans.lazy.compactMap(\.finish), to: nearest(spans.lazy.map(\.start)))
        let target = hidden.contains(.tools) ? activity : nearest(shell.lazy.map(\.started), to: activity)
        guard let nearest = target else { return nil }
        let proposed = WorkflowZoom.pan(range, within: domain, delta: delta, width: length)
        if proposed.contains(nearest) { return proposed }
        // Cross an idle interval in one move, keeping the next recorded activity comfortably inside the window.
        let inset = range.duration * 0.12
        let start = earlier ? nearest.addingTimeInterval(-inset)
            : nearest.addingTimeInterval(inset - range.duration)
        return WorkflowZoom.pan(range, within: domain,
                                delta: CGFloat(range.start.timeIntervalSince(start) / range.duration) * length,
                                width: length)
    }

    private func positionBubbles(_ blocks: [PlotBlock], shell: [SessionShellCommand], range: DateInterval,
                                 length: CGFloat, width: CGFloat) -> [Bubble] {
        var entries: [(position: CGFloat, entry: Bubble.Entry)] = blocks.flatMap { block in
            block.marks.map { mark in
                let individual = PlotBlock(marks: [mark], nearby: block.nearby, rect: block.rect,
                                           message: block.message, primary: mark)
                return (mark.leading, .block(individual))
            }
        }
        entries += shell.map { command in
            let position = 10 + length * command.started.timeIntervalSince(range.start) / range.duration
            return (position, .shell(command))
        }
        entries.sort { ($0.position, $0.entry.id) < ($1.position, $1.entry.id) }
        let expanded = expandedBubble
        let items = entries.map { measuredBubble($0.entry, anchor: $0.position, width: width, expanded: expanded) }
        var rows: [Bubble] = []
        var first = 0
        while first < items.count {
            let item = items[first]
            var end = first + 1
            if item.block?.primary.span.waiting != true {
                while end < items.count, items[end].block?.primary.span.waiting != true,
                      items[end].entry.type == item.entry.type { end += 1 }
            }
            if end == first + 1 {
                rows.append(item)
            } else {
                let id = "group/" + item.id
                let isExpanded = expandedGroup == id
                let headerHeight: CGFloat = 32
                var childTop = headerHeight + 3
                let children = items[first..<end].map { child in
                    let positioned = child.placed(at: childTop)
                    childTop += child.height + 3
                    return positioned
                }
                let entry = Bubble.Entry.group(id: id, children: children, title: item.entry.groupTitle, expanded: isExpanded)
                rows.append(Bubble(entry: entry, anchor: item.anchor, top: 0,
                                   height: isExpanded ? childTop : headerHeight, headerHeight: headerHeight))
            }
            first = end
        }
        return packBubbles(rows.map { (anchor: $0.anchor, bubble: $0) }, length: length)
    }

    private func measuredBubble(_ entry: Bubble.Entry, anchor: CGFloat, width: CGFloat) -> Bubble {
        measuredBubble(entry, anchor: anchor, width: width, expanded: expandedBubble)
    }

    private func measuredBubble(_ entry: Bubble.Entry, anchor: CGFloat, width: CGFloat, expanded: String?) -> Bubble {
        guard case .block(let block) = entry else {
            return Bubble(entry: entry, anchor: anchor, top: 0, height: 36, headerHeight: 36)
        }
        let checkHeight = deliveryCheck(for: block.primary.span.item).map {
            WorkflowDeliveryCheck.height($0, width: width - 24, expanded: expandedDeliveryCheck == $0.originalTurn) + 4
        } ?? 0
        if let request = block.primary.span.request, request.finished == nil, !request.unansweredQuestions.isEmpty {
            return Bubble(entry: entry, anchor: anchor, top: 0,
                          height: questionHeights[request.receipt] ?? 220, headerHeight: Feed.header)
        }
        if expandedCommand == entry.id, block.primary.span.item?.command != nil {
            return Bubble(entry: entry, anchor: anchor, top: 0,
                          height: 24 + 146 + checkHeight, headerHeight: 24)
        }
        if expanded == entry.id, let message = messageText(block) {
            let height = layoutCache.expandedBubbleHeight(message: message, width: width) {
                WorkflowMarkdownMessage.contentHeight(message, width: max(1, width - 20))
            }
            return Bubble(entry: entry, anchor: anchor, top: 0, height: 24 + height + 8 + checkHeight, headerHeight: 24)
        }
        let title = bubbleTitle(block)
        let header = layoutCache.bubbleHeaderHeight(title: title, width: width) {
            bubbleHeaderHeight(title, width: width)
        }
        return Bubble(entry: entry, anchor: anchor, top: 0, height: header + checkHeight, headerHeight: header)
    }

    private func deliveryCheck(for item: Activity?) -> SessionEvaluation.DeliveryCheck? {
        guard let item, item.thread == root, let check = deliveryHistory.checks[root]?[item.turn],
              check.belongs(to: item) else { return nil }
        return check
    }

    private func packBubbles(_ items: [(anchor: CGFloat, bubble: Bubble)], length: CGFloat) -> [Bubble] {
        var next: CGFloat = 2
        var rows = items.map { (anchor, bubble) in
            let top = max(next, anchor - bubble.headerHeight / 2)
            next = top + bubble.height + 5
            return bubble.placed(at: top)
        }
        let total = rows.reduce(CGFloat(0)) { $0 + $1.height + 5 }
        if next > length + 20 && total + 2 <= length + 20 {
            next = length + 20
            for index in rows.indices.reversed() {
                let row = rows[index]
                let top = min(row.top, next - row.height - 5)
                rows[index] = row.placed(at: top)
                next = top
            }
        }
        return rows
    }

    private func reorderBubbles(_ bubbles: [Bubble], viewport: CGRect, length: CGFloat) -> [Bubble] {
        guard !viewport.isEmpty else { return bubbles }
        var changedChildren = false
        func anchor(of child: Bubble) -> CGFloat {
            child.block.map { connectorSourceY($0, viewport: viewport) } ?? child.anchor
        }
        let anchors = bubbles.enumerated().map { index, bubble in
            if case .group(let id, let children, let title, let expanded) = bubble.entry {
                let positions = children.enumerated().map { ($0.offset, anchor(of: $0.element), $0.element) }
                let top = positions.lazy.map { $0.1 }.min() ?? bubble.anchor
                guard expanded else { return (anchor: top, index: index, bubble: bubble) }
                let ordered = positions.sorted { ($0.1, $0.0) < ($1.1, $1.0) }
                guard ordered.enumerated().contains(where: { $0.offset != $0.element.0 }) else {
                    return (anchor: top, index: index, bubble: bubble)
                }
                changedChildren = true
                var position = bubble.headerHeight + 3
                let reordered = ordered.map { child in
                    let card = child.2.placed(at: position)
                    position += child.2.height + 3
                    return card
                }
                let entry = Bubble.Entry.group(id: id, children: reordered, title: title, expanded: true)
                let group = Bubble(entry: entry, anchor: bubble.anchor, top: bubble.top,
                                   height: bubble.height, headerHeight: bubble.headerHeight)
                return (anchor: top, index: index, bubble: group)
            }
            return (anchor: anchor(of: bubble), index: index, bubble: bubble)
        }
        let ordered = anchors.sorted { ($0.anchor, $0.index) < ($1.anchor, $1.index) }
        guard ordered.enumerated().contains(where: { $0.offset != $0.element.index }) else {
            return changedChildren ? anchors.map(\.bubble) : bubbles
        }
        // Reuse chronological slots, not moving the scroll extent when two connectors cross.
        return packBubbles(zip(bubbles, ordered).map { slot, item in (slot.anchor, item.bubble) }, length: length)
    }

    private func shellBubble(_ command: SessionShellCommand, colors: [WorkflowCategory: Color],
                             inspect: @escaping () -> Void) -> some View {
        let failed = command.launchError != nil || (command.result?.exitStatus ?? 0) != 0
        let tint = failed ? Color.red : colors[.tools, default: WorkflowCategory.tools.defaultColor]
        return Button(action: inspect) {
            HStack(spacing: 8) {
                Image(systemName: "terminal").foregroundStyle(tint).frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text("You").font(.caption2).foregroundStyle(.secondary)
                    Text("! " + command.command).font(.caption.weight(.medium)).lineLimit(1)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(command.started, format: .dateTime.hour().minute().second()).monospacedDigit()
                    Text(failed ? "Failed" : command.result != nil ? "Completed" : "Running")
                }
                .font(.caption2).foregroundStyle(failed ? Color.red : .secondary)
            }
            .padding(.horizontal, 8).frame(minHeight: 36)
            .background(.secondary.opacity(0.085), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.22)).allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func verticalRect(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minY + VerticalDimensions.ruler, y: rect.minX, width: rect.height, height: rect.width)
    }

    private func verticalHeaders(_ layout: Layout, rows: Rows, colors: [WorkflowCategory: Color]) -> some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: VerticalDimensions.ruler)
            Color.clear.frame(width: rows.ruler)
            Text("Your messages").lineLimit(1).minimumScaleFactor(0.7).frame(width: rows.height(0))
            Button("Main agent") { workspace.showWorkflowAgent(root, reveal: false) }
                .buttonStyle(.plain).help("Show agent timing").frame(width: rows.height(1)).id(root)
            if rows.showsAgents {
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        subagentsExpanded.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Label("Subagents", systemImage: subagentsExpanded ? "chevron.down" : "chevron.right")
                                .font(.caption2.weight(.semibold))
                            if rows.expanded {
                                Text("\(layout.agentLanes.count) agents").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .help(subagentsExpanded ? "Collapse subagents" : "Expand subagents")
                    .background { subagentsProbe(allowsHitTesting: true) }
                    if rows.expanded {
                        HStack(spacing: 0) {
                            Color.clear.frame(width: Rows.subagentHeading)
                            ForEach(layout.agentLanes) { lane in
                                let title = layout.agentTitles[lane.id] ?? lane.title
                                let guardian = lane.session.isGuardianReview
                                let name = guardian ? "Review" + title.dropFirst(lane.title.count) : title
                                Button(name) { workspace.showWorkflowAgent(lane.id, reveal: false) }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(guardian ? colors[.guardian, default: WorkflowCategory.guardian.defaultColor] : .secondary)
                                    .lineLimit(1).help(title).accessibilityLabel(title)
                                    .frame(width: rows.height(for: lane.id)).id(lane.id)
                            }
                        }
                    }
                }
                .frame(width: rows.total - rows.origin(2), alignment: rows.expanded ? .leading : .center)
            }
        }
        .font(.caption2.weight(.semibold))
        .frame(height: VerticalDimensions.header)
        .background(.quaternary.opacity(0.15))
        .overlay(alignment: .bottom) { Divider() }
    }

    private func verticalPlot(_ tracks: [Projection], blocks: [[PlotBlock]], rows: Rows, length: CGFloat,
                              domain: DateInterval, range: DateInterval, now: Date?, colors: [WorkflowCategory: Color],
                              recovery: WorkflowCommandRecovery?, layout: Layout) -> some View {
        let width = rows.total + VerticalDimensions.ruler
        let selectionFrame = inspectedRange?.intersection(with: range).map { selection in
            CGRect(x: 0, y: 10 + length * selection.start.timeIntervalSince(range.start) / range.duration,
                   width: width, height: length * selection.duration / range.duration)
        }
        return ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                verticalAxis(in: context, tracks: tracks, rows: rows, range: range, length: length, now: now)
                verticalRelations(in: context, blocks: blocks, rows: rows, recovery: recovery, colors: colors)
            }
            .accessibilityHidden(true)
            ForEach(tracks) { track in
                ForEach(blocks[track.id], id: \.activityIdentity) { block in
                    let frame = verticalRect(block.rect)
                    verticalMark(block, colors: colors, recovery: recovery)
                        .frame(width: frame.width, height: frame.height)
                        .animation(reduceMotion ? nil : WorkflowArrivalEffect.animation,
                                   value: block.primary.span.finish)
                        .animation(reduceMotion ? nil : WorkflowArrivalEffect.animation, value: block.primary.span.failed)
                        .modifier(WorkflowArrivalEffect(arrival: layout.arrivals[block.activityIdentity]))
                        .offset(x: frame.minX, y: frame.minY)
                        .background(alignment: .topLeading) {
                            if let test = Self.interactionTarget, test.item == block.primary.span.item?.item {
                                GeometryReader { proxy in
                                    let global = proxy.frame(in: .global)
                                    Color.clear.onChange(of: global, initial: true) {
                                        test.locate(CGPoint(x: global.minX + frame.midX, y: global.minY + frame.midY))
                                    }
                                }
                                .allowsHitTesting(false)
                            }
                        }
                }
                ForEach(track.turns, id: \.id) { turn in
                    if let record = workspace.turns[turn.id] {
                        Button { workspace.revealWorkflowTurn(record, reveal: false) } label: {
                            Color.clear.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .frame(width: 12, height: max(8, turn.trailing - turn.leading))
                        .offset(x: rows.turnRail(track.id) + VerticalDimensions.ruler - 4, y: turn.leading)
                        .help(turn.label + " · " + turnDurationLabel(turn))
                        .accessibilityLabel(turn.label + " turn").accessibilityValue(turnDurationLabel(turn))
                    }
                }
            }
        }
        .frame(width: width, height: length + 20, alignment: .topLeading)
        .overlay {
            WorkflowBrushSurface(brush: rangeBrush, selectionFrame: selectionFrame)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .modifier(plotMagnification(domain: domain, live: now != nil, length: length, axis: \.y))
        .contextMenu { plotRangeMenu(range: range, domain: domain, live: now != nil) }

    }

    private func verticalRuler(length: CGFloat, domain: DateInterval, range: DateInterval,
                               now: Date?) -> some View {
        let measure = Self.timeRulerTarget != nil
        return Canvas { context, _ in
                drawVerticalTicks(in: context, width: VerticalDimensions.ruler, range: range,
                                  length: length, now: now, labels: true)
            }
            .frame(width: VerticalDimensions.ruler, height: length + 20)
            .contentShape(Rectangle())
            .onGeometryChange(for: CGRect.self) { measure ? $0.frame(in: .global) : .zero } action: {
                if !$0.isEmpty { Self.timeRulerTarget?($0) }
            }
            .gesture(DragGesture(minimumDistance: 4).onChanged {
                rangeBrush.update(from: $0.startLocation.y, to: $0.location.y, width: length, viewport: range)
            }.onEnded {
                defer { rangeBrush.clear() }
                guard let base = rangeBrush.viewport,
                      let interval = WorkflowZoom.brush(from: $0.startLocation.y, to: $0.location.y, width: length, in: base) else { return }
                inspect(interval, viewport: base, in: domain, live: now != nil)
            })
            .background {
                WorkflowPanSurface { delta in
                    guard pinch == nil, range.duration < domain.duration else { return false }
                    let next = WorkflowZoom.pan(range, within: domain, delta: delta, width: length)
                    guard next != range else { return false }
                    setRange(next, in: domain, live: now != nil)
                    return true
                }
                .allowsHitTesting(false)
            }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func verticalAxis(in context: GraphicsContext, tracks: [Projection], rows: Rows, range: DateInterval,
                              length: CGFloat, now: Date?) {
        let chartWidth = rows.total + VerticalDimensions.ruler
        for track in tracks {
            let origin = rows.trackOrigin(track.id) + VerticalDimensions.ruler
            let next = track.id + 1 < tracks.count ? rows.trackOrigin(track.id + 1) + VerticalDimensions.ruler : chartWidth
            if track.id.isMultiple(of: 2) {
                context.fill(Path(CGRect(x: origin, y: 0, width: next - origin, height: length + 20)),
                             with: .color(.secondary.opacity(0.045)))
            }
            context.fill(Path(CGRect(x: origin, y: 0, width: 1, height: length + 20)), with: .color(.secondary.opacity(0.24)))
        }
        drawVerticalTicks(in: context, width: chartWidth, range: range, length: length, now: now, labels: false)
        for track in tracks {
            for turn in track.turns {
                let selected = workspace.workflowInspectorDestination == .turn(turn.id)
                let x = rows.turnRail(track.id) + VerticalDimensions.ruler
                let frame = CGRect(x: x, y: turn.leading, width: turn.longest ? 5 : 4, height: max(3, turn.trailing - turn.leading))
                context.fill(Path(roundedRect: frame, cornerRadius: 2),
                             with: .color(selected ? .blue : .indigo.opacity(turn.running || turn.longest ? 1 : 0.65)))
                if track.id == 1 && frame.height >= 20 {
                    context.draw(Text(turnDurationLabel(turn)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                                 at: CGPoint(x: x - 4, y: frame.maxY - 6), anchor: .trailing)
                }
            }
        }
    }

    private func tickStep(duration: TimeInterval, slots: CGFloat) -> TimeInterval {
        let units: [Double] = [0.001, 0.002, 0.005, 0.01, 0.02, 0.05, 0.1, 0.25, 0.5,
                               1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 14400, 43200, 86400]
        let target = duration / max(1, slots)
        return units.first { $0 >= target } ?? ceil(target / 86400) * 86400
    }

    private func drawVerticalTicks(in context: GraphicsContext, width: CGFloat, range: DateInterval,
                                   length: CGFloat, now: Date?, labels: Bool) {
        let step = tickStep(duration: range.duration, slots: length / 80)
        let start = range.start.timeIntervalSince1970
        let end = range.end.timeIntervalSince1970
        let format: Date.FormatStyle = step < 1 ? .dateTime.minute().second().secondFraction(.fractional(3))
            : step < 60 ? .dateTime.hour().minute().second() : .dateTime.hour().minute()
        let showsLatest = now == range.end
        func tick(_ timestamp: Double, label: @autoclosure () -> String, tint: Color) {
            let y = 10 + length * (timestamp - start) / range.duration
            let tickX: CGFloat = labels ? width - 8 : 0
            context.fill(Path(CGRect(x: tickX, y: y, width: width - tickX, height: 1)),
                         with: .color(tint.opacity(tint == .blue ? 0.8 : 0.18)))
            if labels {
                context.draw(Text(label()).font(.system(size: 10, design: .monospaced)).foregroundStyle(tint),
                             at: CGPoint(x: 5, y: y), anchor: .leading)
            }
        }
        for time in stride(from: ceil(start / step) * step, through: end, by: step) {
            if showsLatest && (end - time) * length / range.duration < 18 { continue }
            tick(time, label: Date(timeIntervalSince1970: time).formatted(format), tint: .secondary)
        }
        if showsLatest { tick(end, label: Date(timeIntervalSince1970: end).formatted(format), tint: .blue) }
    }

    private func verticalRelations(in context: GraphicsContext, blocks: [[PlotBlock]], rows: Rows,
                                   recovery: WorkflowCommandRecovery?, colors: [WorkflowCategory: Color]) {
        func rect(_ id: String) -> CGRect? {
            blocks.joined().first(where: { $0.marks.contains { $0.span.id == id } }).map { verticalRect($0.rect) }
        }
        let tint = colors[.agents, default: WorkflowCategory.agents.defaultColor]
        if let item = workspace.activity, let handoff = item.delegation, handoff.tool == .wait,
           let target = handoff.recipients.compactMap({ rows.agentPlots[$0.thread] }).min(), let wait = rect(item.id) {
            let x = rows.turnRail(target) + VerticalDimensions.ruler
            let y = wait.midY
            var path = Path()
            path.move(to: CGPoint(x: wait.maxX, y: y))
            path.addLine(to: CGPoint(x: x, y: y))
            context.stroke(path, with: .color(tint), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            let names = handoff.recipients.map { recipient in
                workspace.sessions[recipient.thread].map(workspace.workflowAgentTitle) ?? recipient.path ?? recipient.thread
            }
            let label = names.isEmpty ? "Waiting for subagent" : "Waiting on " + names.formatted(.list(type: .and))
            context.draw(Text(label).font(.caption2.weight(.semibold)).foregroundStyle(tint),
                         at: CGPoint(x: wait.maxX + 6, y: y - 7), anchor: .leading)
        }
        if let recovery, let failed = rect(recovery.failure.id), let success = rect(recovery.success.id), failed != success {
            let from = CGPoint(x: failed.maxX, y: failed.maxY)
            let to = CGPoint(x: success.maxX, y: success.minY)
            var path = Path()
            path.move(to: from)
            path.addCurve(to: to, control1: CGPoint(x: from.x + 22, y: from.y + 10),
                         control2: CGPoint(x: to.x + 22, y: to.y - 10))
            context.stroke(path, with: .color(.green), style: StrokeStyle(lineWidth: 1.3, dash: [4, 3]))
        }
    }

    private func visibleBubbles(_ bubbles: [Bubble], viewport: CGRect, fallback: CGFloat) -> ArraySlice<Bubble> {
        let overscan = viewport.isEmpty ? fallback : viewport.height
        let minY = viewport.minY - overscan
        let maxY = viewport.maxY + overscan
        func boundary(where included: (Bubble) -> Bool) -> Int {
            var low = 0
            var high = bubbles.count
            while low < high {
                let middle = low + (high - low) / 2
                if included(bubbles[middle]) { high = middle }
                else { low = middle + 1 }
            }
            return low
        }
        let first = boundary { $0.top + $0.height >= minY }
        let end = boundary { $0.top > maxY }
        return bubbles[first..<max(first, end)]
    }

    private func connectorSourceY(_ block: PlotBlock, viewport: CGRect) -> CGFloat {
        let rect = verticalRect(block.rect)
        let started = min(rect.maxY, max(rect.minY, block.primary.leading))
        guard !block.message, rect.height > WorkflowMark.labeledWidth, !viewport.isEmpty else { return started }
        let top = max(rect.minY, viewport.minY)
        let bottom = min(rect.maxY, viewport.maxY)
        guard top <= bottom else { return rect.maxY < viewport.minY ? rect.maxY : rect.minY }
        return min(bottom, max(top, viewport.minY + viewport.height * 0.65))
    }

    private func connectorRoutes(_ bubbles: ArraySlice<Bubble>, chartWidth: CGFloat, viewport: CGRect) -> [ConnectorRoute] {
        bubbles.flatMap { bubble -> [ConnectorRoute] in
            if case .group(_, _, _, true) = bubble.entry { return [] }
            return bubble.items.compactMap { item -> ConnectorRoute? in
                guard let block = item.block, !block.rect.isEmpty else { return nil }
                let rect = verticalRect(block.rect)
                let x = min(chartWidth, max(VerticalDimensions.ruler, rect.maxX - verticalLaneOffset))
                // Nearby messages can share a rounded marker. Its center is on the painted right edge.
                let y = block.message ? rect.midY : connectorSourceY(block, viewport: viewport)
                let targetY = bubble.top + min(18, bubble.headerHeight / 2)
                return ConnectorRoute(block: block, source: CGPoint(x: x, y: y),
                                      end: CGPoint(x: chartWidth + VerticalDimensions.connector, y: targetY),
                                      bendX: chartWidth)
            }
        }
    }

    private func connectorDeflection(_ route: ConnectorRoute, selected: ConnectorRoute?) -> CGFloat {
        guard let selected, selected.block.id != route.block.id else { return 0 }
        let distance = route.middleY - selected.middleY
        let proximity = max(0, 1 - abs(distance) / 34)
        let goesUp = distance == 0 ? route.end.y < selected.end.y : distance < 0
        return (goesUp ? -8 : 8) * proximity
    }

    private func verticalConnectors(_ bubbles: ArraySlice<Bubble>, chartWidth: CGFloat, colors: [WorkflowCategory: Color],
                                    viewport: CGRect, arrivals: WorkflowArrivals) -> some View {
        let routes = connectorRoutes(bubbles, chartWidth: chartWidth, viewport: viewport)
        Self.connectorEndpointsTarget?(routes.map { ($0.block.id, $0.source, $0.end) })
        let focused = routes.first { selected($0.block) }
        let targetID = Self.connectorTarget?.id
        let measured = routes.first { $0.block.id == targetID }
        let measuredOffset = measured.map { connectorDeflection($0, selected: focused) } ?? 0
        let drawnRoutes: [ConnectorRoute]
        if viewport.isEmpty || focused != nil || returningCard != nil {
            drawnRoutes = routes
        } else {
            // Leave room for the stroke and a deflection animation settling after deselection.
            let drawingBounds = viewport.insetBy(dx: 0, dy: -9)
            drawnRoutes = routes.filter {
                min($0.source.y, $0.end.y) <= drawingBounds.maxY
                    && max($0.source.y, $0.end.y) >= drawingBounds.minY
            }
        }
        return ZStack {
            ForEach(drawnRoutes, id: \.block.activityIdentity) { route in
                let active = route.block.id == focused?.block.id
                let deflection = connectorDeflection(route, selected: focused)
                ConnectorShape(route: route, deflection: deflection, animatesEnd: returningCard != nil)
                    .stroke(active ? Color.primary.opacity(0.57) : bubbleTint(route.block, colors: colors).opacity(0.42),
                            style: StrokeStyle(lineWidth: active ? 1.4 : 1, lineCap: .round))
                    .animation(.easeInOut(duration: 0.18), value: deflection)
                    .modifier(WorkflowArrivalEffect(arrival: arrivals[route.block.activityIdentity]))
                    .zIndex(active ? 1 : 0)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
        .onGeometryChange(for: ConnectorProbe?.self) { proxy in
            guard let measured else { return nil }
            let origin = proxy.frame(in: .global).origin
            return ConnectorProbe(midpoint: CGPoint(x: origin.x + measured.middleX,
                                                    y: origin.y + measured.middleY + measuredOffset * 0.75),
                                  endpoint: CGPoint(x: origin.x + measured.end.x, y: origin.y + measured.end.y),
                                  sourceY: measured.source.y)
        } action: { probe in
            if let probe { Self.connectorTarget?.locate(probe.midpoint, probe.endpoint, probe.sourceY) }
        }
        .onChange(of: measured?.source.y, initial: true) { _, sourceY in
            Self.connectorMotionTarget?(sourceY)
        }
    }

    private func selectConnector(at point: CGPoint, bubbles: ArraySlice<Bubble>, plot: [PlotBlock], chartWidth: CGFloat) {
        guard point.x >= VerticalDimensions.ruler, point.x < chartWidth + VerticalDimensions.connector else { return }
        if point.x < chartWidth, plot.contains(where: {
            verticalRect($0.rect).offsetBy(dx: -verticalLaneOffset, dy: 0).contains(point)
        }) { return }
        let routes = connectorRoutes(bubbles, chartWidth: chartWidth, viewport: connectorGeometry.viewport)
        let focused = routes.first { selected($0.block) }
        var hit: PlotBlock?
        var tolerance: CGFloat = 10
        for route in routes {
            let path = ConnectorShape(route: route, deflection: connectorDeflection(route, selected: focused)).path(in: .zero)
            guard path.boundingRect.insetBy(dx: -5, dy: -5).contains(point) else { continue }
            while tolerance > 0, path.strokedPath(StrokeStyle(lineWidth: tolerance, lineCap: .round)).contains(point) {
                hit = route.block
                tolerance -= 2
            }
        }
        if let hit { selectVerticalBlock(hit) }
    }

    private func verticalBubbleList(_ bubbles: ArraySlice<Bubble>, width: CGFloat, height: CGFloat,
                                    colors: [WorkflowCategory: Color], recovery: WorkflowCommandRecovery?,
                                    arrivals: WorkflowArrivals, inspect: @escaping (Bubble) -> Void) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(bubbles, id: \.activityIdentity) { bubble in
                let measureCard = Self.verticalRenderedCardTarget?.ids.contains(bubble.id) == true
                verticalCard(bubble, width: width, colors: colors, recovery: recovery) { inspect(bubble) }
                    .frame(width: width, height: bubble.height, alignment: .topLeading)
                    .background {
                        if measureCard {
                            Color.clear.onGeometryChange(for: CGRect.self) {
                                $0.frame(in: .global)
                            } action: { frame in
                                Self.verticalRenderedCardTarget?.locate(bubble.id, frame)
                            }
                        }
                    }
                    .modifier(WorkflowArrivalEffect(arrival: bubble.arrival(in: arrivals), displacement: 4))
                    .offset(y: bubble.top)
                    .zIndex(pinnedCard?.card.id == bubble.id ? 1 : 0)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .padding(.leading, VerticalDimensions.connector)
    }

    @ViewBuilder
    private func verticalCard(_ bubble: Bubble, width: CGFloat, colors: [WorkflowCategory: Color],
                              recovery: WorkflowCommandRecovery?, inspect: @escaping () -> Void) -> some View {
        switch bubble.entry {
        case .block(let block):
            if let request = block.primary.span.request, request.finished == nil, !request.unansweredQuestions.isEmpty {
                inlineQuestion(request, span: block.primary.span, inspect: inspect)
            } else {
                verticalBubble(block, bubble: bubble, colors: colors, recovery: recovery, inspect: inspect)
            }
        case .shell(let command):
            shellBubble(command, colors: colors, inspect: inspect)
        case .group(let id, let children, let title, let expanded):
            let active = children.contains { $0.block.map { selected($0) } ?? false }
            let measuresDisclosure = Self.groupDisclosureTarget?.id == id
            ZStack(alignment: .topLeading) {
                Button {
                    expandedGroup = expanded ? nil : id
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "chevron.right")
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                            .font(.caption2.weight(.semibold))
                            .frame(width: 14)
                        if let first = children.first?.block?.primary.span {
                            WorkflowIcon.image(first.typeIcon).foregroundStyle(first.tint(colors))
                        }
                        Text(title).font(.caption.weight(.medium))
                        Text("· " + children.count.formatted())
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Spacer()
                        if let date = children.first?.block?.primary.span.start {
                            Text(date, format: .dateTime.hour().minute().second())
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(width: width, height: bubble.headerHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel((expanded ? "Collapse " : "Expand ") + title)
                .accessibilityValue(children.count.formatted())
                .background(.secondary.opacity(0.085), in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(.primary.opacity(active ? 0.48 : 0.14), lineWidth: active ? 1.2 : 1)
                        .allowsHitTesting(false)
                }
                .onGeometryChange(for: CGRect.self) {
                    measuresDisclosure ? $0.frame(in: .global) : .zero
                } action: { frame in
                    if !frame.isEmpty { Self.groupDisclosureTarget?.locate(frame) }
                }
            }
        }
    }

    private func selected(_ block: PlotBlock) -> Bool {
        block.marks.contains { selected($0.span) }
    }

    private func selected(_ span: Span) -> Bool {
        span.id == workspace.selectedActivity || span.id == workspace.selectedRequest
    }

    private func selectVerticalBlock(_ block: PlotBlock) {
        if selected(block) {
            workspace.clearInspectorSelection()
        } else {
            openBlock(block.nearby, preferred: block.primary.span)
        }
    }

    private func bubbleTint(_ block: PlotBlock, colors: [WorkflowCategory: Color]) -> Color {
        let span = block.primary.span
        return span.failed ? .red : span.tint(colors)
    }

    private func verticalMark(_ block: PlotBlock, colors: [WorkflowCategory: Color],
                              recovery: WorkflowCommandRecovery?) -> some View {
        let span = block.primary.span
        let tint = span.tint(colors)
        let focus = selected(block)
        let status: Color? = span.failed ? .red : span.waiting ? .orange
            : block.marks.contains { $0.span.id == recovery?.success.id } ? .green : nil
        let linked = block.marks.contains { related.contains($0.span.id) }
        let control = Button {
            selectVerticalBlock(block)
        } label: {
            let shape = RoundedRectangle(cornerRadius: 3)
            shape.fill(tint.opacity(block.rect.width > 24 && !block.message ? 0.19 : 0.8))
                .overlay(alignment: .leading) {
                    if block.rect.width > 24 && !block.message { Capsule().fill(tint).frame(width: 2) }
                }
                .overlay {
                    if let status { shape.strokeBorder(status, lineWidth: 1.2) }
                    if focus {
                        shape.strokeBorder(Color.primary.opacity(0.56), lineWidth: 1.2).padding(-1)
                    } else if linked {
                        shape.strokeBorder(Color.blue, lineWidth: 1.5).padding(-2)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(blockHelp(block))
        .accessibilityLabel([span.toolKind?.title, span.overviewName].compactMap { $0 }.joined(separator: " · "))
        .accessibilityValue(block.primary.elapsed.map(duration) ?? "")
        .accessibilityHint("Open in Inspector")
        return blockContext(control, block: block)
    }

    private func messageText(_ block: PlotBlock) -> String? {
        guard block.marks.count == 1, !block.primary.span.isReviewInput, let item = block.primary.span.item,
              item.kind == "userMessage" || item.kind == "agentMessage",
              let detail = item.detail, !detail.isEmpty else { return nil }
        return detail
    }

    private func bubbleSource(_ span: Span) -> String {
        if let qualifier = span.item?.claudeMessageQualifier { return "You · " + qualifier }
        return span.source ?? (span.item?.kind == "userMessage" ? "You" : "Main agent")
    }

    private func expandBubbleButton(_ id: String) -> some View {
        let expanded = expandedBubble == id
        return Button {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.72)) {
                expandedBubble = expanded ? nil : id
            }
        } label: {
            Image(systemName: "chevron.right")
                .rotationEffect(.degrees(expanded ? 90 : 0))
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 5)
            .frame(minHeight: 22)
            .background(.secondary.opacity(0.12), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(expanded ? "Collapse" : "Read message")
    }

    private func bubbleTitle(_ block: PlotBlock) -> String {
        let span = block.primary.span
        if let request = span.request {
            return request.finished == nil ? request.waitLabel + " · " + request.title : request.title
        }
        guard let message = messageText(block) else { return span.operationName }
        return span.item?.kind == "agentMessage" ? span.agentPreview(message) : message
    }

    private func bubbleHeaderHeight(_ title: String, width: CGFloat) -> CGFloat {
        let font = NSFont.systemFont(ofSize: VerticalDimensions.previewFontSize, weight: .medium)
        let layoutLine = font.ascender - font.descender + font.leading
        let limit = CGFloat(VerticalDimensions.previewLines)
        let size = (title as NSString).boundingRect(
            with: CGSize(width: max(1, width - VerticalDimensions.previewInset), height: ceil(layoutLine) * limit),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        let lines = min(limit, max(1, (size.height / layoutLine).rounded()))
        return 24 + lines * (ceil(layoutLine) + 2)
    }

    private func inlineQuestion(_ request: HumanRequest, span: Span, inspect: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: inspect) {
                HStack(spacing: 10) {
                    Image(systemName: "questionmark.circle").font(.title3).foregroundStyle(.orange)
                    Text(bubbleSource(span)).font(Feed.heading)
                    Text("Question").foregroundStyle(.orange)
                    Spacer()
                    Text(span.start, format: .dateTime.hour().minute().second()).monospacedDigit().foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }
            .font(Feed.metadata).buttonStyle(.plain)
            WorkflowQuestions(workspace: workspace, request: request, inline: true)
                .environment(\.sessionViewScope, "request/" + request.id)
            if workspace.awaitingAcknowledgement.contains(request.id) {
                Label("Waiting for \(request.platform.title) to confirm", systemImage: "clock").font(Feed.metadata)
            }
        }
        .padding(.horizontal, Feed.inset).padding(.vertical, 12)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .leading) { Rectangle().fill(.orange).frame(width: 3) }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.24)) }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height in
            if questionHeights[request.receipt] != height { questionHeights[request.receipt] = height }
        }
    }

    private func copyControl(_ value: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
        } label: {
            Image(systemName: "doc.on.doc").frame(width: 22, height: 22)
        }
        .buttonStyle(.plain).help("Copy").accessibilityLabel("Copy")
    }

    private func commandPreview(_ command: String, output: String?, exit: Int?, inspect: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(command).lineLimit(1).textSelection(.enabled)
                Spacer(minLength: 4)
                copyControl(command)
            }
            .padding(.horizontal, 12).frame(height: 32)
            .background(.secondary.opacity(0.09))
            Divider()
            Text(output.map { String($0.prefix(1200)) } ?? "Output unavailable")
                .lineLimit(3).lineSpacing(3).textSelection(.enabled)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, 12).padding(.vertical, 6)
            Divider()
            HStack {
                if let exit {
                    Text("Exit \(exit)").foregroundStyle(exit == 0 ? Color.secondary : Color.red)
                }
                Spacer()
                Button("Show full output", action: inspect).buttonStyle(.link)
            }
            .font(Feed.metadata).padding(.horizontal, 12).frame(height: 29)
        }
        .font(Feed.code)
        .frame(height: 136)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.secondary.opacity(0.25)) }
    }

    private func verticalBubble(_ block: PlotBlock, bubble: Bubble, colors: [WorkflowCategory: Color],
                                recovery: WorkflowCommandRecovery?, inspect: @escaping () -> Void) -> some View {
        let id = bubble.id
        let mark = block.primary
        let span = mark.span
        let tint = bubbleTint(block, colors: colors)
        let focus = selected(block)
        let recovered = span.id == recovery?.success.id
        let status = span.item?.result == "queued" ? nil : span.failed ? "Failed" : recovered ? "Recovered"
            : span.request.map { $0.finished == nil ? nil : $0.closedLabel } ?? span.item?.statusLabel
        let message = messageText(block)
        let command = span.item?.command
        let measuring = Self.feedControlTarget != nil
        let commandOpen = command != nil && expandedCommand == id
        let expanded = expandedBubble == id && message != nil
        let title = bubbleTitle(block)
        let cardTargetID = Self.cardTarget?.id
        let measuresCard = span.id == cardTargetID
        let measuresDisclosure = Self.messageDisclosureTarget?.id == id
        let measuresExpanded = Self.expandedMessageTarget?.id == id
        let showDetails = {
            if span.item?.result == "queued" || span.item?.result == "pending" { expandedBubble = expanded ? nil : id }
            else { inspect() }
        }
        let card = VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Button(action: showDetails) {
                        HStack(spacing: 8) {
                            WorkflowIcon.image(span.typeIcon).foregroundStyle(tint).frame(width: 14)
                            Text(command != nil ? "Shell command" : bubbleSource(span))
                                .lineLimit(1)
                            if let source = span.source, command != nil {
                                Text(source).lineLimit(1)
                            } else if span.item?.messagePhase == "final_answer" {
                                Text("Final reply").lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            let timing = mark.elapsed.flatMap { $0 > 0 ? duration($0) : nil }
                            Text([status, timing].compactMap { $0 }.joined(separator: " · "))
                                .lineLimit(1)
                                .foregroundStyle(span.failed || recovered ? tint : .secondary)
                            Text(span.start, format: .dateTime.hour().minute().second()).monospacedDigit()
                                .fixedSize()
                        }
                        .frame(maxWidth: .infinity, minHeight: 22)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHidden(!expanded && !commandOpen)
                    if let message { copyControl(message) }
                    if message != nil {
                        expandBubbleButton(id)
                            .onGeometryChange(for: CGRect.self) { measuresDisclosure ? $0.frame(in: .global) : .zero } action: {
                                if !$0.isEmpty { Self.messageDisclosureTarget?.locate($0) }
                            }
                    } else if command != nil {
                        Button { expandedCommand = commandOpen ? nil : id } label: {
                            Image(systemName: "chevron.right").rotationEffect(.degrees(commandOpen ? 90 : 0))
                                .font(.caption2.weight(.semibold))
                                .frame(width: 20, height: 22)
                                .background(.secondary.opacity(0.12), in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .onGeometryChange(for: CGRect.self) { measuring ? $0.frame(in: .global) : .zero } action: {
                            Self.feedControlTarget?(span.item?.item ?? id, $0)
                        }
                        .accessibilityLabel(commandOpen ? "Collapse command" : "Expand command")
                    }
                }
                .font(.caption2).foregroundStyle(.secondary)
                if !expanded && !commandOpen {
                    Button(action: showDetails) {
                        Text(title)
                            .font(.system(size: VerticalDimensions.previewFontSize, weight: .medium))
                            .lineLimit(VerticalDimensions.previewLines)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .padding(.leading, 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(focus ? .isSelected : [])
                    .accessibilityValue(span.item?.claudeMessageQualifier.map { "You · " + $0 } ?? "")
                    .accessibilityHint(span.item?.result == "queued" ? "Expand message"
                                       : focus ? "Close Inspector" : "Open in Inspector")
                    .onGeometryChange(for: CGRect.self) {
                        measuresCard ? $0.frame(in: .global) : .zero
                    } action: { frame in
                        if !frame.isEmpty { Self.cardTarget?.locate(frame, bubble.headerHeight) }
                    }
                }
            }
            .frame(height: bubble.headerHeight, alignment: .topLeading)
            if commandOpen, let command {
                commandPreview(command, output: span.item?.commandOutput ?? span.item?.diagnostics?.output,
                               exit: span.item?.exitCode, inspect: showDetails)
                    .padding(.bottom, 10)
            } else if expanded, let message {
                Divider()
                WorkflowMarkdownMessage(text: message,
                                        suffix: span.item?.claudeMessageQualifier == nil && span.item?.isSteeredUserMessage == true
                                            ? "Steered" : nil,
                                        fontSize: NSFont.smallSystemFontSize, openDetails: showDetails)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
                .onGeometryChange(for: CGRect.self) { measuresExpanded ? $0.frame(in: .global) : .zero } action: {
                    if !$0.isEmpty { Self.expandedMessageTarget?.locate($0) }
                }
            }
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .background(span.category == .messages || span.failed || span.request != nil
                    ? tint.opacity(0.12) : Color.secondary.opacity(0.085),
                    in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            let border = span.failed || span.waiting ? tint.opacity(0.62) : Color.secondary.opacity(0.22)
            RoundedRectangle(cornerRadius: 6).strokeBorder(focus ? Color.primary.opacity(0.53) : border, lineWidth: focus ? 1.2 : 1)
                .allowsHitTesting(false)
        }
        return VStack(alignment: .leading, spacing: 4) {
            card
            if let check = deliveryCheck(for: span.item) {
                WorkflowDeliveryCheck(check: check, expandedTurn: $expandedDeliveryCheck)
                    .padding(.horizontal, 12)
            }
        }
        .contextMenu {
            if let item = span.item, item.result == "queued" {
                queuedClaudeMessageActions(workspace, item: item)
            }
        }
        .background(alignment: .topLeading) {
            let tracksPoint = block.marks.contains { $0.span.id == Self.liveActivityTarget?.id }
            let tracksFrame = block.marks.contains { $0.span.id == Self.liveActivityFrameTarget?.id }
            if tracksPoint || tracksFrame {
                Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    if tracksPoint { Self.liveActivityTarget?.locate(CGPoint(x: frame.midX, y: frame.midY)) }
                    if tracksFrame { Self.liveActivityFrameTarget?.locate(frame) }
                }
            }
        }
    }

    private enum FeedEvent: Identifiable {
        case activity(Span), shell(SessionShellCommand), group(Span, Int)

        var id: String {
            switch self {
            case .activity(let span): span.id
            case .group(let span, _): "batch/" + span.id
            case .shell(let command): command.id.uuidString
            }
        }
        var date: Date {
            switch self {
            case .activity(let span), .group(let span, _): span.start
            case .shell(let command): command.started
            }
        }
        var span: Span? {
            if case .activity(let span) = self { return span }
            return nil
        }
    }

    @SessionRemembered("workflow.feed.openGroups") private var openGroups: Set<String> = []

    // Only compress adjacent, successful events. A chart selection must remain addressable.
    private static func displayedEvents(_ events: [FeedEvent], openGroups: Set<String>, selectedID: String?,
                                        recovered: Set<String>) -> [FeedEvent] {
        var result: [FeedEvent] = []
        var i = 0
        while i < events.count {
            let first = events[i]
            i += 1
            guard let span = first.span, let item = span.item, !span.failed, !span.current, !recovered.contains(span.id),
                  span.isRoutineHook || (item.kind == "commandExecution" && item.exitCode == 0) else {
                result.append(first)
                continue
            }
            let start = i - 1
            while i < events.count, let next = events[i].span, !next.current, !next.failed, !recovered.contains(next.id),
                  let other = next.item, other.kind == item.kind, other.thread == item.thread,
                  other.turn == item.turn, next.isRoutineHook || other.exitCode == 0 { i += 1 }
            if i == start + 1 { result.append(first); continue }
            let group = FeedEvent.group(span, i - start)
            result.append(group)
            let members = events[start..<i]
            if openGroups.contains(group.id) {
                result.append(contentsOf: members)
            } else if let selected = members.first(where: { $0.id == selectedID }) {
                result.append(selected)
            }
        }
        return result
    }

    @SessionRemembered("workflow.feed.unread") private var unread = 0
    @SessionRemembered("workflow.activity.follow") private var followsFeed = true
    @VisitState private var userScrolling = false

    private struct FeedScope: Equatable {
        let filter: FeedFilter
        let hidden: Set<WorkflowCategory>
        let showsMyMessages: Bool
        let focus: String?
        let selected: String?
    }

    private struct FeedSnapshot: Equatable {
        let scope: FeedScope
        let ids: [String]
    }

    private func horizontalFeed(_ layout: Layout, colors: [WorkflowCategory: Color], live: Bool) -> some View {
        let pending = layout.waits.reversed().filter { $0.finished == nil }
        let focus = pending.first { $0.id == pendingFocus }?.id
        let filter = feedFilter
        let shell = workspace.chatShellCommands[root] ?? []
        let scope = FeedScope(filter: filter, hidden: hidden, showsMyMessages: showsMyMessages,
                              focus: focus, selected: pending.isEmpty ? nil : workspace.selectedActivity)
        let events = layout.filteredEvents(for: scope, pending: pending)
        let commands = shell.filter { !hidden.contains(.tools) && filter.includes($0, root: root) }
        let visible = commands.isEmpty ? events : (events + commands.map(FeedEvent.shell)).sorted { $0.date < $1.date }
        let selected = workspace.selectedActivity ?? workspace.selectedRequest
        let reply = visible.last { $0.span?.item?.kind == "agentMessage" }
        return VStack(spacing: 0) {
            HStack(spacing: 4) {
                activityHeader(layout, pending: pending)
                if !visible.isEmpty, !followsFeed || (live && !following) {
                    Button {
                        if live { zoom = nil; frozen = nil; setFollowing(true) }
                        feedJump = FeedJump(id: nil)
                    } label: {
                        Label(unread > 0 ? "\(unread) new" : "Latest", systemImage: "arrow.down")
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { Self.jumpToLatestTarget?($0) }
                    .controlSize(.small).fixedSize()
                }
                WorkflowMessageFilter(isOn: $showsMyMessages).fixedSize()
                if let reply {
                    Button {
                        followsFeed = false
                        feedJump = FeedJump(id: reply.id)
                    } label: { Image(systemName: "text.bubble").frame(width: 24, height: 24) }
                    .buttonStyle(.plain).help("Jump to latest agent reply")
                    .accessibilityLabel("Jump to latest agent reply")
                }
            }
            .padding(.horizontal, 8).frame(height: Feed.header)
            Divider()
            if workspace.workflowInspectorDestination != nil && selected == nil {
                inlineDetails
            }
            feedScroll(visible, scope: scope, hasShell: !commands.isEmpty, layout: layout, colors: colors, live: live)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: feedFilter) { pendingFocus = nil }
        .onChange(of: hidden) { pendingFocus = nil }
        .onChange(of: pending.map(\.id)) {
            if focus == nil, let previous = pendingFocus {
                if workspace.selectedRequest == previous { workspace.clearInspectorSelection() }
                pendingFocus = nil
            }
        }
    }

    private var inlineDetails: some View {
        InspectorView(workspace: workspace, close: workspace.clearInspectorSelection, explain: explain)
            .frame(height: 260)
    }

    private func activityFooter(_ item: Activity) -> some View {
        let related = workspace.workflowRelatedActivity(to: .activity(item.id))
        let nearby = workspace.workflowSelection.filter { $0 != .activity(item.id) && !related.contains($0) }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                if item.kind == "userMessage" {
                    if let sent = item.started ?? item.finished ?? workspace.turns[item.turn]?.started {
                        Text("Sent \(sent.formatted(date: .omitted, time: .standard))")
                    }
                } else {
                    if let start = item.started { Text("Started \(start.formatted(date: .omitted, time: .standard))") }
                    if let end = item.finished {
                        let time = end.formatted(date: .omitted, time: .standard)
                        Text(item.finishedWithTurn == true ? "Turn ended \(time)" : "Ended \(time)")
                    }
                    if item.kind == "agentMessage", let seconds = activityDuration(item) {
                        Text(durationLabel(seconds))
                    }
                }
                if let turn = workspace.turns[item.turn] {
                    Button("View turn", systemImage: "arrow.turn.up.right") { workspace.revealWorkflowTurn(turn) }
                }
                if let explain {
                    Button("Explain", systemImage: "sparkles") { explain(.activity(item.id)) }
                        .background { WorkView.sessionInsightProbe("event-explain") }
                }
            }
            .monospacedDigit()
            .controlSize(.small)
            .buttonStyle(.bordered)
            messageLinks("Related activity", related)
            messageLinks("Nearby activity", nearby)
        }
        .font(Feed.metadata)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func messageLinks(_ title: LocalizedStringKey, _ entries: [Workspace.WorkflowSelection]) -> some View {
        if !entries.isEmpty {
            DisclosureGroup(title) {
                ForEach(entries, id: \.self) { entry in
                    Button { workspace.locateWorkflowEntry(entry) } label: {
                        switch entry {
                        case .activity(let id): Text(verbatim: workspace.workflowActivity(id)?.title ?? id)
                        case .request(let id): Text(verbatim: workspace.requests[id]?.title ?? id)
                        }
                    }.buttonStyle(.borderless).lineLimit(1)
                }
            }
        }
    }

    @ViewBuilder
    private func payloadContent(_ value: String, structured: Bool) -> some View {
        if structured {
            InspectorContent(raw: value, markdown: false, monospaced: true, framedCode: false)
        } else {
            Text(verbatim: value).font(Feed.commandFont).textSelection(.enabled)
        }
    }

    private func payload(_ title: LocalizedStringKey, icon: String, value: String, structured: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Label(title, systemImage: icon).foregroundStyle(.secondary)
                Spacer()
                copyControl(value)
            }
            ViewThatFits(in: .vertical) {
                payloadContent(value, structured: structured).fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    payloadContent(value, structured: structured)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxHeight: 220, alignment: .topLeading)
        }
        .font(Feed.metadata)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
    }

    @ViewBuilder
    private func activityBody(_ item: Activity, span: Span) -> some View {
        if span.isChatMessage {
            if span.reviewSummary != nil, let raw = item.detail {
                DisclosureGroup("Review data") { payload("Review", icon: "shield", value: raw, structured: true) }
            }
        } else if let path = item.detail, item.kind == "imageView" || item.kind == "imageGeneration" {
            let cwd = workspace.sessions[item.thread]?.cwd
            InspectorImagePreview(path: path, directory: cwd?.isEmpty == false ? cwd : workspace.sessions[root]?.cwd,
                                  inline: true)
        } else {
            if let command = item.command, !command.isEmpty, command != span.feedTitle {
                payload("Command", icon: "terminal", value: command)
            }
            if let input = item.diagnostics?.input, !input.isEmpty, input != item.command {
                payload("Arguments", icon: "slider.horizontal.3", value: input, structured: true)
            }
            if let diagnostics = item.diagnostics {
                ForEach(Array(diagnostics.messages.enumerated()), id: \.offset) { _, message in
                    payload(LocalizedStringKey(message.kind.capitalized), icon: "info.circle", value: message.text)
                }
            }
            let output = item.commandOutput ?? item.diagnostics?.output
            if let output, !output.isEmpty {
                payload("Output", icon: "text.alignleft", value: output, structured: true)
            } else if item.failed && item.diagnostics?.messages.isEmpty != false && item.detail == nil {
                Label("No diagnostic was saved.", systemImage: "info.circle").foregroundStyle(.secondary)
            }
            if let detail = item.detail, !detail.isEmpty, detail != item.command, detail != output,
               detail != item.diagnostics?.input, detail != span.feedTitle {
                if item.kind == "plan" {
                    WorkflowMarkdownMessage(text: detail, fontSize: Feed.readingSize, reading: true)
                } else {
                    payload(span.isReviewInput ? "Review input" : item.kind == "hookRun" ? "Hook source" : "Details",
                            icon: "doc.text", value: detail, structured: true)
                }
            }
            if let paths = item.skillReadPaths {
                payload("Files read", icon: "doc", value: paths.joined(separator: "\n"))
            }
            if let delegation = item.delegation {
                ForEach(delegation.recipients) { recipient in
                    HStack(spacing: 8) {
                        Label(workspace.sessions[delegation.sender].map(workspace.workflowAgentTitle) ?? delegation.sender,
                              systemImage: "person")
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        Button(workspace.sessions[recipient.thread].map(workspace.workflowAgentTitle) ?? recipient.thread) {
                            workspace.showWorkflowAgent(recipient.thread)
                        }.disabled(workspace.sessions[recipient.thread] == nil)
                        if let status = recipient.status { InspectorStatusBadge(status.capitalized) }
                    }
                    if let message = recipient.message { Text(verbatim: message).textSelection(.enabled) }
                }
            }
            if let recovery = workspace.workflowCommandRecovery(for: item) {
                let failed = recovery.failure.id == item.id
                Button(failed ? "Show successful attempt" : "Show earlier failure", systemImage: "arrow.uturn.right") {
                    workspace.locateWorkflowEntry(.activity(failed ? recovery.success.id : recovery.failure.id))
                }
            }
            if !item.changes.isEmpty {
                ForEach(Array(item.changes.enumerated()), id: \.offset) { _, change in
                    if let path = change.string("path") {
                        Label(path, systemImage: "doc").textSelection(.enabled)
                    }
                    if let diff = change.string("diff"), !diff.isEmpty {
                        payload("Diff", icon: "plusminus", value: diff)
                    }
                }
                Button("View changes", systemImage: "doc.text.magnifyingglass") { workspace.pane = .changes }
            }
        }
    }

    private func expandedActivity(_ item: Activity, span: Span) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            activityBody(item, span: span)
            activityFooter(item)
        }
        .font(Feed.metadata).controlSize(.small)
        .environment(\.sessionViewScope, "feed/" + item.id)
    }

    private func feedScroll(_ events: [FeedEvent], scope: FeedScope, hasShell: Bool, layout: Layout, colors: [WorkflowCategory: Color],
                            live: Bool) -> some View {
        let display = layout.display(events, scope: scope, groups: openGroups, selected: workspace.selectedActivity,
                                     hasShell: hasShell)
        let rows = display.rows
        let tail = rows.last
        let tracking = (!live || following) && followsFeed
        let ids = display.ids
        let submitted = submittedMessage.flatMap { id in events.last { $0.span?.item?.workflowMessageID == id } }
        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { event in
                        // One stable child per element keeps LazyVStack from resolving every
                        // conditional row just to count the children in a long session.
                        ActivityCell {
                            feedRow(event, layout: layout, colors: colors)
                                .modifier(WorkflowArrivalEffect(arrival: layout.arrivals[event.span?.activityIdentity ?? event.id],
                                                                displacement: 4))
                        }
                        .background {
                            if Self.liveActivityTarget?.id == event.id || Self.liveActivityFrameTarget?.id == event.id {
                                Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                                    if Self.liveActivityTarget?.id == event.id {
                                        Self.liveActivityTarget?.locate(CGPoint(x: frame.midX, y: frame.midY))
                                    }
                                    if Self.liveActivityFrameTarget?.id == event.id { Self.liveActivityFrameTarget?.locate(frame) }
                                }
                            }
                        }
                    }
                }
                .rememberSessionScroll("workflow-activity", when: !tracking && scope.focus == nil)
            }
            .accessibilityIdentifier("workflow-activity-scroll")
            .task(id: root) {
                // Lazy rows can change height between visits. Restore an open question by identity.
                guard let id = scope.focus, id == workspace.selectedRequest else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                scroll.scrollTo(id, anchor: .center)
            }
            .modifier(ActivityInitialAnchor(followsLatest: tracking))
            .defaultScrollAnchor(tracking ? .bottom : nil, for: .sizeChanges)
            .overlay {
                if events.isEmpty { Text("No matching activity").foregroundStyle(.secondary) }
            }
            .onScrollPhaseChange { _, phase in
                userScrolling = phase == .interacting || phase == .decelerating
            }
            .onScrollGeometryChange(for: ActivityScrollMetrics.self, of: ActivityScrollMetrics.init) { old, new in
                let wheel = new.viewport == old.viewport && new.contentHeight == old.contentHeight
                if userScrolling || wheel, new.offset < old.offset - 1, !new.isNearLatest {
                    followsFeed = false
                    if live && following { setFollowing(false) }
                }
                if new.isNearLatest && userScrolling {
                    followsFeed = true
                    unread = 0
                }
                if tracking, !userScrolling, !new.isAtBottom, let tail,
                   new.viewport != old.viewport || new.contentHeight != old.contentHeight {
                    scroll.scrollTo(tail.id, anchor: .bottom)
                }
            }
            .onChange(of: inspectedShellID) {
                if let id = inspectedShellID { scroll.scrollTo(id.uuidString) }
            }
            .onChange(of: workspace.selectedActivity) {
                if let id = workspace.selectedActivity { scroll.scrollTo(id) }
                else if tracking, let tail { scroll.scrollTo(tail.id, anchor: .bottom) }
            }
            .onChange(of: FeedSnapshot(scope: scope, ids: ids)) { old, new in
                if tracking, let tail { scroll.scrollTo(tail.id, anchor: .bottom) }
                else if old.scope != new.scope { unread = 0 }
                else if let last = old.ids.last, let index = new.ids.lastIndex(of: last) {
                    unread += new.ids.count - index - 1
                }
            }
            .onChange(of: submitted?.id) {
                if let submitted { scroll.scrollTo(submitted.id, anchor: .bottom) }
            }
            .onChange(of: following) {
                if following { feedJump = FeedJump(id: nil) }
            }
            .onChange(of: workspace.workflowReveal) {
                if let id = workspace.selectedActivity ?? workspace.selectedRequest { feedJump = FeedJump(id: id) }
            }
            .onChange(of: feedJump) {
                guard let jump = feedJump else { return }
                followsFeed = jump.id == nil
                if let id = jump.id { scroll.scrollTo(id, anchor: .center) }
                else if let tail { unread = 0; scroll.scrollTo(tail.id, anchor: .bottom) }
            }
        }
    }

    private struct ActivityCell<Content: View>: View {
        @ViewBuilder let content: () -> Content
        var body: some View { VStack(spacing: 0, content: content) }
    }

    private func sourceColumn(_ span: Span, tint: Color) -> some View {
        HStack(spacing: 9) {
            Group {
                if span.start != .distantPast {
                    Text(span.start, format: .dateTime.hour().minute().second()).monospacedDigit()
                } else { Color.clear.frame(height: 1) }
            }.font(Feed.metadata).foregroundStyle(.secondary).frame(width: Feed.timestampWidth, alignment: .leading)
            WorkflowIcon.image(span.typeIcon).foregroundStyle(tint).frame(width: 16)
            Text(bubbleSource(span)).font(Feed.sourceFont).lineLimit(1)
                .foregroundStyle(span.waiting || span.failed || span.isChatMessage ? tint : .secondary)
        }.frame(width: Feed.sourceWidth, alignment: .leading)
    }

    @ViewBuilder
    private func feedRow(_ event: FeedEvent, layout: Layout, colors: [WorkflowCategory: Color]) -> some View {
        switch event {
        case .group(let span, let count):
            let expanded = openGroups.contains(event.id)
            Button {
                if expanded { openGroups.remove(event.id) } else { openGroups.insert(event.id) }
            } label: {
                HStack(spacing: Feed.columnSpacing) {
                    sourceColumn(span, tint: span.tint(colors))
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    Text(span.isRoutineHook ? "Hooks · \(count)" : "Commands · \(count)")
                    Spacer()
                }
                .font(Feed.metadata).foregroundStyle(.secondary).padding(.vertical, 5)
                .padding(.horizontal, Feed.inset + 8).contentShape(Rectangle())
            }.buttonStyle(.plain)
        case .shell(let command):
            VStack(alignment: .leading, spacing: 4) {
                Button { openShell?(command) } label: {
                    HStack(spacing: Feed.columnSpacing) {
                        HStack(spacing: 9) {
                            Text(command.started, format: .dateTime.hour().minute().second())
                                .monospacedDigit().frame(width: Feed.timestampWidth, alignment: .leading)
                            Label("Local shell", systemImage: "terminal").font(Feed.sourceFont)
                        }.frame(width: Feed.sourceWidth, alignment: .leading).foregroundStyle(.secondary)
                        Text(verbatim: "! " + command.command).font(Feed.commandFont).lineLimit(inspectedShellID == command.id ? nil : 1)
                        Spacer()
                        if let result = command.result { Text(result.signal ? "Signal \(result.exitStatus)" : "Exit \(result.exitStatus)") }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                if inspectedShellID == command.id {
                    VStack(alignment: .leading, spacing: 5) {
                        if let error = command.launchError {
                            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).textSelection(.enabled)
                        } else if let result = command.result {
                            if !result.output.isEmpty { payload("Output", icon: "terminal", value: result.output) }
                            else { Label("No output", systemImage: "terminal").foregroundStyle(.secondary) }
                        } else { ProgressView("Running").controlSize(.small) }
                    }
                    .padding(.leading, Feed.sourceWidth + Feed.columnSpacing)
                    .onAppear { WorkView.shellInspectorTarget?(command) }
                }
            }.font(Feed.metadata).padding(.horizontal, Feed.inset + 8).padding(.vertical, 5)
        case .activity(let span):
            let selected = workspace.selectedActivity == span.id || workspace.selectedRequest == span.id
            let measuring = Self.feedControlTarget != nil
            let active = span.waiting || span.failed
            let tint = span.waiting ? Color.orange : span.failed ? Color.red : span.tint(colors)
            let inspect = {
                if selected { workspace.clearInspectorSelection() }
                else if let item = span.item { workspace.select(item) }
                else if let request = span.request { workspace.selectWorkflowRequest(request) }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .top, spacing: Feed.columnSpacing) {
                    Button(action: inspect) {
                        sourceColumn(span, tint: tint)
                            .padding(.top, span.isReviewInput ? 0 : 1)
                            .padding(.vertical, span.isReviewInput ? 0 : 4)
                            .padding(.leading, Feed.inset).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Show activity details")
                        .padding(.vertical, span.isReviewInput ? 0 : -4)
                    if let request = span.request, span.waiting {
                        RequestDetails(workspace: workspace, request: request, inline: true)
                            .environment(\.sessionViewScope, "request/" + request.id)
                            .id(request.receipt)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else if span.isChatMessage, let message = span.item?.detail {
                        if let review = span.reviewSummary {
                            VStack(alignment: .leading, spacing: 3) {
                                Button(action: inspect) {
                                    Text(review.outcome).font(Feed.operationFont) +
                                        Text("    " + review.context).font(Feed.metadata).foregroundColor(.secondary)
                                }.buttonStyle(.plain)
                                Text(verbatim: review.reason).font(Feed.readingFont)
                                    .lineSpacing(Feed.readingLineSpacing).textSelection(.enabled)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        } else if message.contains("![") {
                            InspectorMarkdownMessage(text: message, openDetails: inspect)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            WorkflowMarkdownMessage(text: message, sender: nil, suffix: span.item?.isSteeredUserMessage == true ? "Steered" : nil,
                                                    fontSize: Feed.readingSize, openDetails: inspect,
                                                    parsedMarkdown: span.plainUserLines, reading: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        Button(action: inspect) {
                            VStack(alignment: .leading, spacing: 4) {
                                if !selected, let failure = span.failureSummary {
                                    Text(verbatim: failure).font(Feed.operationFont).lineLimit(2)
                                }
                                Text(verbatim: span.feedTitle)
                                    .font(span.isReviewInput ? Feed.metadata : span.isCommandText ? Feed.commandFont : Feed.operationFont)
                                    .foregroundStyle(span.isCommandText && !span.current ? Color.primary.opacity(0.84) : Color.primary)
                                    .lineSpacing(2).lineLimit(selected ? nil : 2)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        .onGeometryChange(for: CGRect.self) { measuring ? $0.frame(in: .global) : .zero } action: {
                            Self.feedControlTarget?(span.item?.item ?? span.id, $0)
                        }
                    }
                    if let request = span.request {
                        Text(span.waiting ? request.waitLabel : request.closedLabel).foregroundStyle(tint).fixedSize()
                    } else if span.failed {
                        Text(span.item?.exitCode.map { "Exit \($0)" } ?? "Failed").foregroundStyle(.red)
                    } else if span.current { Text("Running").foregroundStyle(.secondary) }
                    else if let item = span.item, item.kind == "commandExecution",
                            layout.recovered.contains(span.id) {
                        Text("Recovered").foregroundStyle(.green)
                    }
                    if !span.waiting && !span.isChatMessage {
                        Button(action: inspect) {
                            Image(systemName: selected ? "chevron.up" : "chevron.down")
                                .frame(width: 18, height: 16).contentShape(Rectangle())
                        }.buttonStyle(.plain).foregroundStyle(.secondary)
                            .accessibilityLabel(selected ? "Collapse details" : "Expand details")
                    }
                    if !(selected && span.isChatMessage), let elapsed = span.duration ?? span.finish.map({ $0.timeIntervalSince(span.start) }), elapsed > 0 {
                        Text(duration(elapsed)).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 54, alignment: .trailing).fixedSize()
                    }
                }
                .font(Feed.metadata).frame(minHeight: span.isReviewInput ? Feed.rowHeight : 18)
                .overlay(alignment: .leading) {
                    if active || span.isChatMessage {
                        Rectangle().fill(tint).frame(width: 2)
                            .padding(.leading, Feed.inset + Feed.timestampWidth + 3)
                            .allowsHitTesting(false)
                    }
                }
                if selected && !span.waiting {
                    if let item = span.item {
                        expandedActivity(item, span: span)
                            .padding(.leading, Feed.readingInset)
                    } else if let request = span.request {
                        VStack(alignment: .leading, spacing: 6) {
                            RequestDetails(workspace: workspace, request: request, inline: true)
                                .environment(\.sessionViewScope, "request/" + request.id)
                                .id(request.receipt)
                            if let explain {
                                Button("Explain", systemImage: "sparkles") { explain(.request(request.id)) }
                                    .controlSize(.small)
                            }
                            messageLinks("Related activity", workspace.workflowRelatedActivity(to: .request(request.id)))
                        }.padding(.leading, Feed.readingInset)
                    }
                }
                if let check = deliveryCheck(for: span.item) {
                    WorkflowDeliveryCheck(check: check, expandedTurn: $expandedDeliveryCheck)
                }
            }
            .padding(.vertical, span.isReviewInput ? 0 : span.isChatMessage || active ? 6 : 5).padding(.trailing, Feed.inset)
            .background(tint.opacity(hover.label?.id == span.id || selected ? 0.12 : active ? 0.055 : 0))
            .onHover { inside in
                if inside { hoveredRow = span.id } else if hoveredRow == span.id { hoveredRow = nil }
            }
            .contextMenu {
                if let item = span.item, item.result == "queued" { queuedClaudeMessageActions(workspace, item: item) }
            }
            .padding(.horizontal, 8)
        }
    }

    private func horizontalChart(_ layout: Layout, size: CGSize, domain: DateInterval, now: Date?,
                               colors: [WorkflowCategory: Color]) -> some View {
        let baseRows = size.height >= 196 ? layout.horizontalExpandedRows : layout.horizontalCollapsedRows
        let plotWidth = max(1, size.width - Rows.headerWidth)
        let width = max(1, plotWidth - 20)
        let range = visibleRange(domain, live: now != nil, plotWidth: plotWidth)
        let tracks = projections(layout, rows: baseRows, range: range, width: width, now: now)
        let placements = tracks.map { blocks(for: $0, rows: baseRows, width: width) }
        let extraTracks = placements.map(\.overflow)
        let rows = Rows(agents: layout.agentLanes, spans: layout.agentSpans, expanded: baseRows.expanded,
                        extraTracks: extraTracks, vertical: false, available: size.height)
        let activityBlocks = placements.enumerated().map { plot, placement in
            let dy = rows.trackOrigin(plot)
            let height = plot < 2 ? rows.height(plot) : rows.agentHeights[plot - 2]
            let usable = height - (plot == 1 ? 9 : 3)
            let extent = placement.blocks.map { $0.rect.maxY }.max() ?? 1
            let scale = min(1, usable / extent)
            return placement.blocks.map { block in
                var frame = block.rect
                frame.origin.y = dy + (plot == 0 ? (height - 18) / 2 : frame.minY * scale)
                frame.size.height = plot == 0 ? 18 : frame.height * scale
                return PlotBlock(marks: block.marks, nearby: block.nearby, rect: frame,
                                 message: block.message, primary: block.primary)
            }
        }
        let fullHeight = rows.total + (layout.untimed.isEmpty ? 0 : 30)
        let chartHeight = size.height
        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 0) {
                    laneHeaders(layout, rows: rows, colors: colors)
                    plot(layout, rows: rows, domain: domain, now: now, range: range, width: width,
                         tracks: tracks, activityBlocks: activityBlocks, colors: colors)
                }
                .frame(height: fullHeight)
                .rememberSessionScroll("workflow-chart")
            }
            .scrollDisabled(chartHeight >= fullHeight)
            .accessibilityIdentifier("workflow-chart-scroll")
            .onChange(of: workspace.workflowReveal, initial: true) { old, new in
                guard old != new || sessionViewState?.value("/scroll/workflow-chart", initial: SessionScrollOffset()).current.point == nil else { return }
                if let thread = inspectedAgentThread, thread == root || (rows.expanded && layout.agentSpans[thread] != nil) {
                    proxy.scrollTo(thread)
                }
            }
        }
        .frame(height: chartHeight)
    }

    private func laneHeaders(_ layout: Layout, rows: Rows, colors: [WorkflowCategory: Color]) -> some View {
        return VStack(alignment: .leading, spacing: 0) {
            laneHeader(rows.ruler) { Text("Time") }.id(root)
            laneHeader(rows.height(0)) { Text("Your messages").lineLimit(1) }
            laneHeader(rows.height(1)) {
                Button {
                    workspace.showWorkflowAgent(root, reveal: false)
                } label: {
                    Label("Main agent", systemImage: "person").lineLimit(1)
                }
                .buttonStyle(.plain)
                .sessionControlHover()
                .accessibilityHint("Show agent timing")
            }
            if rows.showsAgents {
                DisclosureGroup(isExpanded: Binding(get: { rows.expanded }, set: { waterfallHeight = $0 ? 320 : 150 })) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(layout.agentLanes) { lane in
                            let title = layout.agentTitles[lane.id] ?? lane.title
                            let guardian = lane.session.isGuardianReview
                            let name = guardian ? "Review" + title.dropFirst(lane.title.count) : title
                            let tint = colors[.guardian, default: WorkflowCategory.guardian.defaultColor]
                            Button {
                                workspace.showWorkflowAgent(lane.id, reveal: false)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: guardian ? WorkflowCategory.guardian.icon : "person.crop.circle")
                                        .foregroundStyle(guardian ? tint : Color.secondary)
                                    Text(name).lineLimit(1)
                                }
                                .font(.caption)
                                .padding(.leading, 4).padding(.trailing, 8)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .sessionControlHover()
                            .frame(height: rows.height(for: lane.id))
                            .help(title)
                            .accessibilityLabel(title)
                            .accessibilityHint("Show agent timing")
                            .id(lane.id)
                        }
                    }
                } label: {
                    Text("Subagents")
                        .font(.subheadline.weight(.semibold))
                        .frame(height: Rows.subagentHeading - 2 * Theme.disclosureHeaderPadding)
                        .background { subagentsProbe(allowsHitTesting: false) }
                }
                .disclosureGroupStyle(Theme.timelineDisclosureGroup)
                .padding(.horizontal, 12)
                .overlay(alignment: .bottom) { Divider() }
            }
        }
        .frame(width: Rows.headerWidth)
        .background(.quaternary.opacity(0.15))
    }

    @ViewBuilder
    private func subagentsProbe(allowsHitTesting: Bool) -> some View {
        if Self.subagentsTarget != nil {
            GeometryReader { proxy in
                let frame = proxy.frame(in: .global)
                let center = CGPoint(x: frame.midX, y: frame.midY)
                Color.clear
                    .onChange(of: frame, initial: true) { Self.subagentsTarget?(subagentsExpanded, center) }
                    .onChange(of: subagentsExpanded) { Self.subagentsTarget?(subagentsExpanded, center) }
            }
            .allowsHitTesting(allowsHitTesting)
        }
    }

    private func laneHeader<Content: View>(_ height: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        content()
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: height)
            .overlay(alignment: .bottom) { Divider() }
    }

    private func plot(_ layout: Layout, rows: Rows, domain: DateInterval, now: Date?, range: DateInterval,
                      width: CGFloat, tracks: [Projection], activityBlocks: [[PlotBlock]],
                      colors: [WorkflowCategory: Color]) -> some View {
        GeometryReader { geometry in
            let untimed = layout.untimed.filter { !hidden.contains($0.category) && feedFilter.includes($0) }
            let selectionFrame = inspectedRange?.intersection(with: range).map { marked in
                CGRect(x: 10 + width * marked.start.timeIntervalSince(range.start) / range.duration,
                       y: 0, width: width * marked.duration / range.duration, height: rows.total)
            }
            plotContent(tracks, activityBlocks: activityBlocks, layout: layout, untimed: untimed, rows: rows, range: range,
                        width: width, now: now, colors: colors)
            .contentShape(Rectangle())
            .overlay(alignment: .topLeading) {
                WorkflowBrushSurface(brush: rangeBrush, selectionFrame: selectionFrame)
                    .frame(height: rows.total)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .background {
                WorkflowPanSurface(mode: .horizontalTime) { delta in
                    guard pinch == nil, following || range.duration < domain.duration else { return false }
                    let next = WorkflowZoom.pan(range, within: domain, delta: delta, width: width)
                    setRange(next, in: domain, live: now != nil)
                    return true
                }
                .allowsHitTesting(false)
            }
            .highPriorityGesture(DragGesture(minimumDistance: 4)
                .onChanged { value in
                    guard value.startLocation.y >= rows.ruler, value.startLocation.y < rows.total else { return }
                    rangeBrush.update(from: value.startLocation.x, to: value.location.x, width: width, viewport: range, vertical: false)
                }
                .onEnded { value in
                    defer { rangeBrush.clear() }
                    guard let viewport = rangeBrush.viewport,
                          let selection = WorkflowZoom.brush(from: value.startLocation.x, to: value.location.x,
                                                             width: width, in: viewport) else { return }
                    inspect(selection, viewport: viewport, in: domain, live: now != nil)
                })
            .modifier(plotMagnification(domain: domain, live: now != nil, length: width, axis: \.x))
            .contextMenu { plotRangeMenu(range: range, domain: domain, live: now != nil) }
            .onChange(of: geometry.size) { _, _ in locateInteractionTarget(activityBlocks, geometry: geometry) }
            .onChange(of: range) { locateInteractionTarget(activityBlocks, geometry: geometry) }
            .onAppear { locateInteractionTarget(activityBlocks, geometry: geometry) }
        }
    }

    private func plotMagnification(domain: DateInterval, live: Bool, length: CGFloat,
                                   axis: KeyPath<UnitPoint, CGFloat>) -> WorkflowMagnification {
        WorkflowMagnification(preview: updatePinch) { value in
            let base = baseRange(domain, live: live)
            let anchor = timeAnchor(value.startAnchor[keyPath: axis], plotWidth: length + 20)
            let next = WorkflowZoom.magnify(base, within: domain, by: value.magnification, anchor: anchor)
            updatePinch(nil)
            setRange(next, in: domain, live: live)
            Self.measurement?(.zoom(zoom))
        }
    }

    private func updatePinch(_ value: MagnifyGesture.Value?) {
        if value != nil || pinch != nil { pinch = value }
    }

    private struct WorkflowMagnification: ViewModifier {
        let preview: (MagnifyGesture.Value?) -> Void
        let commit: (MagnifyGesture.Value) -> Void
        @GestureState private var tracking = false
        @State private var pending = PendingPreview()

        func body(content: Content) -> some View {
            content.simultaneousGesture(
                MagnifyGesture()
                    .updating($tracking) { _, active, _ in active = true }
                    .onChanged { pending.update($0, deliver: preview) }
                    .onEnded { value in
                        pending.clear()
                        commit(value)
                    }
            )
            .onChange(of: tracking) { _, active in
                if !active { cancelPreview() }
            }
            .onDisappear(perform: cancelPreview)
        }

        private func cancelPreview() {
            pending.clear()
            preview(nil)
        }

        @MainActor private final class PendingPreview {
            private var value: MagnifyGesture.Value?
            private var scheduled = false

            func update(_ next: MagnifyGesture.Value, deliver: @escaping (MagnifyGesture.Value?) -> Void) {
                value = next
                guard !scheduled else { return }
                scheduled = true
                // Rebuild only for the latest preview still awaiting presentation.
                Task { @MainActor in
                    scheduled = false
                    guard let value else { return }
                    self.value = nil
                    deliver(value)
                }
            }

            func clear() { value = nil }
        }
    }

    @ViewBuilder
    private func plotRangeMenu(range: DateInterval, domain: DateInterval, live: Bool) -> some View {
        Button("Inspect visible range") { inspect(range, viewport: range, in: domain, live: live) }
        Button("Zoom In") {
            setRange(WorkflowZoom.magnify(range, within: domain, by: 2, anchor: 0.5), in: domain, live: live)
        }
        Button("Zoom Out") {
            setRange(WorkflowZoom.magnify(range, within: domain, by: 0.5, anchor: 0.5), in: domain, live: live)
        }
        Button("Show Entire Session") { setRange(domain, in: domain, live: live) }
    }

    private func plotContent(_ tracks: [Projection], activityBlocks: [[PlotBlock]], layout: Layout,
                             untimed: [Span], rows: Rows, range: DateInterval,
                             width: CGFloat, now: Date?, colors: [WorkflowCategory: Color]) -> some View {
        let hasVisible = tracks.contains { !$0.spans.isEmpty || !$0.turns.isEmpty }
        if let read = Self.plotBlockFrames {
            read(Dictionary(activityBlocks.joined().compactMap { block in
                block.primary.span.item.map { ($0.item, block.rect) }
            }, uniquingKeysWith: { first, _ in first }))
        }
        if let read = Self.renderedInspectorFocus {
            let focus = workspace.workflowInspectorDestination
            switch focus {
            case .activity(let id), .request(let id):
                read(activityBlocks.joined().contains { $0.marks.contains { $0.span.id == id } } ? focus : nil)
            case .turn(let id):
                read(tracks.contains { $0.turns.contains { $0.id == id } } ? focus : nil)
            default:
                read(nil)
            }
        }
        let selected = workspace.activity
        let recovery = selected.flatMap { item in
            layout.threads.contains(item.thread) ? workspace.workflowCommandRecovery(for: item) : nil
        }
        let connectionColor = colors[.agents, default: WorkflowCategory.agents.defaultColor]
        return ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                drawAxis(in: context, rows: rows, range: range, width: width, now: now)
                for track in tracks {
                    draw(track, in: context, rows: rows)
                }
                if let selected {
                    drawRelations(for: selected, recovery: recovery, blocks: activityBlocks, agentTitles: layout.agentTitles,
                                  rows: rows, width: width, waitColor: connectionColor, context: context)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            ForEach(tracks) { track in
                ForEach(activityBlocks[track.id], id: \.activityIdentity) { block in
                    blockControl(block, recovery: recovery, colors: colors, summary: track.id == 2 && !rows.expanded)
                        .frame(width: block.rect.width, height: block.rect.height)
                        .animation(reduceMotion ? nil : WorkflowArrivalEffect.animation,
                                   value: block.primary.span.finish)
                        .animation(reduceMotion ? nil : WorkflowArrivalEffect.animation, value: block.primary.span.failed)
                        .modifier(WorkflowArrivalEffect(arrival: layout.arrivals[block.activityIdentity]))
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
                        .frame(width: max(8, turn.trailing - turn.leading), height: track.id < 2 ? 18 : 7)
                        .offset(x: turn.leading, y: rows.turnRail(track.id) - (track.id < 2 ? 5 : 2))
                        .help(turn.label + " · " + turnDurationLabel(turn))
                        .accessibilityLabel(turn.label + " turn")
                        .accessibilityValue(turnDurationLabel(turn))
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
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            guard case .active(let point) = phase,
                  let block = activityBlocks.reversed().lazy.compactMap({ row in
                      row.last { $0.rect.contains(point) }
                  }).first else {
                if hover.label != nil { hover.label = nil }
                return
            }
            guard hover.label?.id != block.id else { return }
            hover.label = hoverLabel(for: block, point: point)
        }
        .overlay(alignment: .topLeading) {
            WorkflowBlockHoverLabel(hover: hover, width: width + 20, height: rows.total)
        }
        .onDisappear { hover.label = nil }
    }

    private func hoverLabel(for block: PlotBlock, point: CGPoint) -> WorkflowBlockHover.Label {
        let description = blockDescription(block)
        return .init(id: block.id, title: description.title, details: description.details, point: point)
    }

    private func blockDescription(_ block: PlotBlock) -> (title: String, details: [String]) {
        let span = block.primary.span
        let time = Date.FormatStyle.dateTime.hour().minute().second()
        if block.marks.count > 1 {
            let starts = block.marks.map(\.span.start)
            let ends = block.marks.map { $0.span.finish ?? $0.span.start }
            let failures = block.marks.filter(\.span.failed).count
            let title = WorkflowOverviewLabel.summarize(block.marks.map(\.span.groupLabel))
            let range = (starts.min() ?? span.start).formatted(time) + " – " + (ends.max() ?? span.start).formatted(time)
            return (title, [range, "\(failures) failed"])
        }
        let status = span.item?.statusLabel ?? span.request.map { request in
            request.finished == nil ? request.waitLabel : request.expired || request.resolvedByServer ? request.closedLabel : "Ended"
        }
        let agent = span.source ?? span.thread.flatMap { workspace.sessions[$0]?.titleForLane }
        let details = [span.toolTypeName, agent, status, span.start.formatted(time), block.primary.elapsed.map(duration)]
            .compactMap { $0 }
        return (span.operationName, details)
    }

    private func drawAxis(in context: GraphicsContext, rows: Rows, range: DateInterval, width: CGFloat,
                          now: Date?) {
        let lanes = rows.showsAgents ? 3 : 2
        for lane in 0..<lanes {
            let y = rows.origin(lane)
            if lane.isMultiple(of: 2) {
                let height = lane == 2 ? rows.total - y : rows.height(lane)
                context.fill(Path(CGRect(x: 0, y: y, width: width + 20, height: height)),
                             with: .color(.secondary.opacity(0.045)))
            }
            context.fill(Path(CGRect(x: 0, y: y, width: width + 20, height: 1)),
                         with: .color(.secondary.opacity(0.24)))
        }
        context.fill(Path(CGRect(x: 0, y: rows.total - 1, width: width + 20, height: 1)),
                     with: .color(.secondary.opacity(0.24)))
        let step = tickStep(duration: range.duration, slots: width / 96)
        let start = range.start.timeIntervalSince1970
        let first = ceil(start / step) * step
        let end = range.end.timeIntervalSince1970
        let format: Date.FormatStyle = step < 1
            ? .dateTime.hour().minute().second().secondFraction(.fractional(3))
            : step < 60 ? .dateTime.hour().minute().second()
            : range.duration >= 86400 ? .dateTime.month().day().hour().minute() : .dateTime.hour().minute()
        var previousEnd = -CGFloat.infinity
        var latestStart = CGFloat.infinity
        func tick(_ at: Double, text: String, color: Color) {
            let x = 10 + width * (at - start) / range.duration
            context.fill(Path(CGRect(x: x, y: rows.ruler - 5, width: 1, height: rows.total - rows.ruler + 5)),
                         with: .color(color.opacity(color == .blue ? 0.75 : 0.18)))
            let label = context.resolve(Text(text).font(.system(size: step < 1 ? 9 : 11, design: .monospaced))
                .foregroundStyle(color))
            let half = label.measure(in: CGSize(width: 240, height: 20)).width / 2
            let labelX = min(width + 16 - half, max(4 + half, x))
            if color == .blue {
                latestStart = labelX - half
            } else {
                guard labelX - half >= previousEnd + 10, labelX + half <= latestStart - 10 else { return }
                previousEnd = labelX + half
            }
            context.draw(label, at: CGPoint(x: labelX, y: rows.ruler / 2), anchor: .center)
        }
        let showsLatest = now == range.end
        if showsLatest { tick(end, text: Date(timeIntervalSince1970: end).formatted(format), color: .blue) }
        for at in stride(from: first, through: end, by: step) where !showsLatest || at < end {
            tick(at, text: Date(timeIntervalSince1970: at).formatted(format), color: .secondary)
        }
    }

    private func draw(_ track: Projection, in context: GraphicsContext, rows: Rows) {
        let y = rows.turnRail(track.id)
        for turn in track.turns {
            let length = max(3, turn.trailing - turn.leading)
            let bar = CGRect(x: turn.leading, y: y, width: length, height: turn.longest ? 5 : 4)
            let tint = workspace.workflowInspectorDestination == .turn(turn.id) ? Color.blue
                : turn.longest ? Color.indigo : Color.indigo.opacity(turn.running ? 0.94 : 0.62)
            context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(tint))
            guard track.id < 2, rows.vertical else { continue }
            let label = context.resolve(Text(turnDurationLabel(turn))
                .font(.caption2.weight(turn.longest ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(turn.longest ? Color.primary : Color.secondary))
            if label.measure(in: CGSize(width: 128, height: 16)).width + 10 < length {
                context.draw(label, at: CGPoint(x: turn.trailing - 4, y: y + 10), anchor: .trailing)
            }
        }
    }

    private func drawRelations(for item: Activity, recovery: WorkflowCommandRecovery?, blocks: [[PlotBlock]],
                               agentTitles: [String: String], rows: Rows, width: CGFloat, waitColor: Color,
                               context: GraphicsContext) {
        func rect(for id: String) -> CGRect? {
            blocks.lazy.flatMap { $0 }.first { $0.marks.contains { $0.span.id == id } }?.rect
        }
        if let handoff = item.delegation, handoff.tool == .wait,
           let recipientPlot = handoff.recipients.compactMap({ rows.agentPlots[$0.thread] }).min(),
           let source = rect(for: item.id) {
            let names = handoff.recipients.map { agentTitles[$0.thread] ?? $0.path ?? $0.thread }
            let y = rows.turnRail(recipientPlot) - 14
            let label = "Waiting on " + names.formatted(.list(type: .and))
            let fallback = "Waiting on \(names.count) " + (names.count == 1 ? "agent" : "agents")
            let text = context.resolve(Text(label).font(.caption2.weight(.semibold)).foregroundStyle(Color.primary))
            let constraint = CGSize(width: width, height: 16)
            let resolved = text.measure(in: constraint).width < width - 20 ? text
                : context.resolve(Text(fallback).font(.caption2.weight(.semibold)).foregroundStyle(Color.primary))
            let labelWidth = resolved.measure(in: constraint).width + 14
            let left = min(max(10, source.midX - labelWidth / 2), max(10, width + 10 - labelWidth))
            let tag = CGRect(x: left, y: y, width: labelWidth, height: 16)
            let path = Path { line in
                line.move(to: CGPoint(x: source.midX, y: source.maxY))
                line.addLine(to: CGPoint(x: tag.midX, y: tag.minY))
            }
            context.stroke(path, with: .color(waitColor.opacity(0.80)), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            let shape = Path(roundedRect: tag, cornerRadius: 4)
            context.fill(shape, with: .color(Color(nsColor: .windowBackgroundColor)))
            context.fill(shape, with: .color(waitColor.opacity(0.15)))
            context.draw(resolved, at: CGPoint(x: tag.midX, y: tag.midY), anchor: .center)
        }
        if let recovery, let failed = rect(for: recovery.failure.id), let success = rect(for: recovery.success.id),
           failed != success {
            let start = CGPoint(x: failed.midX, y: failed.maxY)
            let end = CGPoint(x: success.midX, y: success.maxY)
            let curve = Path { line in
                line.move(to: start)
                line.addCurve(to: end, control1: CGPoint(x: start.x, y: start.y + 18),
                              control2: CGPoint(x: end.x, y: end.y + 18))
                line.move(to: CGPoint(x: end.x - 3, y: end.y + 4))
                line.addLine(to: end)
                line.addLine(to: CGPoint(x: end.x + 3, y: end.y + 4))
            }
            context.stroke(curve, with: .color(.green.opacity(0.84)), style: StrokeStyle(lineWidth: 1.2, dash: [4, 2]))
        }
    }

    private func blockControl(_ block: PlotBlock, recovery: WorkflowCommandRecovery?, colors: [WorkflowCategory: Color],
                              summary: Bool) -> some View {
        let span = block.primary.span
        let selected = block.marks.contains { $0.span.id == workspace.selectedActivity || $0.span.id == workspace.selectedRequest }
        let linked = block.marks.contains { related.contains($0.span.id) || hoveredRow == $0.span.id }
        let recovered = block.marks.contains { $0.span.id == recovery?.success.id }
        let waitingOn = span.item?.delegation.flatMap { $0.tool == .wait ? $0.recipients.count : nil }
        let tint = span.tint(colors)
        let summaryColors: [WorkflowCategory] = if summary && block.marks.count > 1 {
            WorkflowCategory.allCases.filter(Set(block.marks.map(\.span.category)).contains)
        } else { [] }
        let status: (icon: String, color: Color, label: String)? = if span.failed {
            ("exclamationmark.circle.fill", .red, "Failed")
        } else if recovered {
            ("checkmark.circle.fill", .green, "Recovered")
        } else if span.waiting || (span.current && waitingOn != nil) {
            ("hourglass", .orange, span.waiting ? "Waiting for you" : "Waiting for subagent")
        } else {
            nil
        }
        let title = block.marks.count == 1 ? span.overviewName
            : WorkflowOverviewLabel.summarize(block.marks.map { $0.span.groupLabel })
        let width = block.rect.width
        let sustained = !block.message && block.rect.height >= 12 && width >= WorkflowMark.labeledWidth
        let operationName = sustained && block.marks.count == 1 && width >= WorkflowMark.operationNameWidth
            ? span.operationName : nil
        let showsStatusIcon = sustained && width >= 44 && status != nil
        let durationWidth: CGFloat = operationName == nil ? 51 : 200
        let showDuration = block.marks.count == 1 && width >= durationWidth + (showsStatusIcon ? 14 : 0)
        let name = operationName.map { [span.source, $0].compactMap { $0 }.joined(separator: " · ") } ?? title
        let accessibleName = [block.marks.count == 1 ? span.toolTypeName : nil, name, status?.label]
            .compactMap { $0 }.joined(separator: " · ")
        let control = Button {
            openBlock(block.nearby, preferred: span)
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 3).fill(tint.opacity(block.message ? 0.18 : sustained ? 0.15 : 0.80))
                if sustained {
                    VStack(spacing: 0) {
                        if summaryColors.count > 1 {
                            HStack(spacing: 0) {
                                ForEach(summaryColors) { category in
                                    Rectangle().fill(colors[category, default: category.defaultColor])
                                }
                            }
                            .clipShape(Capsule()).frame(height: 3)
                            .padding(.top, 2).padding(.horizontal, 2)
                        } else {
                            Capsule().fill(tint).frame(height: 2)
                        }
                        Spacer(minLength: 0)
                    }
                }
                if block.message {
                    Text(title).font(.caption).lineLimit(1)
                        .padding(.horizontal, 7).frame(maxWidth: .infinity, alignment: .leading)
                } else if sustained {
                    HStack(spacing: 4) {
                        WorkflowIcon.image(span.typeIcon)
                            .fixedSize()
                        if let operationName {
                            Text(operationName)
                                .foregroundStyle(Color.primary)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else if summary && block.marks.count > 1 && width >= 39 {
                            Text(block.marks.count.formatted()).monospacedDigit()
                        }
                        if showDuration, let elapsed = block.primary.elapsed {
                            Text((waitingOn ?? 0) > 1 && width >= 104
                                 ? "\(waitingOn ?? 0) agents · \(duration(elapsed))" : duration(elapsed))
                                .monospacedDigit().lineLimit(1)
                        }
                        if showsStatusIcon, let status {
                            Image(systemName: status.icon).foregroundStyle(status.color).fixedSize()
                        }
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                    .accessibilityHidden(true)
                }
            }
            .overlay {
                if let status {
                    RoundedRectangle(cornerRadius: 3).strokeBorder(status.color, lineWidth: 1.25)
                        .padding(selected || linked ? 2 : 0)
                }
                if selected || linked {
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(selected ? Color.primary : .blue, lineWidth: 1.5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibleName)
        .accessibilityValue(block.primary.elapsed.map(duration) ?? "")
        .accessibilityHint("Show in Live activity")
        return blockContext(control, block: block)
    }

    private func locateInteractionTarget(_ activityBlocks: [[PlotBlock]], geometry: GeometryProxy) {
        guard let target = Self.interactionTarget else { return }
        for blocks in activityBlocks {
            guard let block = blocks.first(where: { $0.primary.span.item?.item == target.item }) else { continue }
            let frame = geometry.frame(in: .global)
            target.locate(CGPoint(x: frame.minX + block.rect.midX, y: frame.minY + block.rect.midY))
            return
        }
    }

    private func sessionNavigator(_ layout: Layout, full: DateInterval, live: Bool) -> some View {
        Self.navigatorRange?(full, live)
        let viewport = visibleRange(full, live: live)
        func move(to fraction: Double) {
            let center = full.start.addingTimeInterval(full.duration * min(1, max(0, fraction)))
            let start = min(max(full.start, center.addingTimeInterval(-viewport.duration / 2)),
                            full.end.addingTimeInterval(-viewport.duration))
            setRange(DateInterval(start: start, duration: viewport.duration), in: full, live: live)
        }
        return HStack(spacing: 10) {
            if orientation == .horizontal {
                Button { waterfallHeight = waterfallHeight < 128 ? 150 : 28 } label: {
                    Label("Full session", systemImage: waterfallHeight < 128 ? "chevron.right" : "chevron.down")
                }.buttonStyle(.plain).font(.caption.weight(.semibold))
            } else { Text("Full session").font(.caption.weight(.semibold)) }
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
                            let rect = CGRect(x: x(start), y: lane.depth == 0 ? 10 : 14,
                                              width: max(2, x(end) - x(start)), height: 3)
                            context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(.indigo.opacity(0.65)))
                        }
                    }
                    if orientation == .horizontal {
                        for span in layout.overview where !hidden.contains(span.category) {
                            let start = x(span.start)
                            let end = x(span.finish ?? span.start)
                            let y: CGFloat = span.item?.kind == "userMessage" ? 3 : span.thread == root ? 8 : 14
                            let bar = CGRect(x: start, y: y, width: max(2, end - start), height: 3)
                            context.fill(Path(bar), with: .color(span.failed ? .red : span.category.defaultColor))
                        }
                    }
                    let rect = CGRect(x: x(viewport.start), y: 1, width: max(5, x(viewport.end) - x(viewport.start)), height: 18)
                    let outline = Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 3)
                    context.fill(outline, with: .color(.primary.opacity(0.08)))
                    context.stroke(outline, with: .color(.secondary), lineWidth: 1)
                    let markers = WorkflowAlert.markers(layout.alerts, in: full, width: width, hiding: hidden)
                    for marker in markers {
                        let center = marker.x
                        let triangle = Path { path in
                            path.move(to: CGPoint(x: center - 3.5, y: 2))
                            path.addLine(to: CGPoint(x: center + 3.5, y: 2))
                            path.addLine(to: CGPoint(x: center, y: 8))
                            path.closeSubpath()
                        }
                        context.fill(triangle, with: .color(marker.failure ? .red : .orange))
                    }
                }
                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 3).onChanged {
                    if orientation == .vertical { move(to: $0.location.x / width) }
                }.onEnded { value in
                    guard orientation == .horizontal else { return }
                    let a = max(0, min(width, min(value.startLocation.x, value.location.x)))
                    let b = max(0, min(width, max(value.startLocation.x, value.location.x)))
                    guard b - a >= 3 else { return }
                    setRange(DateInterval(start: full.start.addingTimeInterval(full.duration * a / width),
                                          duration: full.duration * (b - a) / width), in: full, live: live)
                })
                .simultaneousGesture(TapGesture(count: 2).onEnded {
                    if orientation == .horizontal { setRange(full, in: full, live: live) }
                })
                .simultaneousGesture(SpatialTapGesture().onEnded { move(to: $0.location.x / width) })
            }
            .frame(height: 20)
            .accessibilityLabel("Full session time range")
            .accessibilityValue(viewport.start.formatted(date: .omitted, time: .shortened) + " to " +
                                viewport.end.formatted(date: .omitted, time: .shortened))
            .accessibilityAdjustableAction { direction in
                let delta = direction == .increment ? viewport.duration : -viewport.duration
                move(to: (viewport.start.timeIntervalSince(full.start) + viewport.duration / 2 + delta) / full.duration)
            }
            if orientation == .horizontal {
                Text(duration(full.duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, orientation == .horizontal ? 4 : 6)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.42))
        .overlay(alignment: .top) { Divider() }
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
        if following && live {
            if orientation == .vertical, let verticalRevealRange { return verticalRevealRange }
            return recentRange(in: full, duration: zoom?.duration ?? recentDuration)
        }
        return zoom ?? frozen ?? defaultRange(in: full)
    }

    private func visibleRange(_ full: DateInterval, live: Bool, plotWidth: CGFloat? = nil) -> DateInterval {
        let base = baseRange(full, live: live)
        if let pinch {
            let position = orientation == .vertical ? pinch.startAnchor.y : pinch.startAnchor.x
            let anchor = plotWidth.map { timeAnchor(position, plotWidth: $0) } ?? position
            return WorkflowZoom.magnify(base, within: full, by: pinch.magnification, anchor: anchor)
        }
        return WorkflowZoom.magnify(base, within: full, by: 1, anchor: 0.5)
    }

    private func timeAnchor(_ normalizedX: CGFloat, plotWidth: CGFloat) -> CGFloat {
        (normalizedX * plotWidth - 10) / max(1, plotWidth - 20)
    }

    private func inspect(_ selection: DateInterval, viewport: DateInterval, in domain: DateInterval, live: Bool) {
        workspace.closeWorkflowTurn()
        inspectedRange = selection
        setRange(viewport, in: domain, live: live)
        Self.measurement?(.range(selection))
    }

    private func blockHelp(_ block: PlotBlock) -> String {
        let description = blockDescription(block)
        return ([description.title] + description.details).joined(separator: " · ")
    }

    private func recentRange(in full: DateInterval, duration: TimeInterval) -> DateInterval {
        DateInterval(start: max(full.start, full.end.addingTimeInterval(-duration)), end: full.end)
    }

    private func setRange(_ range: DateInterval, in domain: DateInterval, live: Bool) {
        zoom = range == defaultRange(in: domain) ? nil : range
        frozen = zoom == nil ? range : nil
        if live {
            verticalRevealRange = nil
            setFollowing(false)
        }
    }

    private struct Rows {
        static let headerWidth: CGFloat = 152
        static let subagentHeading: CGFloat = 28
        static let trackPitch: CGFloat = 20
        let ruler: CGFloat
        private let messageHeight: CGFloat
        private let mainHeight: CGFloat
        let vertical: Bool
        let agentPlots: [String: Int]
        let agentOrigins: [CGFloat]
        let agentHeights: [CGFloat]
        let agentTrackCounts: [Int]
        let expanded: Bool
        var showsAgents: Bool { !agentHeights.isEmpty }
        var total: CGFloat { (agentOrigins.last ?? origin(2)) + (agentHeights.last ?? 0) }

        init(agents: [Lane], spans: [String: [Span]], expanded: Bool,
             extraTracks: [Int] = [], vertical: Bool = true, available: CGFloat = 122) {
            self.expanded = expanded
            self.vertical = vertical
            ruler = vertical ? 0 : 22
            messageHeight = vertical ? 86 : (expanded ? 32 : 24)
            let overflow = CGFloat(extraTracks.isEmpty ? 0 : extraTracks[1]) * Self.trackPitch
            mainHeight = vertical ? 112 + overflow : expanded ? 70 + overflow
                : max(32, available - ruler - messageHeight - (agents.isEmpty ? 0 : Self.subagentHeading))
            let subagentStart = ruler + messageHeight + mainHeight
            if !expanded {
                agentPlots = Dictionary(uniqueKeysWithValues: agents.map { ($0.id, 2) })
                let overflow = extraTracks.count > 2 ? extraTracks[2] : 0
                agentHeights = agents.isEmpty ? [] : [vertical ? 94 + CGFloat(overflow) * Self.trackPitch : Self.subagentHeading]
                agentOrigins = agents.isEmpty ? [] : [subagentStart]
                agentTrackCounts = []
                return
            }
            agentPlots = Dictionary(uniqueKeysWithValues: agents.enumerated().map { ($0.element.id, $0.offset + 2) })
            agentTrackCounts = agents.enumerated().map { index, lane in
                let count = (spans[lane.id]?.lazy.map(\.track).max() ?? 0) + 1
                return count + (extraTracks.isEmpty ? 0 : extraTracks[index + 2])
            }
            agentHeights = agentTrackCounts.map { max(vertical ? 64 : 0, CGFloat($0) * Self.trackPitch + 9) }
            var next = subagentStart + Self.subagentHeading
            agentOrigins = agentHeights.map { height in
                defer { next += height }
                return next
            }
        }

        func origin(_ lane: Int) -> CGFloat {
            switch lane {
            case 0: ruler
            case 1: ruler + height(0)
            default: ruler + height(0) + height(1)
            }
        }

        func height(_ lane: Int) -> CGFloat { lane == 0 ? messageHeight : mainHeight }
        func height(for thread: String) -> CGFloat { agentPlots[thread].map { agentHeights[$0 - 2] } ?? 0 }
        func trackOrigin(_ plot: Int) -> CGFloat { plot < 2 ? origin(plot) : agentOrigins[plot - 2] }
        func turnRail(_ plot: Int) -> CGFloat {
            if plot < 2 { return origin(plot) + height(plot) - (vertical ? 16 : 6) }
            return trackOrigin(plot) + agentHeights[plot - 2] - 5
        }
    }

    private struct Projection: Identifiable {
        let id: Int
        let spans: [PositionedSpan]
        let turns: [TurnMark]
        let groups: [ActivityGroup]

        func stretched(by scale: CGFloat) -> Self {
            Projection(id: id, spans: spans, turns: turns.map { $0.stretched(by: scale) }, groups: groups)
        }
    }

    private struct PositionedSpan {
        let span: Span
        let leading: CGFloat
        let trailing: CGFloat
        let elapsed: TimeInterval?
        var isCompact: Bool {
            WorkflowMark.compact(width: trailing - leading, routineHook: span.isRoutineHook)
        }

        func stretched(by scale: CGFloat) -> Self {
            PositionedSpan(span: span, leading: 10 + (leading - 10) * scale,
                           trailing: 10 + (trailing - 10) * scale, elapsed: elapsed)
        }
    }

    private struct TurnMark {
        let id: String
        let leading: CGFloat
        let trailing: CGFloat
        let elapsed: TimeInterval
        let label: String
        let running: Bool
        let longest: Bool
        let share: Double?

        func stretched(by scale: CGFloat) -> Self {
            TurnMark(id: id, leading: 10 + (leading - 10) * scale,
                     trailing: 10 + (trailing - 10) * scale, elapsed: elapsed,
                     label: label, running: running, longest: longest, share: share)
        }
    }

    private struct ActivityGroup {
        var entries: [PositionedSpan]
        let leading: CGFloat
    }

    private func projections(_ layout: Layout, rows: Rows, range: DateInterval, width: CGFloat, now: Date?) -> [Projection] {
        let hidden = self.hidden
        let filter = feedFilter
        let showsMyMessages = self.showsMyMessages
        func x(_ date: Date) -> CGFloat {
            10 + width * min(1, max(0, date.timeIntervalSince(range.start) / range.duration))
        }
        func project(_ plot: Int, spans: SpanIndex, lanes: [Lane]) -> Projection {
            let visible = spans.candidates(in: range).compactMap { span -> PositionedSpan? in
                let finish = span.finish ?? (span.current || span.waiting ? now : nil)
                guard (finish ?? span.start) >= range.start,
                      !hidden.contains(span.category), filter.includes(span),
                      showsMyMessages || span.item?.kind != "userMessage" || span.isReviewInput else { return nil }
                let elapsed = finish.flatMap { end in
                    span.item != nil && span.item?.started == nil ? nil : max(0, end.timeIntervalSince(span.start))
                }
                return PositionedSpan(span: span, leading: x(span.start), trailing: x(finish ?? span.start),
                                      elapsed: span.duration ?? elapsed)
            }
            let turns = lanes.flatMap { lane in
                lane.turns.compactMap { turn -> TurnMark? in
                    if plot >= 2, workspace.selectedWorkflowAgent != lane.id,
                       workspace.workflowInspectorDestination != .turn(turn.id) { return nil }
                    let running = now != nil && workspace.liveTurns[lane.id] == turn.id
                    guard let start = turn.started, let end = turn.finished ?? (running ? now : nil),
                          end >= start, start <= range.end, end >= range.start else { return nil }
                    let longest = layout.longestMainTurn
                    let emphasized = longest?.turn.id == turn.id
                    return TurnMark(id: turn.id, leading: x(start), trailing: x(end), elapsed: end.timeIntervalSince(start),
                                    label: layout.agentTitles[lane.id] ?? lane.title, running: running,
                                    longest: emphasized, share: emphasized ? longest?.share : nil)
                }
            }
            var groups: [ActivityGroup] = []
            for mark in visible {
                let gap: CGFloat = !rows.vertical && plot == 0 ? 100 : 12
                if let last = groups.indices.last, mark.leading - groups[last].leading < gap {
                    groups[last].entries.append(mark)
                } else {
                    groups.append(ActivityGroup(entries: [mark], leading: mark.leading))
                }
            }
            return Projection(id: plot, spans: visible, turns: turns, groups: groups)
        }
        let base = [
            project(0, spans: layout.messageIndex, lanes: []),
            project(1, spans: layout.mainIndex, lanes: layout.lanes.filter { !$0.isUser && $0.depth == 0 })
        ]
        guard rows.showsAgents else { return base }
        if !rows.expanded {
            return base + [project(2, spans: layout.combinedAgentIndex, lanes: layout.agentLanes)]
        }
        return base + layout.agentLanes.enumerated().map { index, lane in
            project(index + 2, spans: layout.agentIndexes[lane.id] ?? SpanIndex([]), lanes: [lane])
        }
    }

    private func turnDurationLabel(_ turn: TurnMark) -> String {
        let elapsed = duration(turn.elapsed)
        guard let share = turn.share else { return elapsed }
        return elapsed + " · " + share.formatted(.percent.precision(.fractionLength(0)))
    }

    private struct PlotBlock: Identifiable {
        let marks: [PositionedSpan]
        let nearby: [Span]
        let rect: CGRect
        let message: Bool
        let primary: PositionedSpan
        var id: String { primary.span.id }
        var activityIdentity: String { primary.span.activityIdentity }

        func stretched(by scale: CGFloat) -> Self {
            let anchor = 10 + (primary.leading - 10) * scale
            let isPoint = message || rect.width <= 8
            let start = isPoint ? anchor + rect.minX - primary.leading : 10 + (rect.minX - 10) * scale
            let frame = CGRect(x: start, y: rect.minY, width: isPoint ? rect.width : rect.width * scale, height: rect.height)
            return PlotBlock(marks: marks.map { $0.stretched(by: scale) }, nearby: nearby, rect: frame, message: message,
                             primary: primary.stretched(by: scale))
        }

        func offsetBy(dy: CGFloat) -> Self {
            Self(marks: marks, nearby: nearby, rect: rect.offsetBy(dx: 0, dy: dy), message: message, primary: primary)
        }

        func merging(_ block: Self) -> Self {
            let preferred = block.primary.span.failed || block.primary.span.waiting ? block.primary : primary
            return Self(marks: marks + block.marks, nearby: nearby + block.nearby,
                        rect: rect.union(block.rect), message: message, primary: preferred)
        }
    }

    private func blocks(for track: Projection, rows: Rows, width: CGFloat) -> (blocks: [PlotBlock], overflow: Int) {
        let collapsed = track.id >= 2 && !rows.expanded
        let separatesCategories = track.id != 0 && !collapsed
        let firstSlot: CGFloat = track.id == 1 ? 7 : collapsed ? 5 : 3
        func slotY(_ mark: PositionedSpan) -> CGFloat {
            if collapsed { return firstSlot }
            let slot = track.id < 2 ? min(mark.span.track, 3) : mark.span.track
            return firstSlot + CGFloat(slot) * Rows.trackPitch
        }
        let blocks = track.groups.flatMap { group -> [PlotBlock] in
            let message = track.id == 0
            let nearby = group.entries.map(\.span)
            var results: [PlotBlock] = []
            var compact: [PositionedSpan] = []
            var hooks: [PositionedSpan] = []
            for mark in group.entries {
                if message || mark.isCompact {
                    if mark.span.isRoutineHook { hooks.append(mark) }
                    else { compact.append(mark) }
                } else {
                    results.append(PlotBlock(marks: [mark], nearby: nearby,
                        rect: CGRect(x: mark.leading, y: slotY(mark), width: mark.trailing - mark.leading, height: 16),
                        message: false, primary: mark))
                }
            }
            let compactTracks = track.id != 0 ? [compact, hooks].flatMap { marks in
                Dictionary(grouping: marks) { mark in
                    CompactPlotGroup(category: separatesCategories ? mark.span.category : nil,
                                     toolKind: mark.span.toolKind,
                                     track: track.id == 1 || collapsed ? 0 : mark.span.track)
                }.values
            } : [compact, hooks]
            for marks in compactTracks {
                guard let first = marks.first else { continue }
                let chosen = marks.first { $0.span.failed || $0.span.waiting } ?? first
                let markerWidth: CGFloat = message && !rows.vertical ? max(8, min(94, width + 17 - first.leading)) : 8
                let rect = CGRect(x: first.leading - 3, y: message ? 17 : slotY(chosen),
                                  width: markerWidth, height: message ? 20 : 16)
                results.append(PlotBlock(marks: marks, nearby: nearby, rect: rect,
                                         message: message, primary: chosen))
            }
            return results
        }
        if track.id != 0 {
            let count = track.id == 1 ? 4 : collapsed ? 1 : rows.agentTrackCounts[track.id - 2]
            var slots = Array(repeating: [PlotBlock](), count: count)
            for block in blocks.sorted(by: {
                ($0.rect.minX, $0.rect.minY, $0.id) < ($1.rect.minX, $1.rect.minY, $1.id)
            }) {
                let preferred = Int((block.rect.minY - firstSlot) / Rows.trackPitch)
                if let last = slots[preferred].last, last.rect.maxX > block.rect.minX {
                    if (!separatesCategories || last.primary.span.category == block.primary.span.category),
                       last.primary.span.toolKind == block.primary.span.toolKind {
                        slots[preferred][slots[preferred].count - 1] = last.merging(block)
                        continue
                    }
                    // Keep the event at the same time and move its marker to a free row.
                    let slot = slots.firstIndex { ($0.last?.rect.maxX ?? -.infinity) <= block.rect.minX } ?? slots.count
                    if slot == slots.count { slots.append([]) }
                    slots[slot].append(block.offsetBy(dy: CGFloat(slot - preferred) * Rows.trackPitch))
                } else {
                    slots[preferred].append(block)
                }
            }
            return (slots.flatMap { $0 }, slots.count - count)
        }
        var merged: [PlotBlock] = []
        for block in blocks.sorted(by: { ($0.rect.minY, $0.rect.minX) < ($1.rect.minY, $1.rect.minX) }) {
            guard let last = merged.last, last.rect.minY == block.rect.minY, last.rect.intersects(block.rect) else {
                merged.append(block)
                continue
            }
            merged[merged.count - 1] = last.merging(block)
        }
        return (merged, 0)
    }

    private struct CompactPlotGroup: Hashable {
        let category: WorkflowCategory?
        let toolKind: WorkflowToolKind?
        let track: Int
    }

    @ViewBuilder
    private func blockContext<Content: View>(_ control: Content, block: PlotBlock) -> some View {
        let span = block.primary.span
        if let explain, block.marks.count == 1,
           let selection = span.item.map({ Workspace.WorkflowSelection.activity($0.id) })
                ?? span.request.map({ Workspace.WorkflowSelection.request($0.id) }) {
            control.contextMenu {
                Button("Explain", systemImage: "sparkles") { explain(selection) }
            }
        } else if block.marks.count > 1 {
            control.contextMenu {
                Button("Inspect activities") { openBlock(block.nearby, preferred: span) }
            }
        } else {
            control
        }
    }

    private func openBlock(_ spans: [Span], preferred: Span?) {
        func selection(_ span: Span) -> Workspace.WorkflowSelection? {
            if let request = span.request { return .request(request.id) }
            if let item = span.item { return .activity(item.id) }
            return nil
        }
        guard let preferred, let primary = selection(preferred) else { return }
        if orientation == .horizontal { feedJump = FeedJump(id: preferred.id) }
        workspace.selectWorkflowBlock(primary, nearby: spans.compactMap(selection))
    }

    private func duration(_ seconds: TimeInterval) -> String {
        if seconds < 1 { return "\(Int((seconds * 1000).rounded())) ms" }
        if seconds < 60 { return seconds.formatted(.number.precision(.fractionLength(0...2))) + " s" }
        return Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds],
                                                          width: .narrow, maximumUnitCount: 2))
    }

    private typealias SpanBuilder = ([Entry], [HumanRequest], Session, Bool) -> [Span]

    private func buildLayout(spansForLane: SpanBuilder) -> Layout {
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
        var userMessages: [ActivityRecord] = []
        var failedActivities: [(item: Activity, category: WorkflowCategory)] = []
        var lanes = workspace.lanes(root).map { lane in
            let id = lane.session.id
            let records = workspace.workflowActivityRecords(in: id)
            let checkTurns = Set(records.lazy.filter { $0.activity.deliveryCheckID != nil }.map { $0.activity.turn })
            let checkTurnsWithActivity = checkTurns.isEmpty ? [] : Set(records.lazy.filter {
                checkTurns.contains($0.activity.turn) && $0.activity.kind != "userMessage" && $0.activity.kind != "agentMessage"
            }.map { $0.activity.turn })
            let isGuardian = WorkflowCategory.isGuardian(lane.session)
            var items: [Entry] = []
            items.reserveCapacity(records.count)
            for record in records {
                let item = record.activity
                if checkTurns.contains(item.turn), item.kind == "userMessage" || item.kind == "agentMessage" { continue }
                if item.kind == "userMessage", id == root {
                    userMessages.append(record)
                } else {
                    let entry = Entry(record: record, isGuardian: isGuardian)
                    items.append(entry)
                    if WorkflowAlert.isFailure(item) {
                        failedActivities.append((item, entry.category))
                    }
                }
                include(start: item.started, finish: item.finished)
            }
            let waits = requests[id] ?? []
            let laneTurns = (turns[id] ?? []).filter { !checkTurns.contains($0.id) || checkTurnsWithActivity.contains($0.id) }
            for request in waits { include(start: request.started, finish: request.finished) }
            for turn in laneTurns { include(start: turn.started, finish: turn.finished) }
            let layout = spansForLane(items, waits, lane.session, lane.depth > 0)
            return Lane(session: lane.session, depth: lane.depth, items: items, requests: waits,
                        turns: laneTurns, spans: layout)
        }
        if !userMessages.isEmpty, let session = lanes.first?.session {
            let isGuardian = WorkflowCategory.isGuardian(session)
            let items = userMessages.map { Entry(record: $0, isGuardian: isGuardian) }
            let layout = spans(items, requests: [], session: session, child: false)
            lanes.insert(Lane(session: session, depth: 0, items: items, requests: [], turns: [],
                              spans: layout, isUser: true), at: 0)
        }
        let waits = lanes.flatMap(\.requests).sorted { $0.started > $1.started }
        let alerts = WorkflowAlert.collect(activities: failedActivities, requests: waits, turns: lanes.flatMap(\.turns))
        return Layout(lanes: lanes, waits: waits, earliest: firstStart ?? firstFinish, last: last, alerts: alerts)
    }

    @MainActor private final class Layout {
        lazy var agentTitles = WorkflowAgentTiming.agentTitles(lanes.filter { !$0.isUser }.map(\.session))
        var arrivals = WorkflowArrivals()
        var hasUsedLaneScroll = false
        lazy var activityDates: [String: Date] = Dictionary(lanes.lazy.flatMap(\.spans)
            .filter { $0.start != .distantPast }.map { ($0.activityIdentity, $0.start) },
            uniquingKeysWith: min)
        lazy var longestMainTurn = WorkflowLongestTurn.longest(in: lanes.first { !$0.isUser && $0.depth == 0 }?.turns ?? [])
        lazy var latestCards: [Span] = latestSpans { $0.record != nil || $0.request != nil }
        lazy var latestChatMessages: [Span] = latestSpans { $0.isChatMessage }

        private func latestSpans(where isCandidate: (Span) -> Bool) -> [Span] {
            struct Source: Hashable {
                let category: WorkflowCategory
                let isUser: Bool
            }
            var latest: [Source: Span] = [:]
            for lane in lanes {
                for span in lane.spans {
                    guard span.start != .distantPast, isCandidate(span) else { continue }
                    let source = Source(category: span.category, isUser: span.record?.activity.kind == "userMessage")
                    if let previous = latest[source], (previous.start, previous.id) >= (span.start, span.id) { continue }
                    latest[source] = span
                }
            }
            return Array(latest.values)
        }
        let lanes: [Lane]
        let waits: [HumanRequest]
        let earliest: Date?
        let last: Date?
        let pendingThreads: Set<String>

        var hasItems: Bool { lanes.contains { !$0.items.isEmpty } }
        let messages: [Span]
        let main: [Span]
        let agentLanes: [Lane]
        let agentSpans: [String: [Span]]
        lazy var expandedRows = Rows(agents: agentLanes, spans: agentSpans, expanded: true)
        lazy var collapsedRows = Rows(agents: agentLanes, spans: agentSpans, expanded: false)
        lazy var horizontalExpandedRows = Rows(agents: agentLanes, spans: agentSpans, expanded: true, vertical: false)
        lazy var horizontalCollapsedRows = Rows(agents: agentLanes, spans: agentSpans, expanded: false, vertical: false)
        lazy var combinedAgentSpans = WorkflowView.orderByTime(agentLanes.flatMap { agentSpans[$0.id] ?? [] },
                                                               date: \.start, by: <)
        lazy var overview = lanes.flatMap(\.spans).filter { $0.start != .distantPast }
        lazy var feed = WorkflowView.orderByTime(lanes.flatMap(\.spans), date: \.start, by: <,
                                                 breakingTies: { $0.id < $1.id }).map(FeedEvent.activity)
        // A retry is scoped to the same command, thread and turn. Resolve candidates
        // once per immutable layout, never by scanning the turn while drawing each row.
        lazy var recovered: Set<String> = {
            struct Key: Hashable {
                let thread, turn, command: String
            }
            var buckets: [Key: [Span]] = [:]
            for event in feed {
                guard let span = event.span, let item = span.item, item.kind == "commandExecution",
                      let command = item.command, !command.isEmpty, item.finishedWithTurn != true else { continue }
                buckets[Key(thread: item.thread, turn: item.turn, command: command), default: []].append(span)
            }
            var result = Set<String>()
            for bucket in buckets.values where bucket.count > 1 && bucket.contains(where: { $0.failed }) {
                let items = bucket.compactMap(\.item)
                for span in bucket where !span.failed {
                    if let item = span.item, WorkflowCommandRecovery.matching(item, in: items)?.success.id == item.id {
                        result.insert(span.id)
                    }
                }
            }
            return result
        }()

        struct Display {
            let rows: [FeedEvent]
            let ids: [String]
        }
        private var cachedDisplay: (scope: FeedScope, groups: Set<String>, selected: String?, display: Display)?
        func display(_ events: [FeedEvent], scope: FeedScope, groups: Set<String>, selected: String?,
                     hasShell: Bool) -> Display {
            if !hasShell, let cachedDisplay, cachedDisplay.scope == scope,
               cachedDisplay.groups == groups, cachedDisplay.selected == selected { return cachedDisplay.display }
            let rows = scope.filter.search.isEmpty
                ? WorkflowView.displayedEvents(events, openGroups: groups, selectedID: selected, recovered: recovered)
                : events
            let display = Display(rows: rows, ids: events.map { $0.span?.activityIdentity ?? $0.id })
            if !hasShell { cachedDisplay = (scope, groups, selected, display) }
            return display
        }

        private var filteredFeed: (scope: FeedScope, events: [FeedEvent])?
        func filteredEvents(for scope: FeedScope, pending: [HumanRequest]) -> [FeedEvent] {
            if let filteredFeed, filteredFeed.scope == scope { return filteredFeed.events }
            WorkflowView.liveActivityRead?()
            let duplicates = Set(pending.compactMap { request -> String? in
                guard let item = request.item, let turn = request.turn, !request.questions.isEmpty else { return nil }
                return request.thread + "/" + turn + "/" + item
            })
            let events = feed.filter { event in
                guard let span = event.span else { return false }
                if duplicates.contains(span.id), span.item?.kind == "agentMessage",
                   pending.contains(where: { request in
                       request.item == span.item?.item && request.thread == span.thread &&
                           request.questions.contains { $0.string("question") == span.item?.detail }
                   }), scope.selected != span.id, scope.filter.kind == .all, scope.filter.search.isEmpty { return false }
                return span.id == scope.focus || (!scope.hidden.contains(span.category) && scope.filter.includes(span)
                    && (scope.showsMyMessages || span.item?.kind != "userMessage" || span.isReviewInput))
            }
            filteredFeed = (scope, events)
            return events
        }

        lazy var messageIndex = SpanIndex(messages)
        lazy var mainIndex = SpanIndex(main)
        lazy var combinedAgentIndex = SpanIndex(combinedAgentSpans)
        lazy var agentIndexes = agentSpans.mapValues(SpanIndex.init)
        let untimed: [Span]
        let alerts: [WorkflowAlert]
        lazy var threads = Set(lanes.filter { !$0.isUser }.map(\.id))
        lazy var detailItems = WorkflowView.orderByTime(lanes.flatMap(\.items), date: { $0.item.timelineDate }, by: >)
        private var cachedRange: WorkflowRangeDetail?

        func rangeDetail(_ interval: DateInterval, liveTurns: [String: String]) -> WorkflowRangeDetail {
            if let cachedRange, cachedRange.interval == interval, cachedRange.liveTurns == liveTurns {
                return cachedRange
            }
            let result = WorkflowRangeDetail(interval: interval, activities: lanes.lazy.flatMap { $0.items.lazy.map(\.item) },
                                             requests: waits, liveTurns: liveTurns)
            cachedRange = result
            WorkflowView.measurement?(.rangeDetail)
            return result
        }

        init(lanes: [Lane], waits: [HumanRequest], earliest: Date?, last: Date?, alerts: [WorkflowAlert]) {
            self.lanes = lanes
            self.waits = waits
            self.earliest = earliest
            self.last = last
            self.alerts = alerts
            messages = lanes.first(where: \.isUser)?.spans.filter { $0.start != .distantPast } ?? []
            main = lanes.first { !$0.isUser && $0.depth == 0 }?.spans.filter { $0.start != .distantPast } ?? []
            agentLanes = lanes.filter { $0.depth > 0 }.sorted { $0.id < $1.id }
            agentSpans = Dictionary(uniqueKeysWithValues: agentLanes.map { lane in
                (lane.id, lane.spans.filter { $0.start != .distantPast })
            })
            untimed = lanes.flatMap(\.spans).filter { $0.start == .distantPast }
            pendingThreads = Set(waits.lazy.filter { $0.finished == nil }.map(\.thread))
        }
    }

    private struct SpanIndex {
        private let spans: [Span]
        private let latestFinishes: [TimeInterval]

        init(_ spans: [Span]) {
            self.spans = spans
            var latest = -TimeInterval.infinity
            latestFinishes = spans.map { span in
                // A running span can intersect any later viewport until a finish arrives.
                let finish = span.finish?.timeIntervalSinceReferenceDate
                    ?? (span.current || span.waiting ? .infinity : span.start.timeIntervalSinceReferenceDate)
                latest = max(latest, finish)
                return latest
            }
        }

        func candidates(in range: DateInterval) -> ArraySlice<Span> {
            let start = range.start.timeIntervalSinceReferenceDate
            let first = boundary { latestFinishes[$0] < start }
            let end = boundary { spans[$0].start <= range.end }
            return spans[min(first, end)..<end]
        }

        private func boundary(while belongsBefore: (Int) -> Bool) -> Int {
            var first = 0
            var end = spans.count
            while first < end {
                let middle = first + (end - first) / 2
                if belongsBefore(middle) {
                    first = middle + 1
                } else {
                    end = middle
                }
            }
            return first
        }
    }

    @MainActor
    final class LayoutCache {
        private struct Member: Equatable {
            let session: Session
            let depth: Int
            let liveTurn: String?
            let connected: Bool

            @MainActor init(session: Session, depth: Int, workspace: Workspace) {
                self.session = session
                self.depth = depth
                liveTurn = workspace.liveTurns[session.id]
                connected = workspace.runtimeConnected(for: session.id)
            }
        }

        private struct RequestVersion: Equatable {
            let receipt: UUID
            let finished: Date?
            let resolvedByServer: Bool
            let answeredQuestionIDs: Set<String>
            let endedWithTurn: Bool?
            let expired: Bool

            init(_ request: HumanRequest) {
                receipt = request.receipt
                finished = request.finished
                resolvedByServer = request.resolvedByServer
                answeredQuestionIDs = request.answeredQuestionIDs
                endedWithTurn = request.endedWithTurn
                expired = request.expired
            }
        }

        private struct SpanVersion: Equatable {
            let revision: UInt64
            let session: Session
            let child: Bool
            let liveTurn: String?
            let connected: Bool
            let requests: [String: RequestVersion]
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
                    ($0.id, RequestVersion($0))
                })
            }
        }

        private weak var workspace: Workspace?
        private var root: String?
        private var structureRevision: UInt64?
        private var structure: Structure?
        private var activityRevisions: [String: UInt64] = [:]
        private var cached: Layout?
        private var latestShellID: UUID?
        private var presentation: UUID?
        private var orientation: Orientation?
        private var spansByLane: [String: (version: SpanVersion, spans: [Span])] = [:]
        private var headerWidth: CGFloat?
        private let headerHeights = NSCache<NSString, NSNumber>()
        private var expandedHeight: (message: String, width: CGFloat, height: CGFloat)?

        fileprivate func bubbleHeaderHeight(title: String, width: CGFloat, measure: () -> CGFloat) -> CGFloat {
            if headerWidth != width {
                headerWidth = width
                headerHeights.removeAllObjects()
            }
            let key = title as NSString
            if let height = headerHeights.object(forKey: key) { return CGFloat(height.doubleValue) }
            let height = measure()
            headerHeights.setObject(NSNumber(value: Double(height)), forKey: key)
            return height
        }

        fileprivate func expandedBubbleHeight(message: String, width: CGFloat, measure: () -> CGFloat) -> CGFloat {
            if let expandedHeight, expandedHeight.message == message, expandedHeight.width == width {
                return expandedHeight.height
            }
            let height = measure()
            expandedHeight = (message, width, height)
            return height
        }

        fileprivate func content(for view: WorkflowView) -> some View {
            let samePresentation = workspace === view.workspace && root == view.root
                && presentation == view.presentation && orientation == view.orientation
            let layout = layout(for: view)
            let shell = view.workspace.chatShellCommands[view.root]?.last
            if !samePresentation {
                // Restore history directly when opening the pane or changing orientation.
                layout.arrivals = WorkflowArrivals()
            } else if let shell, shell.id != latestShellID, shell.result == nil, shell.launchError == nil {
                layout.arrivals.insert(shell.id.uuidString)
            }
            presentation = view.presentation
            orientation = view.orientation
            latestShellID = shell?.id
            return view.presentedContent(layout)
        }

        private func layout(for view: WorkflowView) -> Layout {
            let workspace = view.workspace
            let root = view.root
            if self.workspace === workspace, self.root == root,
               let cached, activityRevisions.allSatisfy({ workspace.workflowActivityRevision(for: $0.key) == $0.value }) {
                if structureRevision == workspace.workflowStructureRevision { return cached }
                let members = workspace.lanes(root).map { Member(session: $0.session, depth: $0.depth, workspace: workspace) }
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
            if self.workspace !== workspace || self.root != root { spansByLane.removeAll() }
            let layout = view.buildLayout { items, requests, session, child in
                let id = session.id
                let version = SpanVersion(revision: workspace.workflowActivityRevision(for: id),
                                          session: session, child: child,
                                          liveTurn: workspace.liveTurns[id], connected: workspace.runtimeConnected(for: id),
                                          requests: Dictionary(uniqueKeysWithValues: requests.map { ($0.id, RequestVersion($0)) }))
                if let entry = spansByLane[id], entry.version == version { return entry.spans }
                let spans = view.spans(items, requests: requests, session: session, child: child)
                spansByLane[id] = (version, spans)
                return spans
            }
            if self.workspace === workspace, self.root == root, let previous = cached,
               layout.lanes.contains(where: { !$0.isUser && workspace.runtimeConnected(for: $0.id) }) {
                layout.arrivals = WorkflowArrivals(previous: previous.activityDates, current: layout.activityDates,
                                                   latest: previous.last, retaining: previous.arrivals)
            }
            self.workspace = workspace
            self.root = root
            structureRevision = workspace.workflowStructureRevision
            let members = layout.lanes.filter { !$0.isUser }.map {
                Member(session: $0.session, depth: $0.depth, workspace: workspace)
            }
            let threads = Set(members.map(\.session.id))
            structure = Structure(members: members,
                turns: workspace.turns.values.lazy.filter { threads.contains($0.thread) }, requests: layout.waits)
            spansByLane = spansByLane.filter { threads.contains($0.key) }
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
        let record: ActivityRecord
        let category: WorkflowCategory
        var item: Activity { record.activity }
        var id: String { item.id }

        init(record: ActivityRecord, isGuardian: Bool) {
            self.record = record
            category = WorkflowCategory(item: record.activity, isGuardian: isGuardian)
        }
    }

    private final class Span: Identifiable {
        private final class RequestRecord {
            let request: HumanRequest

            init(_ request: HumanRequest) { self.request = request }
        }

        let id: String
        let start: Date
        let finish: Date?
        let record: ActivityRecord?
        var item: Activity? { record?.activity }
        private let requestRecord: RequestRecord?
        var request: HumanRequest? { requestRecord?.request }
        let current: Bool
        let category: WorkflowCategory
        let failed: Bool
        let source: String?
        var activityIdentity: String {
            record?.activity.workflowMessageID?.uuidString ?? id
        }
        var isChatMessage: Bool {
            guard let item, item.kind == "userMessage" || item.kind == "agentMessage",
                  !isReviewInput, let text = item.detail else { return false }
            return !text.isEmpty
        }
        var isReviewInput: Bool { category == .guardian && record?.activity.kind == "userMessage" }
        var thread: String? { record?.activity.thread ?? requestRecord?.request.thread }
        var duration: TimeInterval? { record?.activity.reportedDuration }
        var waiting: Bool { request != nil && finish == nil }
        let toolKind: WorkflowToolKind?
        var toolTypeName: String? { toolKind?.title }
        var typeIcon: String { toolKind?.icon ?? category.icon }

        func tint(_ colors: [WorkflowCategory: Color]) -> Color {
            toolKind?.tint(colors) ?? colors[category, default: category.defaultColor]
        }
        var track = 0

        init(id: String, start: Date, finish: Date?, entry: Entry?, request: HumanRequest?, current: Bool,
             category: WorkflowCategory, source: String?) {
            self.id = id
            self.start = start
            self.finish = finish
            record = entry?.record
            requestRecord = request.map(RequestRecord.init)
            self.current = current
            self.category = category
            toolKind = WorkflowToolKind(kind: entry?.record.activity.kind, category: category)
            self.source = source
            failed = entry?.record.activity.failed == true || (entry?.record.activity.exitCode ?? 0) != 0
        }

        // Keep text storage off historical spans until a view needs a label.
        private final class Labels {
            var agentPreview: String?
            var operationName: String?
            var name: String?
            var overviewLabel: WorkflowOverviewLabel?
            var groupLabel: WorkflowOverviewLabel?
            var overviewName: String?
            var help: String?
        }

        private lazy var labels = Labels()

        private func cached<Value>(_ key: ReferenceWritableKeyPath<Labels, Value?>, make: () -> Value) -> Value {
            if let value = labels[keyPath: key] { return value }
            let value = make()
            labels[keyPath: key] = value
            return value
        }

        func agentPreview(_ message: String) -> String {
            cached(\.agentPreview) {
                guard message.contains("](") || message.contains("**") || message.contains("`"),
                      let parsed = try? AttributedString(markdown: message, options: .init(
                        interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return message }
                guard parsed.runs.contains(where: { $0.imageURL != nil }) else {
                    return String(parsed.characters)
                }
                let summary = parsed.runs.compactMap { run in
                    run.imageURL == nil ? String(parsed[run.range].characters) : nil
                }.joined().split(whereSeparator: \.isNewline).joined(separator: "\n")
                if !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return summary }
                let description = String(parsed.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                return description.isEmpty ? String(localized: "Image") : description
            }
        }

        // Full Markdown treats a single newline as a space. Keep intentional line
        // breaks in plain prompts without flattening tables, lists or fenced code.
        lazy var plainUserLines: AttributedString? = {
            guard let item, item.kind == "userMessage", let text = item.detail, text.contains("\n"),
                  !text.contains("|"), !text.contains("```"),
                  !text.split(separator: "\n").contains(where: {
                      $0.hasPrefix("#") || $0.hasPrefix(">") || $0.hasPrefix("- ") || $0.hasPrefix("* ")
                      || $0.hasPrefix("+ ") || $0.first?.isNumber == true
                  }) else { return nil }
            return try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        }()

        var isCommandText: Bool {
            guard let item, let command = item.command else { return false }
            return item.title == command || item.title == "Run command"
        }

        var feedTitle: String {
            guard isCommandText, let command = item?.command else { return request?.title ?? operationName }
            let preview = String(command.prefix(480))
            let words = preview.split(separator: " ", maxSplits: 2)
            if words.count == 3, let shell = words[0].split(separator: "/").last,
               ["sh", "zsh", "bash", "fish"].contains(shell), ["-c", "-lc", "-ic"].contains(words[1]),
               let quote = words[2].first, quote == "'" || quote == "\"" {
                let body = words[2].dropFirst()
                return String(body.last == quote ? body.dropLast() : body)
            }
            return preview
        }

        var failureSummary: String? {
            guard failed, let output = item?.commandOutput, !output.isEmpty else { return nil }
            let lines = output.suffix(2048).split(whereSeparator: \.isNewline)
            let line = lines.last(where: { $0.localizedCaseInsensitiveContains("error") || $0.localizedCaseInsensitiveContains("failed") }) ?? lines.last
            return line.map { String($0.prefix(220)) }
        }

        // Keep unstructured and unfamiliar responses intact. Details still expose the original.
        lazy var reviewSummary: (outcome: String, context: String, reason: String)? = {
            guard category == .guardian, item?.kind == "agentMessage", let raw = item?.detail,
                  let fields = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: String],
                  fields.count == 4, let outcome = fields["outcome"], let risk = fields["risk_level"],
                  let auth = fields["user_authorization"], let reason = fields["rationale"] else { return nil }
            return (outcome.capitalized, "Risk · " + risk + "    Authorization · " + auth, reason)
        }()

        var operationName: String {
            cached(\.operationName) {
                if isReviewInput { return "Review input" }
                if let request { return request.finished == nil ? request.waitLabel : request.title }
                guard let item else { return category.title }
                if item.kind == "agentMessage" { return overviewLabel.singular }
                if item.kind == "commandExecution", item.title == item.command {
                    return WorkflowOverviewLabel.commandLabel(String(item.title.prefix(160)))
                }
                return item.diagnosticTitle
            }
        }

        var name: String {
            cached(\.name) {
                let title: String
                if let request {
                    title = request.finished == nil ? request.waitLabel : request.title
                } else if let item {
                    let preview = item.detail?.split(whereSeparator: \.isNewline).first.map { String($0.prefix(160)) }
                    switch item.kind {
                    case "userMessage": title = isReviewInput ? "Review input" : preview ?? item.title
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
            }
        }
        var overviewLabel: WorkflowOverviewLabel {
            cached(\.overviewLabel) {
                if let request {
                    return request.finished == nil
                        ? WorkflowOverviewLabel(request.waitLabel, plural: "requests waiting")
                        : WorkflowOverviewLabel("Request closed", plural: "requests closed")
                }
                guard let item else { return WorkflowOverviewLabel(category.title, plural: category.title) }
                if item.skillReadPaths != nil { return WorkflowOverviewLabel("Read skill", plural: "skill reads") }
                switch item.kind {
                case "userMessage":
                    return isReviewInput ? WorkflowOverviewLabel("Review input", plural: "review inputs")
                        : WorkflowOverviewLabel("Your message", plural: "messages from you")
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
            }
        }

        var isRoutineHook: Bool { item?.kind == "hookRun" && !failed }

        var groupLabel: WorkflowOverviewLabel {
            cached(\.groupLabel) {
                guard let item, item.kind == "commandExecution", item.title == item.command,
                      !failed, (item.exitCode ?? 0) == 0,
                      let executable = WorkflowOverviewLabel.executable(in: item.title) else { return overviewLabel }
                return WorkflowOverviewLabel("Run " + executable, plural: executable + " commands")
            }
        }

        var overviewName: String {
            cached(\.overviewName) {
                guard let item, item.kind == "commandExecution", item.title == item.command else { return name }
                let action = overviewLabel.singular
                return WorkflowOverviewLabel.executable(in: item.title).map { action + " · " + $0 } ?? action
            }
        }

        var help: String {
            cached(\.help) {
                let status = failed ? " · Failed" : current ? " · Running" : ""
                return "\(name) · \(category.title)\(status)"
            }
        }
    }

    private func spans(_ items: [Entry], requests: [HumanRequest], session: Session, child: Bool) -> [Span] {
        let pending = Dictionary(requests.compactMap { request -> (String, Date)? in
            guard request.finished == nil, let item = request.item, let turn = request.turn else { return nil }
            return (turn + "/" + item, request.started)
        }, uniquingKeysWith: min)
        let source = child ? session.titleForLane : nil
        let work = items.map { entry -> Span in
            let item = entry.record.activity
            let start = item.started ?? item.finished ?? .distantPast
            let current = item.isRunning && item.started != nil &&
                (workspace.liveTurns[item.thread] == item.turn ||
                 (item.kind == "hookRun" && item.turn.isEmpty && workspace.runtimeConnected(for: item.thread)))
            let finish = item.kind == "userMessage" || item.kind == "agentMessage" || item.started == nil || item.finishedWithTurn == true ? start
                : item.finished ?? pending[item.turn + "/" + item.item] ?? (current ? nil : start)
            return Span(id: item.id, start: start, finish: finish, entry: entry, request: nil, current: current,
                        category: entry.category, source: source)
        }
        let waits = requests.map {
            Span(id: $0.id, start: $0.started, finish: $0.finished, entry: nil, request: $0, current: false,
                 category: .requests, source: source)
        }
        var tracks = WorkflowTracks()
        let ordered = Self.orderByTime(work + waits, date: \.start, by: <, breakingTies: { left, right in
            // A point at the same start time can reuse a track before a longer span takes it.
            (left.finish ?? .distantFuture, left.id) < (right.finish ?? .distantFuture, right.id)
        })
        return ordered.map { value in
            // Open spans continue to occupy their slot until another event supplies an end.
            value.track = tracks.assign(start: value.start, finish: value.finish ?? .distantFuture)
            return value
        }
    }

    private static func orderByTime<Element>(_ items: [Element], date: (Element) -> Date,
                                             by areInOrder: (Date, Date) -> Bool,
                                             breakingTies: ((Element, Element) -> Bool)? = nil) -> [Element] {
        // Keep large records stationary until their stable chronological order is known.
        let dates = items.map(date)
        return dates.indices.sorted { left, right in
            if let breakingTies, dates[left] == dates[right] {
                return breakingTies(items[left], items[right])
            }
            return areInOrder(dates[left], dates[right])
        }.map { items[$0] }
    }


}

enum WorkflowClock {
    static func isLive(connected: Bool, status: String, turn: TurnSpan?, hasPendingRequest: Bool) -> Bool {
        connected && status == "active" &&
            (hasPendingRequest || (turn?.status == "inProgress" && turn?.finished == nil))
    }
}

enum WorkflowMark {
    static let labeledWidth: CGFloat = 24
    static let operationNameWidth: CGFloat = 110

    static func compact(width: CGFloat, routineHook: Bool) -> Bool {
        width < (routineHook ? labeledWidth : 8)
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
        if item.skillReadPaths != nil || item.kind == "skillRequest" { self = .skills }
        else { self.init(kind: item.kind, isGuardian: isGuardian) }
    }

    static func isGuardian(_ session: Session) -> Bool {
        session.isGuardianReview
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
        case .hooks: WorkflowIcon.anchor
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

private enum WorkflowToolKind: CaseIterable {
    case shell, mcp, tool

    init?(kind: String?, category: WorkflowCategory) {
        guard category == .tools, let kind else { return nil }
        switch kind {
        case "commandExecution": self = .shell
        case "mcpToolCall": self = .mcp
        default: self = .tool
        }
    }

    var title: String {
        switch self {
        case .shell: "Shell command"
        case .mcp: "MCP call"
        case .tool: "Tool call"
        }
    }

    var legendTitle: String {
        switch self {
        case .shell: "Shell Commands"
        case .mcp: "MCP Calls"
        case .tool: "Tool Calls"
        }
    }

    var icon: String {
        switch self {
        case .shell: "terminal"
        case .mcp: "powerplug"
        case .tool: "wrench.adjustable"
        }
    }

    func tint(_ colors: [WorkflowCategory: Color]) -> Color {
        switch self {
        case .shell: colors[.tools, default: WorkflowCategory.tools.defaultColor]
        case .mcp: WorkflowPalette.color(0xC7D96B)
        case .tool: WorkflowPalette.color(0xD2BBFF)
        }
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

private enum WorkflowIcon {
    static let anchor = "anchor"
    private static let anchorTemplate: NSImage = {
        let image = anchorImage(size: 13, color: .black)
        image.isTemplate = true
        return image
    }()

    static func image(_ name: String) -> Image {
        name == anchor ? Image(nsImage: anchorTemplate) : Image(systemName: name)
    }

    // AppKit's system symbol catalog has no anchor. Share the drawing with native filters.
    static func anchorImage(size: CGFloat, color: NSColor) -> NSImage {
        NSImage(size: CGSize(width: size, height: size), flipped: false) { bounds in
            let scale = bounds.width / 14
            let transform = AffineTransform(scale: scale)
            let path = NSBezierPath(ovalIn: CGRect(x: 5.5, y: 10, width: 3, height: 3))
            path.move(to: CGPoint(x: 7, y: 10))
            path.line(to: CGPoint(x: 7, y: 1))
            path.move(to: CGPoint(x: 4.5, y: 8))
            path.line(to: CGPoint(x: 9.5, y: 8))
            path.move(to: CGPoint(x: 1.5, y: 5))
            path.curve(to: CGPoint(x: 12.5, y: 5),
                       controlPoint1: CGPoint(x: 2, y: -0.3), controlPoint2: CGPoint(x: 12, y: -0.3))
            path.move(to: CGPoint(x: 1, y: 3.5))
            path.line(to: CGPoint(x: 1.5, y: 5))
            path.line(to: CGPoint(x: 3.2, y: 4.7))
            path.move(to: CGPoint(x: 13, y: 3.5))
            path.line(to: CGPoint(x: 12.5, y: 5))
            path.line(to: CGPoint(x: 10.8, y: 4.7))
            path.transform(using: transform)
            path.lineWidth = 1.25 * scale
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            color.setStroke()
            path.stroke()
            return true
        }
    }
}

private struct WorkflowFilters: View {
    let colors: [WorkflowCategory: Color]
    let readHidden: () -> Set<WorkflowCategory>
    let changed: (WorkflowCategory, Bool) -> Void

    var body: some View {
        WorkflowFilterBar(colors: colors, hidden: readHidden(), changed: changed)
    }
}

private struct WorkflowFilterBar: NSViewRepresentable {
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
                let state: NSControl.StateValue = hidden.contains(category) ? .off : .on
                if button.state != state { button.state = state }
                let color = colors[category, default: category.defaultColor]
                if previousColors[category] != color {
                    (button.cell as? FilterCell)?.icon = Self.icon(for: category, color: color)
                    button.needsDisplay = true
                    previousColors[category] = color
                }
            }
        }

        private static func icon(for category: WorkflowCategory, color: Color) -> NSImage? {
            if category == .hooks { return WorkflowIcon.anchorImage(size: 10, color: NSColor(color)) }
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
                let frame = CGRect(x: 20 + CGFloat(index % columns) * (width + 8),
                                   y: 10 + CGFloat(index / columns) * 21,
                                   width: width, height: 14)
                if button.frame != frame { button.frame = frame }
            }
        }

        @objc private func changeFilter(_ sender: NSButton) {
            changed?(Self.categories[sender.tag], sender.state == .on)
        }
    }
}


private final class FilterCell: NSButtonCell {
    var icon: NSImage? { didSet { drawing = nil } }

    private struct Appearance: Equatable {
        let frame: CGRect
        let scale: CGFloat
        let style: NSAppearance.Name
        let accent: NSColor
        let state: NSControl.StateValue
        let keyWindow: Bool
        let mainWindow: Bool
        let active: Bool
        let direction: NSUserInterfaceLayoutDirection
    }

    private var drawing: (appearance: Appearance, layer: CGLayer)?

    override func draw(withFrame frame: NSRect, in view: NSView) {
        guard isEnabled, !isHighlighted, !showsFirstResponder, !frame.isEmpty,
              frame.origin == .zero, view.isFlipped, let window = view.window,
              let graphics = NSGraphicsContext.current?.cgContext,
              let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) else {
            drawing = nil
            super.draw(withFrame: frame, in: view)
            return
        }
        let scale = window.backingScaleFactor
        let pixels = graphics.convertToDeviceSpace(frame)
        // Leave fractional positions, printing at other scales and transformed
        // controls to AppKit rather than resampling their text.
        guard pixels == pixels.integral, graphics.ctm.a == scale, graphics.ctm.d == -scale,
              graphics.ctm.b == 0, graphics.ctm.c == 0 else {
            super.draw(withFrame: frame, in: view)
            return
        }
        let appearance = Appearance(frame: frame, scale: scale, style: view.effectiveAppearance.name,
                                    accent: accent, state: state, keyWindow: window.isKeyWindow,
                                    mainWindow: window.isMainWindow, active: NSApp.isActive,
                                    direction: view.userInterfaceLayoutDirection)
        if drawing?.appearance != appearance {
            guard let layer = CGLayer(graphics, size: pixels.size, auxiliaryInfo: nil),
                  let context = layer.context else {
                super.draw(withFrame: frame, in: view)
                return
            }
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: 0, y: frame.height)
            context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            super.draw(withFrame: frame, in: view)
            NSGraphicsContext.restoreGraphicsState()
            drawing = (appearance, layer)
        }
        if let drawing {
            graphics.saveGState()
            graphics.translateBy(x: 0, y: frame.height)
            graphics.scaleBy(x: 1, y: -1)
            graphics.draw(drawing.layer, in: frame)
            graphics.restoreGState()
        }
    }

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
    static let followLiveKey = "workflowFollowLiveByDefault"

    @ObservedObject var workspace: Workspace
    @AppStorage(WorkflowPalette.key) private var colorData = Data()
    @AppStorage(WorkflowSettingsView.followLiveKey) private var followLiveByDefault = true

    var body: some View {
        let colors = WorkflowPalette.colors(from: colorData)
        let replyMinutes = Binding(get: { workspace.asyncQuestionReplyMinutes },
                                   set: { workspace.setAsyncQuestionReplyMinutes($0) })
        Form {
            Section {
                Toggle("Follow Live by default", isOn: $followLiveByDefault)
                    .accessibilityIdentifier("workflow-follow-default")
            }
            Section("Questions") {
                LabeledContent("Reply window after turn ends") {
                    HStack(spacing: Theme.Settings.rowSpacing) {
                        TextField("Reply window in minutes", value: replyMinutes, format: .number.grouping(.never))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: Theme.Settings.minutesFieldWidth)
                            .accessibilityIdentifier("workflow-question-reply-minutes")
                        Text("min").foregroundStyle(.secondary)
                        Stepper("Adjust reply window", value: replyMinutes, in: 1...Int.max)
                            .labelsHidden()
                    }
                    .fixedSize()
                }
            }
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
                            Label {
                                Text(category == .tools ? WorkflowToolKind.shell.legendTitle : category.title)
                            } icon: {
                                WorkflowIcon.image(category.icon)
                            }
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

struct WorkflowAlert {
    let date: Date
    let failure: Bool
    let category: WorkflowCategory

    struct Marker {
        let x: CGFloat
        var failure: Bool
    }

    static func isFailure(_ item: Activity) -> Bool {
        item.failed || (item.exitCode ?? 0) != 0
    }

    static func collect(activities: [(item: Activity, category: WorkflowCategory)],
                        requests: [HumanRequest], turns: [TurnSpan]) -> [Self] {
        var reportedTurns: Set<String> = []
        var alerts: [Self] = activities.compactMap { item, category in
            guard isFailure(item) else { return nil }
            let end = item.finishedWithTurn == true ? nil : item.finished
            guard let date = end ?? item.started else { return nil }
            reportedTurns.insert(item.turn)
            return Self(date: date, failure: true, category: category)
        }
        alerts += turns.compactMap { turn in
            guard turn.status == "failed", !reportedTurns.contains(turn.id),
                  let date = turn.finished ?? turn.started else { return nil }
            return Self(date: date, failure: true, category: .other)
        }
        alerts += requests.map { request in
            Self(date: request.started, failure: false, category: .requests)
        }
        return alerts.sorted { $0.date < $1.date }
    }

    static func markers(_ alerts: [Self], in range: DateInterval, width: CGFloat,
                        hiding hidden: Set<WorkflowCategory>) -> [Marker] {
        guard range.duration > 0 else { return [] }
        let half = min(width / 2, 3.5)
        var markers: [Marker] = []
        for alert in alerts.lazy.drop(while: { $0.date < range.start }).prefix(while: { $0.date <= range.end }) {
            guard !hidden.contains(alert.category) else { continue }
            let fraction = alert.date.timeIntervalSince(range.start) / range.duration
            let x = min(max(half, width * fraction), width - half)
            if let last = markers.indices.last, x - markers[last].x < 8 {
                if alert.failure { markers[last].failure = true }
            } else {
                markers.append(Marker(x: x, failure: alert.failure))
            }
        }
        return markers
    }
}

enum WorkflowZoom {
    static func brush(from first: CGFloat, to last: CGFloat, width: CGFloat, in viewport: DateInterval) -> DateInterval? {
        guard width > 0 else { return nil }
        func date(at x: CGFloat) -> Date {
            viewport.start.addingTimeInterval(viewport.duration * min(1, max(0, (x - 10) / width)))
        }
        let start = date(at: min(first, last))
        let end = date(at: max(first, last))
        return end > start ? DateInterval(start: start, end: end) : nil
    }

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
        // The App Server history reports item timestamps in milliseconds.
        let duration = min(domain.duration, max(0.001, current.duration / Double(magnification)))
        guard duration < domain.duration else { return domain }
        // Recentering an unchanged range can round its end down and exclude the last activity.
        if magnification == 1, duration == current.duration,
           current.start >= domain.start, current.end <= domain.end {
            return current
        }
        let anchor = Double(min(1, max(0, position)))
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

private final class WorkflowRangeBrush {
    weak var layer: CALayer?
    weak var selectionLayer: CALayer?
    private(set) var viewport: DateInterval?

    func update(from first: CGFloat, to last: CGFloat, width: CGFloat, viewport: DateInterval, vertical: Bool = true) {
        if self.viewport == nil { self.viewport = viewport }
        guard let layer, let parent = layer.superlayer else { return }
        let x1 = min(max(10, first), width + 10)
        let x2 = min(max(10, last), width + 10)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = vertical
            ? CGRect(x: 0, y: min(x1, x2), width: parent.bounds.width, height: abs(x2 - x1))
            : CGRect(x: min(x1, x2), y: 0, width: abs(x2 - x1), height: parent.bounds.height)
        layer.isHidden = false
        selectionLayer?.isHidden = true
        CATransaction.commit()
    }

    func clear() {
        viewport = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.isHidden = true
        selectionLayer?.isHidden = selectionLayer?.frame.isEmpty ?? true
        CATransaction.commit()
    }
}

private struct WorkflowBrushSurface: NSViewRepresentable {
    final class BrushView: NSView { override var isFlipped: Bool { true } }

    let brush: WorkflowRangeBrush
    let selectionFrame: CGRect?

    func makeNSView(context: Context) -> NSView {
        let view = BrushView()
        view.wantsLayer = true
        func makeBand(opacity: CGFloat) -> CALayer {
            let layer = CALayer()
            layer.backgroundColor = NSColor.systemBlue.withAlphaComponent(opacity).cgColor
            layer.borderColor = NSColor.systemBlue.withAlphaComponent(0.8).cgColor
            layer.borderWidth = 1
            layer.isHidden = true
            view.layer?.addSublayer(layer)
            return layer
        }
        brush.selectionLayer = makeBand(opacity: 0.10)
        brush.layer = makeBand(opacity: 0.16)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let layer = brush.selectionLayer else { return }
        let frame = selectionFrame ?? .zero
        guard layer.frame != frame else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = frame
        layer.isHidden = frame.isEmpty || brush.viewport != nil
        CATransaction.commit()
    }
}

struct WorkflowPanSurface: NSViewRepresentable {
    enum Mode {
        case verticalTime
        case horizontalTime
        case sharedVertical(chartWidth: CGFloat)
    }

    var mode: Mode = .verticalTime
    var onScrollTowardHistory: (() -> Void)? = nil
    var onSharedScrollOffset: ((CGFloat) -> Void)? = nil
    var onScrollView: ((NSScrollView) -> Void)? = nil
    var onNativeViewportChange: ((CGRect) -> Void)? = nil
    let onPan: (CGFloat) -> Bool

    func makeNSView(context: Context) -> PlotView { PlotView() }

    func updateNSView(_ view: PlotView, context: Context) {
        view.onPan = onPan
        view.mode = mode
        view.onScrollTowardHistory = onScrollTowardHistory
        view.onSharedScrollOffset = onSharedScrollOffset
        view.onScrollView = onScrollView
        view.onNativeViewportChange = onNativeViewportChange
        view.bindScrollView()
    }

    final class PlotView: NSView {
        var onPan: ((CGFloat) -> Bool)?
        var onScrollTowardHistory: (() -> Void)?
        var onSharedScrollOffset: ((CGFloat) -> Void)?
        var onScrollView: ((NSScrollView) -> Void)?
        var onNativeViewportChange: ((CGRect) -> Void)?
        var mode: Mode = .verticalTime
        private var monitor: Any?
        private weak var observedClip: NSClipView?
        private var publishedViewport: CGRect?
        private var viewportReadScheduled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            bindScrollView()
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, window === event.window else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                return self.route(event, at: point) ? nil : event
            }
        }

        func bindScrollView() {
            guard window != nil, let scroll = enclosingScrollView else {
                stopObservingViewport()
                return
            }
            onScrollView?(scroll)
            let clip = scroll.contentView
            guard onNativeViewportChange != nil, clip.isFlipped else {
                stopObservingViewport()
                return
            }
            if observedClip !== clip {
                stopObservingViewport()
                observedClip = clip
                clip.postsBoundsChangedNotifications = true
                clip.postsFrameChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged(_:)),
                                                       name: NSView.boundsDidChangeNotification, object: clip)
                NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged(_:)),
                                                       name: NSView.frameDidChangeNotification, object: clip)
            }
            if publishedViewport != clip.bounds { scheduleViewportRead() }
        }

        @objc private func viewportChanged(_ notification: Notification) {
            scheduleViewportRead()
        }

        private func scheduleViewportRead() {
            guard !viewportReadScheduled else { return }
            viewportReadScheduled = true
            // Read after AppKit installs the update. Other layout callbacks can still carry the previous offset.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.viewportReadScheduled = false
                // A jump can publish an intermediate offset before a wheel event returns to the last reported one.
                guard let clip = self.observedClip, !clip.bounds.isEmpty else { return }
                self.publishedViewport = clip.bounds
                self.onNativeViewportChange?(clip.bounds)
            }
        }

        private func stopObservingViewport() {
            if let observedClip {
                NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: observedClip)
                NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: observedClip)
            }
            observedClip = nil
            publishedViewport = nil
        }

        func route(_ event: NSEvent, at point: CGPoint) -> Bool {
            guard bounds.contains(point), visibleRect.contains(point) else { return false }
            let delta = event.scrollingDeltaY
            switch mode {
            case .verticalTime:
                guard event.modifierFlags.contains(.option), abs(delta) > abs(event.scrollingDeltaX) else { return false }
                return onPan?(-delta) ?? false
            case .horizontalTime:
                guard abs(event.scrollingDeltaX) > abs(delta) else { return false }
                return onPan?(event.scrollingDeltaX) ?? false
            case .sharedVertical:
                guard !event.modifierFlags.contains(.option), abs(delta) > abs(event.scrollingDeltaX),
                      let scroll = enclosingScrollView else { return false }
                let clip = scroll.contentView
                let bounds = clip.bounds
                let direction: CGFloat = (delta > 0) == clip.isFlipped ? -1 : 1
                let nextBounds = clip.constrainBoundsRect(bounds.offsetBy(dx: 0, dy: direction * max(1, bounds.height)))
                let atEdge = abs(nextBounds.minY - bounds.minY) < 1
                if atEdge {
                    if onPan?(delta) == true { return true }
                } else if delta > 0 {
                    onScrollTowardHistory?()
                }
                // Preserve precise trackpad deltas, including momentum, and use line scrolling for a detented wheel.
                let distance = abs(delta) * (event.hasPreciseScrollingDeltas ? 1 : max(1, scroll.verticalLineScroll))
                let target = clip.constrainBoundsRect(bounds.offsetBy(dx: 0, dy: direction * distance))
                clip.scroll(to: target.origin)
                scroll.reflectScrolledClipView(clip)
                if clip.isFlipped { onSharedScrollOffset?(clip.bounds.minY) }
                return true
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            stopObservingViewport()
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

private final class WorkflowBlockHover: ObservableObject {
    struct Label {
        let id: String
        let title: String
        let details: [String]
        let point: CGPoint
    }

    @Published var label: Label?
}

private struct WorkflowBlockHoverLabel: View {
    @ObservedObject var hover: WorkflowBlockHover
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        if let label = hover.label {
            let tooltipWidth = min(width, Theme.Insight.timingHoverWidth)
            VStack(alignment: .leading, spacing: Theme.Insight.titleSpacing) {
                Text(label.title).font(.callout.weight(.semibold)).lineLimit(2)
                Text(label.details.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
            }
            .padding(Theme.Insight.rowSpacing)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.Insight.cardRadius))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Insight.cardRadius)
                    .strokeBorder(Color(nsColor: .separatorColor))
            }
            .frame(width: tooltipWidth, alignment: .leading)
            .offset(x: min(max(0, label.point.x), width - tooltipWidth),
                    y: min(label.point.y + Theme.Insight.rowSpacing, max(0, height - Theme.Insight.workflowHoverClearance)))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

private func activityDuration(_ item: Activity) -> TimeInterval? {
    if let duration = item.reportedDuration { return duration }
    guard item.finishedWithTurn != true, let start = item.started, let finish = item.finished else { return nil }
    return max(0, finish.timeIntervalSince(start))
}

private func durationLabel(_ seconds: TimeInterval) -> String {
    seconds < 1 ? "\(Int((seconds * 1000).rounded())) ms"
        : seconds.formatted(.number.precision(.fractionLength(0...3))) + " s"
}

struct InspectorView: View {
    @MainActor static var interactionTarget: ((InspectorTarget, CGPoint) -> Void)?
    @MainActor static var locateCardVisibility: ((Bool) -> Void)?
    @ObservedObject var workspace: Workspace
    var close: (() -> Void)? = nil
    var explain: ((Workspace.WorkflowSelection) -> Void)? = nil
    var locateCard: (() -> Void)? = nil

    enum InspectorTarget: Hashable {
        case back, locateCard, hooks, activity(String), heading(String), turn, recovery, agentTurns, agentTurn(String)
        case related(Workspace.WorkflowSelection), nearby(Workspace.WorkflowSelection)
    }

    fileprivate struct Entry: Equatable {
        struct Source: Hashable {
            let session: String?
            let block: UUID?
        }

        let session: String?
        let destination: Workspace.WorkflowInspectorDestination?
        let block: UUID?

        var source: Source { Source(session: session, block: block) }
    }

    var body: some View {
        let entry = Entry(session: workspace.selectedSession, destination: workspace.workflowInspectorDestination,
                          block: workspace.workflowBlockSelectionID)
        InspectorPages(workspace: workspace, entry: entry, close: close, explain: explain, locateCard: locateCard)
            .id(entry.source)
            .onChange(of: locateCard != nil, initial: true) { Self.locateCardVisibility?(locateCard != nil) }
    }
}

struct WorkflowLocateCardButton: View {
    let action: () -> Void

    var body: some View {
        Button("Locate in timeline", systemImage: "location.viewfinder", action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Locate in timeline")
    }
}

private struct InspectorPages: View {
    typealias Destination = Workspace.WorkflowInspectorDestination
    private typealias Style = Theme.Inspector

    private struct HistoryEntry {
        let destination: Destination
        let focusedTurn: String?
    }

    @ObservedObject var workspace: Workspace
    @Environment(\.sessionViewScope) private var scope
    let entry: InspectorView.Entry
    let close: (() -> Void)?
    let explain: ((Workspace.WorkflowSelection) -> Void)?
    let locateCard: (() -> Void)?
    @SessionRemembered("inspector.path") private var path: [HistoryEntry] = []
    @SessionRemembered("inspector.source") private var rememberedSource: InspectorView.Entry.Source? = nil
    @State private var expectedEntry: InspectorView.Entry?
    @SessionRemembered("inspector.nearbyHooks") private var nearbyHooksExpanded = false
    @State private var scrollPosition = ScrollPosition(edge: .top)
    @SessionRemembered("inspector.returnToHooks") private var returnToHooks = false

    private var destination: Destination? { entry.destination }

    private func destinationContent() -> AnyView {
        if case .issue(let thread) = destination, let issue = workspace.sessionIssue(for: thread) {
            return AnyView(Group {
                InspectorHeading(issue.title, icon: "exclamationmark.triangle.fill", tint: .orange)
                Text(issue.message).textSelection(.enabled)
                if let id = issue.turn, let turn = workspace.turns[id] {
                    turnLink(turn)
                }
            })
        }
        if case .request(let id) = destination, let request = workspace.requests[id] {
            return AnyView(Group {
                explainButton(for: .request(id))
                RequestDetails(workspace: workspace, request: request)
                    .environment(\.sessionViewScope, "request/" + request.id)
                    .id(request.receipt)
            })
        }
        if case .rule = destination, let hit = workspace.selectedRuleHit {
            return AnyView(Group {
                InspectorHeading(hit.rule.name, icon: "bell.badge", tint: .orange)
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
            })
        }
        if case .agent(let thread) = destination, let session = workspace.sessions[thread] {
            return AnyView(Group {
                if workspace.liveTurns[thread] != nil, workspace.runtimeConnected(for: thread) {
                    TimelineView(.periodic(from: .now, by: 1)) { clock in
                        agentDetails(workspace.workflowTiming(for: session, now: clock.date))
                    }
                } else {
                    agentDetails(workspace.workflowTiming(for: session))
                }
            })
        }
        if case .activity(let id) = destination, let item = workspace.workflowActivity(id) {
            return AnyView(Group {
                activityDetails(item)
            })
        }
        if case .turn(let id) = destination, let turn = workspace.turns[id] {
            return AnyView(Group {
                let status = workspace.turnStatus(id, thread: turn.thread) ?? turn.status
                InspectorHeading("Turn", icon: "clock.arrow.circlepath", tint: .indigo,
                                 subtitle: workspace.sessions[turn.thread].map(workspace.workflowAgentTitle))
                    .background { target(.heading(id)) }
                InspectorStatusBadge(status)
                LabeledContent("Turn ID", value: id).textSelection(.enabled)
                if turn.started != nil || turn.finished != nil {
                    let elapsed = turn.started.flatMap { start in
                        turn.finished.flatMap { $0 >= start ? durationLabel($0.timeIntervalSince(start)) : nil }
                    }
                    inspectorSurface {
                        timingDetails(start: turn.started, end: turn.finished, duration: elapsed,
                                      format: .dateTime.hour().minute().second())
                    }
                }
                if !path.isEmpty || workspace.focusedWorkflowTurn != id {
                    let activities = workspace.activities(in: turn.thread).filter { $0.turn == id }
                    activityList("Tool calls", icon: "terminal", items: activities.filter(\.isToolCall))
                    activityList("Hooks", icon: WorkflowIcon.anchor, items: activities.filter { $0.kind == "hookRun" })
                }
                if let message = turn.errorMessage, !message.isEmpty {
                    Text(message).font(.callout).textSelection(.enabled)
                }
                if let message = turn.retryMessage, !message.isEmpty {
                    contentSection("Retry reported", value: message)
                }
            })
        }
        return AnyView(Group {
            ContentUnavailableView {
                Label("Inspector", systemImage: "sidebar.right")
            } description: {
                Text("Select an activity or request.")
            }
        })
    }

    var body: some View {
        let related = workspace.workflowRelatedActivity(to: destination)
        let relatedIDs = Set(related)
        let nearby = workspace.workflowSelection.filter { !relatedIDs.contains($0) }
        ScrollView {
            VStack(alignment: .leading, spacing: Style.pageSpacing) {
                destinationContent()
                if !related.isEmpty {
                    relatedActivity(related)
                }
                if path.isEmpty, !nearby.isEmpty {
                    nearbyActivity(nearby)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Style.pagePadding)
            .environment(\.sessionViewScope, scope + "/inspector/" + String(describing: destination))
            .id(destination)
            .rememberSessionScroll("inspector")
        }
        .scrollPosition($scrollPosition)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let close {
                HStack {
                    if !path.isEmpty {
                        Button("Back", systemImage: "chevron.left", action: goBack)
                            .buttonStyle(.plain)
                            .sessionControlHover()
                            .background { target(.back) }
                    }
                    Spacer()
                    if let locateCard {
                        WorkflowLocateCardButton(action: locateCard)
                            .background { target(.locateCard) }
                    }
                    Button("Close Inspector", systemImage: "xmark", action: close)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                }
                .font(.callout.weight(.medium))
                .padding(.horizontal, 16)
                .frame(height: 34)
                .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.45))
        .onChange(of: entry.source, initial: true) {
            if let rememberedSource, rememberedSource != entry.source { resetInspectorNavigation() }
            rememberedSource = entry.source
        }
        .onChange(of: entry) {
            if entry != expectedEntry { resetInspectorNavigation() }
            expectedEntry = nil
        }
    }

    private func resetInspectorNavigation() {
        path.removeAll()
        nearbyHooksExpanded = false
        returnToHooks = false
        scrollPosition.scrollTo(edge: .top)
    }

    private func open(_ entry: Destination, fromNearbyHooks: Bool = false) {
        guard entry != destination else { return }
        if close == nil {
            switch entry {
            case .activity(let id):
                if workspace.page == .approvals, let item = workspace.workflowActivity(id) {
                    workspace.select(item)
                } else {
                    workspace.locateWorkflowEntry(.activity(id))
                }
            case .request(let id): workspace.locateWorkflowEntry(.request(id))
            case .turn(let id):
                if let turn = workspace.turns[id] { workspace.revealWorkflowTurn(turn) }
            case .agent(let id): workspace.showWorkflowAgent(id)
            default: break
            }
            return
        }
        guard let destination else { return }
        let previous = HistoryEntry(destination: destination, focusedTurn: workspace.focusedWorkflowTurn)
        let turn: String?
        if case .turn(let id) = entry { turn = id } else { turn = nil }
        guard move(to: entry, focusedTurn: turn) else { return }
        if path.isEmpty { returnToHooks = fromNearbyHooks }
        path.append(previous)
        scrollPosition.scrollTo(edge: .top)
    }

    private func move(to destination: Destination, focusedTurn: String?) -> Bool {
        guard workspace.focusWorkflowInspector(destination, focusedTurn: focusedTurn) else { return false }
        expectedEntry = .init(session: workspace.selectedSession, destination: destination,
                              block: workspace.workflowBlockSelectionID)
        return true
    }

    private func goBack() {
        while let previous = path.popLast() {
            if move(to: previous.destination, focusedTurn: previous.focusedTurn) {
                scrollPosition.scrollTo(edge: path.isEmpty && returnToHooks ? .bottom : .top)
                return
            }
        }
    }

    @ViewBuilder
    private func target(_ target: InspectorView.InspectorTarget) -> some View {
        if InspectorView.interactionTarget != nil {
            Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                if !frame.isEmpty {
                    InspectorView.interactionTarget?(target, CGPoint(x: frame.midX, y: frame.midY))
                }
            }
        }
    }

    @ViewBuilder
    private func nearbyActivity(_ items: [Workspace.WorkflowSelection]) -> some View {
        inspectorActivityList("Nearby activity", items: items, groupSingleHook: true, nearby: true)
    }

    private func relatedActivity(_ items: [Workspace.WorkflowSelection]) -> some View {
        inspectorActivityList("Related activity", items: items, groupSingleHook: false, nearby: false)
    }

    private func inspectorActivityList(_ title: LocalizedStringKey, items: [Workspace.WorkflowSelection],
                                       groupSingleHook: Bool, nearby: Bool) -> some View {
        let hooks = items.compactMap { entry -> Activity? in
            guard case .activity(let id) = entry, let activity = workspace.workflowActivity(id),
                  activity.kind == "hookRun", !activity.failed else { return nil }
            return activity
        }
        let groupedHooks = groupSingleHook || hooks.count > 1 ? hooks : []
        let groupedIDs = Set(groupedHooks.map { Workspace.WorkflowSelection.activity($0.id) })
        return VStack(alignment: .leading, spacing: Style.rowPadding) {
            Divider()
            Text(title).font(Style.sectionFont).accessibilityAddTraits(.isHeader)
            ForEach(items.filter { !groupedIDs.contains($0) }, id: \.self) { entry in
                inspectorActivityRow(entry)
                    .background { target(nearby ? .nearby(entry) : .related(entry)) }
            }
            if !groupedHooks.isEmpty {
                inspectorList("Hooks", icon: WorkflowIcon.anchor, count: groupedHooks.count,
                              expansion: nearby ? $nearbyHooksExpanded : nil, probe: nearby ? .hooks : nil) {
                    LazyVStack(alignment: .leading, spacing: Style.listSpacing) {
                        ForEach(groupedHooks) { hook in
                            workflowActivityLink(hook, fromNearbyHooks: nearby)
                                .background { target(nearby ? .nearby(.activity(hook.id)) : .related(.activity(hook.id))) }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func inspectorActivityRow(_ entry: Workspace.WorkflowSelection) -> some View {
        switch entry {
        case .activity(let id):
            if let item = workspace.workflowActivity(id) {
                workflowActivityLink(item, icon: item.failed ? "exclamationmark.circle" : WorkflowCategory(item: item, isGuardian: false).icon)
            }
        case .request(let id):
            if let request = workspace.requests[id] {
                inspectorLink(request.title, at: request.started, icon: "hand.raised") {
                    open(.request(id))
                }
            }
        }
    }

    private func agentDetails(_ timing: WorkflowAgentTiming) -> some View {
        let category: WorkflowCategory = timing.session.isGuardianReview ? .guardian : .agents
        return VStack(alignment: .leading, spacing: Style.pageSpacing) {
            InspectorHeading(timing.title, icon: category.icon, tint: category.defaultColor)
            InspectorStatusBadge(workspace.status(timing.session))
            if let parent = timing.session.parent, let session = workspace.sessions[parent] {
                inspectorLink(workspace.workflowAgentTitle(session), icon: "arrow.turn.left.up") {
                    open(.agent(parent))
                }
            }
            inspectorSurface {
                VStack(alignment: .leading, spacing: 7) {
                    timingField("Turn time", value: WorkflowAgentTiming.durationLabel(timing.elapsed), emphasized: true)
                    Divider()
                    timingField("Tool time", value: WorkflowAgentTiming.durationLabel(timing.toolTime))
                    timingField("Approval wait", value: WorkflowAgentTiming.durationLabel(timing.approvalTime))
                    Text(timing.hasIncompleteTiming
                         ? "Some timestamps are missing. Tool time and approval wait can overlap."
                         : "Tool time and approval wait can overlap.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !timing.turns.isEmpty {
                inspectorList("Turns", icon: "clock.arrow.circlepath", count: timing.turns.count, probe: .agentTurns) {
                    LazyVStack(alignment: .leading, spacing: Style.listSpacing) {
                        ForEach(timing.turns.reversed()) { turn in
                            inspectorLink(workspace.turnStatus(turn.id, thread: turn.thread) ?? turn.status,
                                          at: turn.started ?? turn.finished, icon: "arrow.up.right") {
                                open(.turn(turn.id))
                            }
                            .background { target(.agentTurn(turn.id)) }
                        }
                    }
                }
            }
            activityList("Tool calls", icon: "terminal", items: timing.tools)
            if !timing.approvals.isEmpty {
                inspectorList("Approvals", icon: "hand.raised", count: timing.approvals.count) {
                    LazyVStack(alignment: .leading, spacing: Style.listSpacing) {
                        ForEach(timing.approvals) { request in
                            inspectorLink(request.title, at: request.started, icon: "hand.raised") {
                                open(.request(request.id))
                            }
                        }
                    }
                }
            }
            activityList("Hooks", icon: WorkflowIcon.anchor, items: timing.hooks)
            activityList("Skill reads", icon: "book.closed", items: timing.skillReads)
        }
    }

    @ViewBuilder
    private func activityList(_ label: LocalizedStringKey, icon: String, items: [Activity]) -> some View {
        if !items.isEmpty {
            inspectorList(label, icon: icon, count: items.count) {
                LazyVStack(alignment: .leading, spacing: Style.listSpacing) {
                    ForEach(items.sorted { ($0.timelineDate, $0.id) > ($1.timelineDate, $1.id) }) {
                        workflowActivityLink($0)
                    }
                }
            }
        }
    }

    private func inspectorList<Content: View>(_ title: LocalizedStringKey, icon: String, count: Int,
                                               expansion: Binding<Bool>? = nil, probe: InspectorView.InspectorTarget? = nil,
                                               @ViewBuilder content: () -> Content) -> some View {
        inspectorSurface {
            InspectorDisclosure(key: "list/" + String(describing: title), expansion: expansion, content: content) {
                HStack {
                    Label { Text(title) } icon: { WorkflowIcon.image(icon) }
                        .font(Style.sectionFont)
                    Spacer()
                    Text(count.formatted())
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
                .accessibilityElement(children: .combine)
                .background { if let probe { target(probe) } }
            }
        }
    }

    private func workflowActivityLink(_ item: Activity, icon: String = "arrow.up.right", fromNearbyHooks: Bool = false) -> some View {
        Button {
            open(.activity(item.id), fromNearbyHooks: fromNearbyHooks)
        } label: {
            if item.kind == "hookRun" {
                let appearance = statusAppearance(item)
                HStack(spacing: 7) {
                    Image(systemName: appearance.icon).foregroundStyle(appearance.color)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(hookEvent(item)).font(.callout.weight(.medium)).lineLimit(1)
                        if let context = hookContext(item) ?? item.detail.map({ URL(fileURLWithPath: $0).lastPathComponent }) {
                            Text(context).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 2)
                    if let time = activityDuration(item) {
                        Text(durationLabel(time)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .modifier(InspectorLinkSurface())
                .help([item.diagnosticTitle, (item.started ?? item.finished)?.formatted(date: .omitted, time: .standard)]
                    .compactMap { $0 }.joined(separator: " · "))
            } else {
                detailLink(item.title, at: item.started ?? item.finished, icon: icon)
            }
        }
        .buttonStyle(.plain)
        .sessionControlHover()
        .accessibilityValue(Text(item.statusLabel ?? ""))
        .background { target(.activity(item.id)) }
    }

    private func inspectorLink(_ title: String, at date: Date? = nil, icon: String,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            detailLink(title, at: date, icon: icon)
        }
        .buttonStyle(.plain)
        .sessionControlHover()
    }

    private func detailLink(_ title: String, at date: Date?, icon: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            WorkflowIcon.image(icon).foregroundStyle(.blue)
            Text(title).lineLimit(1)
            Spacer(minLength: 2)
            if let date {
                Text(date.formatted(date: .omitted, time: .shortened))
                    .monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .font(Style.bodyFont)
        .modifier(InspectorLinkSurface())
        .help(title)
    }

    @ViewBuilder
    private func handoffDetails(_ handoff: AgentHandoff) -> some View {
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
    }

    @ViewBuilder
    private func agentLink(_ thread: String) -> some View {
        if let session = workspace.sessions[thread] {
            Button(workspace.workflowAgentTitle(session)) {
                open(.agent(thread))
            }
            .buttonStyle(.link)
        } else {
            Text(thread).textSelection(.enabled)
        }
    }

    private func activityDetails(_ item: Activity) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(alignment: .top) {
                activityHeading(item).background { target(.heading(item.id)) }
                Spacer(minLength: 0)
                explainButton(for: .activity(item.id))
            }
            activitySummary(item)
            outcomeDetails(item)
            if item.kind == "hookRun" {
                activityTiming(item)
                activityContent(item)
            } else {
                activityContent(item)
                activityTiming(item)
            }
            activityActions(item)
        }
    }

    @ViewBuilder
    private func explainButton(for selection: Workspace.WorkflowSelection) -> some View {
        if let explain {
            Button("Explain", systemImage: "sparkles") { explain(selection) }
                .controlSize(.small)
                .background { WorkView.sessionInsightProbe("event-explain") }
        }
    }

    private func activityHeading(_ item: Activity) -> some View {
        let session = workspace.sessions[item.thread]
        let isGuardian = session?.isGuardianReview == true
        let category = WorkflowCategory(item: item, isGuardian: isGuardian)
        let toolKind = WorkflowToolKind(kind: item.kind, category: category)
        let icon: String
        switch item.kind {
        case "imageView", "imageGeneration": icon = "photo"
        default: icon = toolKind?.icon ?? category.icon
        }
        let title: String
        switch item.kind {
        case "hookRun":
            let event = hookEvent(item)
            switch event.lowercased() {
            case "stop": title = "Stop hook"
            case "pretooluse", "pre-tool-use": title = "Pre-tool-use hook"
            case "posttooluse", "post-tool-use": title = "Post-tool-use hook"
            default: title = item.title
            }
        case "commandExecution" where item.skillReadPaths == nil: title = "Shell command"
        case "userMessage" where isGuardian: title = "Review input"
        case "agentMessage": title = item.messagePhase == "final_answer" ? "Final reply" : item.title
        default: title = item.diagnosticTitle
        }
        let context = item.kind == "hookRun" ? hookContext(item) ?? (title == item.title ? nil : hookEvent(item)) : nil
        let source = item.kind == "userMessage" && !isGuardian ? nil : session?.titleForLane ?? "Codex agent"
        return InspectorHeading(title, icon: icon, tint: toolKind?.tint([:]) ?? category.defaultColor,
                                subtitle: source, context: context)
    }

    private func hookEvent(_ item: Activity) -> String {
        let prefix = "Hook · "
        return item.title.hasPrefix(prefix) ? String(item.title.dropFirst(prefix.count)) : item.title
    }

    private func hookContext(_ item: Activity) -> String? {
        let prefix = item.title + " · "
        let title = item.diagnosticTitle
        return title.hasPrefix(prefix) ? String(title.dropFirst(prefix.count)) : nil
    }

    private func statusAppearance(_ item: Activity) -> (icon: String, color: Color) {
        InspectorStatusBadge.appearance(item.statusLabel ?? "", failed: item.failed || (item.exitCode ?? 0) != 0)
    }

    @ViewBuilder
    private func activitySummary(_ item: Activity) -> some View {
        if item.kind != "userMessage" {
            let status = item.statusLabel
            let duration = activityDuration(item)
            let turn = item.kind == "hookRun" ? workspace.turns[item.turn] : nil
            let inlineTiming = usesToolDetails(item)
                ? [item.exitCode.map { "Exit " + $0.formatted() }, duration.map(durationLabel)].compactMap { $0 }
                : []
            if status != nil || turn != nil || !inlineTiming.isEmpty {
                HStack {
                    if let status {
                        InspectorStatusBadge(status, failed: item.failed || (item.exitCode ?? 0) != 0)
                    }
                    Spacer(minLength: 4)
                    if let turn {
                        turnLink(turn)
                    } else if !inlineTiming.isEmpty {
                        Text(inlineTiming.joined(separator: " · ")).font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func turnLink(_ turn: TurnSpan) -> some View {
        Button("View turn", systemImage: "arrow.turn.up.right") { open(.turn(turn.id)) }
            .controlSize(.small)
            .background { target(.turn) }
    }

    @ViewBuilder
    private func outcomeDetails(_ item: Activity) -> some View {
        if let messages = item.diagnostics?.messages, !messages.isEmpty {
            ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
                contentSection(LocalizedStringKey(message.kind.capitalized), value: message.text)
            }
        } else if item.failed, item.kind == "hookRun" ||
                    (item.isToolCall && [item.diagnostics?.output, item.commandOutput, item.detail]
                        .allSatisfy { $0?.isEmpty != false }) {
            Text("No diagnostic was saved.").foregroundStyle(.secondary)
        }
        if item.failed, let output = item.commandOutput ?? item.diagnostics?.output, !output.isEmpty {
            if usesToolDetails(item) {
                toolPayload("Output", value: output, expanded: true)
            } else {
                contentSection("Output", value: output)
            }
        }
    }

    @ViewBuilder
    private func activityTiming(_ item: Activity) -> some View {
        let endpointFormat: Date.FormatStyle = item.kind == "hookRun" && (item.reportedDuration ?? 1) < 1
            ? .dateTime.hour().minute().second().secondFraction(.fractional(3))
            : .dateTime.hour().minute().second()
        if item.kind == "userMessage" {
            if let sent = item.started ?? item.finished ?? workspace.turns[item.turn]?.started {
                LabeledContent("Sent", value: sent.formatted(date: .omitted, time: .standard))
            }
        } else {
            let duration = usesToolDetails(item) ? nil : activityDuration(item)
            let hasEndpoints = item.started != nil || item.finished != nil
            if hasEndpoints || duration != nil {
                let timing = timingDetails(start: item.started, end: item.finished, duration: duration.map(durationLabel),
                                           endTitle: item.finishedWithTurn == true ? "Turn ended" : "Ended",
                                           format: endpointFormat)
                if usesToolDetails(item) {
                    toolSection("Timing", expanded: item.kind != "commandExecution") { timing }
                } else {
                    inspectorSurface { timing }
                }
            }
        }
        if !usesToolDetails(item), let exitCode = item.exitCode {
            timingField("Exit code", value: exitCode.formatted())
        }
        if let paths = item.skillReadPaths {
            codeSection(item.statusLabel == "Completed" ? "Files read" : "Skill files", value: paths.joined(separator: "\n"))
        }
    }

    private func timingDetails(start: Date?, end: Date?, duration: String?, endTitle: LocalizedStringKey = "Ended",
                               format: Date.FormatStyle) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if let duration {
                timingField("Duration", value: duration, emphasized: true)
                if start != nil || end != nil { Divider() }
            }
            if let start { timingField("Started", value: start.formatted(format)) }
            if let end { timingField(endTitle, value: end.formatted(format)) }
        }
    }

    private func timingField(_ title: LocalizedStringKey, value: String, emphasized: Bool = false) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(emphasized ? .title3.weight(.semibold) : Style.bodyFont).monospacedDigit()
        }
        .font(Style.bodyFont)
    }

    private func inspectorSurface<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Style.cardPadding)
            .background(.quaternary.opacity(Style.cardOpacity), in: RoundedRectangle(cornerRadius: Style.cardRadius))
            .overlay { RoundedRectangle(cornerRadius: Style.cardRadius).strokeBorder(.quaternary).allowsHitTesting(false) }
    }

    @ViewBuilder
    private func activityContent(_ item: Activity) -> some View {
        if item.kind == "hookRun" {
            if let source = item.detail, !source.isEmpty {
                InspectorDisclosure(key: "hook-source") {
                    code(source, wrap: true)
                } label: {
                    Text("Hook source").font(Style.sectionFont)
                }
            }
            if workspace.turns[item.turn] == nil, !item.turn.isEmpty {
                LabeledContent("Turn ID", value: item.turn).textSelection(.enabled)
            }
        } else if item.kind == "commandExecution" {
            commandDetails(item)
        } else if item.kind == "imageView" || item.kind == "imageGeneration", let path = item.detail, !path.isEmpty {
            let directory = workspace.sessions[item.thread]?.cwd
            InspectorImagePreview(path: path,
                                  directory: directory?.isEmpty == false ? directory : workspace.sessions[workspace.root(for: item.thread)]?.cwd)
        } else if item.kind == "runtimeIssue", let turn = workspace.turns[item.turn] {
            turnLink(turn)
        } else if let evidence = item.diagnostics, item.kind != "runtimeIssue", item.kind != "imageGeneration" {
            if let input = evidence.input, !input.isEmpty {
                toolPayload("Arguments", value: input, expanded: false)
            }
            if !item.failed, let output = evidence.output, !output.isEmpty {
                toolPayload("Output", value: output, expanded: false)
            }
        } else if let value = item.detail, !value.isEmpty, item.kind == "agentMessage" || item.kind == "userMessage" {
            inspectorSurface {
                if item.kind == "userMessage", workspace.sessions[item.thread]?.isGuardianReview == true {
                    InspectorContent(raw: value, markdown: false)
                } else if item.kind == "agentMessage" {
                    InspectorMarkdownMessage(text: value)
                } else {
                    WorkflowMarkdownMessage(text: value, fontSize: NSFont.systemFontSize)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } else if let value = item.detail, !value.isEmpty {
            InspectorContent(raw: value, markdown: item.kind == "agentMessage" || item.kind == "plan")
        }
    }

    @ViewBuilder
    private func activityActions(_ item: Activity) -> some View {
        if let handoff = item.delegation, !handoff.recipients.isEmpty {
            handoffDetails(handoff)
        }
        if close != nil, let recovery = workspace.workflowCommandRecovery(for: item) {
            let isFailure = recovery.failure.id == item.id
            inspectorLink(isFailure ? "Show successful attempt" : "Show earlier failure", icon: "arrow.turn.up.right") {
                open(.activity(isFailure ? recovery.success.id : recovery.failure.id))
            }
            .background { target(.recovery) }
        }
        if let server = item.toolServer, !server.isEmpty {
            LabeledContent("MCP server", value: server)
        }
        if !item.changes.isEmpty {
            Button("View changes") { workspace.pane = .changes }
        }
    }

    @ViewBuilder
    private func commandDetails(_ item: Activity) -> some View {
        if let command = item.command, !command.isEmpty {
            toolPayload("Command", value: command, expanded: true, structured: false)
        }
        if !item.failed, let output = item.commandOutput, !output.isEmpty {
            toolPayload("Output", value: output, expanded: true)
        }
        if let saved = item.detail, !saved.isEmpty {
            let prefix = item.title + "\n\n"
            if saved == item.title || saved.hasPrefix(prefix) {
                toolPayload("Command", value: item.title, expanded: true, structured: false)
                if saved.hasPrefix(prefix) {
                    toolPayload("Output", value: String(saved.dropFirst(prefix.count)), expanded: true)
                }
            } else {
                toolPayload("Command and output", value: saved, expanded: true)
            }
        }
    }

    private func usesToolDetails(_ item: Activity) -> Bool {
        switch item.kind {
        case "commandExecution", "mcpToolCall", "dynamicToolCall": true
        default: false
        }
    }

    private func toolPayload(_ title: LocalizedStringKey, value: String, expanded: Bool, structured: Bool = true) -> some View {
        toolSection(title, expanded: expanded) {
            if structured {
                InspectorContent(raw: value, markdown: false, monospaced: true, framedCode: false)
            } else {
                Text(value).font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func toolSection<Content: View>(_ title: LocalizedStringKey, expanded: Bool,
                                           @ViewBuilder content: () -> Content) -> some View {
        InspectorDisclosure(key: "tool/" + String(describing: title), initiallyExpanded: expanded) {
            inspectorSurface(content: content)
                .environment(\.sessionViewScope, scope + "/inspector/" + String(describing: destination) + "/" + String(describing: title))
        } label: {
            Text(title).font(Style.sectionFont)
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

private struct InspectorDisclosure<Content: View, Title: View>: View {
    @Environment(\.sessionViewState) private var state
    @Environment(\.sessionViewScope) private var scope
    let title: Title
    let content: Content
    let expansion: Binding<Bool>?
    let key: String
    let initiallyExpanded: Bool
    @State private var expanded: Bool

    init(key: String, initiallyExpanded: Bool = false, expansion: Binding<Bool>? = nil,
         @ViewBuilder content: () -> Content, @ViewBuilder label: () -> Title) {
        title = label()
        self.content = content()
        self.expansion = expansion
        self.key = key
        self.initiallyExpanded = initiallyExpanded
        _expanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        DisclosureGroup(isExpanded: expansion ?? state?.disclosure(scope + "/" + key, initiallyExpanded: initiallyExpanded) ?? $expanded) {
            content.padding(.top, Theme.Inspector.listSpacing)
        } label: {
            title
        }
        .disclosureGroupStyle(Theme.disclosureGroup)
    }
}

private struct InspectorHeading: View {
    let title: String
    let icon: String
    let tint: Color
    let subtitle: String?
    let context: String?

    init(_ title: String, icon: String, tint: Color, subtitle: String? = nil, context: String? = nil) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.subtitle = subtitle
        self.context = context
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            WorkflowIcon.image(icon)
                .font(.title3.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: Theme.Inspector.iconSize, height: Theme.Inspector.iconSize)
                .background(tint.opacity(Theme.Inspector.iconTintOpacity),
                            in: RoundedRectangle(cornerRadius: Theme.Inspector.iconRadius))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(Theme.Inspector.titleFont).textSelection(.enabled)
                if let context {
                    Text(context).font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary).textSelection(.enabled)
                }
                if let subtitle {
                    Text(subtitle).font(Theme.Inspector.bodyFont).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

private struct InspectorStatusBadge: View {
    let title: String
    let icon: String
    let tint: Color

    init(_ title: String, state: String? = nil, failed: Bool = false) {
        self.title = title
        (icon, tint) = Self.appearance(state ?? title, failed: failed)
    }

    static func appearance(_ status: String, failed: Bool = false) -> (icon: String, color: Color) {
        if failed { return ("exclamationmark.circle.fill", .red) }
        switch status {
        case "Failed", "Errored", "Blocked", "Interrupted", "Declined", "Stopped", "Unavailable":
            return ("exclamationmark.circle.fill", .red)
        case "Completed", "Resolved": return ("checkmark.circle.fill", .green)
        case "Running", "Starting", "Needs you", "Awaiting approval", "Awaiting answer", "Waiting":
            return ("clock.fill", .orange)
        case "History": return ("clock.arrow.circlepath", .secondary)
        default: return ("circle", .secondary)
        }
    }

    var body: some View {
        Label(title, systemImage: icon)
            .font(Theme.Inspector.badgeFont)
            .foregroundStyle(tint)
            .padding(.horizontal, Theme.Inspector.badgeHorizontalPadding)
            .padding(.vertical, Theme.Inspector.badgeVerticalPadding)
            .background(tint.opacity(Theme.Inspector.badgeOpacity), in: Capsule())
    }
}

private struct InspectorLinkSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.Inspector.rowPadding)
            .background(.quaternary.opacity(Theme.Inspector.rowOpacity),
                        in: RoundedRectangle(cornerRadius: Theme.Inspector.rowRadius))
            .contentShape(Rectangle())
    }
}

private struct WorkflowQuestions: View {
    @ObservedObject var workspace: Workspace
    let request: HumanRequest
    let inline: Bool
    var compact = false
    @SessionRemembered("request.selected") private var selected: [String: String] = [:]
    @SessionRemembered("request.multiple") private var multiple: [String: Set<String>] = [:]
    @SessionRemembered("request.custom") private var custom: [String: String] = [:]

    var body: some View {
        let visible = request.finished == nil ? request.unansweredQuestions : request.questions
        let single = compact && visible.count == 1 && visible.first?.objects("options").count == 1
            && visible.first?["isOther"] as? Bool != true
        let layout = single ? AnyLayout(HStackLayout(spacing: 10))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: compact ? 5 : 13))
        return layout {
            ForEach(visible, id: \.formattedJSON) { question in
                if let id = question.string("id") {
                    Text(question.string("question") ?? "Question")
                        .font(compact ? Theme.LiveActivity.readingFont : inline ? .system(size: 17, weight: .semibold) : .headline)
                        .fixedSize(horizontal: false, vertical: true)
                    let options = question.objects("options")
                    if inline {
                        inlineOptions(question, id: id, options: options)
                    } else if isMultiple(question), !options.isEmpty {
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
                    if !inline && (options.isEmpty || selected[id] == "__custom__") {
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
                    .disabled(answers.count != request.unansweredQuestions.count)
                    .background {
                        if RequestDetails.sendAnswerTarget != nil {
                            Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                                RequestDetails.sendAnswerTarget?(request.id, frame)
                            }
                            .allowsHitTesting(false)
                        }
                    }
                    .fixedSize(horizontal: single, vertical: false)
                    .frame(maxWidth: single ? nil : .infinity, alignment: inline ? .trailing : .leading)
            }
        }.disabled(request.finished != nil || !workspace.canReply(to: request))
    }

    private func inlineOptions(_ question: JSONObject, id: String, options: [JSONObject]) -> some View {
        let measuring = WorkflowView.feedControlTarget != nil
        let multi = isMultiple(question)
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(options, id: \.formattedJSON) { option in
                if let label = option.string("label") {
                    let checked = multi ? multiple[id]?.contains(label) == true : selected[id] == label
                    Button {
                        if multi {
                            if checked { multiple[id]?.remove(label) } else { multiple[id, default: []].insert(label) }
                        } else { selected[id] = label }
                    } label: {
                        HStack(spacing: 10) {
                            choiceIcon(checked, multi)
                            Text(label).font(compact ? Theme.LiveActivity.operationFont : Theme.LiveActivity.body)
                            if !compact { Spacer(minLength: 0) }
                            if let detail = option.string("description"), !detail.isEmpty {
                                Text(detail).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10)
                        .frame(minHeight: compact ? 26 : Theme.LiveActivity.optionHeight)
                        .background(Color.accentColor.opacity(checked ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onGeometryChange(for: CGRect.self) { measuring ? $0.frame(in: .global) : .zero } action: {
                        WorkflowView.feedControlTarget?(label, $0)
                    }
                    .accessibilityAddTraits(checked ? .isSelected : [])
                }
            }
            if options.isEmpty || (!multi && question["isOther"] as? Bool == true) {
                HStack(spacing: 10) {
                    if !options.isEmpty {
                        Button { selected[id] = "__custom__" } label: {
                            HStack { choiceIcon(selected[id] == "__custom__", false); Text("Other") }
                        }
                        .buttonStyle(.plain)
                    }
                    let binding = Binding(get: { custom[id] ?? "" }, set: {
                        custom[id] = $0
                        selected[id] = "__custom__"
                    })
                    Group {
                        if question["isSecret"] as? Bool == true {
                            SecureField("Your answer", text: binding)
                        } else {
                            TextField("Your answer", text: binding)
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                }
                .padding(.horizontal, 10)
                .frame(minHeight: compact ? 26 : Theme.LiveActivity.optionHeight)
            }
        }
    }

    private func choiceIcon(_ checked: Bool, _ multiple: Bool) -> some View {
        Image(systemName: multiple ? (checked ? "checkmark.square.fill" : "square")
              : (checked ? "largecircle.fill.circle" : "circle"))
            .font(.system(size: 16))
            .foregroundStyle(checked ? Color.accentColor : Color.secondary)
            .accessibilityHidden(true)
    }

    private func isMultiple(_ question: JSONObject) -> Bool {
        request.platform.supports(.multipleAnswers) && question["multiSelect"] as? Bool == true
    }

    private var answers: [String: [String]] {
        var result: [String: [String]] = [:]
        for question in request.unansweredQuestions {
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
}

struct RequestDetails: View {
    @MainActor static var sendAnswerTarget: ((String, CGRect) -> Void)?
    @MainActor static var computerUseActionTarget: ((UUID, HumanRequest.ComputerUseChoice, CGRect) -> Void)?
    @ObservedObject var workspace: Workspace
    let request: HumanRequest
    var inline = false
    @SessionRemembered("request.elicitation") private var elicitationJSON = "{}"
    @State private var showingGuidance = false
    @State private var loadingRecommendation = false
    @SessionRemembered("request.guidance") private var guidance = ""
    @SessionRemembered("request.turnContextOpen") private var turnContextOpen = false

    private var profile: DecisionProfile? {
        guard workspace.page == .approvals, request.finished == nil,
              request.supportsDecisionRecommendation else { return nil }
        return workspace.decisionProfiles.active
    }

    private var facts: DecisionProfile.Facts? { workspace.decisionFacts(for: request) }
    private var recommendation: DecisionProfile.Recommendation? {
        profile == nil ? nil : workspace.approvalRecommendation(for: request)
    }
    private var prefersDecline: Bool { recommendation?.suggestedAction == .decline }
    private var prefersCancel: Bool { recommendation?.suggestedAction == .cancel }

    var body: some View {
        VStack(alignment: .leading, spacing: inline ? 8 : 14) {
            let simpleApproval = inline && request.method == "item/commandExecution/requestApproval"
                && request.questions.isEmpty && request.finished == nil && !request.isEmptyMCPApproval
            let session = workspace.sessions[request.thread]
            let sessionTitle = workspace.page == .approvals ? session?.alias ?? session?.title : session?.titleForLane
            if !inline {
                InspectorHeading(request.title, icon: request.computerUseApp != nil ? "macwindow" :
                                    request.host == nil ? "person.crop.circle.badge.questionmark" : "globe",
                                 tint: WorkflowCategory.requests.defaultColor,
                                 subtitle: sessionTitle ?? "Codex agent")
                TimelineView(.periodic(from: .now, by: 1)) { time in
                    let duration = max(0, (request.finished ?? time.date).timeIntervalSince(request.started))
                    let elapsed = Duration.seconds(duration).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated))
                    let state = request.finished == nil ? "Waiting" : request.closedLabel
                    let caption = request.finished == nil ? "Waiting " : state + " after "
                    InspectorStatusBadge(request.expired ? state : caption + elapsed, state: state)
                }
                if let turn = request.turn, let status = workspace.turnStatus(turn, thread: request.thread) {
                    LabeledContent("Turn status", value: status)
                }
                if request.finished != nil {
                    Button("Open Session") { Task { await workspace.select(request.thread) } }
                }
                Divider()
            }
            if let host = request.host {
                LabeledContent("Host") { Text(host).font(.system(.callout, design: .monospaced)).textSelection(.enabled) }
            }
            if let app = request.computerUseApp {
                LabeledContent("App", value: app)
            }
            if request.questions.isEmpty && !simpleApproval && !request.computerUseChoices.contains(.cancel) {
                LabeledContent("Scope", value: request.method == "item/permissions/requestApproval" ? "This turn" : "This request")
            }
            if let reason = request.data.string("reason"), !reason.isEmpty {
                Text("Request reason").font(.subheadline).foregroundStyle(.secondary)
                Text(reason).textSelection(.enabled)
            }
            if simpleApproval {
                let command = Text(verbatim: request.details ?? request.title)
                    .font(Theme.LiveActivity.commandFont).lineSpacing(2).textSelection(.enabled)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) {
                        command.fixedSize()
                        approvalButtons.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        command.fixedSize(horizontal: false, vertical: true)
                        approvalButtons
                    }
                }
            } else if let details = request.details, !details.isEmpty {
                InspectorContent(raw: details, markdown: false, monospaced: true)
            }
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
            if !inline { turnContext(simpleApproval: false) }
            if !request.questions.isEmpty {
                WorkflowQuestions(workspace: workspace, request: request, inline: inline, compact: inline)
            } else if request.isEmptyMCPApproval {
                computerUseApproval
            } else if request.method == "mcpServer/elicitation/request" {
                elicitation
            } else if request.finished == nil && !simpleApproval {
                decisionSuggestion
                approvalButtons
            }
            if inline { turnContext(simpleApproval: simpleApproval) }
            if workspace.page == .approvals && request.finished == nil {
                Button("Open Session") { workspace.selectWorkflowRequest(request) }
                    .buttonStyle(.link)
            }
            if workspace.awaitingAcknowledgement.contains(request.id) {
                Label("Waiting for \(request.platform.title) to confirm",
                      systemImage: "clock").font(.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(request.finished == nil && !workspace.canReply(to: request))
        .sheet(isPresented: $showingGuidance) { guidanceSheet }
        .task(id: profile == nil ? nil : workspace.approvalSuggestionKey(for: request)) {
            guard profile != nil, workspace.approvalSuggestionKey(for: request) != nil,
                  recommendation == .noMatch else { return }
            loadingRecommendation = true
            defer { loadingRecommendation = false }
            await workspace.requestApprovalRecommendation(for: request)
        }
    }

    @ViewBuilder private func turnContext(simpleApproval: Bool) -> some View {
        if let turn = request.turn {
            let messages = workspace.activities(in: request.thread, turn: turn)
                .filter { ["userMessage", "plan"].contains($0.kind) }
                .sorted { $0.timelineDate < $1.timelineDate }
            if !messages.isEmpty {
                HStack(alignment: .top, spacing: 14) {
                    if simpleApproval { Text("This request").foregroundStyle(.secondary) }
                    DisclosureGroup("Turn Context", isExpanded: $turnContextOpen) {
                        ForEach(messages) { message in
                            if let detail = message.detail, !detail.isEmpty {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(message.title).font(.caption.bold()).foregroundStyle(.secondary)
                                    Text(EvaluationPrivacy.redact(detail)).textSelection(.enabled)
                                }.padding(.vertical, 5)
                            }
                        }
                    }
                }.font(inline ? Theme.LiveActivity.metadata : nil)
            } else if simpleApproval {
                Text("This request").font(Theme.LiveActivity.metadata).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var decisionSuggestion: some View {
        if loadingRecommendation && recommendation == .noMatch {
            ProgressView("Getting recommendation…").controlSize(.small)
        } else if let profile, let recommendation {
            VStack(alignment: .leading, spacing: Theme.Inspector.listSpacing) {
                Label(recommendation.title, systemImage: recommendation.suggestedAction == nil
                      ? "hand.raised" : "checkmark.shield").font(.headline)
                switch recommendation {
                case .suggested:
                    if let facts {
                        Text("\(profile.name) · Matching \(facts.kind.title) rule")
                        LabeledContent("Project", value: facts.project)
                    }
                case .conflictingRules:
                    Text("Matching rules in \(profile.name) suggest different decisions.")
                case .noMatch:
                    Text("No applicable recommendation in \(profile.name).")
                case .manual(let reason), .rule(_, _, let reason):
                    Text(reason)
                case .model(_, _, let reason, let evidence):
                    Text(reason)
                    ForEach(evidence) { source in
                        if let path = source.path, let lines = source.lineRange {
                            Text("\(path):\(lines) · \(source.excerpt ?? source.summary)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .font(.callout)
            .foregroundStyle(recommendation.suggestedAction == nil ? Color.secondary : Color.primary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.Inspector.cardPadding)
            .background(Theme.accent.opacity(Theme.Inspector.badgeOpacity),
                        in: RoundedRectangle(cornerRadius: Theme.Inspector.cardRadius))
        }
    }

    private var computerUseApproval: some View {
        VStack(alignment: .leading, spacing: Theme.Inspector.pageSpacing) {
            if let message = request.data.string("message") { Text(message).textSelection(.enabled) }
            if request.finished == nil {
                decisionSuggestion
                ViewThatFits(in: .horizontal) {
                    HStack { computerUseButtons }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading) { computerUseButtons }
                }
            }
        }
    }

    private var computerUseButtons: some View {
        ForEach(request.computerUseChoices, id: \.self) { choice in
            computerUseButton(choice)
        }
    }

    @ViewBuilder private func computerUseButton(_ choice: HumanRequest.ComputerUseChoice) -> some View {
        let button = Button(choice.title) {
            guard let result = request.computerUseDecision(choice) else { return }
            workspace.reply(request, result: result)
        }
        let primary = switch choice {
        case .once: !prefersDecline && !prefersCancel
        case .cancel: prefersCancel
        case .decline: prefersDecline
        case .session, .always: false
        }
        Group {
            if primary { button.buttonStyle(PrimaryButtonStyle()) }
            else { button.buttonStyle(.bordered) }
        }
        .background {
            if Self.computerUseActionTarget != nil {
                GeometryReader { proxy in
                    Color.clear.onAppear { Self.computerUseActionTarget?(request.receipt, choice, proxy.frame(in: .global)) }
                        .onChange(of: proxy.frame(in: .global)) { _, frame in
                            Self.computerUseActionTarget?(request.receipt, choice, frame)
                        }
                }.allowsHitTesting(false)
            }
        }
    }

    private var approvalButtons: some View {
        let decisions = request.approvalDecisions
        let layout = inline ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        return layout {
            HStack {
                if decisions.contains("decline") || decisions.contains("cancel") {
                    let decline = decisions.contains("decline")
                    let button = Button {
                        workspace.reply(request, result: decline ? request.decision(accept: false) : ["decision": "cancel"])
                    } label: {
                        Text(decline ? "Decline" : "Cancel").frame(maxWidth: inline ? nil : .infinity)
                    }
                    if (decline && prefersDecline) || (!decline && prefersCancel) { button.buttonStyle(PrimaryButtonStyle()) }
                    else { button.buttonStyle(.bordered) }
                }
                if decisions.contains("accept") {
                    let button = Button { workspace.reply(request, result: request.decision(accept: true)) } label: {
                        Text(request.method == "item/permissions/requestApproval" ? "Grant for this turn" : "Approve once")
                            .frame(maxWidth: inline ? nil : .infinity)
                    }
                    if prefersDecline || prefersCancel { button.buttonStyle(.bordered) }
                    else if inline { button.buttonStyle(PrimaryButtonStyle()) }
                    else { button.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.return, modifiers: .command) }
                }
            }
            if request.platform.supports(.declineWithGuidance), decisions.contains("decline"), let turn = request.turn,
               workspace.liveTurns[request.thread] == turn {
                let guidance = Button("Decline with Guidance…") { showingGuidance = true }
                if inline { guidance } else { guidance.keyboardShortcut(.delete, modifiers: .command) }
            }
        }.controlSize(inline ? .regular : .large)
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
        let line = firstLine(in: command) ?? command
        let words = line.split(separator: " ", maxSplits: 2)
        guard words.count == 3 else { return line }
        let shell = words[0].split(separator: "/").last ?? words[0]
        if ["sh", "bash", "zsh", "fish"].contains(shell), ["-c", "-lc", "-ic"].contains(words[1]) {
            return String(words[2].drop(while: { $0 == "'" || $0 == "\"" }))
        }
        return line
    }

    static func executable(in command: String) -> String? {
        let token = commandLabel(command).drop(while: \.isWhitespace).prefix(while: { !$0.isWhitespace })
        guard !token.isEmpty,
              !token.contains(where: { "=$<>|&;".contains($0) }),
              let executable = token.split(separator: "/").last?
            .trimmingCharacters(in: CharacterSet(charactersIn: "'\"")),
              !executable.isEmpty, executable.count <= 32,
              executable.allSatisfy({ $0.isLetter || $0.isNumber || ".-_".contains($0) }) else { return nil }
        return executable
    }

    static func firstLine(in text: String) -> String? {
        let line = text.drop(while: \.isNewline).prefix(while: { !$0.isNewline })
        return line.isEmpty ? nil : String(line)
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

struct WorkflowRangeDetail {
    let interval: DateInterval
    let tools: [Activity]
    let hooks: [Activity]
    let handoffs: [Activity]
    let requests: [HumanRequest]
    let liveTurns: [String: String]

    init(interval: DateInterval, activities: some Sequence<Activity>, requests: [HumanRequest], liveTurns: [String: String]) {
        self.interval = interval
        self.liveTurns = liveTurns
        let overlapping = activities.filter { item in
            guard item.isToolCall || item.kind == "hookRun" || item.delegation != nil else { return false }
            let liveEnd = liveTurns[item.thread] == item.turn ? interval.end : nil
            if let measured = item.workflowToolInterval(liveEnd: liveEnd) {
                return measured.intersects(interval)
            }
            guard let start = item.started ?? item.finished else { return false }
            let end = item.finishedWithTurn == true ? start : item.finished ?? (item.isRunning ? liveEnd : nil) ?? start
            return start <= interval.end && max(start, end) >= interval.start
        }
        tools = overlapping.filter(\.isToolCall)
        hooks = overlapping.filter { $0.kind == "hookRun" }
        handoffs = overlapping.filter { $0.delegation != nil }
        self.requests = requests.filter { request in
            let live = request.turn.map { liveTurns[request.thread] == $0 } ?? false
            let end = request.finished ?? (live ? interval.end : request.started)
            return request.started <= interval.end && end >= interval.start
        }
    }
}

private enum WorkflowDetailScope {
    case turn(WorkflowTurnDetail)
    case range(WorkflowRangeDetail)

    var interval: DateInterval? {
        switch self { case .turn(let detail): detail.interval; case .range(let detail): detail.interval }
    }
    var title: String {
        switch self { case .turn: "Selected turn"; case .range: "Selected range" }
    }
    var tools: [Activity] {
        switch self { case .turn(let detail): detail.tools; case .range(let detail): detail.tools }
    }
    var handoffs: [Activity] {
        switch self { case .turn(let detail): detail.handoffs; case .range(let detail): detail.handoffs }
    }
    var hooks: [Activity] {
        switch self { case .turn(let detail): detail.hooks; case .range(let detail): detail.hooks }
    }
    var requests: [HumanRequest] {
        switch self { case .turn(let detail): detail.requests; case .range(let detail): detail.requests }
    }

    func liveEnd(thread: String, turn: String?) -> Date? {
        guard let turn else { return nil }
        switch self {
        case .turn(let detail):
            return detail.turn.finished == nil ? detail.interval?.end : nil
        case .range(let detail):
            return detail.liveTurns[thread] == turn ? detail.interval.end : nil
        }
    }
}

private struct WorkflowTurnPanel: View {
    @ObservedObject var workspace: Workspace
    let scope: WorkflowDetailScope
    let colors: [WorkflowCategory: Color]
    let close: () -> Void
    @SessionRemembered("workflow.selectedHooks") private var selectedHooks: Date? = nil
    @SessionRemembered("workflow.hookWindow") private var hookWindow: Date? = nil
    @SessionRemembered("workflow.untimedOpen") private var untimedOpen = false
    @SessionRemembered("workflow.otherCallsOpen") private var otherCallsOpen = false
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
                    Text(scope.title).font(.headline)
                    if let interval = scope.interval {
                        Text(interval.start.formatted(format) + " – " + interval.end.formatted(format))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if hookWindow != nil {
                    Button("Reset detail zoom") { hookWindow = nil }
                }
                Button("Close " + scope.title.lowercased(), systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            .padding(12)
            Divider()
            if let interval = scope.interval, interval.duration > 0 {
                let viewport = hookWindow.map { DateInterval(start: $0, duration: 1) } ?? interval
                VStack(spacing: 0) {
                    HStack {
                        Spacer().frame(width: 103)
                        ruler(viewport)
                    }.padding(.trailing, 10)
                    if !scope.tools.isEmpty {
                        lane("Tool calls", marks: scope.tools.compactMap { mark($0) }, viewport: viewport)
                    }
                    let handoffs = scope.handoffs.filter { $0.delegation?.tool != .wait }
                    let waits = scope.handoffs.filter { $0.delegation?.tool == .wait }
                    if !handoffs.isEmpty {
                        lane("Handoffs", marks: handoffs.compactMap { mark($0) }, viewport: viewport)
                    }
                    if !waits.isEmpty {
                        lane("Agent waits", marks: waits.compactMap { mark($0) }, viewport: viewport)
                    }
                    if !scope.requests.isEmpty {
                        lane("Requests", marks: scope.requests.map { request in
                            let end = request.finished ?? scope.liveEnd(thread: request.thread, turn: request.turn) ?? request.started
                            return Mark(id: request.id, start: request.started, end: max(request.started, end),
                                tint: colors[.requests, default: .orange], label: request.title) {
                                workspace.locateWorkflowEntry(.request(request.id))
                            }
                        }, viewport: viewport)
                    }
                    if !scope.hooks.isEmpty {
                        lane("Hooks", marks: hookMarks, viewport: viewport)
                    }
                    if scope.tools.isEmpty, scope.handoffs.isEmpty, scope.requests.isEmpty, scope.hooks.isEmpty,
                       case .range = scope {
                        Text("No recorded tool calls, hooks, handoffs or requests in this range")
                            .font(.callout).foregroundStyle(.secondary).padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let selectedHooks { hookDetails(selectedHooks) }
            } else {
                Text("Turn timing unavailable").font(.callout).foregroundStyle(.secondary).padding(12)
            }
            if case .turn(let detail) = scope {
                untimedEvents
                Divider()
                turnSummary(detail).padding(12)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { graphWidth = max(1, $0 - 113) }
        .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.quaternary) }
        .padding(.bottom, 8)
    }

    private func mark(_ activity: Activity) -> Mark? {
        let liveEnd = scope.liveEnd(thread: activity.thread, turn: activity.turn)
        let interval = activity.workflowToolInterval(liveEnd: liveEnd)
        guard let start = interval?.start ?? activity.started ?? activity.finished else { return nil }
        let end = interval?.end ?? (activity.finishedWithTurn == true ? start : activity.finished ?? (activity.isRunning ? liveEnd : nil) ?? start)
        let category = WorkflowCategory(item: activity, isGuardian: false)
        let tint = WorkflowToolKind(kind: activity.kind, category: category)?.tint(colors)
            ?? colors[category, default: category.defaultColor]
        return Mark(id: activity.id, start: start, end: max(start, end),
                    tint: activity.failed || (activity.exitCode ?? 0) != 0 ? .red : tint,
                    label: eventTitle(activity)) { workspace.locateWorkflowEntry(.activity(activity.id)) }
    }

    private var hookGroups: [(key: Date, value: [Activity])] {
        Dictionary(grouping: scope.hooks.filter { $0.started != nil || $0.finished != nil }) {
            Date(timeIntervalSince1970: floor(($0.started ?? $0.finished ?? .distantPast).timeIntervalSince1970))
        }.sorted { $0.key < $1.key }
    }

    private var hookMarks: [Mark] {
        hookGroups.compactMap { group in
            if group.value.count == 1 { return mark(group.value[0]) }
            let anchor = max(group.key, scope.interval?.start ?? group.key)
            return Mark(id: group.value[0].id, start: anchor, end: anchor,
                        tint: group.value.contains(where: \.failed) ? .red : colors[.hooks, default: .orange],
                        label: "\(group.value.count) hooks", badge: group.value.count.formatted(),
                        members: Set(group.value.map(\.id))) {
                selectedHooks = group.key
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
                             icon: WorkflowIcon.anchor)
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
        let items = (scope.tools + scope.handoffs + scope.hooks).filter { $0.started == nil && $0.finished == nil }
        if !items.isEmpty {
            DisclosureGroup("Time not recorded (\(items.count))", isExpanded: $untimedOpen) {
                ForEach(items) { evidenceLink($0, title: eventTitle($0), icon: "clock.badge.questionmark") }
            }.padding(12)
        }
    }

    private func timeBreakdown(_ detail: WorkflowTurnDetail) -> some View {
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
                    DisclosureGroup("Other timed calls", isExpanded: $otherCallsOpen) {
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
    private func turnSummary(_ detail: WorkflowTurnDetail) -> some View {
        if graphWidth >= 400 {
            HStack(alignment: .top, spacing: 14) {
                timeBreakdown(detail).frame(maxWidth: .infinity, alignment: .leading)
                Divider()
                requestToResult(detail).frame(maxWidth: .infinity, alignment: .leading)
            }.fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                timeBreakdown(detail)
                Divider()
                requestToResult(detail)
            }
        }
    }

    private func requestToResult(_ detail: WorkflowTurnDetail) -> some View {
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
            Label { Text(title) } icon: { WorkflowIcon.image(icon) }
                .lineLimit(1)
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

private struct WorkflowMessageFilter: View {
    @Binding var isOn: Bool

    var body: some View {
        let measure = WorkflowView.messageFilterTarget != nil
        Toggle("Your messages", isOn: $isOn)
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .accessibilityIdentifier("workflow-your-messages")
            .onGeometryChange(for: CGRect.self) { measure ? $0.frame(in: .global) : .zero } action: { frame in
                if !frame.isEmpty { WorkflowView.messageFilterTarget?(frame) }
            }
    }
}

private struct WorkflowDeliveryCheck: View {
    let check: SessionEvaluation.DeliveryCheck
    @Binding var expandedTurn: String?

    private static let headerHeight: CGFloat = 27
    private static let labelWidth: CGFloat = 70
    private static let padding: CGFloat = 8
    private static let fontSize: CGFloat = 11
    private var expanded: Bool { expandedTurn == check.originalTurn }
    private var tint: Color {
        switch check.status {
        case .checking, .planReady, .inProgress: .secondary
        case .delivered: .green
        case .awaitingApproval, .unclear: .orange
        }
    }

    private static func details(_ check: SessionEvaluation.DeliveryCheck) -> [(String, String)] {
        let question = check.goalObjective.map { ("Goal", $0) } ?? ("Automation", SessionEvaluation.DeliveryCheck.question)
        return [question] + (check.answer.map { [(check.origin.platform.title, $0)] } ?? [])
    }

    static func height(_ check: SessionEvaluation.DeliveryCheck, width: CGFloat, expanded: Bool) -> CGFloat {
        guard expanded else { return headerHeight }
        let font = NSFont.systemFont(ofSize: fontSize)
        let textWidth = max(1, width - 2 * padding - labelWidth - 4)
        return headerHeight + 1 + 2 * padding + details(check).reduce(CGFloat(0)) { result, row in
            result + max(14, ceil((row.1 as NSString).boundingRect(
                with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]).height)) + 4
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                expandedTurn = expanded ? nil : check.originalTurn
            } label: {
                HStack(spacing: 7) {
                    Label("Automation", systemImage: "checklist")
                    Spacer(minLength: 0)
                    Text(check.status.title).foregroundStyle(tint)
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .fontWeight(.medium)
                .padding(.horizontal, Self.padding)
                .frame(height: Self.headerHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("workflow-delivery-check-" + check.originalTurn)
            .accessibilityHint(expanded ? "Collapse delivery check" : "Expand delivery check")
            .onGeometryChange(for: CGRect.self) {
                WorkflowView.deliveryCheckTarget == nil ? .zero : $0.frame(in: .global)
            } action: { frame in
                if !frame.isEmpty { WorkflowView.deliveryCheckTarget?(frame, expanded) }
            }
            .onChange(of: expanded) { _, expanded in
                if expanded { WorkflowView.deliveryCheckTarget?(.zero, true) }
            }
            if expanded {
                Divider().padding(.horizontal, Self.padding)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Self.details(check), id: \.0) { label, value in
                        HStack(alignment: .top, spacing: 4) {
                            Text(label)
                                .foregroundStyle(.secondary)
                                .frame(width: Self.labelWidth, alignment: .leading)
                            Text(value)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(Self.padding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(size: Self.fontSize))
        .background(.secondary.opacity(0.085), in: RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.secondary.opacity(0.22)).allowsHitTesting(false) }
    }
}

private struct WorkflowArrivals {
    private var starts: [String: ContinuousClock.Instant] = [:]

    init() {}

    init(previous: [String: Date], current: [String: Date], latest: Date?, retaining: Self) {
        let now = ContinuousClock.now
        starts = retaining.starts.filter { $0.value.duration(to: now) < .milliseconds(140) }
        for (id, date) in current where previous[id] == nil && date >= (latest ?? .distantPast) {
            starts[id] = now
        }
    }

    mutating func insert(_ id: String) {
        let now = ContinuousClock.now
        starts = starts.filter { $0.value.duration(to: now) < .milliseconds(140) }
        starts[id] = now
    }

    subscript(id: String) -> ContinuousClock.Instant? {
        guard let start = starts[id], start.duration(to: .now) < .milliseconds(140) else { return nil }
        return start
    }
}

private struct WorkflowArrivalEffect: ViewModifier {
    static let animation = Animation.easeOut(duration: 0.14)

    let arrival: ContinuousClock.Instant?
    var displacement: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presented = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if !reduceMotion && (arrival != nil || presented) {
            let opacity = presented ? 1.0 : 0.20
            let offset = presented ? 0 : displacement
            content
                .visualEffect { view, _ in
                    view.opacity(opacity).offset(y: offset)
                }
                .task {
                    guard !presented else { return }
                    WorkflowView.arrivalAnimation?(displacement)
                    withAnimation(Self.animation) { presented = true }
                }
        } else {
            content
        }
    }
}

private struct WorkflowFooter: View {
    @ObservedObject var workspace: Workspace
    let root: String
    let colors: [WorkflowCategory: Color]
    let composer: SessionChatComposer?
    let showQuestions: Bool
    @ScaledMetric(relativeTo: .caption) private var rowHeight = Theme.LiveActivity.rowHeight

    var body: some View {
        let measuresQuestions = WorkflowView.questionTarget != nil
        let questions = workspace.pending.filter {
            showQuestions && $0.platform == .codex && !$0.unansweredQuestions.isEmpty && workspace.root(for: $0.thread) == root
        }
        VStack(alignment: .leading, spacing: 5) {
            ForEach(questions) { request in
                Button {
                    guard let current = workspace.requests[request.id], current.receipt == request.receipt,
                          current.finished == nil else { return }
                    workspace.selectWorkflowRequest(current)
                } label: {
                    HStack(spacing: Theme.LiveActivity.columnSpacing) {
                        Image(systemName: "person.crop.circle.badge.questionmark")
                            .foregroundStyle(colors[.requests, default: WorkflowCategory.requests.defaultColor])
                            .frame(width: rowHeight)
                            .accessibilityHidden(true)
                        Text("Answer Question").fontWeight(.semibold)
                        Text(request.unansweredQuestions.first?.string("question") ?? request.title)
                            .foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "sidebar.right")
                            .foregroundStyle(.secondary)
                            .padding(.trailing, Theme.LiveActivity.actionInset)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: Theme.LiveActivity.controlHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .sessionControlHover()
                .accessibilityIdentifier("workflow-answer-" + request.id)
                .onGeometryChange(for: CGRect.self) {
                    measuresQuestions ? $0.frame(in: .global) : .zero
                } action: { frame in
                    if !frame.isEmpty { WorkflowView.questionTarget?(request.id, frame) }
                }
            }
            if let composer {
                composer.task(id: root) {
                    do { try await workspace.loadChatShellCommands(for: root) }
                    catch { composer.draft.error = "Couldn’t read local shell output. " + error.localizedDescription }
                }
            }
        }
        .font(.caption)
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityIdentifier("workflow-live-activity")
    }

}

@MainActor @ViewBuilder
private func queuedClaudeMessageActions(_ workspace: Workspace, item: Activity) -> some View {
    if let id = item.queuedMessageID, let queue = workspace.claudeMessageQueues[item.thread],
       let message = queue.first(where: { $0.id == id }), !message.sending {
        if queue.first?.id == id, workspace.liveTurns[item.thread] == nil {
            Button(message.error == nil ? "Send queued" : "Retry") {
                workspace.sendNextQueuedClaudeMessage(for: item.thread)
            }
        }
        Button("Remove queued message", systemImage: "xmark") {
            workspace.removeQueuedClaudeMessage(id, from: item.thread)
        }
    }
}

private struct VerticalWorkflowLayout: Layout {
    private let stack = AnyLayout(VStackLayout(spacing: 0))

    static var layoutProperties: LayoutProperties {
        var properties = LayoutProperties()
        properties.stackOrientation = .vertical
        return properties
    }

    func makeCache(subviews: Subviews) -> AnyLayout.Cache {
        stack.makeCache(subviews: subviews)
    }

    func updateCache(_ cache: inout AnyLayout.Cache, subviews: Subviews) {
        stack.updateCache(&cache, subviews: subviews)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout AnyLayout.Cache) -> CGSize {
        if let width = proposal.width, let height = proposal.height,
           width.isFinite, height.isFinite, width > 0, height > 0 {
            return CGSize(width: width, height: height)
        }
        return stack.sizeThatFits(proposal: proposal, subviews: subviews, cache: &cache)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout AnyLayout.Cache) {
        guard let chart = subviews.first else { return }
        let controls = subviews.dropFirst()
        let width = ProposedViewSize(width: bounds.width, height: nil)
        let heights = controls.map { $0.sizeThatFits(width).height }
        let chartHeight = bounds.height - heights.reduce(0, +)
        guard chartHeight > 0 else {
            stack.placeSubviews(in: bounds, proposal: proposal, subviews: subviews, cache: &cache)
            return
        }
        // Only the chart expands. Give it the final size after measuring the
        // composer and navigator, so their layout never sizes the chart provisionally.
        chart.place(at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top,
                    proposal: ProposedViewSize(width: bounds.width, height: chartHeight))
        var y = bounds.minY + chartHeight
        for (control, height) in zip(controls, heights) {
            control.place(at: CGPoint(x: bounds.midX, y: y), anchor: .top,
                          proposal: ProposedViewSize(width: bounds.width, height: height))
            y += height
        }
    }
}

// Defer the position read until the modifier body. Constructing a Binding
// would read it during chart creation and subscribe the chart to scroll changes.
private struct VerticalHistoryScrollMemory: ViewModifier {
    let atLatest: () -> Bool

    func body(content: Content) -> some View {
        content.rememberSessionScroll("workflow-vertical", when: !atLatest())
    }
}

private struct VerticalHistoryInitialAnchor: ViewModifier {
    let atLatest: () -> Bool

    func body(content: Content) -> some View {
        content.modifier(ActivityInitialAnchor(followsLatest: atLatest()))
    }
}

private struct ActivityInitialAnchor: ViewModifier {
    @State private var anchor: UnitPoint

    init(followsLatest: Bool) {
        _anchor = State(initialValue: followsLatest ? .bottom : .top)
    }

    func body(content: Content) -> some View {
        content.defaultScrollAnchor(anchor, for: .initialOffset)
    }
}

private struct ActivityScrollMetrics: Equatable {
    let contentHeight: CGFloat
    let viewport: CGSize
    let offset: CGFloat
    let isAtBottom: Bool
    let isNearLatest: Bool

    init(_ geometry: ScrollGeometry) {
        contentHeight = geometry.contentSize.height
        viewport = geometry.containerSize
        offset = geometry.contentOffset.y
        let distanceToBottom = contentHeight + geometry.contentInsets.bottom - geometry.visibleRect.maxY
        isAtBottom = distanceToBottom <= 1
        isNearLatest = distanceToBottom <= 24
    }
}

private struct InspectorMarkdownMessage: View {
    let text: String
    var openDetails: (() -> Void)? = nil
    private var inline: Bool { openDetails != nil }
    private var fontSize: CGFloat { inline ? Theme.LiveActivity.readingSize : NSFont.systemFontSize }

    private enum Content {
        case text(AttributedString)
        case image(path: String, caption: String, repeatsLabel: Bool)
    }

    private var content: [Content] {
        let options = AttributedString.MarkdownParsingOptions(appliesSourcePositionAttributes: true)
        guard let parsed = try? AttributedString(markdown: text, options: options) else { return [] }
        var sections: [Content] = []
        var precedingText = parsed.startIndex
        for run in parsed.runs {
            guard let url = run.imageURL, url.host?.isEmpty != false,
                  url.scheme == nil || url.isFileURL, url.path.hasPrefix("/") else { continue }
            if precedingText < run.range.lowerBound {
                sections.append(.text(AttributedString(parsed[precedingText..<run.range.lowerBound])))
            }
            let caption = String(parsed[run.range].characters)
            let preceding = String(parsed[precedingText..<run.range.lowerBound].characters)
            sections.append(.image(path: url.path, caption: caption,
                                   repeatsLabel: preceding.trimmingCharacters(in: .whitespacesAndNewlines) == caption))
            precedingText = run.range.upperBound
        }
        guard !sections.isEmpty else { return [] }
        if precedingText < parsed.endIndex {
            sections.append(.text(AttributedString(parsed[precedingText..<parsed.endIndex])))
        }
        return sections
    }

    var body: some View {
        let sections = content
        if sections.isEmpty {
            WorkflowMarkdownMessage(text: text, fontSize: fontSize, openDetails: openDetails, reading: inline)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                    switch section {
                    case .text(let markdown):
                        WorkflowMarkdownMessage(text: String(markdown.characters),
                                                fontSize: fontSize, openDetails: openDetails, parsedMarkdown: markdown, reading: inline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    case .image(let path, let caption, let repeatsLabel):
                        InspectorImagePreview(path: path, directory: nil, caption: caption.isEmpty ? nil : caption,
                                              inline: inline, showsCaption: !repeatsLabel)
                    }
                }
            }
        }
    }
}

private struct WorkflowMarkdownMessage: NSViewRepresentable {
    let text: String
    var sender: String? = nil
    var suffix: String? = nil
    let fontSize: CGFloat
    var openDetails: (() -> Void)? = nil
    var parsedMarkdown: AttributedString? = nil
    var reading = false
    @Environment(\.openURL) private var openURL

    func makeNSView(context: Context) -> MessageView {
        MessageView()
    }

    func updateNSView(_ view: MessageView, context: Context) {
        view.openDetails = openDetails
        view.openLink = { url in
            if !InspectorImagePreview.openLocalImageLink(url) { openURL(url) }
        }
        view.update(text: text, sender: sender, suffix: suffix, fontSize: fontSize, parsedMarkdown: parsedMarkdown, reading: reading)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: MessageView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: view.height(for: width))
    }

    final class MessageView: NSTextView, NSTextViewDelegate {
        private struct Content: Equatable {
            let text: String
            let sender: String?
            let suffix: String?
            let fontSize: CGFloat
            let parsedMarkdown: AttributedString?
            let reading: Bool
        }

        private var content: Content?
        private let storage: NSTextStorage
        var openDetails: (() -> Void)?
        var openLink: ((URL) -> Void)?

        init() {
            // TextKit 1 supports native selectable text and NSTextTable in the same view.
            let container = NSTextContainer(size: CGSize(width: 1, height: CGFloat.greatestFiniteMagnitude))
            let layout = NSLayoutManager()
            storage = NSTextStorage()
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            super.init(frame: .zero, textContainer: container)
            isEditable = false
            isSelectable = true
            drawsBackground = false
            textContainerInset = .zero
            container.lineFragmentPadding = 0
            container.widthTracksTextView = false
            container.heightTracksTextView = false
            delegate = self
        }

        required init?(coder: NSCoder) { nil }

        func update(text: String, sender: String?, suffix: String?, fontSize: CGFloat,
                    parsedMarkdown: AttributedString? = nil, reading: Bool = false) {
            let next = Content(text: text, sender: sender, suffix: suffix, fontSize: fontSize, parsedMarkdown: parsedMarkdown, reading: reading)
            guard content != next else { return }
            content = next
            textStorage?.setAttributedString(WorkflowMarkdownMessage.render(text, sender: sender, suffix: suffix,
                                                                            fontSize: fontSize, parsedMarkdown: parsedMarkdown, reading: reading))
            invalidateIntrinsicContentSize()
        }

        func height(for width: CGFloat) -> CGFloat {
            guard let container = textContainer, let layout = layoutManager else { return 0 }
            if container.size.width != width { container.size.width = width }
            layout.ensureLayout(for: container)
            return ceil(layout.usedRect(for: container).maxY)
        }

        override func mouseDown(with event: NSEvent) {
            guard let openDetails, event.clickCount == 1,
                  event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
                  !hasLink(at: convert(event.locationInWindow, from: nil)) else {
                super.mouseDown(with: event)
                return
            }
            // Leave the queued events available to TextKit's native selection tracking.
            let next = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp],
                                       until: .distantFuture, inMode: .eventTracking, dequeue: false)
            super.mouseDown(with: event)
            if next?.type == .leftMouseUp, selectedRange().length == 0 { openDetails() }
        }

        private func hasLink(at point: CGPoint) -> Bool {
            guard let layout = layoutManager, let container = textContainer, storage.length > 0 else { return false }
            let origin = textContainerOrigin
            let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
            let glyph = layout.glyphIndex(for: local, in: container)
            guard glyph < layout.numberOfGlyphs,
                  layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(local) else { return false }
            return storage.attribute(.link, at: layout.characterIndexForGlyph(at: glyph), effectiveRange: nil) != nil
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let url = link as? URL else { return false }
            openLink?(url)
            return true
        }
    }

    static func contentHeight(_ text: String, width: CGFloat) -> CGFloat {
        let view = MessageView()
        view.update(text: text, sender: nil, suffix: nil, fontSize: NSFont.smallSystemFontSize)
        return view.height(for: width)
    }

    private static func render(_ text: String, sender: String?, suffix: String?, fontSize: CGFloat,
                               parsedMarkdown: AttributedString?, reading: Bool) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: fontSize)
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        guard let parsed = parsedMarkdown ?? (try? AttributedString(markdown: text)), !parsed.characters.isEmpty else {
            return NSAttributedString(string: [sender, text, suffix].compactMap { $0 }.joined(separator: " · "), attributes: base)
        }
        let result = NSMutableAttributedString()
        var block = NSMutableAttributedString()
        var blockIntent: PresentationIntent?
        var tables: [Int: NSTextTable] = [:]

        func appendBlock() {
            guard block.length > 0 else { return }
            let components = blockIntent?.components ?? []
            let paragraph = NSMutableParagraphStyle()
            paragraph.paragraphSpacing = reading ? 3 : fontSize * 0.45
            if reading { paragraph.lineSpacing = Theme.LiveActivity.readingLineSpacing }
            var blockFont = font
            var listPrefix: String?
            var cell: Int?
            var row = 0
            var isTableHeader = false
            var table: NSTextTable?
            var columns: [PresentationIntent.TableColumn] = []
            for component in components {
                switch component.kind {
                case .header(let level):
                    blockFont = reading
                        ? .systemFont(ofSize: fontSize + (level <= 2 ? 1 : 0), weight: .medium)
                        : .systemFont(ofSize: fontSize * (level <= 2 ? 1.28 : 1.15), weight: .semibold)
                case .codeBlock:
                    blockFont = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
                    paragraph.headIndent = fontSize * 0.65
                    paragraph.firstLineHeadIndent = paragraph.headIndent
                    block.addAttribute(.backgroundColor, value: NSColor.quaternaryLabelColor,
                                       range: NSRange(location: 0, length: block.length))
                case .blockQuote:
                    paragraph.headIndent = fontSize
                    paragraph.firstLineHeadIndent = paragraph.headIndent
                    block.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor,
                                       range: NSRange(location: 0, length: block.length))
                case .listItem(let ordinal):
                    let ordered = components.contains { if case .orderedList = $0.kind { return true }; return false }
                    listPrefix = ordered ? "\(ordinal). " : "• "
                    let depth = components.filter { if case .listItem = $0.kind { return true }; return false }.count
                    paragraph.firstLineHeadIndent = CGFloat(depth - 1) * fontSize
                    paragraph.headIndent = CGFloat(depth) * fontSize
                    paragraph.paragraphSpacing = reading ? 2 : fontSize * 0.2
                case .tableCell(let column): cell = column
                case .tableHeaderRow: isTableHeader = true
                case .tableRow(let index): row = index
                case .table(let definition):
                    columns = definition
                    if let existing = tables[component.identity] {
                        table = existing
                    } else {
                        let grid = NSTextTable()
                        grid.numberOfColumns = definition.count
                        grid.layoutAlgorithm = .fixedLayoutAlgorithm
                        grid.collapsesBorders = true
                        grid.setContentWidth(100, type: .percentageValueType)
                        tables[component.identity] = grid
                        table = grid
                    }
                default: break
                }
            }
            if let table, let cell, columns.indices.contains(cell) {
                let column = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: cell, columnSpan: 1)
                column.setWidth(4, type: .absoluteValueType, for: .padding)
                column.setWidth(0.5, type: .absoluteValueType, for: .border)
                column.setBorderColor(.separatorColor)
                paragraph.textBlocks = [column]
                paragraph.paragraphSpacing = 0
                switch columns[cell].alignment {
                case .left: paragraph.alignment = .left
                case .center: paragraph.alignment = .center
                case .right: paragraph.alignment = .right
                @unknown default: break
                }
                if isTableHeader {
                    blockFont = .systemFont(ofSize: fontSize, weight: .semibold)
                }
            }
            if result.length == 0, let sender {
                let inline = components.first.map { if case .paragraph = $0.kind { return components.count == 1 }; return false } ?? false
                if inline {
                    block.insert(NSAttributedString(string: sender + " · ", attributes: base), at: 0)
                } else {
                    result.append(NSAttributedString(string: sender + "\n", attributes: base))
                }
            }
            if let listPrefix { block.insert(NSAttributedString(string: listPrefix, attributes: base), at: 0) }
            let range = NSRange(location: 0, length: block.length)
            block.enumerateAttribute(.init("WorkflowInlineIntent"), in: range) { value, range, _ in
                let intent = InlinePresentationIntent(rawValue: value as? UInt ?? 0)
                var inlineFont = intent.contains(.code)
                    ? NSFont.monospacedSystemFont(ofSize: blockFont.pointSize, weight: .regular) : blockFont
                if intent.contains(.stronglyEmphasized) { inlineFont = NSFontManager.shared.convert(inlineFont, toHaveTrait: .boldFontMask) }
                if intent.contains(.emphasized) { inlineFont = NSFontManager.shared.convert(inlineFont, toHaveTrait: .italicFontMask) }
                block.addAttribute(.font, value: inlineFont, range: range)
                if intent.contains(.strikethrough) { block.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range) }
            }
            block.removeAttribute(.init("WorkflowInlineIntent"), range: range)
            if !block.string.hasSuffix("\n") {
                block.append(NSAttributedString(string: "\n", attributes: base))
            }
            block.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: block.length))
            result.append(block)
            block = NSMutableAttributedString()
        }

        for run in parsed.runs {
            if run.presentationIntent != blockIntent {
                appendBlock()
                blockIntent = run.presentationIntent
            }
            var attributes = base
            if let intent = run.inlinePresentationIntent { attributes[.init("WorkflowInlineIntent")] = intent.rawValue }
            if let link = run.link { attributes[.link] = link }
            block.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attributes))
        }
        appendBlock()
        // A table's final paragraph terminator carries its cell formatting.
        if result.string.hasSuffix("\n"), result.length > 0,
           (result.attribute(.paragraphStyle, at: result.length - 1, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks.isEmpty != false {
            result.deleteCharacters(in: NSRange(location: result.length - 1, length: 1))
        }
        if let suffix { result.append(NSAttributedString(string: " · " + suffix, attributes: base)) }
        return result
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
    var framedCode = true
    @SessionRemembered("inspector.rawOutputOpen") private var rawOutputOpen = false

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
                DisclosureGroup("Raw output", isExpanded: $rawOutputOpen) {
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
            Text(attributed ?? AttributedString(text))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .environment(\.openURL, OpenURLAction { url in
                    InspectorImagePreview.openLocalImageLink(url) ? .handled : .systemAction
                })
        } else if monospaced && framedCode {
            code(text, wrap: true)
        } else if monospaced {
            Text(text).font(.system(.callout, design: .monospaced))
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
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
