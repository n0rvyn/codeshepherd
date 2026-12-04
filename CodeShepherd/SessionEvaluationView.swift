import SwiftUI
import Charts
import UniformTypeIdentifiers

struct SessionEvaluationProfilesView: View {
    @ObservedObject var coordinator: SessionEvaluationCoordinator
    @ObservedObject var workspace: Workspace

    private typealias Design = Theme.Settings
    @State private var editingRole: SessionEvaluationRole?
    @State private var connections: [SessionEvaluationCandidate] = []

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Theme.Runs.listMaximumWidth),
                                         spacing: Design.sectionSpacing)], spacing: Design.sectionSpacing) {
                ForEach(SessionEvaluationRole.allCases) { role in
                    roleCard(profile(role))
                }
            }
            .frame(maxWidth: Design.detailWidth)
            .padding(Design.contentInset)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: "\(workspace.connected)/\(workspace.claudeConnectionRevision)") {
            if let candidates = try? await workspace.sessionEvaluationCandidates(), !Task.isCancelled {
                connections = candidates
            }
        }
        .sheet(item: $editingRole) { role in
            ProfileEditor(coordinator: coordinator, workspace: workspace, draft: profile(role)) {
                editingRole = nil
            }
        }
    }

    private func profile(_ role: SessionEvaluationRole) -> SessionEvaluationProfile {
        coordinator.profiles.first { $0.role == role } ?? .init(role: role)
    }

    private func roleCard(_ profile: SessionEvaluationProfile) -> some View {
        let configured = profile.version > 0
        let connection = connections.first { $0.id == profile.candidateID }?.name ?? profile.provider
        return VStack(alignment: .leading, spacing: Design.sectionSpacing) {
            VStack(alignment: .leading, spacing: Design.rowSpacing) {
                HStack(alignment: .top) {
                    Label(profile.role.title, systemImage: profile.role == .generator ? "list.bullet.clipboard" : "checkmark.seal")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    Text(configured ? "Version \(profile.version)" : "Not configured")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(profile.displayDescription)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(Theme.Evaluation.criterionPreviewLines, reservesSpace: true)
            }
            Grid(alignment: .leading, horizontalSpacing: Design.rowSpacing, verticalSpacing: Design.rowSpacing) {
                GridRow {
                    Text("Connection").foregroundStyle(.secondary)
                    Text(configured ? connection : "—")
                }
                GridRow {
                    Text("Model").foregroundStyle(.secondary)
                    Text(configured ? profile.model : "—")
                }
            }
            .font(.callout)
            Divider()
            Button(configured ? "Edit Profile…" : "Configure…") { editingRole = profile.role }
                .buttonStyle(.bordered)
                .accessibilityLabel(configured ? "Edit \(profile.role.title) profile" : "Configure \(profile.role.title)")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard()
    }

    private struct ProfileEditor: View {
        let coordinator: SessionEvaluationCoordinator
        @ObservedObject var workspace: Workspace
        @State var draft: SessionEvaluationProfile
        let close: () -> Void
        @State private var promptsExpanded: Bool
        @State private var candidates: [SessionEvaluationCandidate] = []
        @State private var models: [AgentModelChoice] = []
        @State private var busy = false
        @State private var message: String?
        @State private var failed = false

        init(coordinator: SessionEvaluationCoordinator, workspace: Workspace, draft: SessionEvaluationProfile,
             close: @escaping () -> Void) {
            self.coordinator = coordinator
            self.workspace = workspace
            self.close = close
            _draft = State(initialValue: draft)
            _promptsExpanded = State(initialValue: draft.version == 0)
        }

        private var candidate: SessionEvaluationCandidate? {
            candidates.first { $0.id == draft.candidateID }
        }

        private var officialAPI: Bool {
            guard let candidate, candidate.route == .api else { return false }
            if let api = workspace.configuredLLMAPIs.first(where: { $0.id == candidate.provider }) {
                return api.target.endpoint.host == "api.openai.com"
            }
            return candidate.provider == "openai"
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: Theme.Evaluation.labelSpacing) {
                        Text(draft.role.title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        Text(draft.displayDescription).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if draft.version > 0 {
                        Text("Version \(draft.version)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(Design.cardInset)
                Divider()
                ScrollView {
                    form
                        .padding(Design.cardInset)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                footer
                    .padding(Design.cardInset)
            }
            .frame(width: Theme.Evaluation.sheetWidth, height: Theme.Evaluation.sheetHeight + Theme.Runs.listMinimumWidth)
            .interactiveDismissDisabled(busy)
            .disclosureGroupStyle(Theme.disclosureGroup)
            .task(id: "\(workspace.connected)/\(workspace.claudeConnectionRevision)/\(draft.candidateID)") {
                await loadChoices()
            }
        }

        private var form: some View {
            VStack(alignment: .leading, spacing: Design.profileSpacing) {
                VStack(spacing: Design.rowSpacing) {
                    SettingsFieldRow(title: "Connection") {
                        Picker("Connection", selection: Binding(get: { draft.provider.isEmpty ? "" : draft.candidateID }, set: { id in
                            let selected = candidates.first { $0.id == id }
                            draft.route = selected?.route
                            draft.provider = selected?.provider ?? ""
                            draft.model = ""
                            draft.reasoningEffort = nil
                            draft.temperature = nil
                            draft.maxOutputTokens = nil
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
                        Picker("Model", selection: Binding(get: { draft.model }, set: { model in
                            draft.model = model
                            draft.reasoningEffort = nil
                            draft.temperature = nil
                            draft.maxOutputTokens = nil
                        })) {
                            Text("Select model").tag("")
                            if !draft.model.isEmpty, !models.contains(where: { $0.id == draft.model }) {
                                Text(draft.model).tag(draft.model)
                            }
                            ForEach(models) { Text($0.name).tag($0.id) }
                        }
                        .disabled(candidate == nil)
                    }
                }

                DisclosureGroup("Profile details") {
                    VStack(alignment: .leading, spacing: Design.rowSpacing) {
                        SettingsFieldRow(title: "Name") {
                            TextField("Name", text: Binding(get: { draft.displayName }, set: { draft.name = $0 }))
                                .labelsHidden()
                        }
                        SettingsFieldRow(title: "Description") {
                            TextField("Description", text: Binding(get: { draft.displayDescription }, set: { draft.description = $0 }))
                                .labelsHidden()
                        }
                    }.padding(.top, Design.rowSpacing)
                }
                DisclosureGroup("Prompts", isExpanded: $promptsExpanded) {
                    VStack(alignment: .leading, spacing: Design.rowSpacing) {
                        Text("System instructions").font(.caption.weight(.semibold))
                        TextField("System instructions", text: Binding(
                            get: { draft.systemInstructions ?? SessionEvaluationDecision.instructions(for: draft.role) },
                            set: { draft.systemInstructions = $0 }), axis: .vertical)
                            .lineLimit(Design.profileInstructionLines)
                        Text("User prompt template").font(.caption.weight(.semibold))
                        TextField("User prompt template", text: Binding(
                            get: { draft.userPromptTemplate ?? SessionEvaluationDecision.template(for: draft.role) },
                            set: { draft.userPromptTemplate = $0 }), axis: .vertical)
                            .lineLimit(Design.profileInstructionLines)
                        Text("Additional instructions").font(.caption.weight(.semibold))
                        TextField("Additional instructions", text: $draft.prompt, prompt: Text("Optional"), axis: .vertical)
                            .lineLimit(Design.profileInstructionLines)
                    }.padding(.top, Design.rowSpacing)
                }
                if candidate?.route == .codex, let model = models.first(where: { $0.id == draft.model }), !model.efforts.isEmpty {
                    SettingsFieldRow(title: "Reasoning effort") {
                        Picker("Reasoning effort", selection: Binding(
                            get: { draft.reasoningEffort ?? (model.efforts.contains("medium") ? "medium" : "") },
                            set: { draft.reasoningEffort = $0.isEmpty ? nil : $0 })) {
                            if !model.efforts.contains("medium") { Text("Provider default").tag("") }
                            ForEach(model.efforts, id: \.self) { Text($0.capitalized).tag($0) }
                        }
                    }
                }
                if officialAPI {
                    SettingsFieldRow(title: "Max output tokens") {
                        TextField("Max output tokens", value: Binding(get: { draft.maxOutputTokens ?? 8192 },
                                                                      set: { draft.maxOutputTokens = $0 }), format: .number)
                            .labelsHidden()
                    }
                    if Workspace.evaluationSupportsTemperature(draft.model) {
                        SettingsFieldRow(title: "Temperature") {
                            TextField("Temperature", value: Binding(
                                get: { draft.temperature ?? (draft.role == .generator ? 0.2 : 0) },
                                set: { draft.temperature = $0 }), format: .number)
                                .labelsHidden()
                        }
                    }
                }
                DisclosureGroup("Output schema · V1") {
                    Text(SessionEvaluationDecision.schemaDescription(for: draft.role))
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, Design.rowSpacing)
                }

            }
        }

        private var footer: some View {
            VStack(alignment: .leading, spacing: Design.rowSpacing) {
                if let message {
                    Label(message, systemImage: failed ? "exclamationmark.circle" : "checkmark.circle")
                        .foregroundStyle(failed ? Color.red : .secondary)
                        .textSelection(.enabled)
                }
                HStack(spacing: Design.rowSpacing) {
                    Button("Cancel", role: .cancel, action: close).disabled(busy)
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    Button("Test Profile") { run { try await coordinator.testProfile(draft) } }
                        .disabled(busy || candidate == nil || draft.model.isEmpty)
                    Button("Save") {
                        run {
                            try await coordinator.saveProfile(draft)
                            close()
                            return "Profile saved."
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || candidate == nil || draft.model.isEmpty)
                }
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
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var coordinator: SessionEvaluationCoordinator
    @ObservedObject var workspace: Workspace
    let session: String

    private var selectedTask: Binding<UUID?> {
        let selection = workspace.sessionViewState(for: session).value("evaluation/selection", initial: Optional<UUID>.none)
        return Binding(get: { selection.current }, set: { selection.current = $0 })
    }
    @State private var replacingTask: UUID?
    @State private var preparationScope: SessionEvaluation.SourceScope = .newMessages
    @State private var reviewedProfiles: [SessionEvaluationProfile] = []
    @State private var selectedSources: Set<String> = []
    @State private var reviewedAttachments: [SessionEvaluationAttachment.Review] = []
    @State private var preparationSourcesHeight: CGFloat = 0
    @State private var preparing = false
    @State private var preparationError: (message: String, opensProfiles: Bool)?
    @State private var destinations: [SessionEvaluationRole: EvaluationJudgeTarget] = [:]
    @State private var approval = false
    @State private var reviewedActivation: SessionEvaluation?
    @State private var destinationReview: SessionEvaluationCoordinator.DestinationReview?
    @State private var clarification = ""
    @State private var error: String?
    @State private var feedback = false
    @State private var toast = false
    @State private var editing: SessionEvaluation.Specification?
    @State private var matrixSelection: (task: UUID, latest: Int, version: Int)?
    @State private var inspecting: Inspection?
    @State private var evidenceDocument: EvaluationDocument?
    @State private var exportingEvidence = false
    @State private var preparingEvidence = false
    @State private var evidenceExportError: String?
    @State private var confirmingBudget = false
    @State private var budgetTask: UUID?
    @State private var confirmingReevaluation = false
    @State private var reviewedReevaluation: SessionEvaluation?

    private struct Inspection: Identifiable {
        let id = UUID()
        let task: SessionEvaluation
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
    private var current: SessionEvaluation? { records.first { $0.id == selectedTask.wrappedValue } ?? active }
    private var busy: Bool { coordinator.working.contains(session) }
    private var unassignedSources: [SessionEvaluation.Source] {
        coordinator.availableSources(session, scope: .newMessages)
    }

    var body: some View {
        let displayedResults = current?.attempts.filter { $0.announcesResult == true } ?? []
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
                        taskPicker(value)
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
        }
        .disclosureGroupStyle(Design.disclosure)
        .task(id: session) {
            await workspace.startSessionEvaluation()
            await workspace.restoreCachedHistory(session)
            perform { try await coordinator.reload(session); await coordinator.reconcile(session) }
            await workspace.restoreEvaluationOpeningGoal(session)
        }
        .task(id: displayedResults.map(\.id)) {
            do { try await coordinator.markResultsViewed(displayedResults, session: session) }
            catch { self.error = error.localizedDescription }
        }
        .sheet(isPresented: $preparing) { prepareSheet(scope: preparationScope) }
        .sheet(item: $editing) { EditingSheet(specification: $0) { goal, criteria in
            perform { try await coordinator.edit(session, goal: goal, criteria: criteria) }
        } }
        .sheet(item: $inspecting) { inspection in
            inspectionSheet(inspection)
        }
        .sheet(item: $destinationReview) { review in
            VStack(alignment: .leading, spacing: Design.spacing) {
                VStack(alignment: .leading, spacing: Design.labelSpacing) {
                    Text("Review Evaluation Destinations").font(.title3.weight(.semibold))
                    Text("Approve where future requests will send task instructions and evidence from the session.")
                        .font(.callout).foregroundStyle(.secondary)
                    if let attachments = coordinator.records[session]?.first(where: { $0.id == review.id })?.reviewedAttachments,
                       attachments.contains(where: { $0.digest != nil }) {
                        Text("Future requests include the approved attachments from the source messages.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                ForEach(SessionEvaluationRole.allCases) { role in
                    if let profile = review.profiles.first(where: { $0.role == role }), let target = review.targets[role] {
                        VStack(alignment: .leading, spacing: Design.rowSpacing) {
                            HStack {
                                Text(role.title).font(.headline)
                                Spacer()
                                Text("Version \(profile.version)").font(.caption).foregroundStyle(.secondary)
                            }
                            LabeledContent("Connection", value: target.destination)
                            LabeledContent("Model", value: profile.model)
                        }
                        .font(.callout)
                        .settingsCard()
                    }
                }
                HStack {
                    Button("Cancel", role: .cancel) { destinationReview = nil }
                    Spacer()
                    Button("Approve destinations") {
                        destinationReview = nil
                        perform { try await coordinator.approveDestinations(review, session: session) }
                    }.buttonStyle(.borderedProminent)
                }
            }
            .padding(Design.cardInset)
            .frame(width: Design.sheetWidth)
        }
        .confirmationDialog("Enable automatic feedback?", isPresented: $approval, titleVisibility: .visible) {
            Button("Enable automatic feedback") {
                if let value = reviewedActivation {
                    perform {
                        try await coordinator.enable(session, confirmedTarget: value.evaluatorTarget, task: value.id,
                            profileVersion: value.evaluator.version, specificationVersion: value.reviewedVersion)
                    }
                }
            }
        } message: {
            if let value = reviewedActivation {
                Text("\(value.evaluatorTarget.destination) · \(value.evaluator.model)\n\(value.remainingRequests) of \(value.requestAllowance) model requests and \(value.remainingRepairs) automatic repair rounds remaining. The evaluator receives evidence from the entire session. Feedback continues in this session.")
            }
        }
        .confirmationDialog("Add five model requests?", isPresented: $confirmingBudget, titleVisibility: .visible) {
            Button("Add five requests") {
                if let budgetTask { perform { try await coordinator.renew(session, task: budgetTask) } }
            }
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
        ViewThatFits(in: .horizontal) {
            taskPickerRow(value) { taskMenu(value).fixedSize(horizontal: true, vertical: false) }
            taskPickerRow(value) { taskMenu(value) }
        }
        .frame(maxWidth: Design.taskPickerWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func taskPickerRow<Picker: View>(_ value: SessionEvaluation, @ViewBuilder picker: () -> Picker) -> some View {
        HStack(spacing: Design.spacing) {
            picker()
            if value.needsSpecificationConfirmation, let specification = value.specification {
                Button("Confirm specification") {
                    perform { try await coordinator.review(session, task: value.id, version: specification.version) }
                }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy)
                    .fixedSize()
            }
        }
    }

    private func taskMenu(_ value: SessionEvaluation) -> some View {
        Menu {
            ForEach(records) { task in
                Button {
                    if value.id != task.id {
                        clarification = ""
                        inspecting = nil
                        feedback = false
                        confirmingReevaluation = false
                    }
                    selectedTask.wrappedValue = task.id
                } label: {
                    if value.id == task.id {
                        Label(taskTitle(task) + " · " + task.status, systemImage: "checkmark")
                    } else {
                        Text(taskTitle(task) + " · " + task.status)
                    }
                }
            }
            Divider()
            Button("New Evaluation") { beginPreparing() }
                .disabled(busy || unassignedSources.isEmpty)
            Button("New Full Evaluation") { beginPreparing(scope: .fullSession) }
                .disabled(busy || coordinator.availableSources(session, scope: .fullSession).isEmpty)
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

    private func attachmentOnly(_ value: SessionEvaluation) -> Bool {
        !value.sources.isEmpty && value.sources.allSatisfy {
            $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == "Attachment"
        }
    }

    private func taskTitle(_ value: SessionEvaluation) -> String {
        var title = value.specification?.goal ?? value.sources.first?.text ?? "New task"
        if title.trimmingCharacters(in: .whitespacesAndNewlines) == "Attachment" {
            title = value.sources.first { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) != "Attachment" }?.text
                ?? "Attachment task"
        }
        return title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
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
        let hasCurrentResult = result?.ended != nil && result?.issue == nil
        let verified = hasCurrentResult ? result : value.attempts.last {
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
                    metric(hasCurrentResult || verified == nil ? "Criteria Passed" : "Last Validated", passed.map { "\($0) / \(required)" } ?? "—")
                    metric("Attempts", "\(value.automaticAttempts) / \(SessionEvaluation.attemptLimit)")
                    metric("Repair Rounds", "\(value.repairRounds) / \(SessionEvaluation.repairLimit)")
                }
            }
            .padding(Design.rowInset)
            .background((value.completed ? verdictColor(.pass) : Theme.accent).opacity(Design.emphasisOpacity),
                        in: RoundedRectangle(cornerRadius: Design.rowRadius))
            if let issue = value.specificationRetry?.request.specificationRejection ?? value.issue {
                Label(issue, systemImage: "exclamationmark.circle").font(.caption)
            }
            if let issue = result?.issue, issue != value.issue {
                Label(issue, systemImage: "exclamationmark.circle").font(.caption)
                    .foregroundStyle(verdictColor(.unknown))
            }
            if let warning = result?.specificationWarning, warning != result?.issue, warning != value.issue {
                Label(warning, systemImage: "exclamationmark.circle").font(.caption)
                    .foregroundStyle(verdictColor(.unknown))
            }
        }
    }

    private func resources(_ value: SessionEvaluation, dockFooter: Bool = false) -> some View {
        let disclosure = workspace.sessionViewState(for: session).disclosure("evaluation/resources")
        let showUsage = disclosure.wrappedValue
        let tokens = value.invocations.compactMap { invocation -> (role: SessionEvaluationRole, count: Int)? in
            guard let input = invocation.inputTokens, let output = invocation.outputTokens else { return nil }
            let (total, overflow) = input.addingReportingOverflow(output)
            return overflow ? nil : (invocation.role, total)
        }
        let durations = value.invocations.compactMap { entry in entry.ended?.timeIntervalSince(entry.started) }
        let cost = evaluatorCost(value.invocations)
        let duration = durations.isEmpty ? "Duration unavailable" : seconds(durations.reduce(0, +))
            + (durations.count == value.invocations.count ? "" : " (partial)")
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
        let used = value.usedRequestCount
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
        let retry = value.specificationRetry?.request.id
        return VStack(alignment: .leading, spacing: 0) {
            if value.invocations.isEmpty && repairTurns.isEmpty {
                Text("No requests yet").foregroundStyle(.secondary)
                    .padding(Design.rowInset)
            } else {
                resourceColumns {
                    Text("Request")
                } status: {
                    Text("Status")
                } usage: {
                    Text("Tokens")
                } duration: {
                    Text("Duration")
                }
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
                .padding(Design.rowInset)
                .background(.primary.opacity(Design.alternateRowOpacity))
                ForEach(value.invocations) { call in
                    Divider()
                    requestRow(call, value: value, canRetry: call.id == retry)
                }
                if !repairTurns.isEmpty {
                    Divider()
                    let durations = repairTurns.compactMap(\.executionDuration)
                    resourceColumns {
                        resourceRequest("Repair execution", detail: "Original session")
                    } status: {
                        Label("Recorded", systemImage: "doc.text").foregroundStyle(.secondary)
                    } usage: {
                        VStack(alignment: .trailing, spacing: Design.labelSpacing) {
                            Text(reported(repairTurns.compactMap(\.executionTokens), count: repairTurns.count))
                            let costs = repairTurns.filter { $0.executionCostEstimated != nil }.compactMap(\.executionCost)
                            let suffix = costs.count == repairTurns.count ? "" : " (partial)"
                            let kind = repairTurns.contains { $0.executionCostEstimated == true } ? "estimated" : "reported"
                            Text(costs.isEmpty ? "Cost unavailable" : usd(costs.reduce(0, +)) + " " + kind + suffix)
                                .foregroundStyle(.secondary)
                        }.monospacedDigit()
                    } duration: {
                        Text(durations.isEmpty ? "—" : seconds(durations.reduce(0, +))).monospacedDigit()
                    }
                    .padding(Design.rowInset)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(Design.cardOpacity))
        .clipShape(RoundedRectangle(cornerRadius: Design.rowRadius))
        .overlay(RoundedRectangle(cornerRadius: Design.rowRadius).strokeBorder(.quaternary).allowsHitTesting(false))
    }

    private func resourceColumns<Request: View, Status: View, Usage: View, Duration: View>(
        @ViewBuilder request: () -> Request, @ViewBuilder status: () -> Status,
        @ViewBuilder usage: () -> Usage, @ViewBuilder duration: () -> Duration
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Design.rowSpacing) {
            request().frame(maxWidth: .infinity, alignment: .leading)
            status().frame(width: Design.attemptMinimumWidth, alignment: .leading)
            usage().frame(width: Design.attemptMinimumWidth + Design.rowSpacing, alignment: .trailing)
            duration().frame(width: Design.rowHeight * 2, alignment: .trailing)
        }
    }

    private func resourceRequest(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: Design.labelSpacing) {
            Text(title).fontWeight(.semibold)
            Text(detail).foregroundStyle(.secondary).lineLimit(2).help(detail)
        }
    }

    private func requestRow(_ call: SessionEvaluation.Invocation, value: SessionEvaluation, canRetry: Bool) -> some View {
        let running = !value.archived && isRunning(call)
        let rejection = call.specificationRejection
        let status = requestStatus(call, running: running, rejection: rejection)
        return VStack(alignment: .leading, spacing: Design.rowSpacing) {
            resourceColumns {
                resourceRequest(call.role.title, detail: requestConnection(call) + " · " + (call.servedModel ?? call.model))
            } status: {
                Label(status.title, systemImage: status.icon).foregroundStyle(status.tint)
            } usage: {
                VStack(alignment: .trailing, spacing: Design.labelSpacing) {
                    if let input = call.inputTokens { Text("\(input.formatted()) in") }
                    if let output = call.outputTokens { Text("\(output.formatted()) out") }
                    if call.inputTokens == nil && call.outputTokens == nil { Text("—").foregroundStyle(.secondary) }
                    if call.cost != nil { Text(evaluatorCost([call])).foregroundStyle(.secondary) }
                }.monospacedDigit()
            } duration: {
                Group {
                    if running { Text(call.started, style: .timer) }
                    else if let end = call.ended { Text(seconds(end.timeIntervalSince(call.started))) }
                    else { Text("—") }
                }.monospacedDigit()
            }
            if let issue = rejection ?? call.issue {
                HStack(alignment: .firstTextBaseline, spacing: Design.rowSpacing) {
                    Text(issue).foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if canRetry {
                        Button {
                            perform { try await coordinator.retrySpecification(session, task: value.id, request: call.id) }
                        } label: {
                            Label("Retry", systemImage: "arrow.clockwise").fontWeight(.semibold)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(busy || value.remainingRequests == 0 ? Color.secondary : Design.requestTint)
                        .sessionControlHover()
                        .fixedSize()
                        .disabled(busy || value.remainingRequests == 0)
                        .accessibilityLabel("Retry specification request")
                    }
                }
            }
            if rejection != nil, let draft = call.output {
                DisclosureGroup("Rejected draft") {
                    Text(draft).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Design.rowInset)
        .background(call.requestTimedOut ? verdictColor(.unknown).opacity(Design.alternateRowOpacity) : .clear)
    }

    private func requestStatus(_ call: SessionEvaluation.Invocation, running: Bool,
                               rejection: String?) -> (title: String, icon: String, tint: Color) {
        if running { return ("Running", "hourglass", Design.requestTint) }
        if rejection != nil { return ("Specification rejected", "xmark.circle", verdictColor(.fail)) }
        if call.requestTimedOut { return ("Timed out", "clock", verdictColor(.unknown)) }
        if call.issue?.localizedCaseInsensitiveContains("timed out") == true {
            return ("Timed out", "clock", verdictColor(.unknown))
        }
        if call.issue != nil {
            return ("Failed", "xmark.circle", verdictColor(.fail))
        }
        if call.ended == nil { return ("Interrupted", "exclamationmark.circle", verdictColor(.unknown)) }
        return ("Completed", "checkmark", verdictColor(.pass))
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
            let question = !value.archived && value.reviewedVersion != value.specification?.version
                ? value.specification?.question : nil
            if let question { clarificationCard(question, value: value) }
            intentSection("Original Intent", icon: "text.bubble", key: "intent", remembersExpansion: true) {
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
                        if source.parts?.contains(where: { $0.type != "text" }) == true {
                            Text("Attachment contents omitted").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if let references = value.referenceSources, !references.isEmpty {
                intentSection("Reference Context", icon: "link", key: "references", count: references.count) {
                    ForEach(references) { reference in
                        Button { openEvidence(reference.id) } label: {
                            Text(reference.text).font(.callout).lineLimit(Design.sourcePreviewLines)
                        }.buttonStyle(.plain).sessionControlHover()
                    }
                }
            }
            if let specification = value.specification {
                intentSection("Interpreted Goal", icon: "scope", key: "goal", remembersExpansion: true) {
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
                                Text("Model judgment")
                                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                detailField("Evidence", criterion.evidence)
                                detailField("Decision rule", criterion.judgment)
                                if let pass = criterion.passCondition { detailField("Pass", pass) }
                                if let fail = criterion.failCondition { detailField("Fail", fail) }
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
                                              remembersExpansion: Bool = false,
                                              @ViewBuilder content: @escaping () -> Content) -> some View {
        DisclosureGroup(isExpanded: workspace.sessionViewState(for: session)
            .disclosure("evaluation/" + key, initiallyExpanded: !remembersExpansion,
                        preferenceKey: remembersExpansion ? "sessionEvaluation.disclosure.\(key).\(session)" : nil)) {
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

    private func clarificationCard(_ question: String, value: SessionEvaluation) -> some View {
        VStack(alignment: .leading, spacing: Design.rowSpacing) {
            Label(value.needsSpecificationConfirmation ? "Optional clarification" : "Clarification needed",
                  systemImage: "pause.circle.fill")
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
        if let specification = value.specification, value.reviewedVersion == specification.version,
           specification.question == nil, !value.completed, !value.automaticStopped, !value.autoFeedback {
            let controlsAvailable = workspace.sessionControlsAvailable(for: session)
            Button("Enable automatic feedback") {
                reviewedActivation = value
                approval = true
            }.disabled(busy || value.destinationReviewRequired == true || !controlsAvailable)
            if !controlsAvailable, let blocker = workspace.evaluationFeedbackBlocker(session, origin: value.origin) {
                Text(blocker).font(.caption).foregroundStyle(.secondary)
            }
        } else if value.specification == nil && value.issue != nil {
            if value.invocations.isEmpty {
                LabeledContent("Specification Generator", value: "\(value.generatorTarget.destination) · \(value.generator.model)")
                LabeledContent("Evaluator", value: "\(value.evaluatorTarget.destination) · \(value.evaluator.model)")
                LabeledContent("Model request allowance", value: "\(value.requestAllowance)")
                Button("Generate Specification") { perform { try await coordinator.generateAgain(session, clarification: nil) } }
                    .disabled(busy || value.remainingRequests == 0 || value.destinationReviewRequired == true)
            } else if let request = value.specificationRetry?.request, request.specificationRejection != nil {
                Button("Retry specification") {
                    perform { try await coordinator.retrySpecification(session, task: value.id, request: request.id) }
                }
                .disabled(busy || value.remainingRequests == 0)
            } else if value.specificationRetry == nil {
                Button("Retry specification") { perform { try await coordinator.generateAgain(session, clarification: nil) } }
                    .disabled(busy || value.remainingRequests == 0 || value.destinationReviewRequired == true)
            }
        }
    }

    private func center(_ value: SessionEvaluation) -> some View {
        VStack(spacing: Design.spacing) {
            evaluationMatrix(value)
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

    private func evaluationMatrix(_ value: SessionEvaluation) -> some View {
        let latest = value.specification
        let selected = matrixSelection.flatMap { selection -> SessionEvaluation.Specification? in
            guard selection.task == value.id, selection.latest == latest?.version else { return nil }
            return value.specifications.first { $0.version == selection.version }
        } ?? latest
        return panel(header: {
            HStack(spacing: Design.spacing) {
                Text("Evaluation Matrix").font(.headline).accessibilityAddTraits(.isHeader)
                if let selected, let latest {
                    Picker("Specification version", selection: Binding(
                        get: { selected.version },
                        set: { matrixSelection = (value.id, latest.version, $0) }
                    )) {
                        ForEach(value.specifications.reversed()) { version in
                            Text("Specification \(version.version)").tag(version.version)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }
            }
        }) {
            if let selected {
                matrix(value, version: selected)
            } else {
                Text("Waiting for a specification").foregroundStyle(.secondary)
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
                                    let result = attempt.results.first { $0.criterion == criterion.id }
                                    let verdict = result?.verdict ?? .pending
                                    let unvalidated = result == nil && attempt.ended != nil && attempt.issue != nil
                                    Button { inspecting = .init(task: value, attempt: attempt, criterion: criterion.id) } label: {
                                        Group {
                                            if unvalidated {
                                                Text("Unvalidated").font(.caption).foregroundStyle(.secondary)
                                            } else {
                                                verdictLabel(verdict, subduedPass: !current)
                                            }
                                        }
                                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                                            .contentShape(Rectangle())
                                    }.buttonStyle(.plain).frame(height: rowHeight)
                                        .accessibilityLabel("\(criterion.assertion) \(unvalidated ? "Unvalidated" : verdict.title), attempt \(index)")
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
                    inspecting = .init(task: value, attempt: attempt, criterion: nil)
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
        let latestAttempt = value.latestAttempt
        let pendingLabel = latestAttempt?.ended != nil && latestAttempt?.issue != nil ? "Unvalidated" : "Pending"
        let statuses = Dictionary(grouping: criteria) { criterion in
            latestAttempt?.results.first(where: { $0.criterion == criterion.id })?.verdict ?? .pending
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
                                SectorMark(angle: .value(verdict == .pending ? pendingLabel : verdict.title, count), innerRadius: .ratio(Design.chartRingShare))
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
                                Text(verdict == .pending ? pendingLabel : verdict.title)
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
                if let attempt = value.latestAttempt { inspecting = .init(task: value, attempt: attempt, criterion: nil) }
            } label: {
                actionLabel("View Evidence & Logs", systemImage: "doc.text.magnifyingglass")
            }.buttonStyle(.bordered).disabled(value.latestAttempt == nil)
            Button {
                reviewedReevaluation = value
                confirmingReevaluation = true
            } label: {
                actionLabel("Re-evaluate", systemImage: "arrow.clockwise")
            }
            .disabled(busy || !value.canReEvaluate)
            .confirmationDialog("Re-evaluate this task?", isPresented: $confirmingReevaluation, titleVisibility: .visible) {
                Button("Re-evaluate") {
                    if let reviewed = reviewedReevaluation {
                        perform { try await coordinator.reEvaluate(session, task: reviewed.id, reviewed: reviewed) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if let reviewed = reviewedReevaluation {
                    Text("This sends evidence from the entire session to \(reviewed.evaluatorTarget.destination) · \(reviewed.evaluator.model) and uses 1 of \(reviewed.remainingRequests) remaining model requests. No automatic repair will run.")
                }
            }
            Button { editing = value.specification } label: {
                actionLabel("Edit Success Criteria", systemImage: "pencil")
            }.disabled(value.archived || value.completed || busy || value.specification?.question != nil || value.specification == nil)
            Button {
                perform { try await coordinator.pause(session, paused: !value.paused) }
            } label: {
                actionLabel(value.paused ? "Resume Auto-loop" : "Pause Auto-loop", systemImage: value.paused ? "play" : "pause")
            }.disabled(value.archived || !value.autoFeedback || value.completed || value.automaticStopped ||
                       (value.paused && !value.canResume))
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
            if value.destinationReviewRequired == true || coordinator.profiles.contains(where: { profile in
                let pinned = profile.role == .generator ? value.generator : value.evaluator
                return profile.version != pinned.version
            }) {
                Button {
                    perform { destinationReview = try await coordinator.destinationReview(for: value.id) }
                } label: {
                    actionLabel("Review Destinations", systemImage: "network")
                }.disabled(busy)
            }
            if value.remainingRequests == 0 {
                Button {
                    budgetTask = value.id
                    confirmingBudget = true
                } label: {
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

    func prepareSheet(selection previewSelection: Set<String>? = nil,
                      attachments previewAttachments: [SessionEvaluationAttachment.Review]? = nil,
                      destinations previewDestinations: [SessionEvaluationRole: EvaluationJudgeTarget]? = nil,
                      scope: SessionEvaluation.SourceScope = .newMessages) -> some View {
        let sources = workspace.evaluationSources(session)
        let owners = scope == .fullSession ? [:] : coordinator.sourceOwners(session)
        let sourceIDs = Set(sources.filter { owners[$0.id] == nil }.map(\.id))
        let selection = (previewSelection ?? selectedSources).intersection(sourceIDs)
        let reviewedAttachments = previewAttachments ?? self.reviewedAttachments
        let destinations = previewDestinations ?? self.destinations
        let references = coordinator.referenceSources(session, selected: selection, scope: scope)
        let attachmentReferences = SessionEvaluationAttachment.references(
            sources.filter { selection.contains($0.id) }, cwd: workspace.sessions[session]?.cwd)
        let attachmentsReady = attachmentReferences == reviewedAttachments.map(\.reference)
        let attachmentsBySource = attachmentsReady ? Dictionary(grouping: reviewedAttachments, by: \.reference.sourceID) : [:]
        let sourceListMaximum = Design.sheetHeight * (attachmentReferences.isEmpty ? Design.matrixShare : 1)
        let initialSourceHeight = Design.sourceRowHeight * CGFloat(sources.count) +
            Design.rowHeight * CGFloat(attachmentReferences.count)
        return VStack(alignment: .leading, spacing: Design.spacing) {
            Text("Prepare specification").font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: Design.rowSpacing) {
                HStack(spacing: Design.rowSpacing) {
                    Text("Source messages").font(.headline)
                    Text("\(selection.count) of \(sourceIDs.count) selected")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Select All") { selectedSources = sourceIDs }
                        .disabled(sourceIDs.isEmpty || selection == sourceIDs)
                    Button("Deselect All") { selectedSources = [] }
                        .disabled(selection.isEmpty)
                }
                if sources.isEmpty {
                    let message: LocalizedStringKey = scope == .fullSession ? "No source messages in this session."
                        : "No unassigned source messages in this session."
                    Text(message).font(.callout).foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Design.rowSpacing) {
                            ForEach(sources) { source in
                                prepareSourceRow(source, owner: owners[source.id], selected: selection.contains(source.id),
                                                 attachments: attachmentsBySource[source.id] ?? [], destinations: destinations)
                            }
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { preparationSourcesHeight = $0 }
                    }
                    .frame(height: min(sourceListMaximum,
                                       preparationSourcesHeight > 0 ? preparationSourcesHeight : initialSourceHeight))
                }
            }
            Divider()
            preparationDestinations(destinations, scope: scope)
            if let prior = records.first(where: { $0.id == replacingTask }) {
                Text("Generating this evaluation archives “\(taskTitle(prior))” and stops its automatic workflow.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !references.isEmpty {
                DisclosureGroup("Reference context (\(references.count) previously assigned messages)") {
                    ForEach(references) { Text($0.text).font(.callout).textSelection(.enabled) }
                }.font(.caption)
            }
            HStack {
                Button("Cancel", role: .cancel) { preparing = false }
                Spacer()
                if !attachmentsReady {
                    ProgressView("Checking attachments…").controlSize(.small)
                }
                Button("Generate Specification") {
                    let approved = destinations
                    let attachments = reviewedAttachments
                    preparing = false
                    let previous = replacingTask
                    let profiles = reviewedProfiles
                    let selectedBeforeSubmit = selectedTask.wrappedValue
                    perform {
                        try await coordinator.prepare(session: session, sourceIDs: selection, approved: approved,
                                                      replacing: previous, reviewedProfiles: profiles,
                                                      reviewedReferenceIDs: Set(references.map(\.id)),
                                                      reviewedAttachments: attachments, scope: scope)
                        if selectedTask.wrappedValue == selectedBeforeSubmit { selectedTask.wrappedValue = nil }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(destinations.count != SessionEvaluationRole.allCases.count || selection.isEmpty || busy || !attachmentsReady)
            }
        }.padding(Design.pageInset).frame(width: Design.sheetWidth)
            .task(id: attachmentReferences.map(\.id)) {
                guard previewAttachments == nil else { return }
                let reviewed = await SessionEvaluationAttachment.review(attachmentReferences)
                if !Task.isCancelled { self.reviewedAttachments = reviewed }
            }
            .task {
                guard previewDestinations == nil else { return }
                do {
                    let profiles = coordinator.profiles
                    let resolved = try await coordinator.destinations()
                    try Task.checkCancellation()
                    reviewedProfiles = profiles
                    self.destinations = resolved
                } catch {
                    guard !Task.isCancelled else { return }
                    let opensProfiles = (error as? SessionEvaluationError) == .invalidProfile
                    preparationError = (error.localizedDescription, opensProfiles)
                }
            }
    }

    private func prepareSourceRow(_ source: SessionEvaluation.Source, owner: SessionEvaluation?, selected: Bool,
                                  attachments: [SessionEvaluationAttachment.Review],
                                  destinations: [SessionEvaluationRole: EvaluationJudgeTarget]) -> some View {
        VStack(alignment: .leading, spacing: Design.labelSpacing) {
            Toggle(isOn: Binding(get: { selected }, set: { selected in
                if selected { selectedSources.insert(source.id) } else { selectedSources.remove(source.id) }
            })) {
                Text(source.text)
                    .font(.callout)
                    .lineLimit(Design.sourcePreviewLines)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.checkbox)
            .disabled(owner != nil)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let owner {
                Text("Assigned to \(taskTitle(owner))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("Full message") {
                Text(source.text).font(.callout).foregroundStyle(.primary).textSelection(.enabled)
            }
            .font(.caption).foregroundStyle(.secondary)
            ForEach(attachments) { attachment in
                preparationAttachmentRow(attachment, destinations: destinations)
            }
        }
        .padding(Design.rowInset)
        .background(.quaternary.opacity(Design.cardOpacity), in: RoundedRectangle(cornerRadius: Design.rowRadius))
    }

    static func preparationAttachmentStatus(_ attachment: SessionEvaluationAttachment.Review,
                                           destinations: [SessionEvaluationRole: EvaluationJudgeTarget]) -> String {
        if let limitation = attachment.limitation { return limitation }
        guard destinations.count == SessionEvaluationRole.allCases.count else { return "Checking destinations…" }
        let roles = SessionEvaluationRole.allCases.filter { attachment.reference.supported(by: destinations[$0]) }
        switch roles.count {
        case 2: return "Shared with both agents"
        case 1: return "Shared with " + roles[0].title
        default: return "Image input unsupported · excluded"
        }
    }

    func preparationAttachmentRow(_ attachment: SessionEvaluationAttachment.Review,
                                  destinations: [SessionEvaluationRole: EvaluationJudgeTarget]) -> some View {
        HStack(spacing: Design.rowSpacing) {
            Label(attachment.reference.name, systemImage: attachment.reference.isImage ? "photo" : "doc")
                .lineLimit(1).truncationMode(.middle)
                .help(attachment.reference.unavailableLabel == nil ? attachment.reference.path : attachment.reference.name)
            Spacer(minLength: Design.labelSpacing)
            Text(Self.preparationAttachmentStatus(attachment, destinations: destinations))
                .foregroundStyle(attachment.limitation == nil ? Color.secondary : Color.orange)
                .fixedSize(horizontal: true, vertical: false)
        }
        .font(.caption)
        .padding(Design.labelSpacing)
        .background(.background.opacity(Design.cardOpacity), in: RoundedRectangle(cornerRadius: Design.rowRadius))
    }

    private func preparationDestinations(_ destinations: [SessionEvaluationRole: EvaluationJudgeTarget],
                                         scope: SessionEvaluation.SourceScope) -> some View {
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
            let message: LocalizedStringKey = scope == .fullSession
                ? "Selected messages define the task. The generator can read assistant replies and command exit results from the selected turns and their preceding turns. The evaluator receives evidence from the entire session."
                : "Selected messages define the task. The generator receives any listed reference messages, plus assistant replies and command exit results from the selected turns and their preceding turns. The evaluator receives evidence from the entire session."
            Text(message)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
    }

    private func inspectionSheet(_ inspection: Inspection) -> some View {
        let results = inspection.attempt.results.filter { inspection.criterion == nil || $0.criterion == inspection.criterion }
        let ids = Set(results.flatMap(\.evidence))
        let evidence = inspection.attempt.evidence.filter { inspection.criterion == nil || ids.contains($0.id) }
        let criteria = inspection.task.specifications.first { $0.version == inspection.attempt.version }?.criteria ?? []
        let index = inspection.task.attempts.firstIndex { $0.id == inspection.attempt.id }.map { $0 + 1 }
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
                    if let warning = inspection.attempt.specificationWarning, warning != inspection.attempt.issue {
                        Label(warning, systemImage: "exclamationmark.circle").font(.callout)
                            .foregroundStyle(verdictColor(.unknown)).textSelection(.enabled)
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
                                    let source = record.sourceActivity ?? activityID(record.id)
                                    if workspace.workflowActivity(source) != nil {
                                        Button("Open in Workflow") { inspecting = nil; openEvidence(source) }
                                    }
                                } label: { Text(record.title).font(.callout) }
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if let evidenceExportError {
                Text(evidenceExportError).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Download Evidence & Logs") { downloadEvidence(inspection) }
                    .disabled(inspection.attempt.ended == nil || preparingEvidence || exportingEvidence)
                Button("Done") { inspecting = nil }.keyboardShortcut(.cancelAction)
            }
        }.padding(Design.pageInset).frame(width: Design.sheetWidth, height: Design.sheetHeight)
            .fileExporter(isPresented: $exportingEvidence, document: evidenceDocument, contentType: .json,
                          defaultFilename: "evaluation-evidence-" + inspection.attempt.id.uuidString.lowercased()) { result in
                evidenceDocument = nil
                if case let .failure(failure) = result, (failure as? CocoaError)?.code != .userCancelled {
                    evidenceExportError = "Couldn’t save Evidence & Logs. " + failure.localizedDescription
                }
            }
            .onDisappear {
                evidenceDocument = nil
                evidenceExportError = nil
                preparingEvidence = false
            }
    }

    private func downloadEvidence(_ inspection: Inspection) {
        evidenceExportError = nil
        preparingEvidence = true
        Task {
            do {
                let data = try await coordinator.evidenceExport(for: inspection.task, attemptID: inspection.attempt.id)
                guard inspecting?.id == inspection.id else { return }
                evidenceDocument = EvaluationDocument(data: data, contentType: .json)
                exportingEvidence = true
            } catch {
                guard inspecting?.id == inspection.id else { return }
                evidenceExportError = "Couldn’t prepare Evidence & Logs. " + error.localizedDescription
            }
            preparingEvidence = false
        }
    }

    private func activityID(_ evidence: String) -> String {
        evidence.components(separatedBy: "#change-").first ?? evidence
    }

    private func openEvidence(_ id: String) {
        if let activity = workspace.workflowActivity(id) { workspace.revealWorkflowActivity(activity) }
    }

    private func beginPreparing(scope: SessionEvaluation.SourceScope = .newMessages) {
        perform {
            await workspace.restoreEvaluationOpeningGoal(session)
            showSourceReview(scope: scope)
        }
    }

    private func showSourceReview(scope: SessionEvaluation.SourceScope) {
        destinations = [:]
        preparationScope = scope
        let sources = coordinator.availableSources(session, scope: scope)
        selectedSources = scope == .fullSession || active == nil ? Set(sources.map(\.id)) : Set(sources.suffix(1).map(\.id))
        replacingTask = active?.id
        reviewedProfiles = []
        reviewedAttachments = []
        preparationSourcesHeight = 0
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
        panel(fillsHeight: fillsHeight, header: {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
        }, content: content)
    }

    private func panel<Header: View, Content: View>(fillsHeight: Bool = false,
        @ViewBuilder header: () -> Header, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Design.rowSpacing) {
            header()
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
