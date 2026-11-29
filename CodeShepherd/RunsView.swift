import SwiftUI
import UniformTypeIdentifiers

struct RunsView: View {
    private typealias Design = Theme.Runs

    enum Tab: String, CaseIterable, Identifiable {
        case templates = "Templates", schedules = "Schedules", runs = "Run History", evals = "Evals"
        var id: Self { self }

        var icon: String {
            switch self {
            case .templates: "doc.text"
            case .schedules: "calendar"
            case .runs: "clock.arrow.circlepath"
            case .evals: "checkmark.seal"
            }
        }
    }

    @ObservedObject var operations: OperationsCoordinator
    @ObservedObject var workspace: Workspace
    @Binding var tab: Tab
    @Binding var selected: UUID?
    @Binding var evaluationSection: EvaluationSection
    var evaluationOnly = false
    var openLaunchProfiles: (() -> Void)?
    var navigate: ((Tab, UUID) -> Void)?
    @State private var editor: Editor?
    @State private var working = false
    @State private var promotedCase: EvaluationDataset.Example?
    @State private var openedDataset: EvaluationRevisionKey?

    enum EvaluationSection: String, CaseIterable, Identifiable {
        case checks = "Checks", datasets = "Datasets", graders = "Graders", scores = "Scores"
        case traceExtractor = "Trace Extractor", experiments = "Experiments"
        var id: Self { self }

        var icon: String {
            switch self {
            case .checks: "checkmark.seal"
            case .datasets: "tray.full"
            case .graders: "list.bullet.clipboard"
            case .scores: "chart.bar"
            case .traceExtractor: "doc.text.magnifyingglass"
            case .experiments: "flask"
            }
        }
    }

    private enum Editor: Equatable {
        case template(RunTemplate)
        case schedule(RunTemplate, daily: Bool)
        case eval(OperationRun, RunResponse, RunEval?)
    }

