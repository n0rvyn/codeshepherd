import SwiftUI

struct WorkflowOperationsView: View {
    @ObservedObject var operations: OperationsCoordinator
    var focusedExecution: UUID? = nil
    var openSchedule: ((UUID) -> Void)? = nil
    let openRun: (UUID) -> Void

    @State private var definitions: [WorkflowDefinition] = []
    @State private var executions: [WorkflowExecution] = []
    @State private var selected: Selection?
    @State private var draft: WorkflowDefinition?
    @State private var scheduleDraft: ScheduleDraft?
    @State private var busy = false
    @State private var error: String?
    @State private var stopTarget: StopRequest?

    private enum Selection: Hashable {
        case definition(UUID), execution(UUID)
    }

    private struct StopRequest {
        let workflow: UUID
        let interrupt: Bool

        var title: String { interrupt ? "Interrupt Workflow" : "Stop Scheduling" }
        var message: String {
            interrupt
                ? "Cancel queued steps and ask Codex to interrupt this workflow’s active turns."
                : "Steps that have not started will be cancelled. Active turns continue."
        }
    }

    private struct ScheduleDraft {
        let definition: WorkflowDefinition
        let daily: Bool
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(selection: $selected) {
                    Section("Definitions") {
                        ForEach(definitions) { definition in
                            entry(definition.name, subtitle: "Version \(definition.version)", icon: "point.3.connected.trianglepath.dotted")
                                .tag(Selection.definition(definition.id))
                        }
                    }
                    Section("Run History") {
                        ForEach(executions) { execution in
                            entry(execution.definition.name, subtitle: execution.started.formatted(date: .abbreviated, time: .shortened),
                                  icon: "clock.arrow.circlepath")
                                .tag(Selection.execution(execution.id))
                        }
                    }
                }
                Divider()
                Button("New Workflow", systemImage: "plus") {
                    scheduleDraft = nil
                    draft = WorkflowDefinition(name: "")
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minWidth: 220, idealWidth: 270, maxWidth: 345, maxHeight: .infinity)
            .disabled(busy)

            ScrollView {
                detail
                    .frame(maxWidth: 870, alignment: .topLeading)
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(minWidth: 475, maxWidth: .infinity, maxHeight: .infinity)
            .disabled(busy)
        }
        .task { await show { try await operations.reload() } }
        .task(id: operations.workflowRevision) { await show { try await refresh() } }
        .onChange(of: selected) { draft = nil; scheduleDraft = nil }
        .onChange(of: focusedExecution, initial: true) {
            if let focusedExecution { selected = .execution(focusedExecution) }
        }
        .confirmationDialog((stopTarget?.title ?? "Stop Scheduling") + "?", isPresented: Binding(get: { stopTarget != nil }, set: {
            if !$0 { stopTarget = nil }
        }), titleVisibility: .visible, presenting: stopTarget) { request in
            Button(request.title, role: .destructive) {
                perform {
                    if request.interrupt { try await operations.interruptWorkflow(request.workflow) }
                    else { try await operations.stopWorkflowScheduling(request.workflow) }
                    try await refresh()
                }
            }
        } message: { request in
            Text(request.message)
        }
        .alert("Workflows", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let scheduleDraft {
            ScheduleEditor(destination: .workflow(scheduleDraft.definition), daily: scheduleDraft.daily, working: busy,
                           cancel: { self.scheduleDraft = nil }) { rule, first in
                perform {
                    let saved = try await operations.schedule(.workflow(scheduleDraft.definition), rule: rule, first: first)
                    self.scheduleDraft = nil
                    openSchedule?(saved.id)
                }
            }
        } else if let draft {
            WorkflowDefinitionEditor(definition: draft, templates: operations.records.templates, cancel: { self.draft = nil }) { value in
                perform {
                    let saved = try await operations.saveWorkflow(value)
                    try await refresh()
                    self.draft = nil
                    selected = .definition(saved.id)
                }
            }
            .id(draft.id)
        } else {
            switch selected {
            case .definition(let id):
                if let definition = definitions.first(where: { $0.id == id }) { definitionDetail(definition) }
            case .execution(let id):
                if let run = executions.first(where: { $0.id == id }) { executionDetail(run) }
            case nil:
                ContentUnavailableView("Select a workflow", systemImage: "point.3.connected.trianglepath.dotted")
                    .frame(maxWidth: .infinity, minHeight: 280)
            }
        }
    }

