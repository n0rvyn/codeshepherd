import SwiftUI

struct SessionTurnJudgeSettings: View {
    @ObservedObject var workspace: Workspace
    @AppStorage(SessionTurnJudgeRoute.providerKey) private var provider = ""
    @AppStorage(SessionTurnJudgeRoute.modelKey) private var model = ""
    @State private var providers: [AgentProviderChoice] = []
    @State private var models: [AgentModelChoice] = []
    @State private var loading = false
    @State private var error: String?
    @State private var keyDraft = ""
    @State private var keySaved = false
    @State private var keyError: String?

    var body: some View {
        Form {
            Picker("Provider", selection: Binding(get: { provider }, set: { value in
                model = ""
                resetKeyField()
                provider = value
            })) {
                Text("Choose a provider").tag("")
                if !provider.isEmpty && !providers.contains(where: { $0.id == provider }) {
                    Text(provider).tag(provider)
                }
                ForEach(providers) { Text($0.name).tag($0.id) }
            }
            Picker("Model", selection: $model) {
                Text("Choose a model").tag("")
                if !model.isEmpty && !models.contains(where: { $0.id == model }) {
                    Text(model).tag(model)
                }
                ForEach(models) { Text($0.name).tag($0.id) }
            }
            .disabled(provider.isEmpty || loading)
            if loading { ProgressView().controlSize(.small) }
            if let error { Text(error).foregroundStyle(.secondary) }
            if let choice = providers.first(where: { $0.id == provider }),
               let target = try? EvaluationJudgeTarget(provider: choice) {
                LabeledContent("Endpoint", value: target.endpoint.absoluteString)
                    .textSelection(.enabled)
                if target.credentialEnvironment != nil {
                    SecureField("API key", text: $keyDraft, prompt: Text(keySaved ? "Enter a replacement key" : "Paste API key"))
                        .onSubmit { if !keyDraft.isEmpty { saveKey(for: target) } }
                    HStack {
                        if keySaved {
                            Label("Key saved", systemImage: "checkmark.circle")
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if keySaved {
                            Button("Remove Key", role: .destructive) { removeKey(for: target) }
                        }
                        Button("Save Key") { saveKey(for: target) }
                            .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if let keyError { Text(keyError).foregroundStyle(.red) }
                }
            }
        }
        .formStyle(.grouped)
        .task(id: provider) {
            let selection = provider
            loading = true
            error = nil
            models = []
            resetKeyField()
            do {
                let choices = try await workspace.configuredProviders()
                try Task.checkCancellation()
                providers = choices.filter { (try? EvaluationJudgeTarget(provider: $0)) != nil }
                if !selection.isEmpty {
                    if let choice = providers.first(where: { $0.id == selection }),
                       let target = try? EvaluationJudgeTarget(provider: choice), target.credentialEnvironment != nil {
                        do { keySaved = try SessionTurnJudgeKeychain.contains(target) }
                        catch { keyError = error.localizedDescription }
                    }
                    let available = try await workspace.configuredModels(provider: selection)
                    try Task.checkCancellation()
                    models = available
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            if !Task.isCancelled { loading = false }
        }
    }

    private func resetKeyField() {
        keyDraft = ""
        keySaved = false
        keyError = nil
    }

    private func saveKey(for target: EvaluationJudgeTarget) {
        do {
            try SessionTurnJudgeKeychain.save(keyDraft, for: target)
            keyDraft = ""
            keySaved = true
            keyError = nil
        } catch {
            keyError = error.localizedDescription
        }
    }

    private func removeKey(for target: EvaluationJudgeTarget) {
        do {
            try SessionTurnJudgeKeychain.remove(target)
            resetKeyField()
        } catch {
            keyError = error.localizedDescription
        }
    }
}

struct SessionTurnJudgePanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var judgments: SessionTurnJudgments
    let event: Activity
    let title: String
    let open: (Activity) -> Void
    var turnPicker: AnyView? = nil
    var activityChart: AnyView? = nil

    @State private var preparing = false
    @State private var pending: Review?
    @State private var preparationError: String?
    @State private var showingConversation = false
    @SessionRemembered("insight.turnEvidenceOpen") private var turnEvidenceOpen = false

    private var turn: SessionInsightTurn { SessionInsightTurn(event) }
    var body: some View {
        let report = judgments.reports[turn]
        let events = workspace.activities(in: event.thread, turn: event.turn)
        let hasReply = events.contains {
            $0.kind == "agentMessage" && $0.messagePhase == "final_answer" && $0.finished != nil && $0.detail?.isEmpty == false
        }
        let timing = workspace.turns[event.turn].flatMap { span -> SessionInsightTurnTiming? in
            guard span.finished != nil, span.thread == event.thread else { return nil }
            return SessionInsightTurnTiming(turn: span, activities: events, requests: workspace.requests.values.filter {
                $0.thread == span.thread && $0.turn == span.id
            })
        }
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                if let turnPicker { turnPicker } else { Text(title).font(.headline) }
                if report == nil {
                    Label(hasReply ? "Not judged" : "No final reply", systemImage: "circle.dashed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if preparing || judgments.running.contains(turn) { ProgressView().controlSize(.small) }
                Button("Judge this turn") { prepare() }
                    .disabled(!hasReply || preparing || judgments.running.contains(turn))
            }
            if let timing {
                SessionInsightTurnTimingChart(timing: timing, open: open) { request in
                    workspace.closeWorkflowTurn()
                    workspace.revealWorkflowRequest(request)
                }
            } else {
                Label(workspace.liveTurns[event.thread] == event.turn ? "Turn in progress" : "Turn timing unavailable",
                      systemImage: "clock")
                    .foregroundStyle(.secondary)
            }
            if let error = preparationError ?? judgments.errors[turn] {
                Text(error).foregroundStyle(.red)
                if SessionTurnJudgeRoute.selected == nil || error == SessionTurnJudgeError.missingKey.localizedDescription {
                    SettingsLink { Text("Open Settings") }
                }
            }
            if let report { findingCard(report) }
            if let activityChart { activityChart }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: $showingConversation) {
            if let report {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Discuss judgment").font(.title2.bold())
                    findingCard(report, showsConversationButton: false)
                    SessionInsightConversation(workspace: workspace, context: report.chat)
                    HStack {
                        Spacer()
                        Button("Done") { showingConversation = false }.keyboardShortcut(.cancelAction)
                    }
                }
                .padding(18)
                .frame(width: 540)
            }
        }
        .sheet(item: $pending) { review in
            SessionTurnJudgeReview(review: review) { request, body in
                pending = nil
                Task {
                    await judgments.judge(request, body: body, route: review.route,
                                          target: review.target, workspace: workspace)
                }
            }
        }
    }

    private func prepare() {
        preparationError = nil
        guard let route = SessionTurnJudgeRoute.selected else {
            preparationError = SessionTurnJudgeError.unconfigured.localizedDescription
            return
        }
        preparing = true
        Task {
            defer { preparing = false }
            do {
                let target = try await route.target(in: workspace)
                if target.credentialEnvironment != nil, try !SessionTurnJudgeKeychain.contains(target) {
                    throw SessionTurnJudgeError.missingKey
                }
                let events = workspace.activities(in: turn.thread)
                let start = workspace.turns[turn.turn].flatMap { $0.thread == turn.thread ? $0.started : nil }
                let request = try SessionTurnJudgeRequest(turn: turn, events: events, includeEarlier: false, turnStart: start)
                let earlier = try SessionTurnJudgeRequest(turn: turn, events: events, includeEarlier: true, turnStart: start)
                pending = Review(route: route, target: target, request: request,
                                 body: try request.body(model: route.model),
                                 earlier: earlier.events.count > request.events.count ? earlier : nil,
                                 earlierBody: earlier.events.count > request.events.count ? try earlier.body(model: route.model) : nil)
            } catch {
                preparationError = error.localizedDescription
            }
        }
    }

    private func findingCard(_ report: SessionTurnJudgments.Report, showsConversationButton: Bool = true) -> some View {
        let result = report.result
        let hasClaim = !result.claim.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let color: Color = if hasClaim {
            switch result.verdict {
            case .supported: .green
            case .contradicted: .red
            case .insufficientEvidence: .orange
            }
        } else { .secondary }
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                StatusBadge(title: hasClaim ? result.verdict.title : "No completion claim", tint: color)
                if showsConversationButton {
                    Spacer()
                    Button("Discuss", systemImage: "bubble.left.and.bubble.right") { showingConversation = true }
                        .controlSize(.small)
                }
            }
            SessionInsightMarkdown(source: result.explanation)
            if let next = result.nextCheck {
                Label {
                    SessionInsightMarkdown(source: next)
                } icon: {
                    Image(systemName: "arrow.right.circle")
                }
                .foregroundStyle(color)
            }
            DisclosureGroup("View evidence", isExpanded: $turnEvidenceOpen) {
                VStack(alignment: .leading, spacing: 7) {
                    if hasClaim { Text(result.claim).textSelection(.enabled) }
                    if let missing = result.missingEvidence { Text(missing).textSelection(.enabled) }
                    ForEach([result.claimEvent] + result.evidence.filter { $0 != result.claimEvent }, id: \.self) { ref in
                        if let id = report.activityIDs[ref], let activity = workspace.workflowActivity(id) {
                            let label = result.eventLabels?.first { $0.eventID == ref }?.label ?? activity.diagnosticTitle
                            Button {
                                showingConversation = false
                                open(activity)
                            } label: {
                                Label(label, systemImage: "arrow.up.right").lineLimit(1)
                            }
                            .buttonStyle(.link)
                        } else {
                            Text("Event unavailable").foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.top, 7)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(color.opacity(0.6)) }
    }

    struct Review: Identifiable {
        let id = UUID()
        let route: SessionTurnJudgeRoute
        let target: EvaluationJudgeTarget
        let request: SessionTurnJudgeRequest
        let body: Data
        let earlier: SessionTurnJudgeRequest?
        let earlierBody: Data?
    }
}

private struct SessionTurnJudgeReview: View {
    let review: SessionTurnJudgePanel.Review
    let send: (SessionTurnJudgeRequest, Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var includeEarlier = false

    var body: some View {
        let request = includeEarlier ? review.earlier ?? review.request : review.request
        let body = includeEarlier ? review.earlierBody ?? review.body : review.body
        VStack(alignment: .leading, spacing: 12) {
            Text("Review turn judgment request").font(.title2.bold())
            LabeledContent("Endpoint", value: review.target.endpoint.absoluteString)
            LabeledContent("Model", value: review.route.model)
            if review.earlier != nil {
                Toggle("Include earlier recorded evidence from this agent", isOn: $includeEarlier)
            }
            Text("Review the redacted evidence before sending. The provider can charge for this request.")
                .foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    Text(SessionTurnJudgeRequest.rules).foregroundStyle(.secondary)
                    ForEach(request.events, id: \.id) { event in
                        Divider()
                        Text(event.id + " · " + event.kind.replacingOccurrences(of: "_", with: " ").capitalized
                             + (event.scope == "earlier_turn" ? " · Earlier turn" : ""))
                            .font(.headline)
                        if let status = event.status { Text(status) }
                        if let code = event.exitCode { Text("Exit \(code)") }
                        if event.endedWithTurn == true { Text("Ended with turn") }
                        if let text = event.text { Text(text) }
                        if let output = event.output { Text(output).font(.system(.callout, design: .monospaced)) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
            Divider()
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Send for Judgment") { send(request, body) }.buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 650, height: 520)
    }
}

struct SessionInsightTurnTiming {
    struct Segment: Identifiable {
        let title: String
        let seconds: TimeInterval
        let tint: Color

        var id: String { title }
    }

    enum Source {
        case tool(Activity)
        case request(HumanRequest)

        var id: String {
            switch self {
            case .tool(let activity): activity.id
            case .request(let request): request.id
            }
        }

        var title: String {
            switch self {
            case .tool(let activity):
                if let command = activity.command { return WorkflowOverviewLabel.commandLabel(command) }
                return activity.diagnosticTitle
            case .request(let request): return request.title
            }
        }
    }

    let elapsed: TimeInterval
    let segments: [Segment]
    let longest: (source: Source, seconds: TimeInterval)?
    let untimedTools: Int

    init?(turn: TurnSpan, activities: [Activity], requests: [HumanRequest]) {
        guard let start = turn.started, let end = turn.finished, end > start else { return nil }
        let bounds = DateInterval(start: start, end: end)
        var untimed = 0
        let tools = activities.compactMap { tool -> (Source, DateInterval)? in
            guard tool.isToolCall else { return nil }
            guard let interval = tool.workflowToolInterval() else {
                untimed += 1
                return nil
            }
            guard let clipped = bounds.intersection(with: interval), clipped.duration > 0 else { return nil }
            return (.tool(tool), clipped)
        }
        let waits = requests.compactMap { request -> (Source, DateInterval)? in
            guard request.resolvedByServer, request.endedWithTurn != true,
                  let end = request.finished, end > request.started,
                  let clipped = bounds.intersection(with: DateInterval(start: request.started, end: end)),
                  clipped.duration > 0 else { return nil }
            return (.request(request), clipped)
        }
        elapsed = bounds.duration
        untimedTools = untimed
        let measured = tools + waits
        let toolTime = WorkflowAgentTiming.coveredTime(tools.map(\.1)) ?? 0
        let waitTime = WorkflowAgentTiming.coveredTime(waits.map(\.1)) ?? 0
        let covered = WorkflowAgentTiming.coveredTime(measured.map(\.1)) ?? 0
        let overlap = min(toolTime, waitTime, max(0, toolTime + waitTime - covered))
        segments = [
            Segment(title: "Tools only", seconds: toolTime - overlap, tint: .teal),
            Segment(title: "Human wait only", seconds: waitTime - overlap, tint: .orange),
            Segment(title: "Overlap", seconds: overlap, tint: .purple),
            Segment(title: "Unattributed", seconds: max(0, elapsed - covered), tint: .secondary)
        ]
        longest = measured.max { ($0.1.duration, $0.0.id) < ($1.1.duration, $1.0.id) }
            .map { ($0.0, $0.1.duration) }
    }
}

private struct SessionInsightTurnTimingChart: View {
    let timing: SessionInsightTurnTiming
    let open: (Activity) -> Void
    let openRequest: (HumanRequest) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Where time went").font(.headline)
                Spacer()
                Text(WorkflowAgentTiming.durationLabel(timing.elapsed))
                    .font(.title3.weight(.semibold).monospacedDigit())
                    .accessibilityLabel("Turn elapsed time, \(WorkflowAgentTiming.durationLabel(timing.elapsed))")
            }
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    ForEach(timing.segments.filter { $0.seconds > 0 }) { segment in
                        Rectangle().fill(segment.tint)
                            .frame(width: proxy.size.width * segment.seconds / timing.elapsed)
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 12)
            .accessibilityHidden(true)
            HStack(alignment: .top, spacing: 16) {
                ForEach(timing.segments) { segment in
                    VStack(alignment: .leading, spacing: 4) {
                        Label {
                            Text(segment.title).foregroundStyle(.secondary)
                        } icon: {
                            Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(segment.tint)
                        }
                        .font(.caption)
                        .help(segment.id == "Overlap" ? "A recorded tool and human wait were active at the same time." :
                            segment.id == "Unattributed" ? "Elapsed time outside the recorded tools and human waits." : segment.title)
                        Text(WorkflowAgentTiming.durationLabel(segment.seconds))
                            .font(.callout.weight(.semibold).monospacedDigit())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
            }
            if timing.untimedTools > 0 {
                Label("\(timing.untimedTools.formatted()) tools without timing", systemImage: "clock.badge.questionmark")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let longest = timing.longest {
                Divider()
                HStack(spacing: 10) {
                    Text("Longest recorded").font(.caption).foregroundStyle(.secondary)
                    Button {
                        switch longest.source {
                        case .tool(let activity): open(activity)
                        case .request(let request): openRequest(request)
                        }
                    } label: {
                        Label(longest.source.title, systemImage: "arrow.up.right").lineLimit(1)
                    }
                    .buttonStyle(.link)
                    .help("Open original event in Workflow")
                    .background { WorkView.sessionInsightProbe("workflow:" + longest.source.id) }
                    Spacer(minLength: 0)
                    Text(WorkflowAgentTiming.durationLabel(longest.seconds)).monospacedDigit()
                }
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.quaternary) }
    }
}

struct SessionInsightMarkdown: View {
    let source: String

    var body: some View {
        let blocks = source.components(separatedBy: "```")
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { offset, block in
                if offset.isMultiple(of: 2) {
                    let lines = block.trimmingCharacters(in: .newlines).components(separatedBy: "\n")
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        if let title = line.wholeMatch(of: /#{1,6} (.+)/) {
                            inline(String(title.1)).font(.headline)
                        } else if let bullet = line.wholeMatch(of: /\s*[-*+] (.+)/) {
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Text("•").accessibilityHidden(true)
                                inline(String(bullet.1))
                            }
                        } else if !line.isEmpty {
                            inline(line)
                        }
                    }
                } else {
                    let code = block.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                    ScrollView(.horizontal) {
                        Text(code.count > 1 ? String(code[1]).trimmingCharacters(in: .newlines) : block)
                            .font(.system(.callout, design: .monospaced))
                            .padding(7)
                    }
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 5))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    private func inline(_ source: String) -> Text {
        var value = (try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(source)
        // Open evidence through native controls rather than arbitrary model-generated URLs.
        value.link = nil
        return Text(value)
    }
}

struct SessionInsightConversation: View {
    let workspace: Workspace
    let context: SessionInsightChatContext
    @State private var draft = ""
    @State private var pending: String?
    @State private var exchanges: [SessionInsightChatContext.Exchange] = []
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !exchanges.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(exchanges) { exchange in
                            Text(exchange.question).textSelection(.enabled)
                                .padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                                .frame(maxWidth: .infinity, alignment: .trailing)
                            SessionInsightMarkdown(source: exchange.answer)
                        }
                    }
                }
                .frame(height: 220)
                .defaultScrollAnchor(.bottom)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack(spacing: 8) {
                TextField("Ask a follow-up", text: $draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                    .disabled(pending != nil)
                if pending != nil {
                    ProgressView().controlSize(.small).accessibilityLabel("Waiting for reply")
                }
                Button("Send", systemImage: "arrow.up") {
                    pending = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(pending != nil || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Text(context.route.model).font(.caption2).foregroundStyle(.secondary)
        }
        .task(id: pending) {
            guard let question = pending else { return }
            error = nil
            do {
                let exchange = try await context.ask(question, exchanges: exchanges, in: workspace)
                exchanges.append(exchange)
                draft = ""
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            if !Task.isCancelled { pending = nil }
        }
    }
}