    private var templatesAreEmpty: Bool {
        !evaluationOnly && tab == .templates && operations.records.templates.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Design.rowSpacing) {
                Text(evaluationOnly ? evaluationSection.rawValue : tab.rawValue)
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if !evaluationOnly, tab == .templates {
                    HStack(spacing: Design.rowSpacing) {
                        if let openLaunchProfiles {
                            Button("Launch Profiles…", systemImage: "slider.horizontal.3", action: openLaunchProfiles)
                        }
                        Button("New Template", systemImage: "plus", action: newTemplate)
                            .buttonStyle(PrimaryButtonStyle())
                            .disabled(working || editor != nil)
                    }
                }
            }
            .padding(.horizontal, Theme.Subtab.horizontalInset)
            .padding(.vertical, Theme.Insight.rowSpacing)
            Divider()
            if evaluationOnly, evaluationSection == .scores {
                EvaluationScoresView(telemetry: workspace.telemetry, openTrace: workspace.openTrace)
            } else if evaluationOnly, evaluationSection == .traceExtractor {
                TraceExtractorView(telemetry: workspace.telemetry, operations: operations, openTrace: workspace.openTrace) { dataset in
                    openedDataset = dataset.revisionKey
                    evaluationSection = .datasets
                }
            } else if evaluationOnly, evaluationSection == .experiments {
                EvaluationExperimentsView(operations: operations, workspace: workspace)
            } else if evaluationOnly, evaluationSection != .checks {
                EvaluationLibraryView(operations: operations, gradersOnly: evaluationSection == .graders,
                                      promotedCase: $promotedCase, initialDataset: openedDataset)
            } else if evaluationOnly, operations.records.evals.isEmpty {
                ContentUnavailableView {
                    Label("No saved checks", systemImage: "checkmark.seal")
                } description: {
                    Text("Create a check from a response in Run History.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if templatesAreEmpty {
                if editor == nil {
                    ContentUnavailableView {
                        Label("No run templates", systemImage: "doc.text")
                    } description: {
                        Text("Save a prompt and project folder to run on demand or on a schedule.")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    detailPane
                }
            } else if tab == .schedules, operations.records.schedules.isEmpty {
                ContentUnavailableView {
                    Label("No schedules", systemImage: "calendar")
                } description: {
                    Text("Open a run template to schedule it once or daily.")
                } actions: {
                    Button("Open Templates") {
                        selected = nil
                        tab = .templates
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if tab == .runs, operations.records.runs.isEmpty {
                ContentUnavailableView {
                    Label("No runs yet", systemImage: "clock.arrow.circlepath")
                } description: {
                    Text("Completed and in-progress runs appear here.")
                } actions: {
                    Button("Open Templates") {
                        selected = nil
                        tab = .templates
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    recordsList
                        .frame(minWidth: Design.listMinimumWidth, idealWidth: Design.listIdealWidth,
                               maxWidth: Design.listMaximumWidth, maxHeight: .infinity)
                    detailPane.frame(minWidth: Design.detailMinimumWidth)
                }
            }
        }
        .onChange(of: selected) { _, _ in
            if evaluationOnly { evaluationSection = .checks }
        }
        .onChange(of: tab) { _, _ in editor = nil }
        .task { await showErrors { try await operations.reload() } }
        .alert("Runs", isPresented: Binding(get: { operations.error != nil }, set: {
            if !$0 { operations.error = nil }
        })) {
            Button("OK") { operations.error = nil }
        } message: {
            Text(operations.error ?? "")
        }
    }

    private var detailPane: some View {
        ScrollView {
            detail
                .frame(maxWidth: Design.detailMaximumWidth, alignment: .topLeading)
                .padding(Design.contentInset)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func newTemplate() {
        selected = nil
        editor = .template(RunTemplate(id: UUID(), version: 0, name: "", directory: "", prompt: ""))
    }

    private var recordsList: some View {
        VStack(spacing: 0) {
            List(selection: $selected) {
                switch tab {
                case .templates:
                    ForEach(operations.records.templates) { template in
                        row(template.name, detail: "Version \(template.version)", icon: "doc.text").tag(template.id)
                    }
                case .schedules:
                    ForEach(operations.records.schedules) { schedule in
                        row(schedule.destination.name, detail: schedule.state.title, icon: "calendar").tag(schedule.id)
                    }
                case .runs:
                    ForEach(operations.records.runs) { run in
                        row(run.template.name, detail: run.state.title, icon: "play.circle").tag(run.id)
                    }
                case .evals:
                    ForEach(operations.records.evals) { eval in
                        let name = operations.records.runs.first { $0.id == eval.runID }?.template.name ?? "Eval"
                        row(name, detail: "\(eval.check.title) · Version \(eval.version)", icon: "checkmark.seal").tag(eval.id)
                    }
                }
            }
            .listStyle(.inset)
            .accessibilityLabel(tab.rawValue)
        }
        .onChange(of: selected) { _, value in
            // Selecting another list row closes the previous draft.
            if value != nil { editor = nil }
        }
        .disabled(working)
    }

    private func row(_ title: String, detail: String, icon: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: Design.rowSpacing) {
                Text(title).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        } icon: { Image(systemName: icon).foregroundStyle(.secondary) }
        .padding(.vertical, Design.rowSpacing)
    }

    @ViewBuilder
    private var detail: some View {
        if let editor {
            switch editor {
            case .template(let draft):
                TemplateEditor(draft: draft, operations: operations, working: working, cancel: cancelEditor) { value in
                    perform {
                        let saved = try await operations.saveTemplate(value)
                        cancelEditor()
                        selected = saved.id
                    }
                }
                .id(draft.id)
            case let .schedule(template, daily):
                ScheduleEditor(destination: .template(template), daily: daily, working: working, cancel: cancelEditor) { rule, first in
                    perform {
                        let saved = try await operations.schedule(template, rule: rule, first: first)
                        show(.schedules, id: saved.id)
                    }
                }
            case let .eval(run, response, revision):
                EvalEditor(response: response, revision: revision, working: working, cancel: cancelEditor) { check, expected in
                    perform {
                        let saved = try await operations.saveEval(run: run, response: response, check: check,
                                                                 expected: expected, revision: revision)
                        show(.evals, id: saved.id)
                    }
                }
            }
        } else {
            switch tab {
            case .templates:
                if let template = operations.records.templates.first(where: { $0.id == selected }) {
                    templateDetail(template)
                } else { empty("Select a template", icon: "doc.text") }
            case .schedules:
                if let schedule = operations.records.schedules.first(where: { $0.id == selected }) {
                    scheduleDetail(schedule)
                } else { empty("Select a schedule", icon: "calendar") }
            case .runs:
                if let run = operations.records.runs.first(where: { $0.id == selected }) {
                    RunDetail(run: run, operations: operations, workspace: workspace) { response in
                        editor = .eval(run, response, nil)
                    }
                    .id(run.id)
                } else { empty("Select a run", icon: "play.circle") }
            case .evals:
                if let eval = operations.records.evals.first(where: { $0.id == selected }) {
                    evalDetail(eval)
                } else { empty("Select an eval", icon: "checkmark.seal") }
            }
        }
    }

    private func templateDetail(_ template: RunTemplate) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(template.name).font(.title2.bold())
            LabeledContent("Version", value: template.version.formatted())
            LabeledContent("Project folder", value: template.directory).textSelection(.enabled)
            if let profile = template.profile { LabeledContent("Launch profile", value: profile.versionLabel) }
            Text("Prompt").font(.headline)
            Text(template.prompt).textSelection(.enabled)
            HStack {
                Button("Run Now", systemImage: "play.fill") {
                    perform {
                        let run = try await operations.runNow(template)
                        show(.runs, id: run.id)
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                Menu("Schedule") {
                    Button("Run Once") { editor = .schedule(template, daily: false) }
                    Button("Run Daily") { editor = .schedule(template, daily: true) }
                }
                .fixedSize()
                Button("Edit Template") { editor = .template(template) }
            }
            .disabled(working)
        }
    }

    private func scheduleDetail(_ schedule: RunSchedule) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(schedule.destination.name).font(.title2.bold())
            LabeledContent(schedule.destination.title + " Version", value: schedule.destination.version.formatted())
            LabeledContent("Status", value: schedule.state.title)
            switch schedule.rule {
            case .once:
                LabeledContent("Repeat", value: "Once")
            case let .daily(hour, minute, zone):
                LabeledContent("Repeat", value: "Daily at \(String(format: "%02d:%02d", hour, minute))")
                LabeledContent("Time zone", value: zone)
            }
            if let next = schedule.nextAt, schedule.state == .active {
                LabeledContent("Next run") { Text(next, format: .dateTime.year().month().day().hour().minute()) }
            }
            if schedule.state == .active || schedule.state == .paused {
                Button(schedule.state == .paused ? "Resume Schedule" : "Pause Schedule") {
                    perform { try await operations.setSchedulePaused(schedule.state == .active, id: schedule.id) }
                }
                .disabled(working)
            }
            let runs = operations.records.runs.filter { $0.scheduleID == schedule.id }
            if !runs.isEmpty {
                Divider()
                Text("Run History").font(.headline)
                ForEach(runs) { run in
                    Button {
                        show(.runs, id: run.id)
                    } label: {
                        Label(run.createdAt.formatted(.dateTime.month().day().hour().minute()), systemImage: "arrow.right.circle")
                    }
                    .buttonStyle(.link)
                }
            }
            if case .workflow = schedule.destination {
                WorkflowScheduleHistory(id: schedule.id, operations: operations, open: workspace.openWorkflow)
                    .id(schedule.id)
            }
        }
    }

    private func evalDetail(_ eval: RunEval) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(operations.records.runs.first { $0.id == eval.runID }?.template.name ?? "Eval")
                .font(.title2.bold())
            LabeledContent("Version", value: eval.version.formatted())
            LabeledContent("Check", value: eval.check.title)
            Text("Expected text").font(.headline)
            Text(eval.expected).textSelection(.enabled)
            Text("Saved final response").font(.headline)
            Text(eval.response.text).textSelection(.enabled)
            HStack {
                Button("Run Check", systemImage: "checkmark.circle") {
                    perform { try await operations.evaluate(eval) }
                }
                .buttonStyle(PrimaryButtonStyle())
                if evaluationOnly, operations.records.results.contains(where: {
                    $0.evalID == eval.id && $0.evalVersion == eval.version && !$0.passed
                }) {
                    Button("Add to Dataset…") { promoteCheck(eval.id, version: eval.version) }
                }
                if let run = operations.records.runs.first(where: { $0.id == eval.runID }) {
                    Button("Edit Check") { editor = .eval(run, eval.response, eval) }
                    Button("Open Run") { show(.runs, id: run.id) }
                }
            }
            .disabled(working)
            Divider()
            Text("Check Results").font(.headline)
            let results = operations.records.results.filter { $0.evalID == eval.id }
            if results.isEmpty { Text("No checks run.").foregroundStyle(.secondary) }
            ForEach(results) { result in
                LabeledContent {
                    HStack {
                        Text(result.checkedAt, format: .dateTime.month().day().hour().minute().second())
                        if evaluationOnly, !result.passed, result.evalVersion != eval.version {
                            Button("Add to Dataset…") { promoteCheck(result.evalID, version: result.evalVersion) }
                                .disabled(working)
                        }
                    }
                } label: {
                    Label(result.passed ? "Passed" : "Failed",
                          systemImage: result.passed ? "checkmark.circle" : "xmark.circle")
                        .foregroundStyle(result.passed ? Color.green : Color.red)
                    Text("Version \(result.evalVersion)")
                }
            }
        }
    }

    private func promoteCheck(_ id: UUID, version: Int) {
        perform {
            promotedCase = try await operations.promotionDraft(check: id, version: version)
            evaluationSection = .datasets
        }
    }

    private func empty(_ title: String, icon: String) -> some View {
        ContentUnavailableView(title, systemImage: icon)
            .frame(maxWidth: .infinity, minHeight: 320)
    }

    private func show(_ target: Tab, id: UUID) {
        editor = nil
        if let navigate, (target == .evals) != evaluationOnly {
            navigate(target, id)
            return
        }
        tab = target
        selected = id
    }

    private func cancelEditor() { editor = nil }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !working else { return }
        working = true
        Task {
            defer { working = false }
            await showErrors(action)
        }
    }

    private func showErrors(_ action: @MainActor () async throws -> Void) async {
        do { try await action() }
        catch { operations.error = error.localizedDescription }
    }
}

private struct TemplateEditor: View {
    @State var draft: RunTemplate
    @ObservedObject var operations: OperationsCoordinator
    let working: Bool
    let cancel: () -> Void
    let save: (RunTemplate) -> Void
    @State private var choosingFolder = false
    @State private var profiles: [AgentLaunchProfile] = []
    @State private var profileError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Runs.contentSpacing) {
            Text(draft.version == 0 ? "New Template" : "Edit Template").font(.title2.bold())
            TextField("Name", text: $draft.name)
            HStack {
                TextField("Project folder", text: $draft.directory)
                Button("Choose Folder…") { choosingFolder = true }
            }
            Picker("Launch profile", selection: Binding(
                get: { draft.profile?.reference },
                set: { reference in draft.profile = profiles.first { $0.reference == reference } }
            )) {
                Text("Codex Defaults").tag(Optional<AgentLaunchProfile.Reference>.none)
                ForEach(profiles, id: \.reference) { profile in
                    Text(profile.versionLabel).tag(Optional(profile.reference))
                }
            }
            if let profileError { Text(profileError).foregroundStyle(.secondary) }
            Text("Prompt").font(.headline)
            TextEditor(text: $draft.prompt)
                .font(.body)
                .frame(minHeight: Theme.NewSession.editorHeight)
                .overlay(RoundedRectangle(cornerRadius: Theme.Inspector.rowRadius).strokeBorder(.quaternary))
                .accessibilityLabel("Prompt")
            HStack {
                Button("Save Template") { save(draft) }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled([draft.name, draft.directory, draft.prompt].contains {
                        $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    })
                Button("Cancel", action: cancel)
            }
        }
        .textFieldStyle(.roundedBorder)
        .disabled(working)
        .task(id: operations.agentProfileRevision) {
            do {
                profiles = try await operations.agentProfiles().applied
                profileError = nil
            } catch { profileError = error.localizedDescription }
            if let pinned = draft.profile, !profiles.contains(where: { $0.reference == pinned.reference }) {
                profiles.append(pinned)
            }
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case let .success(url) = result { draft.directory = url.path }
        }
    }
}

