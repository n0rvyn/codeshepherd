import SwiftUI
import UniformTypeIdentifiers

struct EvaluationExperimentsView: View {
    private typealias Experiment = EvaluationExperiment

    let operations: OperationsCoordinator
    let workspace: Workspace
    @State private var library: EvaluationLibrary?
    @State private var experiments: [Experiment] = []
    @State private var profiles: [AgentLaunchProfile] = []
    @State private var selectedID: UUID?
    @State private var historyFilter: Experiment.Subject?
    @State private var saved: Experiment.Saved?
    @State private var selectedCase: UUID?
    @State private var draft: Draft?
    @State private var draftStep = DraftStep.define
    @State private var shownVersion = VersionSlot.baseline

    private enum DraftStep: String, CaseIterable, Hashable {
        case define = "Define", versions = "Versions", setup = "Run setup"
    }

    private enum VersionSlot: String, CaseIterable, Hashable {
        case baseline = "Baseline", candidate = "Candidate"
    }
    @State private var importing: ImportTarget?
    @State private var showingImport = false
    @State private var confirmation: PendingRun?
    @State private var task: Task<Void, Never>?
    @State private var error: String?
    @State private var showingChanges = false
    @State private var openedEvidence: EvidenceSelection?

    private struct Draft {
        var name = ""
        var subject = Experiment.Subject.prompt
        var runtime = Experiment.Runtime.codex
        var target = ""
        var promptPlacement = Experiment.PromptPlacement.system
        var instructionScope = Experiment.InstructionScope.project
        var baseline = ""
        var candidate = ""
        var baselineName = "Baseline"
        var candidateName = "Candidate"
        var baselineSource = ""
        var candidateSource = ""
        var baselineFiles: [Experiment.FixtureFile] = []
        var candidateFiles: [Experiment.FixtureFile] = []
        var dataset: EvaluationRevisionKey?
        var grader: EvaluationRevisionKey?
        var model = ""
        var endpoint = ""
        var effort = "medium"
        var fixture: [Experiment.FixtureFile] = []
        var expectations: [UUID: CaseCheck] = [:]
    }

    private struct CaseCheck {
        var invoking = true
        var verifySkillBehavior = false
        var action = ""
        var marker = ""
        var event = "PreToolUse"
        var disposition = Experiment.Disposition.allowed
        var exit = ""
        var hookOutput = ""
        var outputExpected = true

        func expectation(for subject: Experiment.Subject) -> Experiment.Expectation {
            let action = Experiment.Action(name: action, inputMarker: marker)
            switch subject {
            case .prompt: return .output
            case .skill: return .skill(invoked: invoking, verifyBehavior: verifySkillBehavior ? true : nil)
            case .agents, .claude: return .action(action, disposition: disposition)
            case .hook: return .hook(event: event, action: action, disposition: disposition,
                                     exitCode: Int(exit), output: hookOutput.isEmpty ? nil : .init(marker: hookOutput, present: outputExpected))
            }
        }
    }

    private enum ImportTarget: Equatable {
        case baseline, candidate, baselineFiles, candidateFiles, fixture

        var acceptsMany: Bool { self != .baseline && self != .candidate }
    }

    private struct PendingRun: Identifiable {
        var id: UUID { examples.first?.id ?? experiment.id }
        let examples: [EvaluationDataset.Example]
        let arms: [Experiment.Attempt.Arm]
        let experiment: Experiment
        var trialDuration: Double? = nil
        var trialCost: Double? = nil

        var isBatch: Bool { arms == Experiment.Attempt.Arm.allCases }
    }

    private struct EvidenceSelection: Identifiable {
        var id: String { arm.rawValue + event.id }
        let arm: Experiment.Attempt.Arm
        let event: Experiment.Observation
    }