    private func definitionDetail(_ definition: WorkflowDefinition) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(definition.name).font(.title2.bold())
            LabeledContent("Version", value: definition.version.formatted())
            HStack {
                Button("Run Workflow", systemImage: "play.fill") {
                    perform {
                        let execution = try await operations.startWorkflow(definition)
                        try await refresh()
                        selected = .execution(execution.id)
                    }
                }
                .buttonStyle(.borderedProminent)
                Menu("Schedule") {
                    Button("Run Once") { scheduleDraft = .init(definition: definition, daily: false) }
                    Button("Run Daily") { scheduleDraft = .init(definition: definition, daily: true) }
                }
                .fixedSize()
                Button("Edit Workflow") { draft = definition }
            }
            Divider()
            Text("Steps").font(.headline)
            ForEach(definition.steps) { step in
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(stepTitle(step, in: definition)).font(.headline)
                        LabeledContent("Template Version", value: step.template.version.formatted())
                        dependencyList(step, definition: definition)
                    }.padding(5)
                }
            }
        }
    }

    private func executionDetail(_ execution: WorkflowExecution) -> some View {
        let runs = Dictionary(uniqueKeysWithValues: operations.records.runs.map { ($0.id, $0) })
        let latest = Dictionary(uniqueKeysWithValues: execution.definition.steps.compactMap { step in
            execution.latest(step.id).flatMap { runs[$0] }.map { (step.id, $0) }
        })
        let complete = execution.definition.steps.allSatisfy { latest[$0.id]?.state == .completed }
        let blocked = latest.values.contains { [.failed, .interrupted].contains($0.state) }
        let active = latest.values.contains { $0.state == .running || $0.state == .dispatching }
        let status = executionStatus(execution, complete: complete, blocked: blocked, active: active, latest: latest)
        return VStack(alignment: .leading, spacing: 16) {
            Text(execution.definition.name).font(.title2.bold())
            LabeledContent("Definition Version", value: execution.definition.version.formatted())
            LabeledContent("Status", value: status)
            if let occurrence = execution.scheduledAt {
                LabeledContent("Scheduled For", value: occurrence.formatted(date: .abbreviated, time: .shortened))
                if let schedule = execution.scheduleID, let openSchedule {
                    Button("Open Schedule") { openSchedule(schedule) }.buttonStyle(.link)
                }
            }
            HStack {
                if execution.stopped == nil && !complete {
                    Button("Stop Scheduling…") { stopTarget = .init(workflow: execution.id, interrupt: false) }
                }
                if active && execution.interruptRequested == nil {
                    Button("Interrupt Workflow…", role: .destructive) {
                        stopTarget = .init(workflow: execution.id, interrupt: true)
                    }
                }
            }
            Divider()
            ForEach(execution.definition.steps) { step in
                let current = latest[step.id]
                let attempts = execution.attempts.filter { $0.step == step.id }.compactMap { runs[$0.run] }
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(stepTitle(step, in: execution.definition)).font(.headline)
                            Spacer()
                            Text(stepStatus(step, latest: latest, stopped: execution.stopped != nil))
                                .foregroundStyle(.secondary)
                        }
                        dependencyList(step, definition: execution.definition)
                        ForEach(Array(attempts.enumerated()), id: \.element.id) { index, attempt in
                            HStack {
                                Text("Attempt \(index + 1) · \(attempt.state.title)").font(.callout)
                                Spacer()
                                Button("Open Run") { openRun(attempt.id) }
                                if execution.stopped == nil, attempt.id == current?.id,
                                   [.failed, .interrupted].contains(attempt.state) {
                                    Button("Retry Step") {
                                        perform {
                                            try await operations.retryWorkflowStep(workflow: execution.id, step: step.id, prior: attempt.id)
                                            try await refresh()
                                        }
                                    }
                                }
                            }
                            if let issue = attempt.issue { Text(issue).font(.callout).foregroundStyle(.secondary) }
                            ForEach(attempt.handoffs ?? []) { item in
                                DisclosureGroup("Input from \(item.sourceName)") {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(item.response.text).textSelection(.enabled)
                                        Button("Open Source Run") { openRun(item.sourceRun) }
                                            .buttonStyle(.link)
                                    }
                                }
                            }
                        }
                    }.padding(5)
                }
            }
        }
    }

    private func executionStatus(_ execution: WorkflowExecution, complete: Bool, blocked: Bool,
                                 active: Bool, latest: [UUID: OperationRun]) -> String {
        if complete { return "Completed" }
        if execution.interruptRequested != nil {
            if active { return "Interrupt requested" }
            return latest.values.contains { $0.state == .interrupted } ? "Interrupted" : "Scheduling stopped"
        }
        if execution.stopped != nil { return "Scheduling stopped" }
        return blocked ? "Blocked" : "In progress"
    }

    @ViewBuilder
    private func dependencyList(_ step: WorkflowDefinition.Step, definition: WorkflowDefinition) -> some View {
        let required = definition.steps.filter { step.dependencies.contains($0.id) }
        if !required.isEmpty {
            LabeledContent("Depends On", value: required.map { stepTitle($0, in: definition) }.joined(separator: ", "))
        }
        let shared = required.filter { step.sharedOutputs.contains($0.id) }
        if !shared.isEmpty {
            LabeledContent("Receives Final Response From", value: shared.map { stepTitle($0, in: definition) }.joined(separator: ", "))
        }
    }

    private func stepStatus(_ step: WorkflowDefinition.Step, latest: [UUID: OperationRun], stopped: Bool) -> String {
        if let run = latest[step.id] { return run.state.title }
        if stopped { return "Cancelled" }
        if step.dependencies.contains(where: { id in
            latest[id].map { [.failed, .interrupted].contains($0.state) } ?? false
        }) { return "Blocked by dependency" }
        if step.dependencies.allSatisfy({ latest[$0]?.state == .completed }) {
            return step.sharedOutputs.isEmpty ? "Ready to queue" : "Waiting for saved responses"
        }
        return "Waiting for dependencies"
    }

    private func entry(_ title: String, subtitle: String, icon: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.callout.weight(.semibold)).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: icon)
        }
        .padding(.vertical, 3)
    }

    private func refresh() async throws {
        definitions = try await operations.workflowDefinitions()
        executions = try await operations.workflowExecutions()
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            await show(action)
        }
    }

    private func show(_ action: @MainActor () async throws -> Void) async {
        do { try await action() }
        catch is CancellationError { return }
        catch { self.error = error.localizedDescription }
    }
}