struct ScheduleEditor: View {
    let destination: RunSchedule.Destination
    let daily: Bool
    let working: Bool
    let cancel: () -> Void
    let save: (RunSchedule.Rule, Date) -> Void
    @State private var date = (Calendar.current.dateInterval(of: .minute, for: .now)?.end ?? .now)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(daily ? "Schedule Daily" : "Schedule Once").font(.title2.bold())
            LabeledContent(destination.title, value: "\(destination.name) · Version \(destination.version)")
            if daily {
                DatePicker("Time", selection: $date, displayedComponents: .hourAndMinute)
                LabeledContent("Time zone", value: Calendar.current.timeZone.identifier)
            } else {
                DatePicker("Run at", selection: $date, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
            }
            Text("Missed runs are skipped.").font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Save Schedule", action: saveSchedule).buttonStyle(PrimaryButtonStyle())
                Button("Cancel", action: cancel)
            }
        }
        .disabled(working)
    }

    private func saveSchedule() {
        if daily {
            let calendar = Calendar.current
            let values = calendar.dateComponents([.hour, .minute], from: date)
            guard let hour = values.hour, let minute = values.minute else { return }
            let rule = RunSchedule.Rule.daily(hour: hour, minute: minute, zone: calendar.timeZone.identifier)
            if let first = rule.next(after: .now) { save(rule, first) }
        } else {
            let start = Calendar.current.dateInterval(of: .minute, for: date)?.start ?? date
            save(.once, start)
        }
    }
}

