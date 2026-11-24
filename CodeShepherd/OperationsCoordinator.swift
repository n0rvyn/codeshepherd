import AppKit

struct TraceReplyPreview: Equatable {
    enum Selection: Hashable {
        case producerLinked
        case sameTurn(itemID: String)
    }

    let selection: Selection
    let itemID: String
    let thread: String
    let turn: String
    let text: String
    let originalDigest: String
    let changedByRedaction: Bool

    init(selection: Selection, response: RunResponse) {
        self.selection = selection
        itemID = response.id
        thread = response.thread
        turn = response.turn
        let redacted = EvaluationPrivacy.redact(response.text)
        text = redacted
        originalDigest = EvaluationPrivacy.digest(response.text)
        changedByRedaction = redacted != response.text
    }
}

struct TraceReplyChoice: Identifiable {
    let id: TraceReplyPreview.Selection
    let itemID: String
}

@MainActor
final class OperationsCoordinator: ObservableObject {
    @Published private(set) var records = OperationsStore.Snapshot()
    @Published private(set) var executionRules: [ExecutionRule] = []
    @Published private(set) var executionHits: [ExecutionRuleHit] = []
    @Published private(set) var securityAuditRevision = 0
    @Published private(set) var evidenceRevision = 0
    @Published private(set) var workflowRevision = 0
    @Published private(set) var agentProfileRevision = 0
    @Published var error: String?

    private weak var workspace: Workspace?
    private let store: OperationsStore
    private let threadSettings: JSONObject
    private let effort: String?
    private var ticker: Task<Void, Never>?
    private var availableSince = Date.now
    private var asleep = false
    private var workspaceObservers: [NSObjectProtocol] = []
    private var processing = false
    private var nextRecoveryAttempt = Date.distantPast
    private var nextWorkflowCapture: [UUID: Date] = [:]
    private var nextWorkflowInterrupt: [UUID: Date] = [:]
    private var executionTurns: [String: ExecutionRuleTurn] = [:]
    private var executionConnection = UUID()
    private var auditTail: Task<Void, Never>?

    init(workspace: Workspace, store: OperationsStore, threadSettings: JSONObject = [:], effort: String? = nil) {
        self.workspace = workspace
        self.store = store
        self.threadSettings = threadSettings
        self.effort = effort
    }

    func priceVersions() async throws -> [FinOpsRate] { try await store.priceVersions() }

    func savePrice(_ price: FinOpsRate) async throws { try await store.savePrice(price) }

    func finOpsAttribution() async throws -> [FinOpsAttribution] { try await store.finOpsAttribution() }

    func saveFinOpsAttribution(_ value: FinOpsAttribution) async throws { try await store.saveFinOpsAttribution(value) }

    func finOpsBills() async throws -> [FinOpsBillingSnapshot] { try await store.finOpsBills() }

    func saveFinOpsBill(_ snapshot: FinOpsBillingSnapshot) async throws { try await store.saveFinOpsBill(snapshot) }

    func evaluationLibrary() async throws -> EvaluationLibrary { try await store.evaluationLibrary() }

    func experimentInsightTarget(for route: SessionTurnJudgeRoute) async throws -> EvaluationJudgeTarget {
        guard let workspace else { throw SessionTurnJudgeError.unconfigured }
        return try await route.target(in: workspace)
    }

    func evaluationExperiments() async throws -> [EvaluationExperiment] { try await store.evaluationExperiments() }

    func evaluationExperiment(_ id: UUID) async throws -> EvaluationExperiment.Saved {
        try await store.evaluationExperiment(id)
    }

    func saveEvaluationExperiment(_ value: EvaluationExperiment) async throws {
        try await store.saveEvaluationExperiment(value)
    }