    var body: some View {
        HSplitView {
            history.frame(minWidth: 150, idealWidth: 175, maxWidth: 245, maxHeight: .infinity)
            ScrollView {
                if draft != nil { editor }
                else if let saved { detail(saved) }
                else {
                    ContentUnavailableView("No Experiment Selected", systemImage: "arrow.left.arrow.right",
                                           description: Text("Choose an experiment or create one."))
                }
            }
            .frame(minWidth: 330, maxWidth: .infinity, maxHeight: .infinity)
            if draft == nil {
                ScrollView { inspector.padding(16).frame(maxWidth: .infinity, alignment: .topLeading) }
                    .background(.thinMaterial)
                    .frame(minWidth: 260, idealWidth: 310, maxWidth: 405, maxHeight: .infinity)
            }
        }
        .task { await load() }
        .onChange(of: selectedID) { _, id in
            guard let id else { return }
            draft = nil
            saved = nil
            selectedCase = nil
            Task { await read(id) }
        }
        .fileImporter(isPresented: $showingImport, allowedContentTypes: [.item], allowsMultipleSelection: importing?.acceptsMany == true) {
            handleImport($0)
        }
        .sheet(item: $confirmation) { confirmationSheet($0) }
        .sheet(item: $openedEvidence) { evidenceSheet($0) }
        .alert("Experiments", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private var history: some View {
        VStack(spacing: 0) {
            Picker("Filter experiments", selection: $historyFilter) {
                Text("All Types").tag(Experiment.Subject?.none)
                ForEach(Experiment.Subject.allCases) { Text($0.rawValue).tag(Optional($0)) }
            }
            .labelsHidden()
            .padding(10)
            List(selection: $selectedID) {
                ForEach(experiments.filter { historyFilter == nil || $0.subject == historyFilter }) { experiment in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(experiment.name).lineLimit(1)
                        Text(experiment.subject.rawValue).font(.caption).foregroundStyle(.secondary)
                    }.tag(experiment.id)
                }
            }
            Divider()
            Button("New Experiment", systemImage: "plus") {
                selectedID = nil
                selectedCase = nil
                saved = nil
                draftStep = .define
                shownVersion = .baseline
                draft = Draft()
            }
            .padding(9)
        }
        .disabled(task != nil)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("New Experiment").font(.title2.bold())
            Picker("Experiment step", selection: $draftStep) {
                ForEach(DraftStep.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            Divider()
            switch draftStep {
            case .define: definitionStep
            case .versions: versionsStep
            case .setup: runSetupStep
            }
            Divider()
            HStack {
                if draftStep == .define {
                    Button("Cancel") { draft = nil }
                } else {
                    Button("Back") { draftStep = draftStep == .setup ? .versions : .define }
                }
                Spacer()
                if draftStep == .setup {
                    Button("Save Experiment", action: saveDraft)
                        .buttonStyle(.borderedProminent)
                        .disabled(task != nil || draftDataset == nil || draftGrader == nil)
                } else {
                    Button("Continue") { draftStep = draftStep == .define ? .versions : .setup }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .frame(maxWidth: 680, alignment: .leading)
        .padding(24)
        .frame(maxWidth: .infinity)
    }

    private var retirement: Bool { draft?.runtime.comparesRemoval == true }

    private var definitionStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What are you testing?").font(.headline)
            TextField("Experiment name", text: binding(\.name))
            Picker("Type", selection: binding(\.subject)) {
                ForEach(Experiment.Subject.allCases) { Text($0.rawValue).tag($0) }
            }
            .onChange(of: draft?.subject) {
                guard let subject = draft?.subject else { return }
                if subject == .claude { draft?.runtime = .claude }
                else if subject == .agents || draft?.runtime.supports(subject) == false { draft?.runtime = .codex }
                draft?.expectations = [:]
                if subject != .skill && subject != .hook {
                    draft?.baselineFiles = []
                    draft?.candidateFiles = []
                }
            }
            if draft?.subject == .hook { runtimePicker }
            if draft?.subject == .skill || draft?.subject == .hook {
                TextField(draft?.subject == .skill ? "Skill name" : retirement ? "Hook filename (.py)" : "Hook filename (.py or .sh)",
                          text: binding(\.target))
            }
            if draft?.subject == .agents, draft?.runtime == .codex {
                Picker("Instruction scope", selection: binding(\.instructionScope)) {
                    ForEach(Experiment.InstructionScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }
            if draft?.subject == .prompt {
                Picker("Prompt placement", selection: binding(\.promptPlacement)) {
                    ForEach(Experiment.PromptPlacement.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }
            Picker("Dataset", selection: binding(\.dataset)) {
                Text("Choose a reviewed dataset").tag(EvaluationRevisionKey?.none)
                ForEach((library?.datasets ?? []).filter { !$0.cases.isEmpty && $0.cases.allSatisfy(\.reviewed) }, id: \.revisionKey) {
                    Text("\($0.name) · v\($0.version)").tag(Optional($0.revisionKey))
                }
            }
            Picker("Grader", selection: binding(\.grader)) {
                Text("Choose a grader").tag(EvaluationRevisionKey?.none)
                ForEach((library?.graders ?? []).filter { $0.modelJudge == nil }, id: \.revisionKey) {
                    Text("\($0.name) · v\($0.version)").tag(Optional($0.revisionKey))
                }
            }
            if draft?.runtime == .fixture {
                Text("Use a reviewed first-edit or Stop replay case. The expected output is the file readback or displayed reply.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if retirement {
                Text("Use case input with prompt and command fields in JSON. Set the expected output to the fixture’s relative path.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if let dataset = draftDataset, draft?.subject != .prompt {
                Text("Case Expectations").font(.headline).padding(.top, 8)
                ForEach(dataset.cases) { example in expectationEditor(example) }
            }
        }.textFieldStyle(.roundedBorder)
    }

    private var runtimePicker: some View {
        Picker("Runtime", selection: binding(\.runtime)) {
            ForEach(Experiment.Runtime.allCases.filter { $0.supports(draft?.subject ?? .prompt) }) {
                Text($0.rawValue).tag($0)
            }
        }
        .onChange(of: draft?.runtime) {
            if draft?.runtime == .responses, let route = SessionTurnJudgeRoute.selected { draft?.model = route.model }
        }
    }

    private var versionsStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            if retirement {
                revisionEditor(title: "Registered baseline", name: binding(\.baselineName),
                               content: binding(\.baseline), target: .baseline)
                Label("Candidate · Hook removed", systemImage: "minus.circle")
            } else {
                Picker("Version", selection: $shownVersion) {
                    ForEach(VersionSlot.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                if shownVersion == .baseline {
                    revisionEditor(title: "Baseline", name: binding(\.baselineName),
                                   content: binding(\.baseline), target: .baseline)
                } else {
                    revisionEditor(title: "Candidate", name: binding(\.candidateName),
                                   content: binding(\.candidate), target: .candidate)
                }
            }
            DisclosureGroup("Shared Fixture Files (\(draft?.fixture.count ?? 0))") {
                filesEditor(binding(\.fixture), target: .fixture)
            }
        }
    }

    private var runSetupStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Run configuration").font(.headline)
            if draft?.subject != .hook { runtimePicker }
            if draft?.runtime == .fixture {
                LabeledContent("Execution", value: "Local · Disposable workspace")
            } else if retirement {
                LabeledContent("Model", value: draft?.model.isEmpty == false ? draft?.model ?? "" : "Choose in Settings → Insight")
                Picker("Reasoning effort", selection: binding(\.effort)) {
                    ForEach(Experiment.reasoningEfforts, id: \.self) { Text($0).tag($0) }
                }
                LabeledContent("API connection", value: insightConnectionName)
                Text("Sends the case prompt, fixture paths, and any hook reminder to the selected API connection.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                TextField("Exact model ID", text: binding(\.model))
                TextField("Local provider URL", text: binding(\.endpoint))
                    .help("Enter the HTTP address of a local Responses or Messages provider, including its port.")
            }
        }.textFieldStyle(.roundedBorder)
    }

    private var insightConnectionName: String {
        guard let provider = SessionTurnJudgeRoute.selected?.provider else { return "Choose in Settings → Insight" }
        if let api = workspace.configuredLLMAPIs.first(where: { $0.id == provider }) { return api.name }
        if provider.hasPrefix(ConfiguredLLMAPI.idPrefix) { return "Unavailable connection" }
        return provider
    }

    private func revisionEditor(title: String, name: Binding<String>, content: Binding<String>, target: ImportTarget) -> some View {
        GroupBox(title) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    TextField("Version name", text: name).textFieldStyle(.roundedBorder)
                    if draft?.subject == .prompt, !profiles.isEmpty {
                        Menu("Profile Version") {
                            ForEach(profiles, id: \.reference) { profile in
                                let content = draft?.promptPlacement == .prefix ? profile.prompt : profile.instructions
                                if !content.isEmpty {
                                    Button(profile.versionLabel) { useProfile(profile, content: content, target: target) }
                                }
                            }
                        }
                    }
                    Button("Import…") { startImport(target) }
                }
                TextEditor(text: content).font(.system(.caption, design: .monospaced))
                    .frame(minHeight: 150, idealHeight: 180)
                    .accessibilityLabel("\(title) source")
                    .border(Color(nsColor: .separatorColor).opacity(0.5))
                if draft?.subject == .skill || draft?.subject == .hook {
                    if target == .baseline { filesEditor(binding(\.baselineFiles), target: .baselineFiles) }
                    else { filesEditor(binding(\.candidateFiles), target: .candidateFiles) }
                }
            }
        }
    }

    private func filesEditor(_ files: Binding<[Experiment.FixtureFile]>, target: ImportTarget) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(files.wrappedValue.indices, id: \.self) { index in
                HStack {
                    let path = Binding(
                        get: { files.wrappedValue.indices.contains(index) ? files.wrappedValue[index].path : "" },
                        set: { newPath in
                            guard files.wrappedValue.indices.contains(index) else { return }
                            let file = files.wrappedValue[index]
                            files.wrappedValue[index] = .init(path: newPath, text: file.text)
                        }
                    )
                    TextField("Relative file path", text: path).textFieldStyle(.roundedBorder)
                    Button("Remove", systemImage: "minus.circle") { files.wrappedValue.remove(at: index) }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
            Button("Add Files…", systemImage: "plus") { startImport(target) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func expectationEditor(_ example: EvaluationDataset.Example) -> some View {
        let check = Binding<CaseCheck>(
            get: { draft?.expectations[example.id] ?? CaseCheck() },
            set: { draft?.expectations[example.id] = $0 })
        return DisclosureGroup(example.label) {
            if draft?.subject == .skill {
                Toggle("Skill should be read or invoked", isOn: check.invoking)
                if check.invoking.wrappedValue {
                    Toggle("Check the final reply too", isOn: check.verifySkillBehavior)
                }
            } else {
                TextField("Action or tool name", text: check.action)
                TextField("Expected text within the action input", text: check.marker)
                Picker("Expected action", selection: check.disposition) {
                    ForEach(Experiment.Disposition.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                if draft?.subject == .hook {
                    TextField("Hook event", text: check.event)
                    TextField("Expected exit code (optional)", text: check.exit)
                        .onChange(of: check.exit.wrappedValue) { _, value in
                            if !value.isEmpty, Int(value) == nil { check.exit.wrappedValue = "" }
                        }
                    TextField("Hook output marker (optional)", text: check.hookOutput)
                    if !check.hookOutput.wrappedValue.isEmpty {
                        Toggle("Hook output should include the marker", isOn: check.outputExpected)
                    }
                }
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(.vertical, 4)
    }

    private func detail(_ value: Experiment.Saved) -> some View {
        let experiment = value.experiment
        let resultRows = value.results
        return VStack(alignment: .leading, spacing: 14) {
            Text(experiment.name).font(.title2.bold())
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
                summary("Type", experiment.subject.rawValue)
                summary("Runtime", "\(experiment.environment.runtime.rawValue) · \(experiment.environment.runtimeVersion)")
                if let effort = experiment.environment.reasoningEffort { summary("Reasoning effort", effort) }
                summary("Model", experiment.environment.model)
                summary("Provider", experiment.environment.provider)
                summary("Permission", experiment.environment.permission)
                if let scope = experiment.instructionScope { summary("Instruction scope", scope.rawValue) }
                summary("Workspace", experiment.environment.workDirectory)
                summary("Dataset", "\(experiment.dataset.name) · v\(experiment.dataset.version)")
                summary("Grader", "\(experiment.grader.name) · v\(experiment.grader.version)")
            }.font(.callout)
            DisclosureGroup("Version Changes", isExpanded: $showingChanges) {
                versionDiff(experiment)
            }
            Divider()
            HStack {
                Text("Cases").font(.headline)
                Spacer()
                if task != nil { ProgressView().controlSize(.small) }
            }
            if value.hasUnfinishedAttempt && task == nil {
                Label("An attempt was interrupted before its evidence was saved.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(resultRows) { result in
                Button { selectedCase = result.id } label: {
                    HStack {
                        Text(result.example.label)
                        Spacer()
                        Text(result.change.rawValue).foregroundStyle(tint(result.change)).font(.caption.weight(.medium))
                    }
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(result.id == selectedCase ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if let example = experiment.dataset.cases.first(where: { $0.id == selectedCase }) {
                runButtons(value, example: example)
            }
        }.padding(18)
    }

    private func summary(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled).lineLimit(2)
        }
    }

    private func versionDiff(_ experiment: Experiment) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("\(experiment.baseline.name) → \(experiment.candidate.name)").font(.callout.weight(.medium))
            if !experiment.baseline.source.isEmpty { Text(experiment.baseline.source).font(.caption).foregroundStyle(.secondary) }
            if !experiment.candidate.source.isEmpty { Text(experiment.candidate.source).font(.caption).foregroundStyle(.secondary) }
            fileDiff(before: experiment.baseline.text, after: experiment.candidate.text)
            let before = Dictionary(uniqueKeysWithValues: experiment.baseline.files.map { ($0.path, $0.text) })
            let after = Dictionary(uniqueKeysWithValues: experiment.candidate.files.map { ($0.path, $0.text) })
            ForEach(Set(before.keys).union(after.keys).sorted().filter { before[$0] != after[$0] }, id: \.self) { path in
                DisclosureGroup(path) { fileDiff(before: before[path] ?? "", after: after[path] ?? "") }
            }
        }.padding(.vertical, 7)
    }

    private func fileDiff(before: String, after: String) -> some View {
        let changes = after.components(separatedBy: .newlines).difference(from: before.components(separatedBy: .newlines))
        return ForEach(Array(changes.enumerated()), id: \.offset) { _, change in
            switch change {
            case .remove(let index, let line, _):
                diffLine("−", index: index, line: line, tint: .red)
            case .insert(let index, let line, _):
                diffLine("+", index: index, line: line, tint: .green)
            }
        }
    }

    private func diffLine(_ symbol: String, index: Int, line: String, tint: Color) -> some View {
        Text("\(symbol) \(index + 1)  \(line)")
            .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).padding(3)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
    }

    private func runButtons(_ saved: Experiment.Saved, example: EvaluationDataset.Example) -> some View {
        let records = saved.attempts.filter { $0.example == example.id }
        let result = saved.results.first { $0.id == example.id }
        return HStack {
            if let task {
                Button("Cancel Run") { task.cancel() }
            } else if !saved.hasUnfinishedAttempt {
                if !records.contains(where: { $0.arm == .repeatBaseline }) {
                    Button("Check Baseline…") {
                        let arms: [Experiment.Attempt.Arm] = records.contains(where: { $0.arm == .baseline }) ?
                            [.repeatBaseline] : [.baseline, .repeatBaseline]
                        confirmation = PendingRun(examples: [example], arms: arms, experiment: saved.experiment)
                    }.buttonStyle(.borderedProminent)
                } else if !records.contains(where: { $0.arm == .candidate }),
                          let result, result.baseline.verdict != .unverified, result.baseline.verdict == result.repeatBaseline.verdict {
                    Button("Run Candidate…") {
                        confirmation = PendingRun(examples: [example], arms: [.candidate], experiment: saved.experiment)
                    }.buttonStyle(.borderedProminent)
                } else if !records.contains(where: { $0.arm == .candidate }), result?.change == .unverified {
                    Label("Baseline repeat did not verify the same outcome.", systemImage: "exclamationmark.triangle").font(.caption)
                }
                if saved.results.contains(where: { $0.change != .unverified }) {
                    let touched = Set(saved.attempts.map(\.example))
                    let pending = saved.experiment.dataset.cases.filter { !touched.contains($0.id) }
                    if !pending.isEmpty {
                        Button("Run Remaining Cases…") {
                            confirmation = PendingRun(examples: pending, arms: Experiment.Attempt.Arm.allCases,
                                experiment: saved.experiment, trialDuration: saved.attempts.compactMap(\.duration).max(),
                                trialCost: saved.attempts.compactMap(\.estimatedUSD).max())
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var inspector: some View {
        if let saved, let result = saved.results.first(where: { $0.id == selectedCase }) {
            VStack(alignment: .leading, spacing: 12) {
                Text(result.example.label).font(.headline)
                evidenceText("Input", result.example.input, tint: .secondary)
                if saved.experiment.subject == .prompt || saved.experiment.subject == .skill ||
                    saved.experiment.environment.runtime.comparesRemoval {
                    evidenceText("Expected Output", result.example.expected, tint: .secondary)
                }
                ForEach(Experiment.Attempt.Arm.allCases, id: \.self) { arm in
                    let judgment = arm == .baseline ? result.baseline : arm == .repeatBaseline ? result.repeatBaseline : result.candidate
                    let attempt = saved.attempts.first { $0.arm == arm && $0.example == result.id }
                    armEvidence(arm, judgment: judgment, attempt: attempt)
                }
            }
        } else {
            ContentUnavailableView("Case Evidence", systemImage: "doc.text.magnifyingglass",
                                   description: Text("Select a case to inspect its results."))
        }
    }

    private func armEvidence(_ arm: Experiment.Attempt.Arm, judgment: Experiment.Judgment,
                             attempt: Experiment.Attempt?) -> some View {
        GroupBox(arm.rawValue) {
            VStack(alignment: .leading, spacing: 5) {
                Text(judgment.verdict.rawValue).font(.callout.weight(.semibold))
                Text(judgment.reason).font(.caption).foregroundStyle(.secondary)
                if let attempt {
                    if let duration = attempt.duration {
                        Text(duration.formatted(.number.precision(.fractionLength(1))) + " s")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let estimatedUSD = attempt.estimatedUSD {
                        Text("Runtime estimate: " + estimatedUSD.formatted(.currency(code: "USD").precision(.fractionLength(5))))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(attempt.observations) { event in
                        if event.kind == .finalOutput || event.kind == .actionFinished {
                            evidenceText(event.name, event.detail ?? "—", tint: .primary)
                        }
                        if event.raw != nil {
                            Button(event.name, systemImage: "doc.text") { openedEvidence = .init(arm: arm, event: event) }
                                .buttonStyle(.link)
                                .font(.caption)
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func evidenceText(_ title: String, _ text: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(text).foregroundStyle(tint).font(.callout).textSelection(.enabled)
        }
    }

    private func evidenceSheet(_ selection: EvidenceSelection) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(selection.event.name).font(.title3.bold())
            if let exit = selection.event.exitCode { Text("Exit code \(exit)").font(.callout) }
            ScrollView {
                Text(selection.event.raw ?? "No raw event was reported.")
                    .font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button("Done") { openedEvidence = nil }.keyboardShortcut(.defaultAction)
        }.padding(20).frame(minWidth: 480, minHeight: 290)
    }

    private func confirmationSheet(_ run: PendingRun) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(run.isBatch ? "Run Remaining Cases" : run.arms == [.candidate] ? "Run Candidate" : "Check Baseline").font(.title2.bold())
            Text(run.experiment.environment.provider).textSelection(.enabled)
            Text("\(run.experiment.environment.model) · \(run.experiment.environment.permission)").foregroundStyle(.secondary)
            if run.experiment.environment.runtime == .responses {
                let count = run.arms.count * run.examples.count
                let effort = run.experiment.environment.reasoningEffort ?? "—"
                Text("\(count) Responses API \(count == 1 ? "request" : "requests") at \(effort) effort.")
                    .font(.callout)
            }
            if run.isBatch {
                Text("\(run.examples.count) cases. Model provider charges apply when configured.")
                    .font(.callout)
                if let cost = run.trialCost {
                    Text("Projected runtime estimate: " + (cost * Double(run.examples.count * run.arms.count))
                        .formatted(.currency(code: "USD").precision(.fractionLength(5))))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("The runtime did not report a cost estimate.").font(.caption).foregroundStyle(.secondary)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(run.examples) { example in evidenceText(example.label, example.input, tint: .primary) }
                    if run.arms.contains(.baseline) || run.arms.contains(.repeatBaseline) {
                        if run.experiment.environment.runtime.comparesRemoval {
                            DisclosureGroup("Review baseline script and files") { reviewRevision(run.experiment.baseline) }
                        } else {
                            reviewRevision(run.experiment.baseline)
                        }
                    }
                    if run.arms.contains(.candidate) {
                        if run.experiment.environment.runtime.comparesRemoval {
                            Label("Candidate · Hook removed", systemImage: "minus.circle")
                        } else {
                            reviewRevision(run.experiment.candidate)
                        }
                    }
                    ForEach(run.experiment.fixture) { evidenceText($0.path, $0.text, tint: .primary) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Cancel") { confirmation = nil }.keyboardShortcut(.cancelAction)
                Button("Run") { confirmation = nil; execute(run) }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 540, height: 360)
    }

    private func reviewRevision(_ revision: Experiment.Revision) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            evidenceText(revision.name, revision.text, tint: .primary)
            ForEach(revision.files) { evidenceText($0.path, $0.text, tint: .primary) }
        }
    }

    private var draftDataset: EvaluationDataset? { library?.datasets.first { $0.revisionKey == draft?.dataset } }
    private var draftGrader: EvaluationGrader? { library?.graders.first { $0.revisionKey == draft?.grader } }

    private func binding<Value>(_ path: WritableKeyPath<Draft, Value>) -> Binding<Value> {
        Binding(get: { (draft ?? Draft())[keyPath: path] }, set: { draft?[keyPath: path] = $0 })
    }

    private func useProfile(_ profile: AgentLaunchProfile, content: String, target: ImportTarget) {
        let identity = "\(profile.id.uuidString) / v\(profile.version)"
        if target == .baseline {
            draft?.baseline = content
            draft?.baselineName = profile.versionLabel
            draft?.baselineSource = identity
        } else {
            draft?.candidate = content
            draft?.candidateName = profile.versionLabel
            draft?.candidateSource = identity
        }
    }

    private func startImport(_ target: ImportTarget) {
        importing = target
        showingImport = true
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        guard let importing else { return }
        do {
            for url in try result.get() {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let text = try String(contentsOf: url, encoding: .utf8)
                switch importing {
                case .baseline:
                    draft?.baseline = text
                    draft?.baselineSource = url.path
                case .candidate:
                    draft?.candidate = text
                    draft?.candidateSource = url.path
                case .fixture, .baselineFiles, .candidateFiles:
                    let file = Experiment.FixtureFile(path: url.lastPathComponent, text: text)
                    guard file.isValid else { throw EvaluationExperimentError.invalidDefinition }
                    let list = switch importing {
                    case .baselineFiles: binding(\.baselineFiles)
                    case .candidateFiles: binding(\.candidateFiles)
                    default: binding(\.fixture)
                    }
                    list.wrappedValue.removeAll { $0.path == file.path }
                    list.wrappedValue.append(file)
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    private func load() async {
        do {
            library = try await operations.evaluationLibrary()
            experiments = try await operations.evaluationExperiments()
            profiles = try await operations.agentProfiles().revisions
            if selectedID == nil { selectedID = experiments.first?.id }
        } catch { self.error = error.localizedDescription }
    }

    private func read(_ id: UUID) async {
        do {
            let value = try await operations.evaluationExperiment(id)
            guard selectedID == id else { return }
            saved = value
            if selectedCase == nil { selectedCase = value.experiment.dataset.cases.first?.id }
        } catch { self.error = error.localizedDescription }
    }

    private func saveDraft() {
        guard let draft, let dataset = draftDataset, let grader = draftGrader else { return }
        task = Task {
            defer { task = nil }
            do {
                let id = UUID()
                let removal = draft.runtime.comparesRemoval
                let environment: Experiment.Environment
                if draft.runtime == .responses {
                    guard let route = SessionTurnJudgeRoute.selected, route.model == draft.model else {
                        throw SessionTurnJudgeError.unconfigured
                    }
                    let target = try await operations.experimentInsightTarget(for: route)
                    environment = try await EvaluationExperimentRuntime.retirementEnvironment(
                        for: id, model: draft.model, effort: draft.effort, target: target, fixture: draft.fixture)
                } else {
                    environment = try await EvaluationExperimentRuntime.environment(
                        for: id, runtime: draft.runtime, model: draft.model, provider: draft.endpoint,
                        fixture: draft.fixture)
                }
                let target = [Experiment.Subject.skill, .hook].contains(draft.subject) ? draft.target : draft.subject.rawValue
                let cases = dataset.cases.map { example in
                    (example.id, removal ? Experiment.Expectation.output :
                        (draft.expectations[example.id] ?? CaseCheck()).expectation(for: draft.subject))
                }
                let experiment = Experiment(id: id, created: .now, name: draft.name, subject: draft.subject, target: target,
                    baseline: .init(name: draft.baselineName, source: draft.baselineSource, text: draft.baseline, files: draft.baselineFiles),
                    candidate: removal ? .init(name: "Removed", source: "", text: "") :
                        .init(name: draft.candidateName, source: draft.candidateSource, text: draft.candidate, files: draft.candidateFiles),
                    dataset: dataset, grader: grader, environment: environment, expectations: Dictionary(uniqueKeysWithValues: cases),
                    fixture: draft.fixture, promptPlacement: draft.promptPlacement,
                    instructionScope: draft.subject == .agents && draft.runtime == .codex ? draft.instructionScope : nil)
                try await operations.saveEvaluationExperiment(experiment)
                experiments = try await operations.evaluationExperiments()
                selectedID = id
            } catch { self.error = error.localizedDescription }
        }
    }

    private func execute(_ run: PendingRun) {
        task = Task {
            defer { task = nil }
            do {
                for example in run.examples {
                    for arm in run.arms {
                        try Task.checkCancellation()
                        let attempt = try await operations.runEvaluationAttempt(run.experiment.id, example: example.id, arm: arm)
                        await read(run.experiment.id)
                        if usesUnexpectedResources(attempt, comparedWith: run) {
                            error = "The last attempt exceeded the trial by a factor of ten. Its evidence is saved."
                            return
                        }
                    }
                }
            } catch is CancellationError {
                await read(run.experiment.id)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func usesUnexpectedResources(_ attempt: Experiment.Attempt, comparedWith run: PendingRun) -> Bool {
        func exceedsTrial(_ measured: Double?, _ trial: Double?) -> Bool {
            guard let measured, let trial, trial > 0 else { return false }
            return measured >= trial * 10
        }
        return exceedsTrial(attempt.duration, run.trialDuration) || exceedsTrial(attempt.estimatedUSD, run.trialCost)
    }

    private func tint(_ change: Experiment.Change) -> Color {
        switch change {
        case .improved: .green
        case .regressed: .red
        case .tied, .unverified: .secondary
        }
    }
}