private struct WorkflowDefinitionEditor: View {
    @State var definition: WorkflowDefinition
    let templates: [RunTemplate]
    let cancel: () -> Void
    let save: (WorkflowDefinition) -> Void
    @State private var templateID: UUID?
    @State private var selectedStep: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(definition.version == 0 ? "New Workflow" : "Edit Workflow").font(.title2.bold())
            TextField("Name", text: $definition.name).textFieldStyle(.roundedBorder)
            HStack {
                Picker("Template", selection: $templateID) {
                    Text("Select").tag(nil as UUID?)
                    ForEach(templates) { template in
                        Text(template.name + " · v" + String(template.version)).tag(Optional(template.id))
                    }
                }
                Button("Add Step", systemImage: "plus") {
                    guard let template = templates.first(where: { $0.id == templateID }) else { return }
                    let step = WorkflowDefinition.Step(template: template)
                    definition.steps.append(step)
                    selectedStep = step.id
                }.disabled(templateID == nil)
            }
            if templates.isEmpty { Text("Create a template in Runs to add workflow steps.").foregroundStyle(.secondary) }
            if !definition.steps.isEmpty {
                Picker("Step", selection: $selectedStep) {
                    Text("Select").tag(nil as UUID?)
                    ForEach(definition.steps) { step in Text(stepTitle(step, in: definition)).tag(Optional(step.id)) }
                }
            }
            if let index = definition.steps.firstIndex(where: { $0.id == selectedStep }) {
                let step = definition.steps[index]
                GroupBox("Depends On") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(definition.steps.filter { $0.id != step.id }) { dependency in
                            Toggle(stepTitle(dependency, in: definition),
                                   isOn: Binding(get: { definition.steps[index].dependencies.contains(dependency.id) },
                                                 set: { setDependency(dependency.id, for: step.id, included: $0) }))
                            if step.dependencies.contains(dependency.id) {
                                Toggle("Share final response", isOn: Binding(
                                    get: { definition.steps[index].sharedOutputs.contains(dependency.id) },
                                    set: { setSharing(dependency.id, for: step.id, enabled: $0) }))
                                    .accessibilityLabel("Share final response from " + stepTitle(dependency, in: definition))
                                    .padding(.leading, 18)
                            }
                        }
                        if definition.steps.count == 1 { Text("No other steps").foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(3)
                }
                Button("Remove Step", role: .destructive) {
                    definition.steps.removeAll { $0.id == step.id }
                    for index in definition.steps.indices {
                        definition.steps[index].dependencies.remove(step.id)
                        definition.steps[index].outputDependencies?.remove(step.id)
                    }
                    selectedStep = definition.steps.first?.id
                }
            }
            if !definition.steps.isEmpty && (try? definition.orderedSteps()) == nil &&
                !definition.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Label("Remove a circular dependency to save.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            HStack {
                Button("Cancel", action: cancel)
                Button("Save") { save(definition) }
                    .buttonStyle(.borderedProminent)
                    .disabled((try? definition.orderedSteps()) == nil)
            }
        }
        .onAppear { selectedStep = definition.steps.first?.id }
    }

    private func setDependency(_ dependency: UUID, for step: UUID, included: Bool) {
        guard let index = definition.steps.firstIndex(where: { $0.id == step }) else { return }
        if included { definition.steps[index].dependencies.insert(dependency) }
        else {
            definition.steps[index].dependencies.remove(dependency)
            definition.steps[index].outputDependencies?.remove(dependency)
        }
    }

    private func setSharing(_ dependency: UUID, for step: UUID, enabled: Bool) {
        guard let index = definition.steps.firstIndex(where: { $0.id == step }),
              definition.steps[index].dependencies.contains(dependency) else { return }
        var outputs = definition.steps[index].sharedOutputs
        if enabled { outputs.insert(dependency) }
        else { outputs.remove(dependency) }
        definition.steps[index].outputDependencies = outputs.isEmpty ? nil : outputs
    }
}

private func stepTitle(_ step: WorkflowDefinition.Step, in definition: WorkflowDefinition) -> String {
    if definition.steps.filter({ $0.template.name == step.template.name }).count > 1,
       let index = definition.steps.firstIndex(where: { $0.id == step.id }) {
        return step.template.name + " · Step " + String(index + 1)
    }
    return step.template.name
}

struct WorkflowScheduleHistory: View {
    let id: UUID
    @ObservedObject var operations: OperationsCoordinator
    let open: (UUID) -> Void
    @State private var executions: [WorkflowExecution] = []
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error {
                Text(error).foregroundStyle(.secondary)
            } else if !executions.isEmpty {
                Divider()
                Text("Workflow Runs").font(.headline)
                ForEach(executions) { execution in
                    let date = execution.scheduledAt ?? execution.started
                    Button {
                        open(execution.id)
                    } label: {
                        Label(date.formatted(date: .abbreviated, time: .shortened), systemImage: "arrow.right.circle")
                    }
                    .buttonStyle(.link)
                }
            }
        }
        .task(id: operations.workflowRevision) {
            do {
                let loaded = try await operations.workflowExecutions(schedule: id)
                guard !Task.isCancelled else { return }
                executions = loaded
                error = nil
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