    @discardableResult
    func runEvaluationAttempt(_ id: UUID, example: UUID, arm: EvaluationExperiment.Attempt.Arm) async throws -> EvaluationExperiment.Attempt {
        let prior = try await store.evaluationExperiment(id)
        guard let value = prior.experiment.dataset.cases.first(where: { $0.id == example }) else {
            throw EvaluationExperimentError.attemptUnavailable
        }
        try Task.checkCancellation()
        let claim = try await store.claimEvaluationAttempt(id, example: example, arm: arm)
        let attempt = await EvaluationExperimentRuntime.run(prior.experiment, example: value, arm: arm, id: claim)
        try await store.finishEvaluationAttempt(attempt, experiment: id)
        return attempt
    }


    func promotionDraft(check id: UUID, version: Int) async throws -> EvaluationDataset.Example {
        try await store.promotionDraft(check: id, version: version)
    }

    func promotionDraft(from evidence: TraceCandidate.Evidence, label: String,
                        check: EvalTextCheck) async throws -> EvaluationDataset.Example {
        guard let workspace, let source = evidence.traceSource else {
            throw EvaluationDatasetError.traceEvidenceUnavailable
        }
        _ = try await workspace.telemetry.verifiedTraceSpan(for: evidence)
        return EvaluationDataset.Example(label: EvaluationPrivacy.redact(label), input: "", original: "",
                                         expected: "", check: check, reviewed: false, traceSource: source)
    }

    func previewTraceReply(from evidence: TraceCandidate.Evidence,
                           selection: TraceReplyPreview.Selection) async throws -> TraceReplyPreview? {
        guard let workspace else { throw EvaluationDatasetError.traceEvidenceUnavailable }
        let response: RunResponse
        switch selection {
        case .producerLinked:
            guard let exact = try await workspace.exactFinalResponse(for: evidence) else { return nil }
            response = exact
        case .sameTurn(let itemID):
            let matches = try await workspace.finalResponsesInTraceTurn(for: evidence).filter { $0.id == itemID }
            guard matches.count == 1, let match = matches.first else { return nil }
            response = match
        }
        return TraceReplyPreview(selection: selection, response: response)
    }

    func traceReplyChoices(from evidence: TraceCandidate.Evidence) async throws -> [TraceReplyChoice] {
        guard let workspace else { throw EvaluationDatasetError.traceEvidenceUnavailable }
        if let exact = try await workspace.exactFinalResponse(for: evidence) {
            return [.init(id: .producerLinked, itemID: exact.id)]
        }
        return try await workspace.finalResponsesInTraceTurn(for: evidence).map {
            .init(id: .sameTurn(itemID: $0.id), itemID: $0.id)
        }
    }

    func saveTracePromotion(_ draft: EvaluationDataset, exampleID: UUID, evidence: TraceCandidate.Evidence,
                            approvedReply: TraceReplyPreview?) async throws -> EvaluationDataset {
        guard let workspace, var source = evidence.traceSource,
              let position = draft.cases.firstIndex(where: { $0.id == exampleID }),
              draft.cases[position].traceSource == source else { throw EvaluationDatasetError.traceEvidenceUnavailable }
        guard draft.cases[position].input.isEmpty,
              approvedReply != nil || draft.cases[position].original.isEmpty else {
            throw EvaluationDatasetError.traceContentUnapproved
        }
        var value = draft
        if let approvedReply {
            let current = try await previewTraceReply(from: evidence, selection: approvedReply.selection)
            guard current == approvedReply,
                  value.cases[position].original.isEmpty || value.cases[position].original == approvedReply.text else {
                throw EvaluationDatasetError.traceReplyChanged
            }
            source.reply = .init(itemID: approvedReply.itemID,
                                 association: approvedReply.selection == .producerLinked ? .producerLinked : .sameTurn,
                                 originalDigest: approvedReply.originalDigest,
                                 reviewedDigest: EvaluationPrivacy.digest(approvedReply.text))
            value.cases[position].traceSource = source
            value.cases[position].original = approvedReply.text
        } else {
            _ = try await workspace.telemetry.verifiedTraceSpan(for: evidence)
        }
        return try await store.saveEvaluationDataset(value)
    }

