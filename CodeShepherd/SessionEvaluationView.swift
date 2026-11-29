import SwiftUI
import Charts

struct SessionEvaluationProfilesView: View {
    @ObservedObject var coordinator: SessionEvaluationCoordinator
    @ObservedObject var workspace: Workspace

    private typealias Design = Theme.Settings

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Design.sectionSpacing) {
                ForEach(SessionEvaluationRole.allCases) { role in
                    let profile = coordinator.profiles.first { $0.role == role } ?? .init(role: role)
                    ProfileEditor(coordinator: coordinator, workspace: workspace, draft: profile)
                        .id("\(role.rawValue)/\(profile.version)")
                }
            }
            .frame(maxWidth: Design.detailWidth, alignment: .leading)
            .padding(Design.contentInset)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private struct ProfileEditor: View {
        let coordinator: SessionEvaluationCoordinator
        @ObservedObject var workspace: Workspace
        @State var draft: SessionEvaluationProfile
        @State private var candidates: [SessionEvaluationCandidate] = []
        @State private var models: [AgentModelChoice] = []
        @State private var busy = false
        @State private var message: String?
        @State private var failed = false
        private var candidate: SessionEvaluationCandidate? {
            candidates.first { $0.id == draft.candidateID }
        }

        var body: some View {
            VStack(alignment: .leading, spacing: Design.profileSpacing) {
                HStack {
                    Text(draft.role.title).font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text(draft.version > 0 ? "Version \(draft.version)" : "Not configured")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(spacing: Design.rowSpacing) {
                    SettingsFieldRow(title: "Connection") {
                        Picker("Connection", selection: Binding(get: { draft.provider.isEmpty ? "" : draft.candidateID }, set: { id in
                            let selected = candidates.first { $0.id == id }
                            draft.route = selected?.route
                            draft.provider = selected?.provider ?? ""
                            draft.model = ""
                            models = []
                        })) {
                            Text("Select configured connection").tag("")
                            if !draft.provider.isEmpty, candidate == nil {
                                Text("Unavailable connection").tag(draft.candidateID)
                            }
                            Section("Runtime") {
                                ForEach(candidates.filter { $0.route != .api }) { Text($0.name).tag($0.id) }
                            }
                            Section("API") {
                                ForEach(candidates.filter { $0.route == .api }) { Text($0.name).tag($0.id) }
                            }
                        }
                    }
                    SettingsFieldRow(title: "Model") {
                        Picker("Model", selection: $draft.model) {
                            Text("Select model").tag("")
                            if !draft.model.isEmpty, !models.contains(where: { $0.id == draft.model }) {
                                Text(draft.model).tag(draft.model)
                            }
                            ForEach(models) { Text($0.name).tag($0.id) }
                        }
                        .disabled(candidate == nil)
                    }
                }

                DisclosureGroup("Additional instructions") {
                    TextField("Additional instructions", text: $draft.prompt,
                              prompt: Text("Optional"), axis: .vertical)
                        .lineLimit(Design.profileInstructionLines)
                        .padding(.top, Design.rowSpacing)
                }

                Divider()
                HStack(spacing: Design.rowSpacing) {
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    HStack(spacing: Design.rowSpacing) {
                        Button("Test Profile") { run { try await coordinator.testProfile(draft) } }
                            .buttonStyle(.bordered)
                        Button("Save") { run { try await coordinator.saveProfile(draft); return "Profile saved." } }
                            .buttonStyle(.borderedProminent)
                    }
                    .disabled(busy || candidate == nil || draft.model.isEmpty)
                }
                if let message { Text(message).foregroundStyle(failed ? Color.red : Color.secondary) }
            }
            .settingsCard()
            .task(id: "\(workspace.connected)/\(workspace.claudeConnectionRevision)/\(draft.candidateID)") {
                await loadChoices()
            }
        }

        private func loadChoices() async {
            do {
                let choices = try await workspace.sessionEvaluationCandidates()
                try Task.checkCancellation()
                candidates = choices
                if let candidate {
                    let routeModels = try await workspace.sessionEvaluationModels(candidate)
                    try Task.checkCancellation()
                    models = routeModels
                    if draft.model.isEmpty, let model = models.first(where: \.isDefault) { draft.model = model.id }
                }
            } catch {
                if !Task.isCancelled {
                    failed = true
                    message = error.localizedDescription
                }
            }
        }

        private func run(_ operation: @escaping () async throws -> String) {
            busy = true
            Task {
                defer { busy = false }
                do { message = try await operation(); failed = false }
                catch { message = error.localizedDescription; failed = true }
            }
        }
    }
}

