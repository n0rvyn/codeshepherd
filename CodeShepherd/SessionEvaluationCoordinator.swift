import Foundation
import Combine
import Darwin

@MainActor
final class SessionEvaluationCoordinator: ObservableObject {
    @Published private(set) var records: [String: [SessionEvaluation]] = [:]
    @Published private(set) var profiles: [SessionEvaluationProfile] = []
    @Published private(set) var working: Set<String> = []
    @Published var error: String?

    private weak var workspace: Workspace?
    private let store: OperationsStore
    private let request: ((Data, String, EvaluationJudgeTarget) async throws -> EvaluationJudgeExecutor.Receipt)?
    private let resolveTarget: (SessionEvaluationProfile, Workspace) async throws -> EvaluationJudgeTarget
    private var queuedTerminals: [String: [SessionEvaluation.Terminal]] = [:]

    init(workspace: Workspace, store: OperationsStore,
         resolveTarget: @escaping (SessionEvaluationProfile, Workspace) async throws -> EvaluationJudgeTarget =
            { profile, workspace in try await profile.target(workspace) },
         request: ((Data, String, EvaluationJudgeTarget) async throws -> EvaluationJudgeExecutor.Receipt)? = nil) {
        self.workspace = workspace
        self.store = store
        self.request = request
        self.resolveTarget = resolveTarget
    }

    func active(_ session: String) -> SessionEvaluation? { records[session]?.first { !$0.archived } }

    func start() async {
        do {
            profiles = try await store.sessionEvaluationProfiles()
            let saved = try await store.sessionEvaluations()
            for value in saved.reversed() { publish(value) }
        } catch { self.error = error.localizedDescription }
    }

    func reload(_ session: String) async throws {
        records[session] = try await store.sessionEvaluations(session: session)
    }

    func saveProfile(_ profile: SessionEvaluationProfile) async throws {
        guard let workspace else { throw SessionEvaluationError.unavailable }
        _ = try await resolveTarget(profile, workspace)
        _ = try SessionEvaluationDecision.makeRequest(profile: profile, input: "{}")
        _ = try await store.saveSessionEvaluationProfile(profile)
        profiles = try await store.sessionEvaluationProfiles()
    }

    func destinations() async throws -> [SessionEvaluationRole: EvaluationJudgeTarget] {
        guard let workspace else { throw SessionEvaluationError.unavailable }
        var destinations: [SessionEvaluationRole: EvaluationJudgeTarget] = [:]
        for role in SessionEvaluationRole.allCases {
            guard let profile = profiles.first(where: { $0.role == role }) else { throw SessionEvaluationError.invalidProfile }
            destinations[role] = try await resolveTarget(profile, workspace)
        }
        return destinations
    }

    func testProfile(_ profile: SessionEvaluationProfile) async throws -> String {
        guard let workspace else { throw SessionEvaluationError.unavailable }
        let target = try await resolveTarget(profile, workspace)
        let source = SessionEvaluation.Source(id: "fixture-message", turn: "fixture-turn",
                                              text: "Check that the fixture says READY.", redacted: false)
        let criterion = SessionEvaluation.Criterion(id: "fixture", assertion: "The fixture says READY.", required: true,
            method: .semantic, evidence: "Fixture output", judgment: "Pass only for READY.", sources: [source.id])
        let evidence = SessionEvaluation.Evidence(id: "fixture-output", turn: source.turn, kind: "commandExecution",
            title: "Fixture output", detail: "READY", command: nil, exitCode: nil)
        let input = try profile.role == .generator ?
            SessionEvaluationDecision.encode(SessionEvaluationDecision.GenerationInput(messages: [source], previous: nil, clarification: nil)) :
            SessionEvaluationDecision.encode(SessionEvaluationDecision.JudgingInput(messages: [source], goal: criterion.assertion,
                criteria: [criterion], evidence: [evidence]))
        let body = try SessionEvaluationDecision.makeRequest(profile: profile, input: input)
        let receipt = try await call(body, model: profile.model, target: target)
        let data = Data(receipt.text.utf8)
        if profile.role == .generator {
            let draft = try JSONDecoder().decode(SessionEvaluationDecision.Draft.self, from: data)
            if draft.question == nil {
                try SessionEvaluation.Specification(version: 1, goal: draft.goal, requirements: draft.requirements,
                    assumptions: draft.assumptions, criteria: draft.criteria, question: nil, sourceIDs: [source.id]).validate()
            }
        } else {
            _ = try SessionEvaluationDecision.validateJudgment(data, criteria: [criterion], evidence: [evidence])
        }
        return "Validated by \(receipt.model)"
    }

