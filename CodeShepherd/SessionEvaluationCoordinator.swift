import Foundation
import Combine
import Darwin

@MainActor
final class SessionEvaluationCoordinator: ObservableObject {
    @MainActor
    final class SidebarStatus: ObservableObject {
        @Published fileprivate(set) var generatingSpecification: Set<String> = []
        @Published fileprivate(set) var judging: Set<String> = []
        @Published fileprivate(set) var unread: Set<String> = []
    }

    @Published private(set) var records: [String: [SessionEvaluation]] = [:]
    @Published private(set) var profiles: [SessionEvaluationProfile] = []
    @Published private(set) var working: Set<String> = []
    @Published var error: String?

    let sidebarStatus = SidebarStatus()
    private weak var workspace: Workspace?
    private let store: OperationsStore
    private let request: ((Data, String, EvaluationJudgeTarget) async throws -> EvaluationJudgeExecutor.Receipt)?
    private let resolveTarget: (SessionEvaluationProfile, Workspace) async throws -> EvaluationJudgeTarget
    private var queuedTerminals: [String: [SessionEvaluation.Terminal]] = [:]
    private var pausing: Set<String> = []
    private var viewedResults: Set<UUID> = []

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

    func evidenceExport(for task: SessionEvaluation, attemptID: UUID) async throws -> Data {
        let invocations = SessionEvaluationExport.invocations(for: task, attemptID: attemptID)
        var revisions: [Int: SessionEvaluationProfile] = [:]
        for revision in Set(invocations.map(\.profileVersion)) where revision != task.evaluator.version {
            revisions[revision] = try await store.sessionEvaluationProfile(role: .evaluator, version: revision)
        }
        return try SessionEvaluationExport.make(task: task, attemptID: attemptID, profileRevisions: revisions)
    }

    func start() async {
        do {
            profiles = try await store.sessionEvaluationProfiles()
            viewedResults.formUnion(try await store.viewedSessionEvaluationResults())
            let saved = try await store.sessionEvaluations()
            for value in saved.reversed() { publish(value) }
        } catch { self.error = error.localizedDescription }
    }

    func reload(_ session: String) async throws {
        records[session] = try await store.sessionEvaluations(session: session)
        updateUnreadResults(session)
    }

    func markResultsViewed(_ attempts: [SessionEvaluation.Attempt], session: String) async throws {
        let unread = Set(attempts.lazy.filter { $0.announcesResult == true }.map(\.id)).subtracting(viewedResults)
        guard !unread.isEmpty else { return }
        try await store.markSessionEvaluationResultsViewed(unread)
        viewedResults.formUnion(unread)
        updateUnreadResults(session)
    }