    func saveEvaluationDataset(_ draft: EvaluationDataset) async throws -> EvaluationDataset {
        try await store.saveEvaluationDataset(draft)
    }

    func saveEvaluationGrader(_ draft: EvaluationGrader) async throws -> EvaluationGrader {
        try await store.saveEvaluationGrader(draft)
    }

    func saveEvaluationCandidate(_ draft: EvaluationCandidate) async throws -> EvaluationCandidate {
        try await store.saveEvaluationCandidate(draft)
    }

    func compareEvaluation(dataset: EvaluationDataset, grader: EvaluationGrader,
                           baseline: EvaluationCandidate, candidate: EvaluationCandidate) async throws -> EvaluationComparison {
        try await store.compareEvaluation(dataset: dataset, grader: grader, baseline: baseline, candidate: candidate)
    }

    func importEvaluation(_ package: EvaluationPackage) async throws { try await store.importEvaluation(package) }

    func judgeReports(grader: EvaluationGrader) async throws -> [EvaluationJudgeReport] {
        try await store.judgeReports(grader: grader)
    }

    func prepareJudgeExecution(_ input: EvaluationJudgeInput) async throws -> EvaluationJudgeTarget {
        guard let workspace else { throw EvaluationJudgeExecutionError.unsupportedProvider }
        try await store.verifyJudgeInput(input)
        let providers = try await workspace.configuredProviders()
        guard let provider = providers.first(where: { $0.id == input.definition.provider }),
              try await workspace.configuredModels(provider: provider.id).contains(where: { $0.id == input.definition.model })
        else { throw EvaluationJudgeExecutionError.unsupportedProvider }
        return try EvaluationJudgeTarget(provider: provider)
    }

    func runJudge(_ input: EvaluationJudgeInput, confirmedTarget: EvaluationJudgeTarget) async throws -> EvaluationJudgeReport {
        guard try await prepareJudgeExecution(input) == confirmedTarget else {
            throw EvaluationJudgeExecutionError.routeChanged
        }
        let (first, second) = try await EvaluationJudgeExecutor.run(input, target: confirmedTarget)
        return try await store.recordJudgeReport(input: input, first: first, second: second)
    }

    func recordJudgeReport(input: EvaluationJudgeInput, first: EvaluationJudgeMeasurement,
                           second: EvaluationJudgeMeasurement) async throws -> EvaluationJudgeReport {
        try await store.recordJudgeReport(input: input, first: first, second: second)
    }

    func securityAudit() async throws -> [SecurityAuditEvent] { try await store.securityAudit() }

    func checkMCPIntegrity(thread: String?) async throws -> MCPIntegritySnapshot {
        guard let workspace else { throw RPCError.offline }
        let snapshot = try await workspace.collectMCPIntegrity(thread: thread)
        try await store.recordMCPCheck(snapshot)
        return snapshot
    }

    func lastMCPCheck(scope: MCPIntegrityScope?) async throws -> MCPIntegritySnapshot? {
        try await store.lastMCPCheck(scope: scope)
    }

    func mcpBaseline(_ scope: MCPIntegrityScope) async throws -> MCPIntegritySnapshot? {
        try await store.mcpBaseline(scope)
    }

    func approveMCPBaseline(_ snapshot: MCPIntegritySnapshot) async throws {
        try await store.approveMCPBaseline(snapshot.id)
    }

    func evidenceSnapshots() async throws -> [SourceEvidence] { try await store.evidenceSnapshots() }

    func evidenceLibrary() async throws -> EvidenceLibrary { try await store.evidenceLibrary() }

    func linkEvidence(_ read: EvidenceRead, response id: String, pointer: String) async throws {
        guard let workspace,
              let output = try await workspace.evidenceResponses(thread: read.thread, turn: read.turn)
                .first(where: { $0.id == id }) else { throw SourceEvidenceError.unavailable }
        _ = try await store.saveEvidenceLink(read: read.id, response: output, pointer: pointer)
        evidenceRevision &+= 1
    }