    func prepare(session: String, sourceIDs: Set<String>, approved: [SessionEvaluationRole: EvaluationJudgeTarget]) async throws {
        try await perform(session) {
            guard let workspace, let root = workspace.sessions[session],
                  let generator = profiles.first(where: { $0.role == .generator }),
                  let evaluator = profiles.first(where: { $0.role == .evaluator }),
                  let generatorTarget = approved[.generator], let evaluatorTarget = approved[.evaluator],
                  try await resolveTarget(generator, workspace) == generatorTarget,
                  try await resolveTarget(evaluator, workspace) == evaluatorTarget
            else { throw SessionEvaluationError.invalidProfile }
            let sources = workspace.evaluationSources(session).filter { sourceIDs.contains($0.id) }
            guard !sources.isEmpty, sources.count == sourceIDs.count else { throw SessionEvaluationError.invalidSpecification }
            let turn = sources.last?.turn
            let directory = root.cwd
            let baseline = await Task.detached { SessionEvaluationGit.baseline(directory: directory) }.value
            let earlierSources = Set(sources.map(\.turn)).subtracting(turn.map { [$0] } ?? [])
            let earlierTerminals = earlierSources.compactMap { workspace.evaluationTerminal(session: session, turn: $0) }
                .sorted { $0.ended < $1.ended }
            let value = SessionEvaluation(id: UUID(), session: session, origin: root.origin ?? .legacy(session),
                started: .now, generator: generator, evaluator: evaluator, generatorTarget: generatorTarget,
                evaluatorTarget: evaluatorTarget, sources: sources, watchedTurn: turn, terminals: earlierTerminals,
                gitBaseline: baseline)
            let saved = try await store.createSessionEvaluation(value, replacing: active(session))
            publish(saved)
            if let turn, let terminal = workspace.evaluationTerminal(session: session, turn: turn) {
                try await ingest(terminal, session: session)
            } else {
                try await generate(saved, clarification: nil)
            }
        }
    }

    func generateAgain(_ session: String, clarification: String?) async throws {
        try await perform(session) {
            guard let value = active(session), !value.completed, !value.archived else { throw SessionEvaluationError.stale }
            try await generate(value, clarification: clarification)
        }
    }

    func assignFollowUp(_ session: String, extend: Bool) async throws {
        try await perform(session) {
            guard let value = active(session), !value.pendingSources.isEmpty else { throw SessionEvaluationError.stale }
            if extend && !value.completed {
                try await self.extend(value)
            } else {
                try await createFollowUp(value)
            }
        }
    }

    enum FollowUpBoundary { case related, separate, ambiguous }

    static func explicitBoundary(_ text: String) -> FollowUpBoundary {
        let label = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["new task:", "unrelated request:", "separate task:", "新任务："].contains(where: label.hasPrefix) { return .separate }
        if ["same task:", "for this task:", "extend this task:", "同一任务："].contains(where: label.hasPrefix) { return .related }
        return .ambiguous
    }

    private func extend(_ original: SessionEvaluation) async throws {
        var value = original
        value.sources += value.pendingSources
        value.watchedTurn = value.pendingSources.last?.turn
        value.pendingSources = []
        value.reviewedVersion = nil
        value.autoFeedback = false
        value = try await save(value)
        try await generate(value, clarification: nil)
    }

