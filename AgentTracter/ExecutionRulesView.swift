import SwiftUI

struct ExecutionRulesView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var operations: OperationsCoordinator
    @ObservedObject var workspace: Workspace
    @State private var selected: UUID?
    @State private var draft: Draft?
    @State private var saving = false
    @State private var error: String?

    private enum ScopeChoice: String, CaseIterable, Identifiable {
        case unset = "Select scope", session = "One session", template = "One run template", all = "All monitored sessions"
        var id: Self { self }
    }

    private enum ActionChoice: String, CaseIterable, Identifiable {
        case alert = "Alert only", stop = "Stop this turn", model = "Change model"
        var id: Self { self }
    }

    private struct Draft {
        var original: ExecutionRule?
        var name = ""
        var enabled = true
        var scope: ScopeChoice = .unset
        var thread: String?
        var template: UUID?
        var metric: ExecutionRule.Metric = .tokens
        var threshold = ""
        var action: ActionChoice = .alert
        var model = ""

        init(_ rule: ExecutionRule? = nil) {
            guard let rule else { return }
            original = rule
            name = rule.name
            enabled = rule.enabled
            metric = rule.metric
            threshold = String(rule.threshold)
            switch rule.scope {
            case .all: scope = .all
            case .thread(let id):
                scope = .session
                thread = id
            case .template(let id):
                scope = .template
                template = id
            }
            switch rule.action {
            case .alert: action = .alert
            case .stop: action = .stop
            case .changeModel(let id):
                action = .model
                model = id
            }
        }

        var rule: ExecutionRule? {
            let target: ExecutionRule.Scope
            switch scope {
            case .unset: return nil
            case .all: target = .all
            case .session:
                guard let thread else { return nil }
                target = .thread(thread)
            case .template:
                guard let template else { return nil }
                target = .template(template)
            }
            guard let limit = Int64(threshold) else { return nil }
            let control: ExecutionRule.Action
            switch action {
            case .alert: control = .alert
            case .stop: control = .stop
            case .model: control = .changeModel(model.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            var value = ExecutionRule(name: name.trimmingCharacters(in: .whitespacesAndNewlines), enabled: enabled,
                                      scope: target, metric: metric, threshold: limit, action: control)
            if let original { value.id = original.id }
            return value.isValid ? value : nil
        }
    }

    private var sessions: [Session] {
        workspace.sessions.values.sorted {
            ($0.title.lowercased(), $0.id) < ($1.title.lowercased(), $1.id)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Rules").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(16).background(.background)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                if draft == nil, let error {
                    Text(error).font(.caption).foregroundStyle(.red).padding(10)
                }
                HSplitView {
                    VStack(spacing: 0) {
                        Button("New Rule", systemImage: "plus") {
                            selected = nil
                            draft = Draft()
                            error = nil
                        }.disabled(saving).padding(10)
                        List(selection: $selected) {
                            ForEach(operations.executionRules) { rule in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(rule.name).lineLimit(1)
                                    Text(rule.enabled ? rule.metric.title : "Disabled")
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }.tag(rule.id)
                            }
                        }
                        .listStyle(.sidebar)
                        .disabled(saving)
                    }.frame(minWidth: 210, idealWidth: 230, maxWidth: 270)
                    if let editor = Binding($draft) {
                        edit(editor)
                    } else {
                        ContentUnavailableView("Select or create a rule", systemImage: "bell.badge")
                            .frame(minWidth: 465, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }.frame(minHeight: 350)
                Divider()
                journal
            }
        }.frame(width: 790, height: 680).background(.background)
        .task {
            do { try await operations.loadExecutionRules() }
            catch { self.error = error.localizedDescription }
        }
        .onChange(of: selected) { _, id in
            if let rule = operations.executionRules.first(where: { $0.id == id }) {
                draft = Draft(rule)
                error = nil
            }
        }
        .onChange(of: operations.executionHits.first?.id) { workspace.executionNoticeCount = 0 }
    }

    private func edit(_ input: Binding<Draft>) -> some View {
        let value = input.wrappedValue
        return VStack(alignment: .leading, spacing: 0) {
            Form {
                TextField("Name", text: input.name)
                Toggle("Enabled", isOn: input.enabled)
                Picker("Scope", selection: input.scope) {
                    ForEach(ScopeChoice.allCases) { Text($0.rawValue).tag($0) }
                }
                if value.scope == .session {
                    Picker("Session", selection: input.thread) {
                        Text("Select session").tag(nil as String?)
                        if let id = value.thread, workspace.sessions[id] == nil {
                            Text(id).tag(Optional(id))
                        }
                        ForEach(sessions) { session in Text(session.title).tag(Optional(session.id)) }
                    }
                }
                if value.scope == .template {
                    Picker("Template", selection: input.template) {
                        Text("Select template").tag(nil as UUID?)
                        if let id = value.template, !operations.records.templates.contains(where: { $0.id == id }) {
                            Text(id.uuidString).tag(Optional(id))
                        }
                        ForEach(operations.records.templates) { template in Text(template.name).tag(Optional(template.id)) }
                    }
                }
                Picker("Measure", selection: input.metric) {
                    ForEach(ExecutionRule.Metric.allCases) { Text($0.title).tag($0) }
                }
                TextField("Alert or act at", text: input.threshold, prompt: Text("Enter a threshold"))
                    .monospacedDigit()
                if value.metric == .inferenceStall {
                    Text("Requires response notifications. AgentTracter requests them when opening a matching new session.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Picker("On trigger", selection: input.action) {
                    ForEach(ActionChoice.allCases) { Text($0.rawValue).tag($0) }
                }
                if value.action == .model {
                    TextField("Model ID", text: input.model)
                    Text("Requires model switching to be enabled on the connected Codex server.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.formStyle(.grouped).textFieldStyle(.roundedBorder)
            Divider()
            HStack {
                if let error { Text(error).foregroundStyle(.red).font(.caption) }
                Spacer()
                Button("Save Rule") {
                    guard let rule = value.rule else { return }
                    Task { await save(rule, prior: value.original?.revision) }
                }.disabled(saving || value.rule == nil)
            }.padding(10)
        }.frame(minWidth: 465, maxWidth: .infinity, maxHeight: .infinity)
    }

    private var journal: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Rule activity").font(.headline)
            if operations.executionHits.isEmpty {
                Text("No rules have triggered").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(operations.executionHits) {
                    TableColumn("Rule") { hit in Text(hit.rule.name).lineLimit(1) }
                    TableColumn("Observed") { hit in
                        Text(hit.lowerBound ? "≥ \(hit.measured.formatted())" : hit.measured.formatted())
                            .help(hit.rule.metric.title)
                    }.width(80)
                    TableColumn("Session") { hit in
                        Text(workspace.sessions[hit.thread]?.title ?? hit.thread)
                            .lineLimit(1).help(hit.thread)
                    }
                    TableColumn("Result") { hit in
                        Text(result(hit.outcome)).help(hit.detail ?? result(hit.outcome))
                    }.width(130)
                    TableColumn("Time") { hit in
                        Text(hit.at, format: .dateTime.month().day().hour().minute())
                    }.width(120)
                }
            }
        }.padding(14).frame(minHeight: 170, maxHeight: 220)
    }

    private func result(_ outcome: ExecutionRuleHit.Outcome) -> String {
        switch outcome {
        case .alert: "Alert"
        case .dispatching, .unconfirmed: "Unconfirmed"
        case .accepted: "Request accepted"
        case .skipped: "Skipped"
        case .failed: "Rejected"
        }
    }

    private func save(_ rule: ExecutionRule, prior: UUID?) async {
        saving = true
        defer { saving = false }
        error = nil
        do {
            try await operations.saveExecutionRule(rule, replacing: prior)
            selected = rule.id
            if let saved = operations.executionRules.first(where: { $0.id == rule.id }) {
                draft = Draft(saved)
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