struct SessionEvaluationView: View {
    private typealias Design = Theme.Evaluation
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openSettings) private var openSettings
    @ObservedObject var coordinator: SessionEvaluationCoordinator
    @ObservedObject var workspace: Workspace
    let session: String

    @State private var selectedTask: UUID?
    @State private var selectedSources: Set<String> = []
    @State private var preparing = false
    @State private var preparationError: (message: String, opensProfiles: Bool)?
    @State private var destinations: [SessionEvaluationRole: EvaluationJudgeTarget] = [:]
    @State private var approval = false
    @State private var clarification = ""
    @State private var error: String?
    @State private var feedback = false
    @State private var toast = false
    @State private var editing: SessionEvaluation.Specification?
    @State private var inspecting: Inspection?
    @State private var confirmingBudget = false
    @State private var confirmingReevaluation = false

    private struct Inspection: Identifiable {
        var id: UUID { attempt.id }
        let attempt: SessionEvaluation.Attempt
        let criterion: String?
    }

    private struct DashboardColumns {
        let leading: CGFloat
        let center: CGFloat
        let trailing: CGFloat

        init(width: CGFloat) {
            let extra = max(0, width - Design.dashboardMinimumWidth)
            leading = Design.intentMinimumWidth + extra * Design.intentShare
            trailing = Design.railMinimumWidth + extra * Design.railShare
            center = max(0, width - leading - trailing - 2 * Design.spacing)
        }
    }

    private struct SummaryRow: Layout {
        let widths: [CGFloat]
        let spacing: CGFloat

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let height = zip(subviews, widths).map { subview, width in
                subview.sizeThatFits(.init(width: width, height: nil)).height
            }.max() ?? 0
            return CGSize(width: widths.reduce(0, +) + spacing * CGFloat(max(0, widths.count - 1)), height: height)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            var x = bounds.minX
            for (subview, width) in zip(subviews, widths) {
                subview.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                              proposal: .init(width: width, height: bounds.height))
                x += width + spacing
            }
        }
    }

    private var records: [SessionEvaluation] { coordinator.records[session] ?? [] }
    private var active: SessionEvaluation? { records.first { !$0.archived } }
    private var current: SessionEvaluation? { records.first { $0.id == selectedTask } ?? active }
    private var busy: Bool { coordinator.working.contains(session) }
    private var unassignedSources: [SessionEvaluation.Source] {
        let assigned = Set(records.flatMap { ($0.sources + $0.pendingSources).map(\.id) })
        return workspace.evaluationSources(session).filter { !assigned.contains($0.id) }
    }

    var body: some View {
        GeometryReader { geometry in
            let contentWidth = min(geometry.size.width - 2 * Design.pageInset, Design.dashboardMaximumWidth)
            let columns = DashboardColumns(width: contentWidth)
            ScrollView {
                VStack(alignment: .leading, spacing: Design.spacing) {
                    if let error = error ?? coordinator.error {
                        Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                    if let value = current {
                        if records.count > 1 || !unassignedSources.isEmpty {
                            taskPicker(value)
                        }
                        hero(value, width: contentWidth)
                        if contentWidth >= Design.dashboardMinimumWidth {
                            HStack(alignment: .top, spacing: Design.spacing) {
                                intent(value).frame(width: columns.leading)
                                center(value).frame(width: columns.center)
                                VStack(spacing: Design.spacing) {
                                    visualization(value)
                                    actions(value)
                                }.frame(width: columns.trailing)
                            }
                        } else {
                            center(value)
                            HStack(alignment: .top, spacing: Design.spacing) {
                                intent(value)
                                VStack(spacing: Design.spacing) {
                                    visualization(value)
                                    actions(value)
                                }.frame(width: Design.railMinimumWidth)
                            }
                        }
                    } else {
                        ContentUnavailableView {
                            Label("No evaluation task", systemImage: "checklist")
                        } actions: {
                            Button("Prepare specification") { beginPreparing() }.buttonStyle(.borderedProminent)
                        }.frame(maxWidth: .infinity, minHeight: Theme.Insight.sessionChartHeight)
                    }
                }
                .frame(maxWidth: Design.dashboardMaximumWidth)
                .padding(Design.pageInset)
                .frame(maxWidth: .infinity)
            }
            .rememberSessionScroll("evaluation")
            .safeAreaInset(edge: .bottom, spacing: .zero) {
                if let value = current, needsSpecificationConfirmation(value) {
                    specificationConfirmation
                }
            }
        }
        .disclosureGroupStyle(Design.disclosure)
        .task(id: session) {
            await workspace.startSessionEvaluation()
            await workspace.restoreCachedHistory(session)
            perform { try await coordinator.reload(session); await coordinator.reconcile(session) }
        }
        .sheet(isPresented: $preparing) { prepareSheet }
        .sheet(item: $editing) { EditingSheet(specification: $0) { goal, criteria in
            perform { try await coordinator.edit(session, goal: goal, criteria: criteria) }
        } }
        .sheet(item: $inspecting) { inspection in
            inspectionSheet(inspection)
        }
        .confirmationDialog("Enable automatic feedback?", isPresented: $approval, titleVisibility: .visible) {
            Button("Enable automatic feedback") {
                if let value = active { perform { try await coordinator.enable(session, confirmedTarget: value.evaluatorTarget) } }
            }
        } message: {
            if let value = active {
                Text("\(value.evaluatorTarget.destination) · \(value.evaluator.model)\n\(value.remainingRequests) of \(value.requestAllowance) model requests and \(value.remainingRepairs) automatic repair rounds remaining. Feedback continues in this session.")
            }
        }
        .confirmationDialog("Add five model requests?", isPresented: $confirmingBudget, titleVisibility: .visible) {
            Button("Add five requests") { perform { try await coordinator.renew(session) } }
        }
        .overlay(alignment: .bottom) {
            if toast {
                Label("Feedback saved", systemImage: "checkmark.circle.fill")
                    .padding(Design.rowInset).background(.regularMaterial, in: Capsule())
                    .padding(.bottom, Design.pageInset)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
    }

    private func taskPicker(_ value: SessionEvaluation) -> some View {
        HStack(spacing: Design.spacing) {
            if records.count > 1 {
                ViewThatFits(in: .horizontal) {
                    taskMenu(value).fixedSize(horizontal: true, vertical: false)
                    taskMenu(value)
                }
                .frame(maxWidth: Design.taskPickerWidth, alignment: .leading)
            }
            Spacer()
            if !unassignedSources.isEmpty {
                Button("New task") { beginPreparing() }.disabled(busy)
            }
        }
    }

    private func taskMenu(_ value: SessionEvaluation) -> some View {
        HStack(spacing: Design.rowSpacing) {
            Text("Task").font(.caption).foregroundStyle(.secondary)
            Menu {
                ForEach(records) { task in
                    Button {
                        if value.id != task.id { clarification = "" }
                        selectedTask = task.id
                    } label: {
                        if value.id == task.id {
                            Label(taskTitle(task), systemImage: "checkmark")
                        } else {
                            Text(taskTitle(task))
                        }
                    }
                }
            } label: {
                Label(taskTitle(value), systemImage: attachmentOnly(value) ? "paperclip" : "checklist")
                    .lineLimit(1)
            }
            .font(.caption)
            .tint(.primary)
            .menuStyle(.borderlessButton)
            .padding(.horizontal, Design.rowInset)
            .frame(minHeight: Design.disclosureHitHeight)
            .background(.quaternary.opacity(Design.cardOpacity),
                        in: RoundedRectangle(cornerRadius: Design.rowRadius))
            .overlay {
                RoundedRectangle(cornerRadius: Design.rowRadius)
                    .strokeBorder(.quaternary, lineWidth: Design.flowStrokeWidth)
                    .allowsHitTesting(false)
            }
            .accessibilityLabel("Evaluation task")
            .accessibilityValue(taskTitle(value))
            .help(taskTitle(value))
        }
    }

    private func attachmentOnly(_ value: SessionEvaluation) -> Bool {
        !value.sources.isEmpty && value.sources.allSatisfy {
            $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == "Attachment"
        }
    }

    private func taskTitle(_ value: SessionEvaluation) -> String {
        let title = value.specification?.goal ?? value.sources.first?.text ?? "New task"
        if title.trimmingCharacters(in: .whitespacesAndNewlines) == "Attachment" {
            return value.sources.first { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) != "Attachment" }?.text
                ?? "Attachment task"
        }
        return title
    }

    @ViewBuilder
    private func hero(_ value: SessionEvaluation, width: CGFloat) -> some View {
        if width >= Design.dashboardMinimumWidth {
            let half = (width - Design.spacing) / 2
            SummaryRow(widths: [half, half], spacing: Design.spacing) {
                overviewPanel(value, horizontalFlow: true)
                panel("Resources", fillsHeight: true) { resources(value, dockFooter: true) }
            }
        } else {
            VStack(spacing: Design.spacing) {
                overviewPanel(value, horizontalFlow: false)
                panel("Resources") { resources(value) }
            }
        }
    }

    private func overviewPanel(_ value: SessionEvaluation, horizontalFlow: Bool) -> some View {
        panel("Evaluation Overview", fillsHeight: horizontalFlow) {
            VStack(alignment: .leading, spacing: Design.spacing) {
                overview(value)
                flow(value, horizontal: horizontalFlow)
            }
        }
    }

    private func overview(_ value: SessionEvaluation) -> some View {
        let required = value.specification?.criteria.filter(\.required).count ?? 0
        let result = value.latestAttempt
        let verified = result?.issue == nil ? result : value.attempts.last {
            $0.version == value.specification?.version && $0.ended != nil && $0.issue == nil
        }
        let passed = verified.map { value.requiredResults(in: $0).filter { $0?.verdict == .pass }.count }
        return VStack(alignment: .leading, spacing: Design.rowSpacing) {
            VStack(alignment: .leading, spacing: Design.rowSpacing) {
                Label(value.completed ? "Task Completed" : value.status,
                      systemImage: value.completed ? "checkmark.circle.fill" : "checklist")
                    .labelStyle(.titleAndIcon)
                    .font(.headline)
                    .foregroundStyle(value.completed ? verdictColor(.pass) : Color.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(alignment: .top, spacing: Design.rowSpacing) {
                    metric(result?.issue == nil ? "Criteria Passed" : "Last Validated", passed.map { "\($0) / \(required)" } ?? "—")
                    metric("Attempts", "\(value.automaticAttempts) / \(SessionEvaluation.attemptLimit)")
                    metric("Repair Rounds", "\(value.dispatches.count) / \(SessionEvaluation.repairLimit)")
                }
            }
            .padding(Design.rowInset)
            .background((value.completed ? verdictColor(.pass) : Theme.accent).opacity(Design.emphasisOpacity),
                        in: RoundedRectangle(cornerRadius: Design.rowRadius))
            if let issue = value.issue { Label(issue, systemImage: "exclamationmark.circle").font(.caption) }
            if let issue = result?.issue, issue != value.issue {
                Label(issue, systemImage: "exclamationmark.circle").font(.caption)
                    .foregroundStyle(verdictColor(.unknown))
            }
        }
    }

    private func resources(_ value: SessionEvaluation, dockFooter: Bool = false) -> some View {
        let disclosure = workspace.sessionViewState(for: session).disclosure("evaluation/resources")
        let showUsage = disclosure.wrappedValue
        let tokens = value.invocations.compactMap { invocation -> (role: SessionEvaluationRole, count: Int)? in
            guard let input = invocation.inputTokens, let output = invocation.outputTokens else { return nil }
            return (invocation.role, input + output)
        }
        let durations = value.invocations.compactMap { entry in entry.ended?.timeIntervalSince(entry.started) }
        let cost = evaluatorCost(value.invocations)
        let duration = durations.isEmpty ? "Duration unavailable" : seconds(durations.reduce(0, +))
        let running = !value.archived && value.invocations.contains(where: isRunning)
        return VStack(alignment: .leading, spacing: Design.rowSpacing) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Design.spacing) {
                    resourceBudget(value).frame(minWidth: Design.attemptMinimumWidth, maxWidth: Design.railMinimumWidth)
                    resourceTokens(tokens, invocationCount: value.invocations.count)
                        .frame(minWidth: Design.railMinimumWidth)
                }
                VStack(alignment: .leading, spacing: Design.spacing) {
                    resourceBudget(value)
                    resourceTokens(tokens, invocationCount: value.invocations.count)
                }
            }
            if dockFooter { Spacer(minLength: 0) }
            Divider()
            Button {
                withAnimation { disclosure.wrappedValue.toggle() }
            } label: {
                HStack(spacing: Design.rowSpacing) {
                    Text("\(cost == "Unavailable" ? "Cost unavailable" : cost) · \(duration)")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Label("Resource details", systemImage: showUsage ? "chevron.down" : "chevron.right")
                    if running { ResourceRequestIndicator() }
                }
                .font(.caption)
                .frame(maxWidth: .infinity, minHeight: Design.disclosureHitHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sessionControlHover()
            .accessibilityValue(running ? (showUsage ? "Expanded, request running" : "Collapsed, request running")
                                        : (showUsage ? "Expanded" : "Collapsed"))
            if showUsage {
                resourceDetails(value).font(.caption)
            }
        }
    }

    private func resourceBudget(_ value: SessionEvaluation) -> some View {
        let used = value.invocations.count
        let allowance = value.requestAllowance
        return VStack(alignment: .leading, spacing: Design.labelSpacing) {
            resourceHeadline("Model Requests", "\(value.remainingRequests) remaining")
            resourceBar([(used, Design.generatorTint)], total: max(allowance, used))
            Text("\(used) / \(allowance) used").font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    private func resourceTokens(_ tokens: [(role: SessionEvaluationRole, count: Int)], invocationCount: Int) -> some View {
        let counts = tokens.map(\.count)
        let total = counts.reduce(0, +)
        let roles = SessionEvaluationRole.allCases
        let countsByRole = Dictionary(grouping: tokens, by: \.role)
        let segments = roles.map { role in
            (countsByRole[role]?.reduce(0) { $0 + $1.count } ?? 0, resourceTint(role))
        }
        return VStack(alignment: .leading, spacing: Design.labelSpacing) {
            resourceHeadline("Token Usage", reported(counts, count: invocationCount))
            resourceBar(segments, total: total)
            ForEach(roles) { role in
                let count = countsByRole[role]?.reduce(0) { $0 + $1.count }
                HStack(spacing: Design.labelSpacing) {
                    RoundedRectangle(cornerRadius: Design.labelSpacing / 2)
                        .fill(resourceTint(role)).frame(width: Design.resourceBarHeight, height: Design.resourceBarHeight)
                        .accessibilityHidden(true)
                    Text(role.title)
                    Spacer(minLength: Design.labelSpacing)
                    if let count {
                        let share = total > 0 ? " (\((Double(count) / Double(total)).formatted(.percent.precision(.fractionLength(0)))))" : ""
                        Text(count.formatted() + share).monospacedDigit().foregroundStyle(.secondary)
                    } else {
                        Text("Unavailable").foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func resourceHeadline(_ label: String, _ figure: String) -> some View {
        VStack(alignment: .leading, spacing: Design.labelSpacing) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(figure).font(.title3.weight(.semibold)).monospacedDigit()
        }
    }

    private func resourceTint(_ role: SessionEvaluationRole) -> Color {
        role == .generator ? Design.generatorTint : Design.requestTint
    }

    private func resourceBar(_ segments: [(Int, Color)], total: Int) -> some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                ForEach(segments.indices, id: \.self) { index in
                    let (count, tint) = segments[index]
                    tint.frame(width: total > 0 ? geometry.size.width * CGFloat(count) / CGFloat(total) : 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: Design.resourceBarHeight)
        .background(.quaternary)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }

    private struct ResourceRequestIndicator: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let arc = Circle().trim(from: 0, to: 0.75)
                .stroke(.secondary, style: StrokeStyle(lineWidth: Design.flowStrokeWidth, lineCap: .round))
                .padding(Design.flowStrokeWidth / 2)
            Group {
                if reduceMotion {
                    arc
                } else {
                    TimelineView(.animation) { context in
                        let phase = context.date.timeIntervalSinceReferenceDate
                            .truncatingRemainder(dividingBy: Theme.StopIndicator.halfCycle * 2)
                        arc.rotationEffect(.degrees(180 * phase / Theme.StopIndicator.halfCycle))
                    }
                }
            }
            .frame(width: Theme.Sidebar.activeIconSize, height: Theme.Sidebar.activeIconSize)
            .accessibilityHidden(true)
        }
    }

    private func isRunning(_ call: SessionEvaluation.Invocation) -> Bool {
        call.ended == nil && SessionEvaluationCoordinator.processIsAlive(call.ownerPID)
    }

    private func resourceDetails(_ value: SessionEvaluation) -> some View {
        let repairTurns = value.terminals.filter { terminal in
            value.dispatches.contains { $0.state == .confirmed && $0.turn == terminal.turn }
        }
        return VStack(alignment: .leading, spacing: Design.rowSpacing) {
            if value.invocations.isEmpty && repairTurns.isEmpty {
                Text("No requests yet").foregroundStyle(.secondary)
            } else {
                Grid(alignment: Alignment(horizontal: .leading, vertical: .top),
                     horizontalSpacing: Design.rowSpacing, verticalSpacing: Design.rowSpacing) {
                    GridRow {
                        Text("Request")
                        Text("Connection / Model").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Status")
                        Text("Tokens")
                        Text("Duration")
                    }.foregroundStyle(.secondary)
                    Divider().gridCellUnsizedAxes(.horizontal)
                    ForEach(value.invocations) { call in
                        requestRow(call, running: !value.archived && isRunning(call))
                    }
                    if !repairTurns.isEmpty {
                        Divider().gridCellUnsizedAxes(.horizontal)
                        GridRow {
                            Text("Repair execution").fontWeight(.medium)
                            Text("Original session").foregroundStyle(.secondary)
                            Text("Recorded").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: Design.labelSpacing) {
                                Text(reported(repairTurns.compactMap(\.executionTokens), count: repairTurns.count))
                                let costs = repairTurns.compactMap(\.executionCost)
                                if !costs.isEmpty {
                                    Text(usd(costs.reduce(0, +)) + " reported").foregroundStyle(.secondary)
                                }
                            }
                            let durations = repairTurns.compactMap(\.executionDuration)
                            Text(durations.isEmpty ? "—" : seconds(durations.reduce(0, +))).monospacedDigit()
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(Design.rowInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(Design.cardOpacity), in: RoundedRectangle(cornerRadius: Design.rowRadius))
    }

    @ViewBuilder
    private func requestRow(_ call: SessionEvaluation.Invocation, running: Bool) -> some View {
        let status = requestStatus(call, running: running)
        GridRow {
            Text(call.role.title).fontWeight(.medium)
            VStack(alignment: .leading, spacing: Design.labelSpacing) {
                Text(requestConnection(call))
                Text(call.servedModel ?? call.model)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .help(call.servedModel ?? call.model)
            }
            Text(status.title).foregroundStyle(status.tint)
            VStack(alignment: .leading, spacing: Design.labelSpacing) {
                if let input = call.inputTokens { Text("\(input.formatted()) in") }
                if let output = call.outputTokens { Text("\(output.formatted()) out") }
                if call.inputTokens == nil && call.outputTokens == nil { Text("—") }
                if call.cost != nil { Text(evaluatorCost([call])).foregroundStyle(.secondary) }
            }.monospacedDigit()
            Group {
                if running { Text(call.started, style: .timer) }
                else if let end = call.ended { Text(seconds(end.timeIntervalSince(call.started))) }
                else { Text("—") }
            }.monospacedDigit()
        }
        if let issue = call.issue {
            GridRow {
                Text(issue).foregroundStyle(.secondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .gridCellColumns(5)
            }
        }
    }

    private func requestStatus(_ call: SessionEvaluation.Invocation, running: Bool) -> (title: String, tint: Color) {
        if running { return ("Running", Design.requestTint) }
        if let issue = call.issue {
            return (issue.localizedCaseInsensitiveContains("timed out") ? "Timed out" : "Failed", verdictColor(.fail))
        }
        if call.ended == nil { return ("Interrupted", verdictColor(.unknown)) }
        return ("Completed", verdictColor(.pass))
    }

    private func requestConnection(_ call: SessionEvaluation.Invocation) -> String {
        let endpoint = URL(string: call.route)
        switch call.runtime ?? (endpoint?.scheme == "codeshepherd-runtime"
                                ? (endpoint?.host == "claude-code" ? .claude : .codex) : .api) {
        case .codex: return "Codex Runtime"
        case .claude: return "Claude Code Runtime"
        case .api:
            if endpoint?.host == "api.openai.com" { return "OpenAI API" }
            if let api = workspace.configuredLLMAPIs.first(where: { $0.id == call.provider }) {
                return api.name + " · API"
            }
            if let host = endpoint?.host { return host + " · API" }
            return "API"
        }
    }

    private func evaluatorCost(_ calls: [SessionEvaluation.Invocation]) -> String {
        let costs = calls.compactMap(\.cost)
        guard !costs.isEmpty else { return "Unavailable" }
        let kind = calls.contains { $0.costEstimated == true } ? "estimated" : "reported"
        return usd(costs.reduce(0, +)) + " " + kind + (costs.count == calls.count ? "" : " (partial)")
    }

    private func reported(_ items: [Int], count: Int) -> String {
        guard !items.isEmpty else { return "Unavailable" }
        let sum = items.reduce(0, +).formatted()
        return items.count == count ? sum : sum + " recorded"
    }

    private func seconds(_ value: TimeInterval) -> String { value.formatted(.number.precision(.fractionLength(1))) + " s" }
    private func usd(_ value: Decimal) -> String { value.formatted(.currency(code: "USD").precision(.fractionLength(2...5))) }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: Design.labelSpacing) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
                .lineLimit(Design.criterionPreviewLines).fixedSize(horizontal: false, vertical: true)
            Text(value).font(.subheadline.weight(.semibold).monospacedDigit())
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detailField(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: Design.labelSpacing) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(value).font(.callout).textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func flow(_ value: SessionEvaluation, horizontal: Bool = false) -> some View {
        let reached: FlowStage = value.completed ? .completed : value.latestAttempt != nil ? .evaluation :
            value.reviewedVersion != nil ? .execution : value.specification != nil ? .criteria : .intent
        let repaired = value.dispatches.contains { $0.state == .accepted || $0.state == .confirmed }
        if horizontal {
            VStack(spacing: Design.labelSpacing) {
                HStack(spacing: 0) {
                    ForEach(FlowStage.allCases, id: \.self) { stage in
                        horizontalFlowStage(stage, reached: reached, completed: value.completed)
                    }
                }
                if repaired {
                    horizontalRepairConnector
                }
            }
        } else {
            verticalFlow(reached: reached, completed: value.completed, repaired: repaired)
        }
    }

    private func verticalFlow(reached: FlowStage, completed: Bool, repaired: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            flowStage(.intent, reached: reached, completed: completed)
            flowStage(.criteria, reached: reached, completed: completed)
            HStack(spacing: Design.rowSpacing) {
                VStack(alignment: .leading, spacing: 0) {
                    flowStage(.execution, reached: reached, completed: completed)
                    flowStage(.evaluation, reached: reached, completed: completed)
                }
                if repaired {
                    HStack(spacing: Design.labelSpacing) {
                        repairConnector
                        Text("Repair loop").font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Repair loop from Evaluation back to Execution")
                }
            }
            flowStage(.completed, reached: reached, completed: completed)
        }
    }

    private enum FlowStage: Int, CaseIterable {
        case intent, criteria, execution, evaluation, completed

        var title: String {
            switch self {
            case .intent: "Intent"
            case .criteria: "Criteria"
            case .execution: "Execution"
            case .evaluation: "Evaluation"
            case .completed: "Completed"
            }
        }
    }

    private func flowStage(_ stage: FlowStage, reached: FlowStage, completed: Bool) -> some View {
        let done = completed || stage.rawValue < reached.rawValue
        let current = stage == reached
        let line = verdictColor(.pass)
        return HStack(spacing: Design.rowSpacing) {
            VStack(spacing: 0) {
                Rectangle().fill(stage == .intent ? .clear : done || current ? line : Color.secondary)
                    .frame(width: Design.flowStrokeWidth)
                flowMarker(done: done, current: current)
                Rectangle().fill(stage == .completed ? .clear : done ? line : Color.secondary)
                    .frame(width: Design.flowStrokeWidth)
            }
            .frame(width: Design.iconWidth, height: Design.flowStepHeight)
            .accessibilityHidden(true)
            Text(stage.title).font(.caption.weight(current ? .semibold : .regular))
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? "Complete" : current ? "Current step" : "Pending")
    }

    private func horizontalFlowStage(_ stage: FlowStage, reached: FlowStage, completed: Bool) -> some View {
        let done = completed || stage.rawValue < reached.rawValue
        let current = stage == reached
        let line = verdictColor(.pass)
        return VStack(spacing: Design.labelSpacing) {
            HStack(spacing: Design.labelSpacing) {
                Rectangle().fill(stage == .intent ? .clear : done || current ? line : Color.secondary)
                flowMarker(done: done, current: current)
                Rectangle().fill(stage == .completed ? .clear : done ? line : Color.secondary)
            }
            .frame(height: Design.flowStrokeWidth)
            .padding(.vertical, Design.rowSpacing)
            .accessibilityHidden(true)
            Text(stage.title).font(.caption.weight(current ? .semibold : .regular))
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? "Complete" : current ? "Current step" : "Pending")
    }

    private func flowMarker(done: Bool, current: Bool) -> some View {
        Image(systemName: done ? "checkmark.circle.fill" : current ? "circle.inset.filled" : "circle")
            .foregroundStyle(done ? verdictColor(.pass) : current ? Color.primary : Color.secondary)
            .font(.callout)
    }

    private var horizontalRepairConnector: some View {
        GeometryReader { geometry in
            let column = geometry.size.width / CGFloat(FlowStage.allCases.count)
            let execution = column * (CGFloat(FlowStage.execution.rawValue) + 0.5)
            let evaluation = column * (CGFloat(FlowStage.evaluation.rawValue) + 0.5)
            let inset = Design.labelSpacing
            let turn = Design.rowSpacing + inset
            Path { path in
                path.move(to: CGPoint(x: evaluation, y: inset))
                path.addLine(to: CGPoint(x: evaluation, y: turn))
                path.addLine(to: CGPoint(x: execution, y: turn))
                path.addLine(to: CGPoint(x: execution, y: inset))
                path.addLines([
                    CGPoint(x: execution - inset, y: inset * 2),
                    CGPoint(x: execution, y: inset),
                    CGPoint(x: execution + inset, y: inset * 2)
                ])
            }
            .stroke(Design.requestTint, style: StrokeStyle(lineWidth: Design.flowStrokeWidth, lineCap: .round, lineJoin: .round))
            Text("Repair loop")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .position(x: (execution + evaluation) / 2, y: turn + Design.rowSpacing + inset)
        }
        .frame(height: Design.flowStepHeight + Design.labelSpacing * 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Repair loop from Evaluation back to Execution")
    }

    private var repairConnector: some View {
        Path { path in
            let width = Design.flowConnectorWidth - Design.flowStrokeWidth
            let top = Design.labelSpacing
            let bottom = top + Design.flowStepHeight
            path.move(to: CGPoint(x: 0, y: bottom))
            path.addLine(to: CGPoint(x: width, y: bottom))
            path.addLine(to: CGPoint(x: width, y: top))
            path.addLine(to: CGPoint(x: 0, y: top))
            path.addLines([CGPoint(x: top, y: 0), CGPoint(x: 0, y: top), CGPoint(x: top, y: top * 2)])
        }
        .stroke(Design.requestTint, style: StrokeStyle(lineWidth: Design.flowStrokeWidth, lineCap: .round, lineJoin: .round))
        .frame(width: Design.flowConnectorWidth, height: Design.flowStepHeight + 2 * Design.labelSpacing)
        .accessibilityHidden(true)
    }

    private func intent(_ value: SessionEvaluation) -> some View {
        panel("Intent & Goals") {
            let question = !value.archived && value.pendingSources.isEmpty ? value.specification?.question : nil
            if let question { clarificationCard(question, value: value) }
            intentSection("Original Intent", icon: "text.bubble", key: "intent") {
                VStack(alignment: .leading, spacing: Design.rowSpacing) {
                    ForEach(value.sources) { source in
                        Button { openEvidence(source.id) } label: {
                            HStack(alignment: .top, spacing: Design.rowSpacing) {
                                Text(source.text).lineLimit(Design.sourcePreviewLines).multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                                Image(systemName: "arrow.up.right").font(.caption2)
                            }.font(.callout).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain).sessionControlHover().help("Open original message")
                        if source.redacted { Text("Sensitive text omitted").font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            if let specification = value.specification {
                intentSection("Interpreted Goal", icon: "scope", key: "goal") {
                    Text(specification.goal).font(.callout.weight(.semibold)).textSelection(.enabled)
                    if !specification.requirements.isEmpty {
                        DisclosureGroup("Requirements") {
                            ForEach(specification.requirements.indices, id: \.self) {
                                Text(specification.requirements[$0]).textSelection(.enabled)
                            }
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    if !specification.assumptions.isEmpty {
                        VStack(alignment: .leading, spacing: Design.labelSpacing) {
                            Text("Assumptions").fontWeight(.medium).foregroundStyle(.secondary)
                            ForEach(specification.assumptions.indices, id: \.self) { index in
                                Text(specification.assumptions[index]).textSelection(.enabled)
                            }
                        }
                        .font(.caption)
                    }
                }
                intentSection("Success Criteria", icon: "checklist", key: "criteria", count: specification.criteria.count) {
                    ForEach(Array(specification.criteria.enumerated()), id: \.element.id) { index, criterion in
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: Design.rowSpacing) {
                                Text(criterion.method == .semantic ? "Model judgment" : "Command exit")
                                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                detailField("Evidence", criterion.evidence)
                                detailField("Decision rule", criterion.judgment)
                            }.padding(.vertical, Design.labelSpacing)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: Design.rowSpacing) {
                                criterionNumber(index)
                                Text(criterion.assertion).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .font(.callout)
                        .disclosureGroupStyle(FullWidthDisclosureGroupStyle(
                            minimumHeaderHeight: Design.disclosureHitHeight, alignsIndicatorToFirstLine: true))
                    }
                }
            }
            if !value.archived && question == nil { reviewControls(value) }
        }
    }

    private func intentSection<Content: View>(_ title: String, icon: String, key: String, count: Int? = nil,
                                              @ViewBuilder content: @escaping () -> Content) -> some View {
        DisclosureGroup(isExpanded: workspace.sessionViewState(for: session)
            .disclosure("evaluation/" + key, initiallyExpanded: true)) {
            VStack(alignment: .leading, spacing: Design.labelSpacing, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Design.rowInset)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: Design.labelSpacing) {
                Label(title, systemImage: icon).font(.callout.weight(.semibold))
                if let count {
                    Text("(\(count.formatted()))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, Design.labelSpacing)
        .background(.quaternary.opacity(Design.cardOpacity), in: RoundedRectangle(cornerRadius: Design.rowRadius))
    }

    private func criterionNumber(_ index: Int) -> some View {
        Text((index + 1).formatted())
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(minWidth: Design.iconWidth, alignment: .leading)
    }

    private func needsSpecificationConfirmation(_ value: SessionEvaluation) -> Bool {
        guard !value.archived, !value.completed, value.pendingSources.isEmpty,
              let specification = value.specification, specification.question == nil else { return false }
        return value.reviewedVersion != specification.version
    }

    private var specificationConfirmation: some View {
        VStack(spacing: .zero) {
            Divider()
            HStack(alignment: .firstTextBaseline, spacing: Design.spacing) {
                Text("Confirm the success criteria to start the evaluation.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer(minLength: .zero)
                Button("Confirm specification") { perform { try await coordinator.review(session) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy)
            }
            .frame(maxWidth: Design.dashboardMaximumWidth)
            .padding(.horizontal, Design.pageInset)
            .padding(.vertical, Design.rowInset)
            .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func clarificationCard(_ question: String, value: SessionEvaluation) -> some View {
        VStack(alignment: .leading, spacing: Design.rowSpacing) {
            Label("Clarification needed", systemImage: "pause.circle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(verdictColor(.unknown))
            if value.sources.contains(where: { $0.text.components(separatedBy: .newlines).contains("Attachment") }) {
                Text("Only the attachment labels reached this evaluation.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(question)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            TextField("Your answer", text: $clarification, axis: .vertical)
                .lineLimit(2...Design.sourcePreviewLines)
                .frame(minHeight: Design.disclosureHitHeight, alignment: .topLeading)
                .textFieldStyle(.plain)
                .padding(Design.rowInset)
                .background(.background, in: RoundedRectangle(cornerRadius: Design.rowRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: Design.rowRadius)
                        .strokeBorder(.quaternary, lineWidth: Design.flowStrokeWidth)
                        .allowsHitTesting(false)
                }
            HStack(spacing: Design.rowSpacing) {
                Button("Send answer") {
                    perform {
                        try await coordinator.generateAgain(session, clarification: clarification)
                        clarification = ""
                    }
                }
                .buttonStyle(.bordered)
                .disabled(busy || clarification.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          value.remainingRequests == 0)
                Text(value.remainingRequests == 0 ? "No requests remaining" : "Uses 1 model request")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(Design.rowInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(Design.cardOpacity), in: RoundedRectangle(cornerRadius: Design.rowRadius))
    }

    @ViewBuilder
    private func reviewControls(_ value: SessionEvaluation) -> some View {
        if !value.pendingSources.isEmpty {
            Text("Assign follow-up messages").font(.subheadline.weight(.semibold))
            ForEach(value.pendingSources) { Text($0.text).font(.caption).textSelection(.enabled) }
            HStack {
                if !value.completed {
                    Button("Extend task") { perform { try await coordinator.assignFollowUp(session, extend: true) } }
                }
                Button("Start new task") { perform { try await coordinator.assignFollowUp(session, extend: false) } }
            }.disabled(busy)
        } else if !needsSpecificationConfirmation(value), !value.completed, !value.automaticStopped,
                  !value.autoFeedback, value.specification != nil {
            Button("Enable automatic feedback") { approval = true }
                .disabled(busy || !workspace.sessionControlsAvailable(for: session))
        } else if value.specification == nil && value.issue != nil {
            if value.invocations.isEmpty {
                LabeledContent("Specification Generator", value: value.generatorTarget.destination)
                LabeledContent("Evaluator", value: value.evaluatorTarget.destination)
                LabeledContent("Model request allowance", value: "\(value.requestAllowance)")
                Button("Generate Specification") { perform { try await coordinator.generateAgain(session, clarification: nil) } }
                    .disabled(busy || value.remainingRequests == 0)
            } else {
                Button("Retry specification") { perform { try await coordinator.generateAgain(session, clarification: nil) } }
                    .disabled(busy || value.remainingRequests == 0)
            }
        }
    }

    private func center(_ value: SessionEvaluation) -> some View {
        VStack(spacing: Design.spacing) {
            panel("Evaluation Matrix") {
                if let version = value.specifications.first, value.specifications.count == 1 {
                    matrix(value, version: version)
                } else {
                    if value.specifications.isEmpty { Text("Waiting for a specification").foregroundStyle(.secondary) }
                    ForEach(value.specifications.reversed()) { version in
                        let disclosure = workspace.sessionViewState(for: session).disclosure(
                            "evaluation/version/\(value.id)/\(version.version)", initiallyExpanded: version.version == value.specification?.version)
                        DisclosureGroup("Specification \(version.version)", isExpanded: disclosure) {
                            matrix(value, version: version)
                        }
                    }
                }
            }
            panel("Evaluation History") {
                if value.attempts.isEmpty { Text("No evaluation attempts").foregroundStyle(.secondary) }
                VStack(spacing: 0) {
                    ForEach(value.attempts) { attempt in
                        if attempt.id != value.attempts.first?.id { Divider() }
                        history(value, attempt: attempt)
                    }
                }
            }
        }
    }

    private func matrix(_ value: SessionEvaluation, version: SessionEvaluation.Specification) -> some View {
        let attempts = value.attempts.filter { $0.version == version.version }
        let rowHeight = Design.rowHeight
        return GeometryReader { geometry in
            let visibleAttempts = max(1, min(attempts.count, SessionEvaluation.attemptLimit))
            let preferredCriterionWidth = min(geometry.size.width * Design.criterionShare,
                                              geometry.size.width - CGFloat(visibleAttempts) * Design.attemptMinimumWidth)
            let criterionWidth = max(Design.criterionMinimumWidth, preferredCriterionWidth)
            let attemptWidth = max(Design.attemptMinimumWidth,
                                   (geometry.size.width - criterionWidth) / CGFloat(max(1, attempts.count)))
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    matrixHeading("Success Criterion")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Design.rowInset)
                        .frame(height: rowHeight)
                        .background(.quaternary.opacity(Design.cardOpacity))
                    ForEach(Array(version.criteria.enumerated()), id: \.element.id) { index, criterion in
                        HStack(alignment: .firstTextBaseline, spacing: Design.rowSpacing) {
                            criterionNumber(index)
                            Text(criterion.assertion).font(.caption).lineLimit(Design.criterionPreviewLines)
                        }
                        .padding(.horizontal, Design.rowInset)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: rowHeight)
                        .background(matrixRowTint(index))
                        .help(criterion.assertion)
                    }
                }.frame(width: criterionWidth)
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        if attempts.isEmpty {
                            VStack(spacing: 0) {
                                matrixHeading("Attempt").frame(maxWidth: .infinity).frame(height: rowHeight)
                                    .background(.quaternary.opacity(Design.cardOpacity))
                                ForEach(version.criteria.indices, id: \.self) { index in
                                    verdictLabel(.pending).frame(maxWidth: .infinity).frame(height: rowHeight)
                                        .background(matrixRowTint(index))
                                }
                            }.frame(width: attemptWidth)
                        }
                        ForEach(attempts) { attempt in
                            let index = value.attempts.firstIndex { $0.id == attempt.id }.map { $0 + 1 } ?? 0
                            let current = attempt.id == value.latestAttempt?.id
                            VStack(spacing: 0) {
                                VStack(spacing: 0) {
                                    matrixHeading(attempt.automatic ? "Attempt \(index)" : "Manual \(index)")
                                    if current { Text("Latest").font(.caption2).foregroundStyle(.secondary) }
                                }.frame(maxWidth: .infinity).frame(height: rowHeight)
                                    .background(.quaternary.opacity(Design.cardOpacity))
                                ForEach(Array(version.criteria.enumerated()), id: \.element.id) { row, criterion in
                                    let verdict = attempt.results.first { $0.criterion == criterion.id }?.verdict ?? .pending
                                    Button { inspecting = .init(attempt: attempt, criterion: criterion.id) } label: {
                                        verdictLabel(verdict, subduedPass: !current)
                                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                                            .contentShape(Rectangle())
                                    }.buttonStyle(.plain).frame(height: rowHeight)
                                        .accessibilityLabel("\(criterion.assertion) \(verdict.title), attempt \(index)")
                                        .sessionControlHover()
                                        .background(matrixRowTint(row))
                                }
                            }
                            .frame(width: attemptWidth)
                            .background(current ? Theme.accent.opacity(Design.emphasisOpacity) : .clear)
                        }
                    }
                }.scrollBounceBehavior(.basedOnSize)
            }
            .background(.quaternary.opacity(Design.cardOpacity))
            .clipShape(RoundedRectangle(cornerRadius: Design.rowRadius))
        }
        .frame(height: rowHeight * CGFloat(version.criteria.count + 1))
        .padding(.top, Design.labelSpacing)
    }

    private func matrixHeading(_ text: String) -> some View {
        Text(text).font(.caption.weight(.semibold)).lineLimit(1)
    }

    private func matrixRowTint(_ index: Int) -> Color {
        index.isMultiple(of: 2) ? .clear : .primary.opacity(Design.alternateRowOpacity)
    }

    private func verdictLabel(_ verdict: SessionEvaluation.Verdict, subduedPass: Bool = false) -> some View {
        let symbol: String = switch verdict {
        case .pass: "checkmark"
        case .fail: "xmark"
        case .unknown: "questionmark"
        case .pending: "minus"
        }
        let tint = verdictColor(verdict)
        return Label(verdict.title, systemImage: symbol)
            .font(.caption.weight(.medium)).foregroundStyle(tint)
            .padding(.horizontal, Design.rowInset).padding(.vertical, Design.labelSpacing)
            .background(verdict == .pass && subduedPass ? .clear : tint.opacity(Design.emphasisOpacity),
                        in: RoundedRectangle(cornerRadius: Design.rowRadius))
    }

    private func history(_ value: SessionEvaluation, attempt: SessionEvaluation.Attempt) -> some View {
        let index = value.attempts.firstIndex { $0.id == attempt.id }.map { $0 + 1 } ?? 0
        let dispatches = value.dispatches.filter { $0.attempt == attempt.id }
        return DisclosureGroup {
            VStack(alignment: .leading, spacing: Design.rowSpacing) {
                if let issue = attempt.issue { Text(issue).foregroundStyle(.secondary) }
                ForEach(dispatches) { dispatch in
                    VStack(alignment: .leading, spacing: Design.labelSpacing) {
                        HStack(alignment: .firstTextBaseline) {
                            Label("Feedback to Agent", systemImage: "text.bubble").fontWeight(.semibold)
                            Spacer()
                            Text(dispatch.state.rawValue.capitalized).foregroundStyle(.secondary)
                        }
                        ForEach(attempt.results.filter { $0.verdict == .fail }, id: \.criterion) { result in
                            Text(result.rationale).foregroundStyle(.secondary)
                        }
                        if let issue = dispatch.issue { Text(issue).foregroundStyle(.secondary) }
                        DisclosureGroup("Full feedback") {
                            Text(dispatch.prompt).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            if let receipt = dispatch.receipt {
                                Text(receipt, format: .dateTime.month().day().hour().minute().second())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }.font(.caption).padding(Design.rowInset)
                        .background(.quaternary.opacity(Design.cardOpacity), in: RoundedRectangle(cornerRadius: Design.rowRadius))
                }
                Button("View Evidence", systemImage: "doc.text.magnifyingglass") {
                    inspecting = .init(attempt: attempt, criterion: nil)
                }.controlSize(.small)
                if let review = value.outcomes.last(where: { $0.attempt == attempt.id }) {
                    LabeledContent("Human feedback", value: review.resolved ? "Resolved" : "Unresolved")
                }
            }.padding(.vertical, Design.labelSpacing)
        } label: {
            HStack {
                Text(attempt.automatic ? "Attempt \(index)" : "Manual evaluation \(index)").fontWeight(.medium)
                Text(attempt.started, format: .dateTime.hour().minute()).foregroundStyle(.secondary)
                Spacer()
                if dispatches.contains(where: { $0.state == .confirmed }) {
                    Image(systemName: "checkmark.bubble")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help("Feedback delivered to the original session")
                        .accessibilityLabel("Feedback delivered")
                }
                ForEach(SessionEvaluation.Verdict.allCases, id: \.self) { verdict in
                    let count = attempt.results.filter { $0.verdict == verdict }.count
                    if count > 0 {
                        Text("\(count) \(verdict.title)").font(.caption.weight(.medium))
                            .foregroundStyle(verdictColor(verdict))
                            .padding(.horizontal, Design.chipInset).padding(.vertical, Design.labelSpacing)
                            .background(verdictColor(verdict).opacity(Design.emphasisOpacity), in: Capsule())
                    }
                }
            }.font(.callout).padding(.vertical, Design.chipInset)
        }
    }

    private func visualization(_ value: SessionEvaluation) -> some View {
        let criteria = value.specification?.criteria ?? []
        let verdicts: [SessionEvaluation.Verdict] = [.pass, .fail, .unknown, .pending]
        let statuses = Dictionary(grouping: criteria) { criterion in
            value.latestAttempt?.results.first(where: { $0.criterion == criterion.id })?.verdict ?? .pending
        }
        let finished = value.attempts.enumerated().filter { $0.element.version == value.specification?.version && $0.element.ended != nil }
        let trend = finished.filter { $0.element.issue == nil }
            .map { (attempt: $0.offset + 1, passed: $0.element.results.filter { $0.verdict == .pass }.count) }
        return panel("Visualization") {
            if criteria.isEmpty {
                Text("Waiting for criteria").font(.caption).foregroundStyle(.secondary)
            } else {
                HStack(spacing: Design.spacing) {
                    Chart {
                        ForEach(verdicts, id: \.self) { verdict in
                            if let count = statuses[verdict]?.count, count > 0 {
                                SectorMark(angle: .value(verdict.title, count), innerRadius: .ratio(Design.chartRingShare))
                                    .foregroundStyle(verdictColor(verdict))
                            }
                        }
                    }
                    .chartLegend(.hidden)
                    .frame(width: Design.chartSize, height: Design.chartSize)
                    .overlay {
                        VStack(spacing: 0) {
                            Text(value.latestAttempt?.issue == nil ? "\(statuses[.pass]?.count ?? 0) / \(criteria.count)" : "—")
                                .font(.headline.monospacedDigit())
                            Text(value.latestAttempt?.issue == nil ? "Passed" : "Unverified").font(.caption2)
                        }
                    }
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: Design.labelSpacing) {
                        ForEach(verdicts, id: \.self) { verdict in
                            HStack(spacing: Design.labelSpacing) {
                                Circle().fill(verdictColor(verdict))
                                    .frame(width: Design.chipInset, height: Design.chipInset)
                                Text(verdict.title)
                                Spacer(minLength: 0)
                                Text((statuses[verdict]?.count ?? 0).formatted()).monospacedDigit()
                            }.font(.caption)
                        }
                    }
                }
                if !trend.isEmpty {
                    Text("Progress by Attempt").font(.caption.weight(.semibold))
                    Chart {
                        ForEach(trend, id: \.attempt) { value in
                            AreaMark(x: .value("Attempt", String(value.attempt)), y: .value("Passed", value.passed))
                                    .foregroundStyle(verdictColor(.pass).opacity(Design.emphasisOpacity))
                            LineMark(x: .value("Attempt", String(value.attempt)), y: .value("Passed", value.passed))
                                .foregroundStyle(verdictColor(.pass))
                            PointMark(x: .value("Attempt", String(value.attempt)), y: .value("Passed", value.passed))
                                .foregroundStyle(verdictColor(.pass))
                        }
                    }.chartYScale(domain: 0...max(criteria.count, 1)).frame(height: Design.chartSize)
                }
                if let latest = finished.last, latest.element.issue != nil {
                    Label("Attempt \(latest.offset + 1) not validated", systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(verdictColor(.unknown))
                }
            }
        }
    }

    private func verdictColor(_ verdict: SessionEvaluation.Verdict) -> Color {
        switch verdict {
        case .pass: Design.pass(in: colorScheme)
        case .fail: Design.fail(in: colorScheme)
        case .unknown: Design.unknown(in: colorScheme)
        case .pending: .secondary
        }
    }

    private func actions(_ value: SessionEvaluation) -> some View {
        panel("Actions") {
            Button {
                if let attempt = value.latestAttempt { inspecting = .init(attempt: attempt, criterion: nil) }
            } label: {
                actionLabel("View Evidence & Logs", systemImage: "doc.text.magnifyingglass")
            }.buttonStyle(.bordered).disabled(value.latestAttempt == nil)
            Button { confirmingReevaluation = true } label: {
                actionLabel("Re-evaluate", systemImage: "arrow.clockwise")
            }
            .disabled(value.archived || busy || value.reviewedVersion == nil || value.latestAttempt?.ended == nil ||
                      (value.needsEvaluatorRequest && value.remainingRequests == 0))
            .confirmationDialog("Re-evaluate this task?", isPresented: $confirmingReevaluation, titleVisibility: .visible) {
                Button("Re-evaluate") { perform { try await coordinator.reEvaluate(session) } }
                Button("Cancel", role: .cancel) {}
            } message: {
                if value.needsEvaluatorRequest {
                    Text("This uses 1 of \(value.remainingRequests) remaining model requests with \(value.evaluatorTarget.destination) · \(value.evaluator.model). No automatic repair will run.")
                } else {
                    Text("This reruns the checks against the saved evidence. No model request or automatic repair will run.")
                }
            }
            Button { editing = value.specification } label: {
                actionLabel("Edit Success Criteria", systemImage: "pencil")
            }.disabled(value.archived || value.completed || busy || value.specification?.question != nil || value.specification == nil)
            Button {
                perform { try await coordinator.pause(session, paused: !value.paused) }
            } label: {
                actionLabel(value.paused ? "Resume Auto-loop" : "Pause Auto-loop", systemImage: value.paused ? "play" : "pause")
            }.disabled(value.archived || !value.autoFeedback || value.completed || value.automaticStopped)
            Button { feedback = true } label: { actionLabel("Human Feedback", systemImage: "person.crop.circle.badge.checkmark") }
                .disabled(busy || value.latestAttempt?.ended == nil)
                .popover(isPresented: $feedback) {
                    VStack(alignment: .leading, spacing: Design.spacing) {
                        Text("Was the original task actually resolved?").font(.callout)
                        HStack {
                            Button("Yes") { saveFeedback(value, resolved: true) }
                            Button("No") { saveFeedback(value, resolved: false) }
                        }
                    }.padding(Design.cardInset)
                }
            if value.remainingRequests == 0 && !value.archived {
                Button { confirmingBudget = true } label: {
                    actionLabel("Renew Model Budget", systemImage: "plus.circle")
                }.disabled(busy)
            }
        }
        .buttonStyle(.borderless)
        .tint(.primary)
    }

    private func actionLabel(_ title: String, systemImage: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage).frame(width: Design.iconWidth)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Design.labelSpacing)
    }

    private var prepareSheet: some View {
        let sources = unassignedSources
        let sourceIDs = Set(sources.map(\.id))
        let selection = selectedSources.intersection(sourceIDs)
        let allSelected = !sourceIDs.isEmpty && selection == sourceIDs
        return VStack(alignment: .leading, spacing: Design.spacing) {
            Text("Prepare specification").font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: Design.rowSpacing) {
                HStack(spacing: Design.rowSpacing) {
                    Text("Source messages").font(.headline)
                    Text("\(selection.count) of \(sourceIDs.count) selected")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button(allSelected ? "Clear Selection" : "Select All") {
                        selectedSources = allSelected ? [] : sourceIDs
                    }
                    .disabled(sourceIDs.isEmpty)
                }
                if sources.isEmpty {
                    Text("No unassigned source messages in this session.").font(.callout).foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Design.rowSpacing) {
                            ForEach(sources) { source in
                                prepareSourceRow(source)
                            }
                        }
                    }
                    .frame(height: min(Design.sheetHeight * Design.matrixShare,
                                       Design.sourceRowHeight * CGFloat(sources.count)))
                }
            }
            Divider()
            preparationDestinations
            HStack {
                Button("Cancel", role: .cancel) { preparing = false }
                Spacer()
                Button("Generate Specification") {
                    let approved = destinations
                    preparing = false
                    selectedTask = nil
                    perform { try await coordinator.prepare(session: session, sourceIDs: selection, approved: approved) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(destinations.count != SessionEvaluationRole.allCases.count || selection.isEmpty || busy)
            }
        }.padding(Design.pageInset).frame(width: Design.sheetWidth)
            .task {
                do {
                    let resolved = try await coordinator.destinations()
                    try Task.checkCancellation()
                    destinations = resolved
                } catch {
                    guard !Task.isCancelled else { return }
                    let opensProfiles = (error as? SessionEvaluationError) == .invalidProfile
                    preparationError = (error.localizedDescription, opensProfiles)
                }
            }
    }

    private func prepareSourceRow(_ source: SessionEvaluation.Source) -> some View {
        VStack(alignment: .leading, spacing: Design.labelSpacing) {
            Toggle(isOn: Binding(get: { selectedSources.contains(source.id) }, set: { selected in
                if selected { selectedSources.insert(source.id) } else { selectedSources.remove(source.id) }
            })) {
                Text(source.text)
                    .font(.callout)
                    .lineLimit(Design.sourcePreviewLines)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.checkbox)
            .frame(maxWidth: .infinity, alignment: .leading)
            DisclosureGroup("Full message") {
                Text(source.text).font(.callout).foregroundStyle(.primary).textSelection(.enabled)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(Design.rowInset)
        .background(.quaternary.opacity(Design.cardOpacity), in: RoundedRectangle(cornerRadius: Design.rowRadius))
    }

    private var preparationDestinations: some View {
        VStack(alignment: .leading, spacing: Design.rowSpacing) {
            if let preparationError {
                HStack(alignment: .firstTextBaseline, spacing: Design.rowSpacing) {
                    Label(preparationError.opensProfiles ? "Set up both evaluation profiles to continue." : preparationError.message,
                          systemImage: "exclamationmark.circle")
                        .foregroundStyle(verdictColor(.fail))
                    if preparationError.opensProfiles {
                        Spacer(minLength: 0)
                        Button("Evaluation Profiles") {
                            preparing = false
                            workspace.settingsSection = .evaluationProfiles
                            openSettings()
                        }
                    }
                }
            } else if destinations.isEmpty {
                ProgressView("Checking evaluation profiles…").controlSize(.small)
            }
            Grid(alignment: Alignment(horizontal: .leading, vertical: .firstTextBaseline),
                 horizontalSpacing: Design.spacing, verticalSpacing: Design.labelSpacing) {
                ForEach(SessionEvaluationRole.allCases) { role in
                    if let target = destinations[role], let profile = coordinator.profiles.first(where: { $0.role == role }) {
                        GridRow {
                            Text(role.title).foregroundStyle(.secondary)
                            Text(target.destination + " · " + profile.model)
                        }
                    }
                }
                GridRow {
                    Text("Model request allowance").foregroundStyle(.secondary)
                    Text(SessionEvaluation.initialRequestAllowance.formatted()).monospacedDigit()
                }
            }
            Text("The generator uses selected messages and later requests in this session to identify task follow-ups.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .font(.callout)
    }

    private func inspectionSheet(_ inspection: Inspection) -> some View {
        let results = inspection.attempt.results.filter { inspection.criterion == nil || $0.criterion == inspection.criterion }
        let ids = Set(results.flatMap(\.evidence))
        let evidence = inspection.attempt.evidence.filter { inspection.criterion == nil || ids.contains($0.id) }
        let criteria = current?.specifications.first { $0.version == inspection.attempt.version }?.criteria ?? []
        let index = (current?.attempts.firstIndex { $0.id == inspection.attempt.id }).map { $0 + 1 }
        let sharedUnknown = inspection.attempt.issue != nil && results.allSatisfy {
            $0.verdict == .unknown && $0.rationale == results.first?.rationale
        }
        return VStack(alignment: .leading, spacing: Design.spacing) {
            VStack(alignment: .leading, spacing: Design.labelSpacing) {
                Text("Evidence & Logs").font(.title3.weight(.semibold))
                HStack {
                    if let index {
                        Text(inspection.attempt.automatic ? "Attempt \(index)" : "Manual evaluation \(index)")
                    }
                    Text("Specification \(inspection.attempt.version)")
                }.font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: Design.spacing) {
                    if let issue = inspection.attempt.issue {
                        VStack(alignment: .leading, spacing: Design.labelSpacing) {
                            Label("Evaluation not validated", systemImage: "exclamationmark.circle").font(.headline)
                            Text(issue).font(.callout).textSelection(.enabled)
                        }
                        .foregroundStyle(verdictColor(.unknown))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Design.rowInset)
                        .background(verdictColor(.unknown).opacity(Design.emphasisOpacity),
                                    in: RoundedRectangle(cornerRadius: Design.rowRadius))
                    }
                    if !results.isEmpty {
                        VStack(alignment: .leading, spacing: Design.rowSpacing) {
                            Text("Criteria results").font(.headline)
                            ForEach(results, id: \.criterion) { result in
                                VStack(alignment: .leading, spacing: Design.labelSpacing) {
                                    HStack(alignment: .firstTextBaseline, spacing: Design.rowSpacing) {
                                        Text(criteria.first { $0.id == result.criterion }?.assertion ?? result.criterion)
                                            .font(.callout.weight(.semibold))
                                        Spacer(minLength: 0)
                                        verdictLabel(result.verdict).fixedSize()
                                    }
                                    if !sharedUnknown {
                                        Text(result.rationale).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                                        if let method = result.method {
                                            Text(method).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .padding(Design.rowInset)
                                .background(.quaternary.opacity(Design.cardOpacity),
                                            in: RoundedRectangle(cornerRadius: Design.rowRadius))
                            }
                        }
                    }
                    if !evidence.isEmpty {
                        VStack(alignment: .leading, spacing: Design.labelSpacing) {
                            Text("Recorded evidence").font(.headline)
                            ForEach(evidence) { record in
                                DisclosureGroup {
                                    Text(record.detail ?? "No recorded output").font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                    if workspace.workflowActivity(activityID(record.id)) != nil {
                                        Button("Open in Workflow") { inspecting = nil; openEvidence(activityID(record.id)) }
                                    }
                                } label: { Text(record.title).font(.callout) }
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack { Spacer(); Button("Done") { inspecting = nil }.keyboardShortcut(.cancelAction) }
        }.padding(Design.pageInset).frame(width: Design.sheetWidth, height: Design.sheetHeight)
    }

    private func activityID(_ evidence: String) -> String {
        evidence.components(separatedBy: "#change-").first ?? evidence
    }

    private func openEvidence(_ id: String) {
        if let activity = workspace.workflowActivity(id) { workspace.revealWorkflowActivity(activity) }
    }

    private func beginPreparing() {
        destinations = [:]
        selectedSources = []
        preparationError = nil
        error = nil
        preparing = true
    }

    private func saveFeedback(_ value: SessionEvaluation, resolved: Bool) {
        guard let attempt = value.latestAttempt else { return }
        feedback = false
        perform {
            try await coordinator.humanFeedback(session, task: value.id, attempt: attempt.id, resolved: resolved)
            toast = true
            try? await Task.sleep(for: .seconds(2))
            toast = false
        }
    }

    private func perform(_ work: @escaping () async throws -> Void) {
        error = nil
        Task {
            do { try await work() }
            catch { self.error = error.localizedDescription }
        }
    }

    private func panel<Content: View>(_ title: String, fillsHeight: Bool = false, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Design.rowSpacing) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            content()
        }.padding(Design.cardInset)
            .frame(maxWidth: .infinity, maxHeight: fillsHeight ? .infinity : nil, alignment: .topLeading)
            .background(.quaternary.opacity(Design.cardOpacity), in: RoundedRectangle(cornerRadius: Design.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: Design.cardRadius).strokeBorder(.quaternary))
    }

    private struct EditingSheet: View {
        @Environment(\.dismiss) private var dismiss
        @State var specification: SessionEvaluation.Specification
        let onSave: (String, [SessionEvaluation.Criterion]) -> Void

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text("Edit Success Criteria").font(.title3.bold())
                TextField("Interpreted Goal", text: $specification.goal, axis: .vertical)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach($specification.criteria) { $criterion in
                            GroupBox {
                                VStack(alignment: .leading, spacing: 6) {
                                    TextField("Assertion", text: $criterion.assertion, axis: .vertical)
                                    Toggle("Required", isOn: $criterion.required)
                                    Picker("Validation", selection: $criterion.method) {
                                        Text("Command exit").tag(SessionEvaluation.Criterion.Method.commandExit)
                                        Text("Model judgment").tag(SessionEvaluation.Criterion.Method.semantic)
                                    }
                                    if criterion.method == .commandExit {
                                        TextField("Exact command", text: Binding(get: { criterion.command ?? "" },
                                            set: { criterion.command = $0 }))
                                    }
                                    TextField("Evidence requirement", text: $criterion.evidence)
                                    TextField("Judgment conditions", text: $criterion.judgment)
                                    Button("Remove Criterion", role: .destructive) {
                                        specification.criteria.removeAll { $0.id == criterion.id }
                                    }
                                }.padding(6)
                            }
                        }
                    }
                }
                HStack {
                    Button("Add Criterion") {
                        specification.criteria.append(.init(id: UUID().uuidString, assertion: "", required: true,
                            method: .semantic, evidence: "", judgment: "", sources: specification.sourceIDs))
                    }
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }
                    Button("Save New Version") { onSave(specification.goal, specification.criteria); dismiss() }
                        .disabled((try? specification.validate()) == nil)
                        .buttonStyle(.borderedProminent)
                }
            }.padding(20).frame(width: 640, height: 540)
        }
    }
}