    private func createFollowUp(_ previous: SessionEvaluation) async throws {
        guard let workspace, let root = workspace.sessions[previous.session],
              let latest = previous.pendingSources.last else { throw SessionEvaluationError.unavailable }
        var archived = previous
        archived.pendingSources = []
        let sourceTurns = Set(previous.pendingSources.map(\.turn))
        let next = SessionEvaluation(id: UUID(), session: previous.session, origin: root.origin ?? .legacy(previous.session),
            started: .now, generator: previous.generator, evaluator: previous.evaluator,
            generatorTarget: previous.generatorTarget, evaluatorTarget: previous.evaluatorTarget,
            sources: previous.pendingSources, issue: "Review the new task before generating its specification.",
            watchedTurn: latest.turn, terminals: previous.terminals.filter { sourceTurns.contains($0.turn) })
        _ = try await store.createSessionEvaluation(next, replacing: archived)
        try await reload(previous.session)
    }

    func review(_ session: String) async throws {
        try await perform(session) {
            guard var value = active(session), !value.completed, let version = value.specification,
                  version.question == nil, value.pendingSources.isEmpty,
                  Set(version.sourceIDs) == Set(value.sources.map(\.id)) else { throw SessionEvaluationError.invalidSpecification }
            try version.validate()
            value.reviewedVersion = version.version
            value.issue = nil
            value = try await save(value)
            try await advance(value)
        }
    }

    func edit(_ session: String, goal: String, criteria: [SessionEvaluation.Criterion]) async throws {
        try await perform(session) {
            guard var value = active(session), !value.completed, var version = value.specification,
                  version.question == nil, value.pendingSources.isEmpty else { throw SessionEvaluationError.invalidSpecification }
            version.version += 1
            version.goal = EvaluationPrivacy.redact(goal)
            version.criteria = criteria.map(Self.redactedCriterion)
            version.correction = "Edited by user"
            try version.validate()
            value.specifications.append(version)
            value.reviewedVersion = nil
            value.autoFeedback = false
            value.issue = nil
            _ = try await save(value)
        }
    }

    func enable(_ session: String, confirmedTarget: EvaluationJudgeTarget) async throws {
        try await perform(session) {
            guard var value = active(session), let specification = value.specification,
                  specification.question == nil, value.reviewedVersion == specification.version,
                  !value.completed, !value.automaticStopped, value.pendingSources.isEmpty,
                  let workspace, workspace.canSendEvaluation(session, origin: value.origin),
                  confirmedTarget == value.evaluatorTarget,
                  try await resolveTarget(value.evaluator, workspace) == confirmedTarget
            else { throw SessionEvaluationError.unavailable }
            value.autoFeedback = true
            value.paused = false
            value = try await save(value)
            try await advance(value)
        }
    }

    func pause(_ session: String, paused: Bool) async throws {
        guard var value = active(session), value.autoFeedback, !value.completed else { throw SessionEvaluationError.unavailable }
        value.paused = paused
        _ = try await save(value)
        if !paused { await reconcile(session) }
    }

    func renew(_ session: String) async throws {
        try await perform(session) {
            guard var value = active(session) else { throw SessionEvaluationError.stale }
            value.requestAllowance += SessionEvaluation.initialRequestAllowance
            if !value.automaticStopped { value.issue = nil }
            _ = try await save(value)
        }
    }

    func reEvaluate(_ session: String) async throws {
        try await perform(session) {
            guard let value = active(session), let terminal = value.terminals.last(where: { $0.turn == value.watchedTurn })
            else { throw SessionEvaluationError.unavailable }
            guard !value.needsEvaluatorRequest || value.remainingRequests > 0 else {
                throw SessionEvaluationError.exhausted
            }
            try await assess(value, terminal: terminal, automatic: false)
        }
    }

    func humanFeedback(_ session: String, task: UUID, attempt: UUID, resolved: Bool) async throws {
        try await perform(session) {
            guard var value = records[session]?.first(where: { $0.id == task }),
                  let result = value.attempts.first(where: { $0.id == attempt && $0.ended != nil })
            else { throw SessionEvaluationError.stale }
            value.outcomes.append(.init(attempt: attempt, version: result.version, resolved: resolved, date: .now))
            _ = try await save(value)
        }
    }