    func verifyEvidenceLink(_ link: EvidenceFieldLink) async throws -> Bool {
        try await store.verifyEvidenceSource(for: link)
        guard let workspace else { throw SourceEvidenceError.unavailable }
        let responses = try await workspace.evidenceResponses(thread: link.thread, turn: link.turn)
        return responses.contains(where: link.matchesResponse)
    }

    func saveEvidence(file: EvidenceFile, source: UUID, title: String, first: Int, last: Int) async throws -> SourceEvidence {
        let snapshot = try await store.saveEvidence(file: file, source: source, title: title, first: first, last: last)
        evidenceRevision &+= 1
        return snapshot
    }

    func evidenceForSharing(_ ids: Set<UUID>) async throws -> [SourceEvidence] {
        var snapshots: [SourceEvidence] = []
        for id in ids.sorted(by: { $0.uuidString < $1.uuidString }) {
            snapshots.append(try await store.evidenceSnapshot(id))
        }
        return snapshots
    }

    func prepareEvidenceRead(_ id: UUID, thread: String, turn: String, call: String) async throws -> (SourceEvidence, EvidenceRead) {
        let prepared = try await store.prepareEvidenceRead(id, thread: thread, turn: turn, call: call)
        evidenceRevision &+= 1
        return prepared
    }

    func finishEvidenceRead(_ read: EvidenceRead) async throws {
        try await store.finishEvidenceRead(read)
        evidenceRevision &+= 1
    }