private struct EvalEditor: View {
    let response: RunResponse
    let revision: RunEval?
    let working: Bool
    let cancel: () -> Void
    let save: (RunEval.Check, String) -> Void
    @State private var check: RunEval.Check?
    @State private var expected = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(revision == nil ? "New Eval" : "Edit Eval").font(.title2.bold())
            Text("Final response").font(.headline)
            Text(response.text).textSelection(.enabled)
            Picker("Check", selection: $check) {
                Text("Choose a check").tag(nil as RunEval.Check?)
                ForEach(RunEval.Check.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
            }
            Text("Expected text").font(.headline)
            TextEditor(text: $expected)
                .frame(minHeight: 80)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary))
                .accessibilityLabel("Expected text")
            HStack {
                Button("Save Eval") {
                    if let check { save(check, expected) }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(check == nil || expected.isEmpty)
                Button("Cancel", action: cancel)
            }
        }
        .onAppear {
            check = revision?.check
            expected = revision?.expected ?? ""
        }
        .disabled(working)
    }
}

private struct RunDetail: View {
    let run: OperationRun
    @ObservedObject var operations: OperationsCoordinator
    @ObservedObject var workspace: Workspace
    @ObservedObject private var telemetry: TelemetryStore
    let newEval: (RunResponse) -> Void
    @State private var responses: [RunResponse] = []
    @State private var selectedResponse: String?
    @State private var metricResult: (scope: TelemetryTurnScope, records: [TelemetryRecord])?
    @State private var loadError: String?