    func observed(_ terminal: SessionEvaluation.Terminal, session: String) {
        guard active(session) != nil || working.contains(session),
              active(session)?.terminals.contains(where: { $0.turn == terminal.turn }) != true,
              queuedTerminals[session]?.contains(where: { $0.turn == terminal.turn }) != true
        else { return }
        queuedTerminals[session, default: []].append(terminal)
        Task { await reconcile(session) }
    }

    func reconcile(_ session: String) async {
        guard !working.contains(session), active(session) != nil else { return }
        do {
            try await perform(session) {
                while let terminal = queuedTerminals[session]?.first {
                    queuedTerminals[session]?.removeFirst()
                    try await ingest(terminal, session: session)
                }
                guard var value = active(session), let workspace else { return }
                // A request or dispatch left in flight by a prior process is never replayed automatically.
                if let index = value.invocations.lastIndex(where: { $0.ended == nil }) {
                    if Self.processIsAlive(value.invocations[index].ownerPID) { return }
                    value.invocations[index].ended = .now
                    value.invocations[index].issue = "The prior request ended without a recorded response."
                    value.issue = value.invocations[index].issue
                    if let attempt = value.attempts.lastIndex(where: { $0.ended == nil }) {
                        value.attempts[attempt].ended = .now
                        value.attempts[attempt].issue = value.issue
                    }
                    value = try await save(value)
                }
                if let dispatch = value.dispatches.last, [.sending, .accepted, .uncertain].contains(dispatch.state) {
                    if let match = await workspace.reconcileEvaluationDispatch(value, dispatch: dispatch) {
                        if let index = value.dispatches.lastIndex(where: { $0.id == dispatch.id }) {
                            value.dispatches[index].state = .confirmed
                            value.dispatches[index].turn = match
                            value.dispatches[index].receipt = .now
                            value.watchedTurn = match
                            value.issue = nil
                            value = try await save(value)
                        }
                    } else if (dispatch.state == .sending && !Self.processIsAlive(dispatch.ownerPID)) ||
                                (dispatch.state == .accepted && value.terminals.contains(where: { $0.turn == dispatch.turn })) {
                        value.dispatches[value.dispatches.count - 1].state = .uncertain
                        value.issue = "Feedback delivery is unconfirmed. Review the original conversation before sending again."
                        value = try await save(value)
                    }
                }
                if let turn = value.watchedTurn, !value.terminals.contains(where: { $0.turn == turn }),
                   let terminal = await workspace.recoverEvaluationTerminal(value, turn: turn) {
                    try await ingest(terminal, session: session)
                } else if let turn = value.watchedTurn, value.origin.platform == .claudeCode,
                          !value.terminals.contains(where: { $0.turn == turn }), workspace.liveTurns[session] == nil,
                          workspace.turns[turn]?.finished != nil {
                    value.issue = "Claude Code ended without a confirmed foreground result. Human review is required."
                    _ = try await save(value)
                } else {
                    try await advance(value)
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    private func ingest(_ terminal: SessionEvaluation.Terminal, session: String) async throws {
        guard var value = active(session), let workspace,
              workspace.evaluationOrigin(session) == value.origin,
              !value.terminals.contains(where: { $0.turn == terminal.turn }) else { return }
        let deliveryIndex = value.dispatches.lastIndex { terminal.deliveryIDs.contains($0.id) || $0.turn == terminal.turn }
        let sources = workspace.evaluationSources(session).filter { source in
            source.turn == terminal.turn && !value.sources.contains(where: { $0.id == source.id }) &&
                !value.pendingSources.contains(where: { $0.id == source.id })
        }
        guard value.watchedTurn == terminal.turn || deliveryIndex != nil || !sources.isEmpty else { return }
        if let index = deliveryIndex, terminal.deliveryIDs.contains(value.dispatches[index].id) {
            value.dispatches[index].state = .confirmed
            value.dispatches[index].turn = terminal.turn
            value.dispatches[index].receipt = terminal.ended
            value.watchedTurn = terminal.turn
            value.issue = nil
        }
        value.pendingSources += sources
        value.terminals.append(terminal)
        value = try await save(value)
        if !sources.isEmpty, value.completed || sources.allSatisfy({ Self.explicitBoundary($0.text) == .separate }) {
            try await createFollowUp(value)
            return
        }
        if !sources.isEmpty, sources.count == value.pendingSources.count,
           sources.allSatisfy({ Self.explicitBoundary($0.text) == .related }) {
            try await extend(value)
            return
        }
        if !sources.isEmpty, sources.count == value.pendingSources.count, value.specification != nil,
           value.reviewedVersion != nil, !value.paused, value.remainingRequests > 0 {
            try await classifyFollowUp(value)
            return
        }
        if value.specification == nil && value.pendingSources.isEmpty && !value.paused && value.invocations.isEmpty {
            try await generate(value, clarification: nil)
        } else {
            try await advance(value)
        }
    }

    private func advance(_ value: SessionEvaluation) async throws {
        guard !value.paused, !value.completed, !value.automaticStopped, value.pendingSources.isEmpty,
              let terminal = value.terminals.last(where: { $0.turn == value.watchedTurn }),
              let version = value.specification, version.question == nil, value.reviewedVersion == version.version
        else { return }
        if let dispatch = value.dispatches.last, dispatch.turn == terminal.turn, dispatch.state != .confirmed { return }
        if let latest = value.latestAttempt, latest.turn == terminal.turn, !latest.automatic { return }
        if let attempt = value.attempts.last(where: { $0.automatic && $0.version == version.version && $0.turn == terminal.turn }) {
            if value.canRepair(attempt) { try await repair(value, attempt: attempt) }
        } else if value.remainingAttempts > 0 && value.issue == nil {
            try await assess(value, terminal: terminal, automatic: true)
        }
    }

    private func classifyFollowUp(_ original: SessionEvaluation) async throws {
        var value = original
        let input = try SessionEvaluationDecision.encode(SessionEvaluationDecision.GenerationInput(
            messages: value.sources, previous: value.specification, clarification: nil, followUp: value.pendingSources))
        do {
            let draft = try await invoke(&value, role: .generator, input: input, attempt: nil) {
                try JSONDecoder().decode(SessionEvaluationDecision.Draft.self, from: $0)
            }
            switch draft.relationship {
            case .related:
                var extended = value
                extended.sources += value.pendingSources
                extended.watchedTurn = value.pendingSources.last?.turn
                extended.pendingSources = []
                try append(draft, to: &extended, correction: nil)
                _ = try await save(extended)
            case .separate:
                try await createFollowUp(value)
            case .ambiguous, nil:
                break
            }
        } catch {
            value.issue = error.localizedDescription
            _ = try await save(value)
        }
    }

    private func generate(_ original: SessionEvaluation, clarification: String?) async throws {
        var value = original
        let correction = clarification.map(EvaluationPrivacy.redact)
        let input = try SessionEvaluationDecision.encode(SessionEvaluationDecision.GenerationInput(
            messages: value.sources, previous: value.specification, clarification: correction))
        do {
            let draft = try await invoke(&value, role: .generator, input: input, attempt: nil) {
                try JSONDecoder().decode(SessionEvaluationDecision.Draft.self, from: $0)
            }
            try append(draft, to: &value, correction: correction)
        } catch {
            value.issue = error.localizedDescription
        }
        _ = try await save(value)
    }

    private func append(_ draft: SessionEvaluationDecision.Draft, to value: inout SessionEvaluation, correction: String?) throws {
        let criteria = Self.identifyNewCriteria(draft.criteria, previous: value.specification?.criteria ?? [])
        let version = SessionEvaluation.Specification(version: (value.specification?.version ?? 0) + 1,
            goal: EvaluationPrivacy.redact(draft.goal), requirements: draft.requirements.map(EvaluationPrivacy.redact),
            assumptions: draft.assumptions.map(EvaluationPrivacy.redact), criteria: criteria.map(Self.redactedCriterion),
            question: draft.question.map(EvaluationPrivacy.redact), sourceIDs: value.sources.map(\.id), correction: correction)
        if version.question == nil { try version.validate() }
        value.specifications.append(version)
        value.reviewedVersion = nil
        value.autoFeedback = false
        value.issue = nil
    }

    static func identifyNewCriteria(_ criteria: [SessionEvaluation.Criterion], previous: [SessionEvaluation.Criterion])
        -> [SessionEvaluation.Criterion] {
        let priorIDs = Set(previous.map(\.id))
        let duplicates = Set(Dictionary(grouping: criteria, by: \.id).filter { $0.value.count > 1 }.keys)
        return criteria.map { original in
            guard duplicates.contains(original.id), !priorIDs.contains(original.id) else { return original }
            var criterion = original
            criterion.id = UUID().uuidString.lowercased()
            return criterion
        }
    }

    private static func redactedCriterion(_ original: SessionEvaluation.Criterion) -> SessionEvaluation.Criterion {
        var value = original
        value.assertion = EvaluationPrivacy.redact(value.assertion)
        value.evidence = EvaluationPrivacy.redact(value.evidence)
        value.judgment = EvaluationPrivacy.redact(value.judgment)
        value.command = value.command.map(EvaluationPrivacy.redact)
        return value
    }

    private func assess(_ original: SessionEvaluation, terminal: SessionEvaluation.Terminal, automatic: Bool) async throws {
        var value = original
        guard let version = value.specification, value.reviewedVersion == version.version, version.question == nil,
              value.pendingSources.isEmpty, !value.archived,
              !automatic || (!value.completed && !value.automaticStopped && !value.paused && value.remainingAttempts > 0)
        else { throw SessionEvaluationError.invalidSpecification }
        let scoped = value.terminals.filter { candidate in
            candidate.ended <= terminal.ended && (candidate.turn == terminal.turn ||
                value.sources.contains { $0.turn == candidate.turn } ||
                value.dispatches.contains { $0.state == .confirmed && $0.turn == candidate.turn })
        }
        var evidence = scoped.flatMap(\.evidence)
        let directory = workspace?.sessions[value.session]?.cwd ?? ""
        let paths = Set(evidence.filter { $0.kind == "fileChange" }.map(\.title))
        let baseline = value.gitBaseline
        if terminal.ended >= value.started, workspace?.liveTurns[value.session] == nil {
            evidence += await Task.detached {
                SessionEvaluationGit.evidence(directory: directory, baseline: baseline, turn: terminal.turn, paths: paths)
            }.value
        }
        // Pause may be persisted while the Git snapshot is being gathered.
        guard let current = active(value.session), current.id == value.id, current.revision == value.revision
        else { return }
        var attempt = SessionEvaluation.Attempt(version: version.version, turn: terminal.turn,
                                                automatic: automatic, started: .now, evidence: evidence)
        value.attempts.append(attempt)
        value = try await save(value)
        let available = Self.currentEvidence(evidence, currentTurn: terminal.turn)
        let checks = version.criteria.compactMap { SessionEvaluation.deterministic($0, evidence: available) }
        let semantic = version.criteria.filter { $0.method == .semantic }
        do {
            let judged: [SessionEvaluation.Result]
            if semantic.isEmpty { judged = [] }
            else {
                let input = try SessionEvaluationDecision.encode(SessionEvaluationDecision.JudgingInput(
                    messages: value.sources, goal: version.goal, criteria: semantic, evidence: available))
                judged = try await invoke(&value, role: .evaluator, input: input, attempt: attempt.id) {
                    try SessionEvaluationDecision.validateJudgment($0, criteria: semantic, evidence: available)
                }
            }
            attempt.results = checks + judged
        } catch {
            attempt.issue = error.localizedDescription
            attempt.results = checks + semantic.map {
                .init(criterion: $0.id, verdict: .unknown, evidence: [], rationale: "No validated model verdict is available.")
            }
        }
        attempt.ended = .now
        guard let index = value.attempts.firstIndex(where: { $0.id == attempt.id }) else { throw SessionEvaluationError.stale }
        value.attempts[index] = attempt
        if terminal.status != "completed" {
            attempt.issue = "The execution turn ended with status \(terminal.status). Review the recorded evidence."
            value.attempts[index] = attempt
        }
        if value.passes(attempt) {
            value.completed = true
            value.issue = nil
        } else if automatic {
            let unknown = value.requiredResults(in: attempt).contains { $0?.verdict == .unknown || $0 == nil }
            value.issue = attempt.issue ?? (unknown ? "Required evidence is missing or inconclusive. Review evidence or re-evaluate." : nil)
            if value.remainingAttempts == 0 {
                value.automaticStopped = true
                value.issue = value.issue ?? "Automatic evaluation finished without resolving the task. Human review is required."
            }
        }
        value = try await save(value)
        if automatic && value.canRepair(attempt) { try await repair(value, attempt: attempt) }
    }

    static func currentEvidence(_ evidence: [SessionEvaluation.Evidence], currentTurn: String) -> [SessionEvaluation.Evidence] {
        // An earlier success cannot prove a property survived a subsequent execution turn.
        evidence.filter { $0.turn == currentTurn }
    }

    private func repair(_ original: SessionEvaluation, attempt: SessionEvaluation.Attempt) async throws {
        var value = original
        guard value.canRepair(attempt), let workspace, let version = value.specification else { return }
        guard workspace.canSendEvaluation(value.session, origin: value.origin) else {
            value.issue = "The original session has pending work or is unavailable. Resume when it is idle."
            _ = try await save(value)
            return
        }
        let needsModel = version.criteria.contains { $0.method == .semantic }
        guard !needsModel || value.remainingRequests > 0 else {
            value.issue = SessionEvaluationError.exhausted.localizedDescription
            _ = try await save(value)
            return
        }
        let failures = attempt.results.filter { $0.verdict == .fail && !$0.evidence.isEmpty }
        let lines = failures.compactMap { result -> String? in
            guard let criterion = version.criteria.first(where: { $0.id == result.criterion }) else { return nil }
            return "- \(criterion.assertion) — \(result.rationale) [\(result.evidence.joined(separator: ", "))]"
        }
        guard !lines.isEmpty else { return }
        var dispatch = SessionEvaluation.Dispatch(attempt: attempt.id, version: version.version,
            prompt: "Repair the verified failures for this task. Preserve its constraints and re-run the applicable checks.\n" +
                "Goal: \(version.goal)\n" + lines.joined(separator: "\n"),
            started: .now)
        dispatch.ownerPID = getpid()
        value.dispatches.append(dispatch)
        value.issue = nil
        value = try await save(value)
        let session = value.session
        let origin = value.origin
        let taskID = value.id
        let result = await workspace.sendEvaluationFeedback(session: session, origin: origin, dispatch: dispatch) { [weak self] in
            guard let current = self?.active(session) else { return false }
            return current.id == taskID && current.reviewedVersion == dispatch.version &&
                current.autoFeedback && !current.paused && !current.completed && current.pendingSources.isEmpty &&
                self?.queuedTerminals[session]?.isEmpty != false
        }
        value = active(session) ?? value
        guard value.id == taskID, let index = value.dispatches.firstIndex(where: { $0.id == dispatch.id })
        else { throw SessionEvaluationError.stale }
        value.dispatches[index].state = result.state
        value.dispatches[index].turn = result.turn
        value.dispatches[index].receipt = result.state == .confirmed ? .now : nil
        value.dispatches[index].issue = result.issue
        value.issue = result.issue
        if let turn = result.turn { value.watchedTurn = turn }
        _ = try await save(value)
    }

    private func invoke<Output>(_ value: inout SessionEvaluation, role: SessionEvaluationRole,
                                input: String, attempt: UUID?, decode: (Data) throws -> Output) async throws -> Output {
        guard let workspace, value.remainingRequests > 0 else { throw SessionEvaluationError.exhausted }
        let profile = role == .generator ? value.generator : value.evaluator
        let target = role == .generator ? value.generatorTarget : value.evaluatorTarget
        guard try await resolveTarget(profile, workspace) == target else { throw EvaluationJudgeExecutionError.routeChanged }
        let body = try SessionEvaluationDecision.makeRequest(profile: profile, input: input)
        var entry = SessionEvaluation.Invocation(role: role, profileVersion: profile.version, promptVersion: profile.version,
            provider: target.provider, route: target.endpoint.absoluteString, model: profile.model,
            version: value.specification?.version, attempt: attempt, input: input, started: .now,
            runtime: target.runtime ?? .api)
        if let current = active(value.session), current.id == value.id, current.revision != value.revision {
            guard !current.paused else { throw SessionEvaluationError.busy }
            value = current
        }
        entry.ownerPID = getpid()
        value.invocations.append(entry)
        value = try await save(value)
        let response: Result<Output, Error>
        do {
            let receipt = try await call(body, model: profile.model, target: target)
            entry.servedModel = receipt.model
            entry.responseID = receipt.id
            entry.output = EvaluationPrivacy.redact(receipt.text)
            entry.inputTokens = receipt.inputTokens
            entry.outputTokens = receipt.outputTokens
            if let cost = receipt.reportedCostUSD {
                entry.cost = cost
                entry.costEstimated = receipt.costEstimated
            } else if let input = receipt.inputTokens, let output = receipt.outputTokens,
                      let cached = receipt.cachedInputTokens, cached <= input,
                      target.provider == "openai", target.runtime == nil || target.runtime == .api,
                      let rates = try? await store.priceVersions(),
                      let rate = rates.filter({ $0.isValid && $0.model == receipt.model && $0.authentication == "api_key" &&
                          $0.currency == "USD" && $0.modalityScope == nil && $0.effectiveAt <= entry.started })
                          .max(by: { $0.effectiveAt < $1.effectiveAt }),
                      let inputRate = rate.input, let outputRate = rate.output, cached == 0 || rate.cachedInput != nil {
                entry.cost = (Decimal(input - cached) * inputRate + Decimal(cached) * (rate.cachedInput ?? 0) +
                    Decimal(output) * outputRate) / 1_000_000
                entry.costEstimated = true
            }
            response = .success(try decode(Data((entry.output ?? receipt.text).utf8)))
        } catch {
            entry.issue = error.localizedDescription
            response = .failure(error)
        }
        entry.ended = .now
        if let current = active(value.session), current.id == value.id { value = current }
        guard let index = value.invocations.firstIndex(where: { $0.id == entry.id }) else { throw SessionEvaluationError.stale }
        value.invocations[index] = entry
        value = try await save(value)
        return try response.get()
    }

    private func call(_ body: Data, model: String, target: EvaluationJudgeTarget) async throws -> EvaluationJudgeExecutor.Receipt {
        if let request { return try await request(body, model, target) }
        guard let workspace else { throw SessionEvaluationError.unavailable }
        return try await workspace.requestSessionEvaluation(body, model: model, target: target)
    }

    private func perform(_ session: String, _ action: () async throws -> Void) async throws {
        guard working.insert(session).inserted else { throw SessionEvaluationError.busy }
        defer {
            working.remove(session)
            if queuedTerminals[session]?.isEmpty == false {
                Task { await reconcile(session) }
            }
        }
        try await action()
    }

    private func save(_ value: SessionEvaluation) async throws -> SessionEvaluation {
        do {
            let updated = try await store.saveSessionEvaluation(value)
            publish(updated)
            return updated
        } catch {
            try? await reload(value.session)
            throw error
        }
    }

    static func processIsAlive(_ pid: Int32?) -> Bool {
        guard let pid else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    private func publish(_ value: SessionEvaluation) {
        var prior = records[value.session] ?? []
        if let index = prior.firstIndex(where: { $0.id == value.id }) {
            guard prior[index].revision <= value.revision else { return }
            prior[index] = value
        } else { prior.insert(value, at: 0) }
        records[value.session] = prior
    }
}