    func saveProfile(_ profile: SessionEvaluationProfile) async throws {
        guard let workspace else { throw SessionEvaluationError.unavailable }
        let target = try await resolveTarget(profile, workspace)
        let reviewed = try await workspace.appliedEvaluationProfile(profile, target: target)
        _ = try SessionEvaluationDecision.makeRequest(profile: reviewed, input: "{}", target: target)
        _ = try await store.saveSessionEvaluationProfile(reviewed)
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

    struct DestinationReview: Identifiable, Equatable {
        let id: UUID
        let profiles: [SessionEvaluationProfile]
        let targets: [SessionEvaluationRole: EvaluationJudgeTarget]
    }

    func destinationReview(for task: UUID) async throws -> DestinationReview {
        let reviewedProfiles = profiles
        let targets = try await destinations()
        guard reviewedProfiles == profiles else { throw SessionEvaluationError.stale }
        return .init(id: task, profiles: reviewedProfiles, targets: targets)
    }

    func approveDestinations(_ review: DestinationReview, session: String) async throws {
        try await perform(session) {
            guard try await destinationReview(for: review.id) == review,
                  var value = records[session]?.first(where: { $0.id == review.id }),
                  let generator = review.profiles.first(where: { $0.role == .generator }),
                  let evaluator = review.profiles.first(where: { $0.role == .evaluator }),
                  let generatorTarget = review.targets[.generator], let evaluatorTarget = review.targets[.evaluator]
            else { throw SessionEvaluationError.stale }
            value.generator = generator
            value.evaluator = evaluator
            value.generatorTarget = generatorTarget
            value.evaluatorTarget = evaluatorTarget
            if value.destinationReviewRequired == true {
                value.destinationReviewRequired = nil
                if value.issue == SessionEvaluationError.destinationChanged.localizedDescription { value.issue = nil }
            }
            _ = try await save(value)
        }
        if active(session)?.id == review.id { await reconcile(session) }
    }

    @discardableResult
    private func verifyDestination(_ value: SessionEvaluation, role: SessionEvaluationRole) async throws -> EvaluationJudgeTarget {
        guard let workspace else { throw SessionEvaluationError.unavailable }
        let profile = role == .generator ? value.generator : value.evaluator
        let target = role == .generator ? value.generatorTarget : value.evaluatorTarget
        guard value.destinationReviewRequired != true, let current = try? await resolveTarget(profile, workspace),
              current.matchesApprovedDestination(target),
              value.reviewedAttachments?.contains(where: { $0.digest != nil && $0.reference.isImage }) != true ||
                (current.acceptsImages != false) == (target.acceptsImages != false) else {
            throw SessionEvaluationError.destinationChanged
        }
        return current
    }

    private func markDestinationChanged(_ value: inout SessionEvaluation) {
        value.destinationReviewRequired = true
        value.issue = SessionEvaluationError.destinationChanged.localizedDescription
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
        let reviewed = try await workspace.appliedEvaluationProfile(profile, target: target)
        let body = try SessionEvaluationDecision.makeRequest(profile: reviewed, input: input, target: target)
        let receipt = try await call(body, model: profile.model, target: target, role: profile.role)
        let data = Data(receipt.text.utf8)
        if profile.role == .generator {
            let draft = try SessionEvaluationDecision.validateDraft(data)
            if draft.question == nil {
                try SessionEvaluation.Specification(version: 1, goal: draft.goal, requirements: draft.requirements,
                    assumptions: draft.assumptions, criteria: draft.criteria, question: nil, sourceIDs: [source.id]).validate()
            }
        } else {
            let judgment = try SessionEvaluationDecision.validateJudgmentEnvelope(data, criteria: [criterion], evidence: [evidence])
            guard !judgment.incomplete else { throw SessionEvaluationError.invalidJudgment }
        }
        return "Validated by \(receipt.model)"
    }

    func sourceOwners(_ session: String) -> [String: SessionEvaluation] {
        guard let origin = workspace?.evaluationOrigin(session) else { return [:] }
        return Dictionary((records[session] ?? []).filter { $0.origin == origin }.flatMap { task in
            task.sources.map { ($0.id, task) }
        }, uniquingKeysWith: { first, _ in first })
    }

    func availableSources(_ session: String, scope: SessionEvaluation.SourceScope) -> [SessionEvaluation.Source] {
        guard let workspace else { return [] }
        let sources = workspace.evaluationSources(session)
        if scope == .fullSession { return sources }
        let owned = sourceOwners(session)
        return sources.filter { owned[$0.id] == nil }
    }

    func referenceSources(_ session: String, selected: Set<String>, scope: SessionEvaluation.SourceScope = .newMessages)
        -> [SessionEvaluation.Source] {
        guard scope == .newMessages else { return [] }
        guard let workspace else { return [] }
        let owners = sourceOwners(session)
        let timeline = workspace.evaluationSources(session)
        guard let first = timeline.firstIndex(where: { selected.contains($0.id) }),
              let prior = timeline[..<first].last(where: { owners[$0.id] != nil }),
              let owner = owners[prior.id] else { return [] }
        return timeline[..<first].filter { owners[$0.id]?.id == owner.id }
    }

    func prepare(session: String, sourceIDs: Set<String>, approved: [SessionEvaluationRole: EvaluationJudgeTarget],
                 replacing expectedTask: UUID? = nil, reviewedProfiles: [SessionEvaluationProfile]? = nil,
                 reviewedReferenceIDs: Set<String>? = nil,
                 reviewedAttachments: [SessionEvaluationAttachment.Review]? = nil,
                 scope: SessionEvaluation.SourceScope = .newMessages) async throws {
        try await perform(session) {
            guard let workspace, let root = workspace.sessions[session],
                  let generator = profiles.first(where: { $0.role == .generator }),
                  let evaluator = profiles.first(where: { $0.role == .evaluator }),
                  let generatorTarget = approved[.generator], let evaluatorTarget = approved[.evaluator],
                  try await resolveTarget(generator, workspace) == generatorTarget,
                  try await resolveTarget(evaluator, workspace) == evaluatorTarget
            else { throw SessionEvaluationError.invalidProfile }
            if let reviewedProfiles, reviewedProfiles != profiles { throw SessionEvaluationError.stale }
            let prior = active(session)
            guard prior?.id == expectedTask else { throw SessionEvaluationError.stale }
            let eligible = availableSources(session, scope: scope)
            let sources = eligible.filter { sourceIDs.contains($0.id) }
            guard !sources.isEmpty, sources.count == sourceIDs.count else { throw SessionEvaluationError.invalidSpecification }
            if let reviewedAttachments,
               reviewedAttachments.map(\.reference) != SessionEvaluationAttachment.references(sources, cwd: root.cwd) {
                throw SessionEvaluationError.stale
            }
            let references = referenceSources(session, selected: sourceIDs, scope: scope)
            if let reviewedReferenceIDs, reviewedReferenceIDs != Set(references.map(\.id)) {
                throw SessionEvaluationError.stale
            }
            let sourceTurns = sources.map(\.turn).filter { !$0.isEmpty }
            let contextTurns = Self.generationContextTurns(
                timeline: workspace.evaluationSources(session), selected: sourceIDs)
            let turn = sourceTurns.last
            let earlierSources = Set(sourceTurns).subtracting(turn.map { [$0] } ?? [])
            let earlierTerminals = earlierSources.compactMap { workspace.evaluationTerminal(session: session, turn: $0) }
                .sorted { $0.ended < $1.ended }
            let value = SessionEvaluation(id: UUID(), session: session, origin: root.origin ?? .legacy(session),
                started: .now, generator: generator, evaluator: evaluator, generatorTarget: generatorTarget,
                evaluatorTarget: evaluatorTarget, sources: sources, watchedTurn: turn, terminals: earlierTerminals,
                excludedSourceIDs: Set(eligible.map(\.id)).subtracting(sourceIDs),
                referenceSources: references, reviewedAttachments: reviewedAttachments, sourceScope: scope,
                generationContextTurns: contextTurns)
            try Task.checkCancellation()
            if let reviewedProfiles, reviewedProfiles != profiles { throw SessionEvaluationError.stale }
            let saved = try await store.createSessionEvaluation(value, replacing: prior)
            try await reload(session)
            if let turn, let terminal = workspace.evaluationTerminal(session: session, turn: turn) {
                try await ingest(terminal, session: session)
            } else {
                try await generate(saved, clarification: nil, automatic: false)
            }
        }
    }

    func generateAgain(_ session: String, clarification: String?) async throws {
        try await perform(session) {
            guard let value = active(session), !value.completed, !value.archived else { throw SessionEvaluationError.stale }
            try await generate(value, clarification: clarification, automatic: false)
        }
    }

    func retrySpecification(_ session: String, task: UUID, request: UUID) async throws {
        try await perform(session) {
            guard let value = active(session), value.id == task,
                  let retry = value.specificationRetry, retry.request.id == request else {
                throw SessionEvaluationError.stale
            }
            guard value.remainingRequests > 0 else { throw SessionEvaluationError.exhausted }
            try await withSpecificationGeneration(session) {
                var input = retry.request.input
                if let reason = retry.request.specificationRejection,
                   var context = try JSONSerialization.jsonObject(with: Data(input.utf8)) as? JSONObject {
                    context["generatorFeedback"] = reason
                    input = String(decoding: try JSONSerialization.data(withJSONObject: context, options: [.sortedKeys]), as: UTF8.self)
                }
                try await finishGeneration(value, input: input,
                                           correction: retry.context.clarification, automatic: false)
            }
        }
    }

    func review(_ session: String, task: UUID? = nil, version expectedVersion: Int? = nil) async throws {
        try await perform(session) {
            guard var value = active(session) else { throw SessionEvaluationError.invalidSpecification }
            guard task == nil || value.id == task,
                  expectedVersion == nil || value.specification?.version == expectedVersion else { throw SessionEvaluationError.stale }
            guard let version = value.specification,
                  value.needsSpecificationConfirmation else { throw SessionEvaluationError.invalidSpecification }
            value.reviewedVersion = version.version
            if value.destinationReviewRequired != true { value.issue = nil }
            value = try await save(value)
            try await advance(value)
        }
    }

    func edit(_ session: String, goal: String, criteria: [SessionEvaluation.Criterion]) async throws {
        try await perform(session) {
            guard var value = active(session), !value.completed, var version = value.specification,
                  version.question == nil else { throw SessionEvaluationError.invalidSpecification }
            version.version += 1
            version.goal = EvaluationPrivacy.redact(goal)
            version.criteria = criteria.map(Self.redactedCriterion)
            version.correction = "Edited by user"
            try version.validate()
            value.specifications.append(version)
            value.cancelUnsentRepair()
            value.reviewedVersion = nil
            value.autoFeedback = false
            value.issue = nil
            _ = try await save(value)
        }
    }

    func enable(_ session: String, confirmedTarget: EvaluationJudgeTarget, task: UUID? = nil,
                profileVersion: Int? = nil, specificationVersion: Int? = nil) async throws {
        try await perform(session) {
            guard var value = active(session), !value.completed, !value.automaticStopped,
                  confirmedTarget == value.evaluatorTarget, task == nil || task == value.id,
                  profileVersion == nil || profileVersion == value.evaluator.version,
                  specificationVersion == nil || specificationVersion == value.specification?.version
            else { throw SessionEvaluationError.stale }
            guard let specification = value.specification, specification.question == nil,
                  value.reviewedVersion == specification.version else {
                throw SessionEvaluationError.feedbackBlocked("Confirm the success criteria in Evaluation, then enable automatic feedback.")
            }
            guard let workspace else { throw SessionEvaluationError.unavailable }
            if let blocker = workspace.evaluationFeedbackBlocker(session, origin: value.origin) {
                throw SessionEvaluationError.feedbackBlocked(blocker)
            }
            guard try await checkEvaluatorDestination(value) else { return }
            value.autoFeedback = true
            value.paused = false
            value = try await save(value)
            try await advance(value)
        }
    }

    func pause(_ session: String, paused: Bool) async throws {
        guard pausing.insert(session).inserted else { throw SessionEvaluationError.busy }
        do {
            defer { pausing.remove(session) }
            while true {
                guard var value = active(session), value.autoFeedback || (paused && working.contains(session)), !value.completed,
                      paused || value.canResume else { throw SessionEvaluationError.unavailable }
                if value.paused == paused { break }
                value.paused = paused
                do {
                    _ = try await save(value)
                    break
                } catch SessionEvaluationError.stale {
                    // A model receipt or reservation was written while Pause was being saved.
                    guard let current = active(session), current.id == value.id,
                          current.revision != value.revision else { throw SessionEvaluationError.stale }
                }
            }
        }
        if !paused { await reconcile(session) }
    }

    func renew(_ session: String, task: UUID? = nil) async throws {
        try await perform(session) {
            guard var value = task.flatMap({ id in records[session]?.first { $0.id == id } })
                ?? (task == nil ? active(session) : nil) else { throw SessionEvaluationError.stale }
            value.requestAllowance += SessionEvaluation.initialRequestAllowance
            if value.issue == SessionEvaluationError.exhausted.localizedDescription { value.issue = nil }
            _ = try await save(value)
        }
    }

    func reEvaluate(_ session: String, task: UUID? = nil, reviewed: SessionEvaluation? = nil) async throws {
        try await perform(session) {
            let selected = task.flatMap { id in records[session]?.first { $0.id == id } } ?? (task == nil ? active(session) : nil)
            guard let value = selected, let terminal = value.terminals.last(where: { $0.turn == value.watchedTurn })
            else { throw SessionEvaluationError.unavailable }
            if let reviewed, reviewed.id != value.id || reviewed.reviewedVersion != value.reviewedVersion ||
                reviewed.evaluator != value.evaluator || reviewed.evaluatorTarget != value.evaluatorTarget ||
                reviewed.watchedTurn != value.watchedTurn {
                throw SessionEvaluationError.stale
            }
            guard value.remainingRequests > 0 else {
                throw SessionEvaluationError.exhausted
            }
            guard value.canReEvaluate else { throw SessionEvaluationError.unavailable }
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
              active(session)?.terminals.contains(terminal) != true
        else { return }
        if let index = queuedTerminals[session]?.firstIndex(where: { $0.turn == terminal.turn }) {
            queuedTerminals[session]?[index] = terminal
            return
        }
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
                                (dispatch.state == .accepted &&
                                    (value.terminals.contains(where: { $0.turn == dispatch.turn }) ||
                                     dispatch.turn.flatMap { workspace.turns[$0]?.finished } != nil)) {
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
                    value.issue = workspace.turns[turn]?.errorMessage.map(EvaluationPrivacy.redact)
                        ?? "Claude Code ended without a confirmed foreground result. Human review is required."
                    _ = try await save(value)
                } else {
                    try await advance(value)
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    private func ingest(_ terminal: SessionEvaluation.Terminal, session: String) async throws {
        guard var value = active(session), let workspace,
              workspace.evaluationOrigin(session) == value.origin else { return }
        if let index = value.terminals.firstIndex(where: { $0.turn == terminal.turn }) {
            let prior = value.terminals[index]
            var merged = prior
            merged.deliveryIDs = Array(Set(prior.deliveryIDs).union(terminal.deliveryIDs)).sorted { $0.uuidString < $1.uuidString }
            var evidenceByID = Dictionary(prior.evidence.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for entry in terminal.evidence { evidenceByID[entry.id] = entry }
            merged.evidence = evidenceByID.values.sorted {
                ($0.capturedAt ?? .distantPast, $0.id) < ($1.capturedAt ?? .distantPast, $1.id)
            }
            guard merged != prior else { return }
            value.terminals[index] = merged
            if value.watchedTurn == terminal.turn, let attempt = value.latestAttempt, attempt.turn == terminal.turn,
               merged.evidence.filter({ $0.kind != "agentMessage" }) != prior.evidence.filter({ $0.kind != "agentMessage" }) {
                value.cancelUnsentRepair()
                if value.completed {
                    value.completed = false
                    value.automaticStopped = true
                }
                value.issue = "New evidence arrived after this turn was checked. Re-evaluate the saved turn."
            }
            _ = try await save(value)
            return
        }
        let deliveryIndex = value.dispatches.lastIndex { terminal.deliveryIDs.contains($0.id) || $0.turn == terminal.turn }
        guard value.watchedTurn == terminal.turn || deliveryIndex != nil else { return }
        if let index = deliveryIndex, terminal.deliveryIDs.contains(value.dispatches[index].id),
           [.sending, .accepted, .confirmed, .uncertain].contains(value.dispatches[index].state) {
            value.dispatches[index].state = .confirmed
            value.dispatches[index].turn = terminal.turn
            value.dispatches[index].receipt = terminal.ended
            value.watchedTurn = terminal.turn
            value.issue = nil
        }
        value.terminals.append(terminal)
        value = try await save(value)
        try await advance(value)
    }

    private func advance(_ value: SessionEvaluation) async throws {
        guard !value.paused, !pausing.contains(value.session), !value.completed, !value.automaticStopped,
              value.destinationReviewRequired != true else { return }
        if value.specification == nil, value.invocations.isEmpty, value.issue == nil {
            try await generate(value, clarification: nil, automatic: true)
            return
        }
        guard
              let terminal = value.terminals.last(where: { $0.turn == value.watchedTurn }),
              let version = value.specification, value.reviewedVersion == version.version
        else { return }
        if let dispatch = value.pendingRepair {
            if dispatch.state == .reserved {
                try await sendReservedRepair(value, dispatch: dispatch)
                return
            }
            guard dispatch.state == .confirmed, dispatch.turn == terminal.turn else { return }
        }
        if let latest = value.latestAttempt, latest.turn == terminal.turn, !latest.automatic { return }
        if let attempt = value.attempts.last(where: { $0.automatic && $0.version == version.version && $0.turn == terminal.turn }) {
            if value.canRepair(attempt),
               terminal.evidence.filter({ $0.kind != "agentMessage" }).allSatisfy(attempt.evidence.contains) {
                try await repair(value, attempt: attempt)
            }
        } else if value.remainingAttempts > 0 && value.issue == nil {
            if value.requestsAvailable(for: terminal.turn, automatic: true) == 0 {
                var exhausted = value
                exhausted.issue = SessionEvaluationError.exhausted.localizedDescription
                _ = try await save(exhausted)
            } else {
                try await assess(value, terminal: terminal, automatic: true)
            }
        }
    }

    private func generate(_ original: SessionEvaluation, clarification: String?, automatic: Bool) async throws {
        try await withSpecificationGeneration(original.session) {
            var value = original
            let correction = clarification.map(EvaluationPrivacy.redact)
            if let clarification, let correction {
                value.clarifications = (value.clarifications ?? []) + [
                    .init(id: UUID().uuidString, turn: value.watchedTurn ?? "", text: correction,
                          redacted: correction != clarification)
                ]
            }
            if correction != nil { value = try await save(value) }
            let skills = await invokedSkills(for: value)
            let executionContext = await generationContext(for: value)
            try Task.checkCancellation()
            let input = try SessionEvaluationDecision.encode(SessionEvaluationDecision.GenerationInput(
                messages: value.sources, previous: value.specification, clarification: correction,
                references: value.referenceSources ?? [], clarifications: value.clarifications ?? [],
                invokedSkills: skills.isEmpty ? nil : skills, executionContext: executionContext))
            try await finishGeneration(value, input: input, correction: correction, automatic: automatic)
        }
    }

    private func withSpecificationGeneration(_ session: String, _ action: () async throws -> Void) async rethrows {
        sidebarStatus.generatingSpecification.insert(session)
        defer { sidebarStatus.generatingSpecification.remove(session) }
        try await action()
    }

    private static func generationContextTurns(timeline: [SessionEvaluation.Source], selected: Set<String>) -> [String] {
        var context: [String] = []
        var seen: Set<String> = []
        var currentTurn: String?
        var previousTurn: String?
        for source in timeline where !source.turn.isEmpty {
            if source.turn != currentTurn {
                previousTurn = currentTurn
                currentTurn = source.turn
            }
            if selected.contains(source.id) {
                for turn in [previousTurn, source.turn].compactMap({ $0 }) where seen.insert(turn).inserted {
                    context.append(turn)
                }
            }
        }
        return context
    }

    private func generationContext(for value: SessionEvaluation) async -> [SessionEvaluationDecision.GenerationInput.ExecutionReference] {
        guard let turns = value.generationContextTurns, !turns.isEmpty,
              let workspace, workspace.evaluationOrigin(value.session) == value.origin else { return [] }
        if turns.contains(where: { workspace.turns[$0] == nil }) {
            await workspace.restoreCachedHistory(value.session)
        }
        guard workspace.evaluationOrigin(value.session) == value.origin else { return [] }
        let allowedTurns = Set(turns)
        let saved = value.terminals.filter { allowedTurns.contains($0.turn) }
        let observed = turns.compactMap { workspace.evaluationTerminal(session: value.session, turn: $0) }
        return Self.sessionEvidence(saved + observed).compactMap { evidence in
            switch evidence.kind {
            case "agentMessage":
                guard let text = evidence.detail, !text.isEmpty else { return nil }
                return .init(id: evidence.id, turn: evidence.turn, kind: evidence.kind, text: text)
            case "commandExecution":
                guard let command = evidence.command, let exitCode = evidence.exitCode else { return nil }
                return .init(id: evidence.id, turn: evidence.turn, kind: evidence.kind,
                             command: command, exitCode: exitCode)
            default:
                return nil
            }
        }
    }

    private func invokedSkills(for value: SessionEvaluation) async -> [SessionEvaluationDecision.GenerationInput.InvokedSkill] {
        guard value.sources.contains(where: { $0.parts?.contains(where: { $0.type == "skill" }) == true }) else {
            return []
        }
        let current = await catalogInvokedSkills(for: value)
        let saved = value.invocations.reversed().lazy.filter { $0.role == .generator }.compactMap { invocation in
            try? JSONDecoder().decode(SessionEvaluationDecision.GenerationInput.RecordedSkills.self,
                                      from: Data(invocation.input.utf8)).invokedSkills
        }.first { !$0.isEmpty } ?? []
        return current + saved.filter { skill in
            !current.contains { $0.sourceID == skill.sourceID && $0.name == skill.name } &&
            value.sources.contains { source in
                source.id == skill.sourceID &&
                source.parts?.contains { $0.type == "skill" && $0.name == skill.name } == true
            }
        }
    }

    private func catalogInvokedSkills(for value: SessionEvaluation) async -> [SessionEvaluationDecision.GenerationInput.InvokedSkill] {
        guard let workspace, let session = workspace.sessions[value.session], session.platform == .codex,
              let catalog = try? await workspace.codexSlashSkills(cwd: session.cwd) else { return [] }
        return value.sources.flatMap { source in
            var matchedPaths: Set<String> = []
            return (source.parts ?? []).compactMap { part -> SessionEvaluationDecision.GenerationInput.InvokedSkill? in
                guard part.type == "skill", let name = part.name, let path = part.localReference,
                      let entry = catalog.first(where: { $0.skillPath == path && $0.name == name }),
                      let description = entry.purpose?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !description.isEmpty, matchedPaths.insert(path).inserted else { return nil }
                return .init(sourceID: source.id, name: name, purpose: EvaluationPrivacy.redact(description))
            }
        }
    }

    private func finishGeneration(_ original: SessionEvaluation, input: String, correction: String?, automatic: Bool) async throws {
        var value = original
        do {
            let attachments = await SessionEvaluationAttachment.load(value.reviewedAttachments ?? [], target: value.generatorTarget)
            try Task.checkCancellation()
            try await invoke(&value, role: .generator, input: input, automatic: automatic,
                             attachments: attachments) { data, current in
                let draft = try SessionEvaluationDecision.validateDraft(data)
                try append(draft, to: &current, correction: correction)
            }
            return
        } catch SessionEvaluationError.busy {
            return
        } catch SessionEvaluationError.destinationChanged {
            markDestinationChanged(&value)
        } catch {
            let reason = EvaluationPrivacy.redact(error.localizedDescription)
            if value.issue == reason { return }
            value.issue = reason
        }
        _ = try await save(value)
    }

    private func append(_ draft: SessionEvaluationDecision.Draft, to value: inout SessionEvaluation, correction: String?) throws {
        let criteria = Self.identifyNewCriteria(draft.criteria, previous: value.specification?.criteria ?? [])
        let version = SessionEvaluation.Specification(version: (value.specification?.version ?? 0) + 1,
            goal: EvaluationPrivacy.redact(draft.goal), requirements: draft.requirements.map(EvaluationPrivacy.redact),
            assumptions: draft.assumptions.map(EvaluationPrivacy.redact), criteria: criteria.map(Self.redactedCriterion),
            question: draft.question.map(EvaluationPrivacy.redact), sourceIDs: value.intentSourceIDs, correction: correction)
        if version.question == nil { try version.validate() }
        else {
            guard version.question?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
                  version.criteria.allSatisfy({ Set($0.sources).isSubset(of: Set(version.sourceIDs)) })
            else { throw SessionEvaluationError.invalidSpecification }
        }
        value.specifications.append(version)
        value.reviewedVersion = nil
        value.autoFeedback = false
        value.issue = nil
    }

    static func identifyNewCriteria(_ criteria: [SessionEvaluation.Criterion], previous: [SessionEvaluation.Criterion])
        -> [SessionEvaluation.Criterion] {
        let matches = Dictionary(grouping: criteria, by: \.id)
        let reserved = Set(previous.filter { prior in
            guard let candidates = matches[prior.id] else { return false }
            return candidates.contains { $0.assertion == prior.assertion } ||
                (candidates.count == 1 && candidates[0].sources.contains { prior.sources.contains($0) })
        }.map(\.id))
        var used: Set<String> = []
        return criteria.map { original in
            var criterion = original
            let exactID = previous.first {
                $0.id == original.id && reserved.contains($0.id) && !used.contains($0.id) &&
                    ($0.assertion == original.assertion || matches[original.id]?.count == 1)
            }
            let matching = exactID ?? previous.first {
                !used.contains($0.id) && $0.assertion == original.assertion &&
                    ($0.id == original.id || !reserved.contains($0.id))
            }
            criterion.id = matching?.id ?? UUID().uuidString.lowercased()
            used.insert(criterion.id)
            return criterion
        }
    }

    private static func redactedCriterion(_ original: SessionEvaluation.Criterion) -> SessionEvaluation.Criterion {
        var value = original
        value.assertion = EvaluationPrivacy.redact(value.assertion)
        value.evidence = EvaluationPrivacy.redact(value.evidence)
        value.judgment = EvaluationPrivacy.redact(value.judgment)
        value.evidenceRequirements = value.evidenceRequirements?.map(EvaluationPrivacy.redact)
        value.passCondition = value.passCondition.map(EvaluationPrivacy.redact)
        value.failCondition = value.failCondition.map(EvaluationPrivacy.redact)
        value.command = value.command.map(EvaluationPrivacy.redact)
        return value
    }

    private func assess(_ original: SessionEvaluation, terminal: SessionEvaluation.Terminal, automatic: Bool) async throws {
        var value = original
        guard let version = value.specification, value.reviewedVersion == version.version,
              !automatic || (!value.archived && !value.completed && !value.automaticStopped && !value.paused && value.remainingAttempts > 0)
        else { throw SessionEvaluationError.invalidSpecification }
        let session = value.session
        sidebarStatus.judging.insert(session)
        defer {
            if sidebarStatus.judging.contains(session) { sidebarStatus.judging.remove(session) }
        }
        let history = await workspace?.evaluationHistory(session: value.session, origin: value.origin) ?? []
        let sessionEvidence = Self.sessionEvidence(value.terminals + [terminal] + history)
        let reviewed = value.reviewedAttachments ?? []
        let target = value.evaluatorTarget
        let cwd = workspace?.sessions[session]?.cwd
        async let sourceAttachments = SessionEvaluationAttachment.load(reviewed, target: target)
        async let outputImages = SessionEvaluationAttachment.outputImages(sessionEvidence, cwd: cwd, target: target)
        let attachments = await sourceAttachments + outputImages
        try Task.checkCancellation()
        let evidence = sessionEvidence + attachments.compactMap(\.evidence)
        var attempt = SessionEvaluation.Attempt(version: version.version, turn: terminal.turn,
                                                automatic: automatic, started: .now, evidence: evidence)
        if automatic, let dispatch = value.pendingRepair, dispatch.state == .confirmed, dispatch.turn == terminal.turn {
            attempt.repairDispatchID = dispatch.id
        }
        var limitations = evidence.isEmpty ? ["No evidence is available from this session."] : []
        limitations.append(contentsOf: attachments.compactMap(\.limitation))
        if let gitLimitation = terminal.gitLimitation { limitations.append(gitLimitation) }
        else if terminal.gitEvidence == nil { limitations.append(SessionEvaluationGit.unavailable) }
        if terminal.status != "completed" {
            limitations.append("The execution turn ended with status \(terminal.status).")
        }
        attempt.evidenceLimitations = limitations
        attempt.judgmentSchemaVersion = SessionEvaluation.judgmentSchemaVersion
        do {
            let input = try SessionEvaluationDecision.encode(SessionEvaluationDecision.JudgingInput(
                messages: value.sources + (value.clarifications ?? []), goal: version.goal, criteria: version.criteria,
                evidence: evidence, specificationVersion: version.version, evidenceLimitations: limitations))
            let judgment = try await invoke(&value, role: .evaluator, input: input, automatic: automatic,
                                            attempt: attempt, attachments: attachments) { data, _ in
                try SessionEvaluationDecision.validateJudgmentEnvelope(data, criteria: version.criteria, evidence: evidence)
            }
            attempt.results = judgment.results
            attempt.specificationIssues = judgment.specificationIssues
            if judgment.incomplete {
                attempt.issue = "Evaluation incomplete. The evaluator returned missing, duplicate, or invalid criterion results."
            }
        } catch SessionEvaluationError.busy {
            return
        } catch SessionEvaluationError.destinationChanged {
            markDestinationChanged(&value)
            _ = try await save(value)
            return
        } catch {
            if !value.attempts.contains(where: { $0.id == attempt.id }) {
                value.issue = EvaluationPrivacy.redact(error.localizedDescription)
                _ = try await save(value)
                return
            }
            attempt.issue = EvaluationPrivacy.redact(error.localizedDescription)
        }
        attempt.ended = .now
        if !attempt.results.isEmpty { attempt.announcesResult = true }
        if let index = value.attempts.firstIndex(where: { $0.id == attempt.id }) {
            value.attempts[index] = attempt
        } else {
            guard !automatic || (!value.paused && !pausing.contains(value.session)) else { return }
            value.attempts.append(attempt)
        }
        if !value.archived && value.passes(attempt) {
            value.completed = true
            value.cancelUnsentRepair()
            value.issue = nil
        } else if !automatic && value.completed {
            value.completed = false
            value.automaticStopped = true
            value.issue = attempt.issue ?? "The latest manual check did not establish that all required criteria pass."
        } else if automatic {
            let unknown = value.requiredResults(in: attempt).contains { $0?.verdict == .unknown || $0 == nil }
            value.issue = attempt.issue ?? (unknown ? "Required evidence is missing or inconclusive. Review evidence or re-evaluate." : nil)
            if value.remainingAttempts == 0 {
                value.automaticStopped = true
                value.issue = value.issue ?? "Automatic evaluation finished without resolving the task. Human review is required."
            }
        } else if !value.archived {
            value.issue = attempt.issue ?? "The latest manual check did not establish that all required criteria pass."
        }
        value = try await save(value)
        sidebarStatus.judging.remove(session)
        if automatic && value.canRepair(attempt) { try await repair(value, attempt: attempt) }
    }

    private static func sessionEvidence(_ terminals: [SessionEvaluation.Terminal]) -> [SessionEvaluation.Evidence] {
        let byTurn = Dictionary(grouping: terminals, by: \.turn)
        return byTurn.values.sorted {
            ($0[0].ended, $0[0].turn) < ($1[0].ended, $1[0].turn)
        }.flatMap { copies in
            let evidence = copies.flatMap { $0.evidence + ($0.gitEvidence ?? []) }
            let unique = Dictionary(evidence.map { ($0.id, $0) }, uniquingKeysWith: { saved, observed in
                observed.detail == nil && saved.detail != nil ? saved : observed
            })
            return unique.values.sorted { ($0.capturedAt ?? .distantPast, $0.id) < ($1.capturedAt ?? .distantPast, $1.id) }
        }
    }

    private func repair(_ original: SessionEvaluation, attempt: SessionEvaluation.Attempt) async throws {
        var value = original
        guard value.canRepair(attempt), !pausing.contains(value.session),
              queuedTerminals[value.session]?.isEmpty != false, let workspace, let version = value.specification else { return }
        guard canRepairCurrentConversation(value, workspace: workspace) else { return }
        if try await recordRepairBlockerIfNeeded(value, workspace: workspace) { return }
        guard value.remainingRequests > 0 else {
            value.issue = SessionEvaluationError.exhausted.localizedDescription
            _ = try await save(value)
            return
        }
        guard try await checkEvaluatorDestination(value) else { return }
        guard !pausing.contains(value.session), active(value.session)?.revision == value.revision else { return }
        let failures = attempt.results.filter { $0.verdict == .fail && !$0.evidence.isEmpty }
        let lines = failures.compactMap { result -> String? in
            guard let criterion = version.criteria.first(where: { $0.id == result.criterion }),
                  let guidance = result.correctiveFeedback
            else { return nil }
            return "- \(criterion.assertion) — \(guidance) [\(result.evidence.joined(separator: ", "))]"
        }
        guard !lines.isEmpty else { return }
        var dispatch = SessionEvaluation.Dispatch(attempt: attempt.id, version: version.version,
            prompt: "Repair the verified failures for this task. Preserve its constraints and re-run the applicable checks.\n" +
                "Goal: \(version.goal)\n" + lines.joined(separator: "\n"),
            started: .now)
        dispatch.state = .reserved
        do {
            value = try await store.reserveSessionEvaluationRepair(dispatch, for: value.id, revision: value.revision)
            publish(value)
        } catch {
            try? await reload(value.session)
            throw error
        }
        if pausing.contains(value.session) || active(value.session)?.paused == true {
            // This round was reserved while Pause was being saved. No send was started.
            while var current = active(value.session), current.id == value.id,
                  current.dispatches.last?.id == dispatch.id, current.dispatches.last?.state == .reserved {
                current.dispatches.removeLast()
                do {
                    _ = try await save(current)
                    break
                } catch SessionEvaluationError.stale {
                    continue
                }
            }
            return
        }
        try await sendReservedRepair(value, dispatch: dispatch)
    }

    private func sendReservedRepair(_ original: SessionEvaluation, dispatch: SessionEvaluation.Dispatch) async throws {
        var value = original
        guard let workspace, value.pendingRepair?.id == dispatch.id, dispatch.state == .reserved,
              value.autoFeedback, value.reviewedVersion == dispatch.version, !value.paused,
              !pausing.contains(value.session), !value.completed, !value.automaticStopped,
              queuedTerminals[value.session]?.isEmpty != false else { return }
        guard let attempt = value.attempts.first(where: { $0.id == dispatch.attempt }),
              attempt.judgmentSchemaVersion == SessionEvaluation.judgmentSchemaVersion,
              attempt.issue == nil else {
            value.cancelUnsentRepair()
            _ = try await save(value)
            return
        }
        if try await recordRepairBlockerIfNeeded(value, workspace: workspace) { return }
        guard canRepairCurrentConversation(value, workspace: workspace) else {
            value.cancelUnsentRepair()
            _ = try await save(value)
            return
        }
        guard try await checkEvaluatorDestination(value) else { return }
        guard !pausing.contains(value.session), active(value.session)?.revision == value.revision else { return }
        guard let index = value.dispatches.firstIndex(where: { $0.id == dispatch.id }) else { return }
        value.dispatches[index].state = .sending
        value.dispatches[index].ownerPID = getpid()
        value = try await save(value)
        let session = value.session
        let origin = value.origin
        let taskID = value.id
        let result = await workspace.sendEvaluationFeedback(session: session, origin: origin, dispatch: dispatch) { [weak self] in
            guard let self, let current = active(session) else { return false }
            return current.id == taskID && current.reviewedVersion == dispatch.version &&
                current.autoFeedback && !current.paused && !pausing.contains(session) &&
                !current.completed && canRepairCurrentConversation(current, workspace: workspace) &&
                queuedTerminals[session]?.isEmpty != false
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

    private func recordRepairBlockerIfNeeded(_ value: SessionEvaluation, workspace: Workspace) async throws -> Bool {
        guard let blocker = workspace.evaluationFeedbackBlocker(value.session, origin: value.origin) else { return false }
        if value.issue != blocker {
            var updated = value
            updated.issue = blocker
            _ = try await save(updated)
        }
        return true
    }

    private func checkEvaluatorDestination(_ value: SessionEvaluation) async throws -> Bool {
        do {
            try await verifyDestination(value, role: .evaluator)
            return true
        } catch SessionEvaluationError.destinationChanged {
            var updated = value
            markDestinationChanged(&updated)
            _ = try await save(updated)
            return false
        }
    }

    private func canRepairCurrentConversation(_ value: SessionEvaluation, workspace: Workspace) -> Bool {
        guard let latest = workspace.evaluationSources(value.session).last else { return value.pendingSources.isEmpty }
        return value.sources.contains { $0.id == latest.id }
    }

    private func invoke<Output>(_ value: inout SessionEvaluation, role: SessionEvaluationRole,
                                input: String, automatic: Bool, attempt: SessionEvaluation.Attempt? = nil,
                                attachments: [SessionEvaluationAttachment.Input] = [],
                                decode: (Data, inout SessionEvaluation) throws -> Output) async throws -> Output {
        guard value.requestsAvailable(for: attempt?.turn, automatic: automatic) > 0 else {
            throw SessionEvaluationError.exhausted
        }
        guard !automatic || (!value.paused && !pausing.contains(value.session)) else { throw SessionEvaluationError.busy }
        let profile = role == .generator ? value.generator : value.evaluator
        let target = try await verifyDestination(value, role: role)
        if target.acceptsImages == false && attachments.contains(where: {
            if case .image = $0.content { return true }
            return false
        }) {
            throw SessionEvaluationError.destinationChanged
        }
        let body = try SessionEvaluationDecision.makeRequest(profile: profile, input: input, target: target,
                                                             attachments: attachments)
        var entry = SessionEvaluation.Invocation(role: role, profileVersion: profile.version, promptVersion: profile.version,
            provider: target.provider, route: EvaluationPrivacy.redact(target.destination), model: profile.model,
            version: value.specification?.version, attempt: attempt?.id, input: input, started: .now,
            runtime: target.runtime ?? .api, schemaVersion: SessionEvaluation.judgmentSchemaVersion)
        if !attachments.isEmpty { entry.attachments = attachments.map(\.receipt) }
        if let current = records[value.session]?.first(where: { $0.id == value.id }), current.revision != value.revision {
            if automatic && current.paused { throw SessionEvaluationError.busy }
            throw SessionEvaluationError.stale
        }
        guard !automatic || !pausing.contains(value.session) else { throw SessionEvaluationError.busy }
        entry.ownerPID = getpid()
        if let attempt { value.attempts.append(attempt) }
        value.invocations.append(entry)
        value = try await save(value)
        let session = value.session
        let taskID = value.id
        let maySend = { [self] in
            !automatic || (!pausing.contains(session) && active(session).map { $0.id == taskID && !$0.paused } == true)
        }
        let response: Result<Data, Error>
        do {
            let receipt = try await call(body, model: profile.model, target: target, role: role, maySend: maySend)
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
                      target.endpoint == ConfiguredLLMAPI.openAIEndpoint, target.runtime == nil || target.runtime == .api,
                      let rates = try? await store.priceVersions(),
                      let rate = rates.filter({ $0.isValid && $0.model == receipt.model && $0.authentication == "api_key" &&
                          $0.currency == "USD" && $0.modalityScope == nil && $0.effectiveAt <= entry.started })
                          .max(by: { $0.effectiveAt < $1.effectiveAt }),
                      let inputRate = rate.input, let outputRate = rate.output, cached == 0 || rate.cachedInput != nil {
                entry.cost = (Decimal(input - cached) * inputRate + Decimal(cached) * (rate.cachedInput ?? 0) +
                    Decimal(output) * outputRate) / 1_000_000
                entry.costEstimated = true
            }
            response = .success(Data((entry.output ?? receipt.text).utf8))
        } catch SessionEvaluationError.busy {
            // The runtime reached its send boundary after Pause took effect. Release the unused claim.
            while let current = records[session]?.first(where: { $0.id == taskID }) {
                value = current
                value.invocations.removeAll { $0.id == entry.id }
                value.attempts.removeAll { $0.id == attempt?.id }
                do {
                    value = try await save(value)
                    break
                } catch SessionEvaluationError.stale {
                    continue
                }
            }
            throw SessionEvaluationError.busy
        } catch EvaluationJudgeExecutionError.routeChanged {
            entry.issue = SessionEvaluationError.destinationChanged.localizedDescription
            response = .failure(SessionEvaluationError.destinationChanged)
        } catch {
            entry.timedOut = EvaluationJudgeExecutor.isRequestTimeout(error)
            entry.issue = EvaluationPrivacy.redact(error.localizedDescription)
            if entry.responseID == nil, attachments.contains(where: { $0.content != nil }) {
                entry.issue = "Attachment delivery was not confirmed. " + (entry.issue ?? "")
            }
            response = .failure(error)
        }
        entry.ended = .now
        if let current = records[value.session]?.first(where: { $0.id == value.id }) { value = current }
        guard let index = value.invocations.firstIndex(where: { $0.id == entry.id }) else { throw SessionEvaluationError.stale }
        let result: Result<Output, Error>
        switch response {
        case .success(let data):
            result = Result { try decode(data, &value) }
            if case .failure(let error) = result {
                entry.issue = EvaluationPrivacy.redact(error.localizedDescription)
                if role == .generator { value.issue = entry.issue }
            }
        case .failure(let error):
            result = .failure(error)
        }
        value.invocations[index] = entry
        if entry.issue == SessionEvaluationError.destinationChanged.localizedDescription, let attempt,
           let attemptIndex = value.attempts.firstIndex(where: { $0.id == attempt.id }) {
            value.attempts[attemptIndex].ended = entry.ended
            value.attempts[attemptIndex].issue = entry.issue
        }
        value = try await save(value)
        return try result.get()
    }

    private func call(_ body: Data, model: String, target: EvaluationJudgeTarget, role: SessionEvaluationRole,
                      maySend: @escaping () -> Bool = { true }) async throws -> EvaluationJudgeExecutor.Receipt {
        guard maySend() else { throw SessionEvaluationError.busy }
        if let request { return try await request(body, model, target) }
        guard let workspace else { throw SessionEvaluationError.unavailable }
        return try await workspace.requestSessionEvaluation(body, model: model, target: target, role: role, maySend: maySend)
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
        updateUnreadResults(value.session)
    }

    private func updateUnreadResults(_ session: String) {
        let hasUnread = records[session]?.contains { task in
            task.attempts.contains { $0.announcesResult == true && !viewedResults.contains($0.id) }
        } == true
        guard hasUnread != sidebarStatus.unread.contains(session) else { return }
        if hasUnread { sidebarStatus.unread.insert(session) }
        else { sidebarStatus.unread.remove(session) }
    }
}