    init(run: OperationRun, operations: OperationsCoordinator, workspace: Workspace,
         newEval: @escaping (RunResponse) -> Void) {
        self.run = run
        self.operations = operations
        self.workspace = workspace
        self.newEval = newEval
        _telemetry = ObservedObject(wrappedValue: workspace.telemetry)
    }

    var body: some View {
        let scope: TelemetryTurnScope? = if let thread = run.thread, let turn = run.turn {
            workspace.telemetryTurnScope(thread: thread, turn: turn)
        } else { nil }
        let metrics = metricResult.flatMap { $0.scope == scope ? $0.records : nil } ?? []
        VStack(alignment: .leading, spacing: 15) {
            Text(run.template.name).font(.title2.bold())
            LabeledContent("Status", value: run.state.title)
            LabeledContent("Template version", value: run.template.version.formatted())
            if let profile = run.template.profile { LabeledContent("Launch profile", value: profile.versionLabel) }
            if let launch = run.profileLaunch {
                if let model = launch.returnedModel { LabeledContent("Reported model", value: model) }
                if let provider = launch.returnedProvider { LabeledContent("Reported provider", value: provider) }
                if let route = launch.selectedRoute { LabeledContent("Reviewed endpoint", value: route.endpoint.label) }
                if let reason = launch.fallbackReason { LabeledContent("Fallback used", value: reason) }
            }
            LabeledContent("Requested") { Text(run.createdAt, format: .dateTime.month().day().hour().minute()) }
            if let issue = run.issue { Text(issue).foregroundStyle(.secondary) }
            if run.thread != nil {
                Button("Open Session", systemImage: "arrow.right.circle") {
                    Task { await operations.selectSession(run) }
                }
            }
            if run.turn != nil {
                Divider()
                measurements(metrics)
            }
            if run.state == .completed {
                Divider()
                Text("Final Response").font(.headline)
                if responses.isEmpty { Text("No final response available.").foregroundStyle(.secondary) }
                ForEach(responses) { response in
                    Button {
                        selectedResponse = response.id
                    } label: {
                        Label(response.text, systemImage: selectedResponse == response.id ? "largecircle.fill.circle" : "circle")
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityAddTraits(selectedResponse == response.id ? .isSelected : [])
                }
                if let response = responses.first(where: { $0.id == selectedResponse }) {
                    Text(response.text).textSelection(.enabled)
                    Button("Save as Eval", systemImage: "checkmark.seal") { newEval(response) }
                        .buttonStyle(PrimaryButtonStyle())
                }
            }
            if let loadError { Text(loadError).foregroundStyle(.secondary) }
        }
        .task(id: run.state) {
            do { responses = try await operations.responses(in: run) }
            catch { loadError = error.localizedDescription }
        }
        .task(id: MeasureRevision(scope: scope, revision: telemetry.revision)) {
            guard let scope else { return }
            do {
                let records = try await telemetry.runMetrics(in: scope)
                guard !Task.isCancelled else { return }
                metricResult = (scope, records)
            } catch {
                if !Task.isCancelled { loadError = error.localizedDescription }
            }
        }
    }

    private struct MeasureRevision: Equatable {
        let scope: TelemetryTurnScope?
        let revision: Int
    }

    private func measurements(_ metrics: [TelemetryRecord]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Measurements").font(.headline)
            let turn = run.turn.flatMap { workspace.turns[$0] }
            let turnDuration = turn?.started.flatMap { start in turn?.finished.map { $0.timeIntervalSince(start) } }
            LabeledContent("Turn elapsed · App Server", value: duration(turnDuration, unit: "s"))
            let total = run.thread.flatMap { workspace.usage[$0]?.object("total") }
            ForEach(["inputTokens", "cachedInputTokens", "outputTokens", "reasoningOutputTokens"], id: \.self) { name in
                LabeledContent(tokenLabel(name) + " · session total",
                               value: total?.number(name).map { $0.formatted(.number.precision(.fractionLength(0))) } ?? "No data")
            }
            Text("Turn telemetry · OpenTelemetry").font(.subheadline.bold())
            if metrics.isEmpty {
                Text("No turn-linked telemetry.").foregroundStyle(.secondary)
            } else {
                ForEach(metrics) { metric in
                    let dimensions = metric.attributes["token_type"].map { " · \($0)" } ?? ""
                    let label = metric.name + dimensions
                    LabeledContent(label, value: metricValue(metric))
                }
            }
            Text("Exporter averages · All observed turns").font(.subheadline.bold()).padding(.top, 4)
            LabeledContent("Turn elapsed", value: duration(telemetry.mean("turn.e2e_duration_ms"), unit: "ms"))
            LabeledContent("Time to first token", value: duration(telemetry.mean("turn.ttft.duration_ms"), unit: "ms"))
        }
    }

    private func duration(_ value: Double?, unit: String) -> String {
        value.map { "\($0.formatted(.number.precision(.fractionLength(0...2)))) \(unit)" } ?? "No data"
    }

    private func tokenLabel(_ name: String) -> String {
        switch name {
        case "inputTokens": "Input tokens"
        case "cachedInputTokens": "Cached input tokens"
        case "outputTokens": "Output tokens"
        default: "Reasoning tokens"
        }
    }

    private func metricValue(_ metric: TelemetryRecord) -> String {
        guard let sum = metric.sum else { return "No data" }
        let value = sum.formatted(.number.precision(.fractionLength(0...2)))
        return metric.unit.map { value + " " + $0 } ?? value
    }
}

private extension RunSchedule.State {
    var title: String { self == .finished ? "Dispatched" : rawValue.capitalized }
}

extension OperationRun.State {
    var title: String {
        switch self {
        case .creatingThread: "Thread creation pending"
        case .ready: "Ready to start"
        case .dispatching: "Awaiting Codex confirmation"
        default: rawValue.capitalized
        }
    }
}

extension EvalTextCheck {
    var title: String {
        switch self {
        case .exact: "Exact match"
        case .contains: "Contains text"
        }
    }
}