    func recordSecurityEvent(_ event: SecurityAuditEvent) {
        let previous = auditTail
        auditTail = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            do {
                try await store.appendSecurityEvent(event)
                securityAuditRevision &+= 1
            } catch { report(error) }
        }
    }

    func flushSecurityAudit() async { await auditTail?.value }

    func start() {
        guard ticker == nil else { return }
        workspace?.operationsObserver = self
        availableSince = .now
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.asleep = true }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.availableSince = .now
                    self?.asleep = false
                }
            }
        ]
        ticker = Task { [weak self] in
            do { try await self?.reload() } catch { self?.report(error) }
            do { try await self?.loadExecutionRules() } catch { self?.report(error) }
            var ownsSchedule = false
            while !Task.isCancelled, let self {
                do {
                    if !ownsSchedule {
                        ownsSchedule = try await self.store.acquireScheduler()
                        if !ownsSchedule {
                            try await Task.sleep(for: .seconds(3))
                            self.availableSince = .now
                            continue
                        }
                        try await self.reload()
                    }
                    try await self.tick(now: .now, availableSince: self.availableSince)
                    try await Task.sleep(for: .seconds(1))
                } catch is CancellationError {
                    break
                } catch {
                    self.report(error)
                    try? await Task.sleep(for: .seconds(3))
                }
            }
        }
    }

    func stop() {
        if workspace?.operationsObserver === self { workspace?.operationsObserver = nil }
        resetExecutionConnection()
        ticker?.cancel()
        ticker = nil
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers { center.removeObserver(observer) }
        workspaceObservers.removeAll()
    }

    func reload() async throws {
        records = try await store.snapshot()
    }

    func loadExecutionRules() async throws {
        executionRules = try await store.executionRules()
        executionHits = try await store.executionHits()
    }

    func saveExecutionRule(_ draft: ExecutionRule, replacing prior: UUID? = nil) async throws {
        var revision = draft
        revision.revision = UUID()
        try await store.saveExecutionRule(revision, replacing: prior)
        try await loadExecutionRules()
    }

    func resetExecutionConnection() {
        executionTurns.removeAll()
        executionConnection = UUID()
    }

    func observeExecutionStart(thread: String, turn: String, fresh: Bool) {
        guard executionTurns[thread]?.id != turn else { return }
        executionTurns[thread] = ExecutionRuleTurn(id: turn, fresh: fresh)
    }

    func observeExecutionEnd(thread: String, turn: String) {
        if executionTurns[thread]?.id == turn { executionTurns.removeValue(forKey: thread) }
    }

    func forgetExecutionThread(_ thread: String) { executionTurns.removeValue(forKey: thread) }

    func observeExecutionTokens(thread: String, turn: String, usage: JSONObject, at date: Date) {
        let rules = matchingExecutionRules(thread: thread) { $0.measuresTokens }
        guard var current = executionTurns[thread], current.id == turn,
              let tokens = current.observeTokens(usage, at: date)
        else { return }
        assess(&current, against: rules, thread: thread, lowerBound: !current.fresh, at: date) { rule in
            rule.metric == .tokenVelocity ? tokens.recent : tokens.total
        }
    }

    func observeExecutionTool(thread: String, turn: String, item: JSONObject, at date: Date) {
        let rules = matchingExecutionRules(thread: thread) { !$0.measuresTokens }
        guard !rules.isEmpty,
              var current = executionTurns[thread], current.id == turn else { return }
        let repeats = current.observeTool(item)
        if let repeats {
            assess(&current, against: rules.filter { $0.metric == .repeatedTool }, thread: thread,
                   lowerBound: false, at: date) { _ in repeats }
        } else {
            executionTurns[thread] = current
        }
    }

    func wantsExecutionResponses(template: UUID?) -> Bool {
        executionRules.contains {
            $0.enabled && $0.metric == .inferenceStall && $0.scope.matches(thread: "", template: template)
        }
    }

    func observeExecutionResponse(thread: String, turn: String, response: String, at date: Date) {
        let rules = matchingExecutionRules(thread: thread) { $0 == .inferenceStall }
        guard !rules.isEmpty,
              var current = executionTurns[thread], current.id == turn,
              let responses = current.observeResponse(response) else { return }
        assess(&current, against: rules, thread: thread, lowerBound: false, at: date) { _ in responses }
    }

    private func matchingExecutionRules(thread: String, metric: (ExecutionRule.Metric) -> Bool) -> [ExecutionRule] {
        let candidates = executionRules.filter { $0.enabled && metric($0.metric) }
        let hasTemplate = candidates.contains { if case .template = $0.scope { true } else { false } }
        let template = hasTemplate ? records.runs.first(where: { $0.thread == thread })?.template.id : nil
        return candidates.filter { $0.scope.matches(thread: thread, template: template) }
    }

    private func assess(_ current: inout ExecutionRuleTurn, against rules: [ExecutionRule], thread: String,
                        lowerBound: Bool, at date: Date, measurement: (ExecutionRule) -> Int64?) {
        let hits = rules.compactMap { rule -> ExecutionRuleHit? in
            guard let value = measurement(rule), value >= rule.threshold,
                  current.triggered.insert(rule.id).inserted else { return nil }
            return ExecutionRuleHit(rule: rule, thread: thread, turn: current.id, at: date,
                                    measured: value, lowerBound: lowerBound,
                                    outcome: rule.action == .alert ? .alert : .dispatching)
        }
        executionTurns[thread] = current
        guard !hits.isEmpty else { return }
        let connection = executionConnection
        Task { [weak self] in
            guard let self else { return }
            for hit in hits { await handleExecutionHit(hit, connection: connection) }
        }
    }

    private func handleExecutionHit(_ hit: ExecutionRuleHit, connection: UUID) async {
        var hit = hit
        do {
            guard try await store.claimExecutionHit(hit) else { return }
            workspace?.executionNoticeCount &+= 1
            workspace?.recordRuleAttention(hit, isNew: true)
            if hit.rule.action != .alert {
                if connection != executionConnection || executionTurns[hit.thread]?.id != hit.turn ||
                    !executionRules.contains(hit.rule) || workspace == nil {
                    hit.outcome = .skipped
                    hit.detail = ExecutionRuleError.inactiveTurn.localizedDescription
                } else if let workspace {
                    do {
                        let rule = hit.rule
                        try await workspace.applyExecutionAction(rule.action, thread: hit.thread, turn: hit.turn) {
                            self.executionConnection == connection && self.executionRules.contains(rule)
                        }
                        hit.outcome = .accepted
                    } catch let issue as ExecutionRuleError {
                        hit.outcome = issue == .unknownModelSwitchOutcome ? .unconfirmed : .skipped
                        hit.detail = issue.localizedDescription
                    } catch RPCError.rejected(let message) {
                        hit.outcome = .failed
                        hit.detail = message
                    } catch {
                        hit.outcome = .unconfirmed
                        hit.detail = error.localizedDescription
                    }
                }
                try await store.finishExecutionHit(hit)
                workspace?.recordRuleAttention(hit)
            }
            executionHits = try await store.executionHits()
        } catch {
            report(error)
        }
    }

    func saveTemplate(_ draft: RunTemplate) async throws -> RunTemplate {
        let template = try await store.saveTemplate(draft)
        try await reload()
        return template
    }

    func agentProfiles() async throws -> AgentProfileLibrary { try await store.agentProfiles() }

    func saveAgentProfile(_ draft: AgentLaunchProfile) async throws -> AgentLaunchProfile {
        let revision = try await store.saveAgentProfile(draft)
        agentProfileRevision &+= 1
        return revision
    }

    func applyAgentProfile(_ selected: AgentLaunchProfile.Reference,
                           expected: AgentLaunchProfile.Reference?, restore: Bool) async throws -> AgentLaunchProfile {
        let revision = try await store.applyAgentProfile(selected, expected: expected, restore: restore)
        agentProfileRevision &+= 1
        return revision
    }

    func schedule(_ template: RunTemplate, rule: RunSchedule.Rule, first: Date) async throws -> RunSchedule {
        try await schedule(.template(template), rule: rule, first: first)
    }

    func schedule(_ destination: RunSchedule.Destination, rule: RunSchedule.Rule, first: Date) async throws -> RunSchedule {
        let schedule = try await store.schedule(destination: destination, rule: rule, first: first)
        try await reload()
        return schedule
    }

    func setSchedulePaused(_ paused: Bool, id: UUID) async throws {
        try await store.setSchedulePaused(paused, id: id)
        try await reload()
    }

    func runNow(_ template: RunTemplate) async throws -> OperationRun {
        let run = try await store.enqueue(template)
        try await reload()
        return run
    }

    func workflowDefinitions() async throws -> [WorkflowDefinition] { try await store.workflowDefinitions() }
    func workflowExecutions(schedule: UUID? = nil) async throws -> [WorkflowExecution] {
        try await store.workflowExecutions(schedule: schedule)
    }

    func saveWorkflow(_ draft: WorkflowDefinition) async throws -> WorkflowDefinition {
        let saved = try await store.saveWorkflow(draft)
        workflowRevision &+= 1
        return saved
    }

    func startWorkflow(_ value: WorkflowDefinition) async throws -> WorkflowExecution {
        let run = try await store.startWorkflow(value)
        workflowRevision &+= 1
        try await reload()
        return run
    }

    func retryWorkflowStep(workflow id: UUID, step: UUID, prior: UUID) async throws {
        _ = try await store.retryWorkflowStep(workflow: id, step: step, prior: prior)
        workflowRevision &+= 1
        try await reload()
    }

    func stopWorkflowScheduling(_ id: UUID) async throws {
        try await store.stopWorkflowScheduling(id)
        workflowRevision &+= 1
        try await reload()
    }

    func interruptWorkflow(_ id: UUID) async throws {
        try await store.interruptWorkflow(id)
        workflowRevision &+= 1
        try await reload()
    }

    func selectSession(_ run: OperationRun) async {
        guard let thread = run.thread else { return }
        await workspace?.openTelemetrySession(thread)
    }

    func responses(in run: OperationRun) async throws -> [RunResponse] {
        guard run.state == .completed, let thread = run.thread, let turn = run.turn, let workspace else { return [] }
        await workspace.restoreCachedHistory(thread)
        var responses = workspace.operationResponses(thread: thread, turn: turn)
        if responses.isEmpty, workspace.connected {
            await workspace.subscribe(thread, quiet: true)
            _ = try await workspace.refreshOperationTurn(thread: thread, turn: turn, clientMessageID: run.id.uuidString)
            responses = workspace.operationResponses(thread: thread, turn: turn)
        }
        return responses
    }

    func saveEval(run: OperationRun, response: RunResponse, check: RunEval.Check,
                  expected: String, revision: RunEval? = nil) async throws -> RunEval {
        if revision == nil {
            guard try await responses(in: run).contains(response) else { throw OperationsError.unavailableResponse }
        }
        let eval = try await store.saveEval(run: run, response: response, check: check, expected: expected, revision: revision)
        try await reload()
        return eval
    }

    func evaluate(_ eval: RunEval) async throws {
        _ = try await store.evaluate(eval)
        try await reload()
    }

    func tick(now: Date, availableSince: Date) async throws {
        guard !processing, !asleep, let workspace else { return }
        processing = true
        defer { processing = false }
        try Task.checkCancellation()
        if try await store.claimDue(through: now, after: availableSince) {
            workflowRevision &+= 1
            try await reload()
        }
        try await captureWorkflowOutputs(now: now, workspace: workspace)
        if try await store.advanceWorkflows(now: now) {
            workflowRevision &+= 1
            try await reload()
        }
        let unfinished = try await store.unfinishedRuns()
        if !workspace.connected, nextRecoveryAttempt <= now,
           unfinished.contains(where: { $0.state == .running || $0.state == .dispatching }) {
            nextRecoveryAttempt = now.addingTimeInterval(30)
            do { try await workspace.ensureRunConnection() } catch { report(error) }
        }
        for run in unfinished {
            try Task.checkCancellation()
            guard !asleep else { break }
            do {
                switch run.state {
                case .queued: try await prepare(run, workspace: workspace)
                case .ready: try await dispatch(run, workspace: workspace)
                case .dispatching, .running: try await reconcile(run, workspace: workspace, now: now)
                default: break
                }
            } catch {
                report(error)
            }
        }
        if !asleep { try await interruptWorkflowTurns(now: now, workspace: workspace) }
    }

    private func interruptWorkflowTurns(now: Date, workspace: Workspace) async throws {
        let due = try await store.dueWorkflowInterruptions(before: now.addingTimeInterval(-5))
        nextWorkflowInterrupt = nextWorkflowInterrupt.filter { id, date in
            date > now && due.contains { $0.id == id }
        }
        for run in due where nextWorkflowInterrupt[run.id] == nil {
            try Task.checkCancellation()
            guard let thread = run.thread, let turn = run.turn, workspace.liveTurns[thread] == turn else { continue }
            nextWorkflowInterrupt[run.id] = now.addingTimeInterval(5)
            do {
                try await workspace.applyExecutionAction(.stop, thread: thread, turn: turn) { true }
                try await store.markWorkflowInterruptionSent(run.id, at: now)
            } catch ExecutionRuleError.inactiveTurn {
                continue
            } catch {
                report(error)
            }
        }
    }

    private func captureWorkflowOutputs(now: Date, workspace: Workspace) async throws {
        let pending = try await store.pendingWorkflowOutputs()
        guard !pending.isEmpty else {
            nextWorkflowCapture.removeAll()
            return
        }
        if !workspace.connected, nextRecoveryAttempt <= now {
            nextRecoveryAttempt = now.addingTimeInterval(30)
            do { try await workspace.ensureRunConnection() } catch { report(error) }
        }
        for run in pending where nextWorkflowCapture[run.id, default: .distantPast] <= now {
            try Task.checkCancellation()
            nextWorkflowCapture[run.id] = now.addingTimeInterval(5)
            do {
                let output = try await responses(in: run)
                if output.count == 1, let response = output.first {
                    try await store.recordWorkflowOutput(response, for: run.id)
                    nextWorkflowCapture.removeValue(forKey: run.id)
                }
            } catch {
                report(error)
            }
        }
    }

    private func prepare(_ run: OperationRun, workspace: Workspace) async throws {
        var preparing = run
        preparing.state = .creatingThread
        guard try await store.update(preparing, from: run) else { return }
        try await reload()

        var ready = preparing
        do {
            try Task.checkCancellation()
            try await workspace.ensureRunConnection()
            let launch = try await workspace.createRunSession(template: run.template, settings: threadSettings)
            ready.thread = launch.id
            ready.profileLaunch = launch.profile
            ready.state = .ready
        } catch {
            ready.state = .failed
            ready.issue = error.localizedDescription
        }
        if try await store.update(ready, from: preparing) { try await reload() }
        if ready.state == .ready, !asleep {
            try Task.checkCancellation()
            try await dispatch(ready, workspace: workspace)
        }
    }

    private func dispatch(_ run: OperationRun, workspace: Workspace) async throws {
        guard let thread = run.thread else { return }
        var intent = run
        intent.state = .dispatching
        guard try await store.update(intent, from: run) else { return }
        try await reload()

        var result = intent
        do {
            try Task.checkCancellation()
            try await workspace.ensureRunConnection()
            if try await store.hasWorkflowInterruption(run.id) {
                result.state = .interrupted
                result.issue = "The interruption was requested before the turn started."
            } else {
                let context = try WorkflowHandoff.inputContext(run.handoffs ?? [])
                let profile = run.template.profile
                let prompt = profile?.prompt(for: run.template.prompt) ?? run.template.prompt
                let runEffort = profile.flatMap { $0.effort.isEmpty ? nil : $0.effort } ?? effort
                if let route = run.profileLaunch?.selectedRoute { try await workspace.confirmModelEndpoint(route) }
                guard let turn = try await workspace.send(prompt, thread: thread,
                                                           clientMessageID: run.id.uuidString,
                                                           effort: runEffort, workflowContext: context) else {
                    throw OperationsError.missingTurn
                }
                result.turn = turn
                result.state = .running
            }
        } catch RPCError.rejected(let detail) {
            result.state = .failed
            result.issue = detail
        } catch let error as AgentModelRouteError {
            result.state = .failed
            result.issue = error.localizedDescription
        } catch {
            // The connection can disappear after Codex accepts the turn.
            result.issue = error.localizedDescription
        }
        if try await store.update(result, from: intent) { try await reload() }
    }

    private var nextReconcile: [UUID: Date] = [:]

    private func reconcile(_ run: OperationRun, workspace: Workspace, now: Date) async throws {
        guard let thread = run.thread else { return }
        let known = run.turn.flatMap { workspace.turns[$0] }
        if known?.status == "inProgress", workspace.liveTurns[thread] == run.turn { return }
        let observed: TurnSpan?
        if let known, known.status != "inProgress" {
            observed = known
        } else if workspace.connected {
            guard nextReconcile[run.id, default: .distantPast] <= now else { return }
            nextReconcile[run.id] = now.addingTimeInterval(5)
            await workspace.subscribe(thread, quiet: true)
            observed = try await workspace.refreshOperationTurn(thread: thread, turn: run.turn,
                                                               clientMessageID: run.id.uuidString)
        } else { return }
        guard let observed else { return }

        var updated = run
        updated.turn = observed.id
        updated.issue = nil
        switch observed.status {
        case "completed": updated.state = .completed
        case "failed": updated.state = .failed
        case "interrupted": updated.state = .interrupted
        case "inProgress": updated.state = .running
        default: return
        }
        if updated != run, try await store.update(updated, from: run) {
            nextReconcile.removeValue(forKey: run.id)
            try await reload()
        }
    }

    private func report(_ error: Error) {
        let message = error.localizedDescription
        if self.error != message { self.error = message }
    }
}
