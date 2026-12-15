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
    @Published private(set) var automationSettings: [String: SessionEvaluation.Automation] = [:]
    @MainActor
    final class DeliveryHistory: ObservableObject {
        @Published fileprivate(set) var checks: [String: [String: SessionEvaluation.DeliveryCheck]] = [:]
    }

    let deliveryHistory = DeliveryHistory()
    private var deliveryChecks: [String: [String: SessionEvaluation.DeliveryCheck]] { deliveryHistory.checks }
    @Published private(set) var working: Set<String> = []
    @Published var error: String?

    let sidebarStatus = SidebarStatus()
    private weak var workspace: Workspace?
    private let store: OperationsStore
    private let request: ((Data, String, EvaluationJudgeTarget) async throws -> EvaluationJudgeExecutor.Receipt)?
    private let resolveTarget: (SessionEvaluationProfile, Workspace) async throws -> EvaluationJudgeTarget
    private var queuedTerminals: [String: [SessionEvaluation.Terminal]] = [:]
    private var pausing: Set<String> = []
    private var changingAutomation: Set<String> = []
    private var reconcileAgain: Set<String> = []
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

    var observedSessions: Set<String> { Set(records.keys).union(automationSettings.keys) }

    func automation(_ session: String) -> SessionEvaluation.Automation? {
        guard let settings = automationSettings[session], workspace?.evaluationOrigin(session) == settings.origin else { return nil }
        return settings
    }

    func observes(_ session: String) -> Bool {
        automation(session)?.enabled == true || active(session) != nil || working.contains(session) ||
            deliveryChecks[session]?.values.contains(where: { $0.status == .checking }) == true
    }

    func feedbackEnabled(_ session: String) -> Bool {
        if let settings = automation(session) { return settings.enabled && settings.feedback }
        return active(session).map { $0.autoFeedback && !$0.paused && !$0.automaticStopped && !$0.completed } ?? false
    }

    func automationReview(_ session: String) async throws -> SessionEvaluation.Automation {
        guard let origin = workspace?.evaluationOrigin(session) else { throw SessionEvaluationError.unavailable }
        let reviewed = profiles
        let targets = try await destinations()
        guard reviewed == profiles, workspace?.evaluationOrigin(session) == origin else { throw SessionEvaluationError.stale }
        return .init(session: session, origin: origin, profiles: reviewed, targets: targets)
    }

    func enableAutomaticEvaluation(_ review: SessionEvaluation.Automation) async throws {
        guard try await automationReview(review.session) == review else { throw SessionEvaluationError.stale }
        var settings = review
        let current = automation(review.session)
        settings.enabledSince = current?.enabledSince ?? .now
        settings.feedback = current?.enabled == true && current?.feedback == true
        try await saveAutomation(settings)
        if let task = active(review.session), task.automated == true, task.destinationReviewRequired == true {
            try await approveDestinations(.init(id: task.id, profiles: review.profiles, targets: review.targets), session: review.session)
        }
    }

    func disableAutomaticEvaluation(_ session: String) async throws {
        guard var settings = automation(session) else { return }
        settings.enabledSince = nil
        settings.feedback = false
        try await saveAutomation(settings)
    }

    func setAutomaticFeedback(_ session: String, enabled: Bool) async throws {
        if var settings = automation(session), settings.enabled {
            guard !enabled || workspace?.supportsEvaluationFeedback(session, origin: settings.origin) == true else {
                throw SessionEvaluationError.feedbackBlocked("Open the original writable conversation to enable automatic feedback.")
            }
            settings.feedback = enabled
            try await saveAutomation(settings)
        } else if !enabled, var value = active(session), value.autoFeedback {
            guard !working.contains(session) else {
                try await pause(session, paused: true)
                return
            }
            value.autoFeedback = false
            value.cancelUnsentRepair()
            _ = try await save(value)
        }
    }

    private func saveAutomation(_ value: SessionEvaluation.Automation) async throws {
        guard changingAutomation.insert(value.session).inserted else { throw SessionEvaluationError.busy }
        do {
            defer { changingAutomation.remove(value.session) }
            try await store.saveSessionEvaluationAutomation(value)
            automationSettings[value.session] = value
        }
        conversationChanged(value.session)
    }

    private func automaticWorkAllowed(_ value: SessionEvaluation) -> Bool {
        !value.paused && !pausing.contains(value.session) && !changingAutomation.contains(value.session) &&
            (automation(value.session)?.enabled ?? (value.automated != true))
    }

    private func automaticFeedbackAllowed(_ value: SessionEvaluation) -> Bool {
        automaticWorkAllowed(value) && (automation(value.session)?.feedback ?? value.autoFeedback)
    }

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
            automationSettings = Dictionary(uniqueKeysWithValues: try await store.sessionEvaluationAutomation().map { ($0.session, $0) })
            for var check in try await store.sessionDeliveryChecks() {
                if check.origin.platform == .claudeCode, check.sideCheck == true, check.status == .checking {
                    // A restarted bridge cannot reclaim a prior Query's side response.
                    check.status = .unclear
                    try await store.saveSessionDeliveryCheck(check)
                }
                deliveryHistory.checks[check.session, default: [:]][check.originalTurn] = check
            }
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
            if value.automated == true, let settings = automation(session), settings.enabled {
                var updated = SessionEvaluation.Automation(session: session, origin: settings.origin,
                    profiles: review.profiles, targets: review.targets)
                updated.enabledSince = settings.enabledSince
                updated.feedback = settings.feedback
                if updated != settings { try await saveAutomation(updated) }
            }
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
                if let current = active(session), current.id == saved.id,
                   !automaticWorkAllowed(current), current.specification == nil {
                    try await generate(current, clarification: nil, automatic: false)
                }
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
        guard observes(session),
              active(session)?.terminals.contains(terminal) != true
        else { return }
        if let index = queuedTerminals[session]?.firstIndex(where: { $0.turn == terminal.turn }) {
            queuedTerminals[session]?[index] = terminal
            return
        }
        queuedTerminals[session, default: []].append(terminal)
        Task { await reconcile(session) }
    }

    func conversationChanged(_ session: String) {
        if working.contains(session) { reconcileAgain.insert(session) }
        else { Task { await reconcile(session) } }
    }

    func recoverDeliveryChecks(_ session: String) async {
        guard let workspace, workspace.connected, !working.contains(session) else { return }
        do {
            try await perform(session) {
                for check in (deliveryChecks[session] ?? [:]).values where check.origin == workspace.evaluationOrigin(session) {
                    if check.status == .checking || (check.status == .unclear && check.checkTurn == nil) {
                        if check.sideCheck == true {
                            // Ephemeral turns cannot be recovered from the parent transcript.
                            if check.status == .checking {
                                var interrupted = check
                                interrupted.status = .unclear
                                try await saveDeliveryCheck(interrupted)
                            }
                            continue
                        }
                        let turn = try await workspace.refreshOperationTurn(thread: session, turn: check.checkTurn,
                                                                            clientMessageID: check.messageID)
                        if let turn, let terminal = workspace.evaluationTerminal(session: session, turn: turn.id) {
                            try await finishDeliveryCheck(check, terminal: terminal)
                        } else if turn == nil, check.status == .checking {
                            var unconfirmed = check
                            unconfirmed.status = .unclear
                            try await saveDeliveryCheck(unconfirmed)
                        }
                    } else if check.status == .delivered, check.goalObjective == nil {
                        try await advanceAfterDeliveryCheck(check)
                    }
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    func reconcile(_ session: String) async {
        guard !working.contains(session), !changingAutomation.contains(session), observes(session) else { return }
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
        if let check = deliveryChecks[session]?.values.first(where: {
            $0.sideCheck != true && ($0.messageID == terminal.deliveryCheckID || $0.checkTurn == terminal.turn)
        }) {
            try await finishDeliveryCheck(check, terminal: terminal)
            return
        }
        guard terminal.deliveryCheckID == nil else { return }
        if try await acceptAutomaticHandoff(terminal, session: session) { return }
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
            merged.finalReply = terminal.finalReply ?? prior.finalReply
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
            value = try await save(value)
            try await advance(value)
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

    private func acceptAutomaticHandoff(_ terminal: SessionEvaluation.Terminal, session: String,
                                        confirmed: Bool = false) async throws -> Bool {
        guard let settings = automation(session), let enabledSince = settings.enabledSince,
              !changingAutomation.contains(session), terminal.ended >= enabledSince,
              terminal.status == "completed",
              terminal.deliveryIDs.isEmpty, let workspace, workspace.sessions[session]?.parent == nil,
              !workspace.pending.contains(where: { $0.thread == session }),
              !((records[session] ?? []).contains { $0.watchedTurn == terminal.turn || $0.terminals.contains { $0.turn == terminal.turn } }),
              let generator = settings.profiles.first(where: { $0.role == .generator }),
              let evaluator = settings.profiles.first(where: { $0.role == .evaluator }),
              let generatorTarget = settings.targets[.generator], let evaluatorTarget = settings.targets[.evaluator]
        else { return false }
        let prior = active(session)
        guard prior?.pendingRepair == nil else { return false }
        var timeline = workspace.evaluationSources(session)
        var additions = availableSources(session, scope: .newMessages).filter {
            $0.turn == terminal.turn || (workspace.turns[$0.turn]?.finished ?? .distantPast) >= enabledSince
        }
        let hasFinalReply = terminal.finalReply?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        var confirmed = confirmed
        var goalObjective: String?
        var priorTurns = Set(additions.map(\.turn))
        if !confirmed {
            guard deliveryChecks[session]?[terminal.turn] == nil,
                  workspace.latestEvaluationTurn(session, ignoring: []) == terminal.turn else { return false }
            if settings.origin.platform == .codex, let goal = try await workspace.evaluationGoal(session) {
                // Previous completed goals remain in the thread. Only the turn that completed a goal owns it.
                guard goal.string("status") == "complete",
                      let updated = goal.number("updatedAt"), let created = goal.number("createdAt"),
                      let objective = goal.string("objective") else { return false }
                let goalTurn = workspace.evaluationCompletedGoalTurns[session]
                let completionDuringTurn = updated >= floor((terminal.started ?? terminal.ended).timeIntervalSince1970) &&
                    updated <= ceil(terminal.ended.timeIntervalSince1970)
                if goalTurn == terminal.turn || (goalTurn == nil && completionDuringTurn) {
                    let opening = workspace.sessions[session]?.evaluationOpeningGoal
                    let sanitized = EvaluationPrivacy.redact(objective)
                    let openingID = opening.flatMap { opening -> String? in
                        guard opening.text == sanitized, let turn = opening.turn,
                              let time = workspace.turns[turn]?.started ?? workspace.turns[turn]?.finished,
                              time.timeIntervalSince1970 >= created else { return nil }
                        return opening.source(session: session).id
                    }
                    let source = SessionEvaluation.Source(
                        id: openingID ?? session + "/goal/" + String(created) + "/" + SourceEvidence.hash(Data(objective.utf8)),
                        turn: terminal.turn, text: sanitized, redacted: sanitized != objective)
                    if sourceOwners(session)[source.id] == nil {
                        timeline.removeAll { $0.id == source.id }
                        timeline.append(source)
                        additions.removeAll { $0.id == source.id }
                        additions.append(source)
                        goalObjective = sanitized
                        let first = Date(timeIntervalSince1970: created)
                        let cutoff = created >= floor(enabledSince.timeIntervalSince1970) ? max(first, enabledSince) : first
                        priorTurns.formUnion(workspace.turns.values.lazy.filter {
                            $0.thread == session && ($0.finished ?? .distantPast) >= cutoff &&
                                ($0.started ?? $0.finished ?? .distantPast) >= first
                        }.map(\.id))
                        confirmed = true
                    }
                }
            }
            guard automation(session) == settings, workspace.latestEvaluationTurn(session, ignoring: []) == terminal.turn else {
                return false
            }
            if !confirmed {
                guard hasFinalReply, timeline.last?.turn == terminal.turn,
                      additions.contains(where: { $0.turn == terminal.turn }) else { return false }
                try await beginDeliveryCheck(terminal, settings: settings)
                return true
            }
        }
        if confirmed, goalObjective == nil, let start = deliveryChecks[session]?[terminal.turn]?.scopeStart,
           let index = timeline.firstIndex(where: { $0.turn == start }) {
            let excluded = Set(timeline[..<index].map(\.id))
            additions.removeAll { excluded.contains($0.id) }
            priorTurns = Set(additions.map(\.turn))
        }
        guard confirmed || hasFinalReply, let lastSource = timeline.last, lastSource.turn == terminal.turn,
              additions.contains(where: { $0.id == lastSource.id }) else { return false }
        priorTurns.remove(terminal.turn)
        let earlier = priorTurns.compactMap { workspace.evaluationTerminal(session: session, turn: $0) }
            .filter { $0.deliveryCheckID == nil }
            .sorted { ($0.ended, $0.turn) < ($1.ended, $1.turn) }
        let sourceIDs = Set(additions.map(\.id))
        let attachments = SessionEvaluationAttachment.references(additions, cwd: workspace.sessions[session]?.cwd ?? "")
        let attachmentIssue = attachments.isEmpty ? nil : "Review source attachments in Evaluation before checking this delivery."
        var terminal = terminal
        if let goalObjective {
            terminal.evidence.append(.init(id: terminal.turn + "/codex-goal-status", turn: terminal.turn,
                kind: "goalStatus", title: "Codex Goal marked complete", detail: goalObjective,
                command: nil, exitCode: nil, capturedAt: terminal.ended))
        }
        let value: SessionEvaluation
        if !confirmed, var ongoing = prior, ongoing.automated == true, ongoing.specification == nil, ongoing.issue == nil {
            ongoing.sources += additions
            ongoing.watchedTurn = terminal.turn
            ongoing.terminals.append(terminal)
            ongoing.generationContextTurns = Self.generationContextTurns(timeline: timeline, selected: Set(ongoing.sources.map(\.id)))
            ongoing.issue = attachmentIssue
            ongoing.needsAttachmentReview = attachmentIssue == nil ? nil : true
            value = try await save(ongoing)
        } else {
            let next = SessionEvaluation(id: UUID(), session: session, origin: settings.origin, started: .now,
                generator: generator, evaluator: evaluator, generatorTarget: generatorTarget, evaluatorTarget: evaluatorTarget,
                sources: additions, autoFeedback: settings.feedback, issue: attachmentIssue, watchedTurn: terminal.turn,
                terminals: earlier + [terminal], referenceSources: referenceSources(session, selected: sourceIDs),
                generationContextTurns: Self.generationContextTurns(timeline: timeline, selected: sourceIDs), automated: true,
                checkedHandoffTurn: confirmed ? terminal.turn : nil,
                needsAttachmentReview: attachmentIssue == nil ? nil : true)
            value = try await store.createSessionEvaluation(next, replacing: prior)
            try await reload(session)
        }
        if let goalObjective {
            let check = SessionEvaluation.DeliveryCheck(id: UUID(), session: session, origin: settings.origin,
                originalTurn: terminal.turn, enabledSince: enabledSince, goalObjective: goalObjective,
                status: .delivered, answer: "Completed")
            if try await store.reserveSessionDeliveryCheck(check) {
                deliveryHistory.checks[session, default: [:]][terminal.turn] = check
            }
        }
        try await advance(value)
        return true
    }

    private func beginDeliveryCheck(_ terminal: SessionEvaluation.Terminal, settings: SessionEvaluation.Automation) async throws {
        guard let workspace, let enabledSince = settings.enabledSince,
              workspace.evaluationFeedbackBlocker(settings.session, origin: settings.origin) == nil else { return }
        var check = SessionEvaluation.DeliveryCheck(id: UUID(), session: settings.session, origin: settings.origin,
                                                   originalTurn: terminal.turn, enabledSince: enabledSince)
        let previous = deliveryChecks[settings.session]?.values.filter {
            $0.origin == settings.origin && $0.enabledSince == enabledSince && $0.goalObjective == nil
        }.max {
            ($0.sequence ?? 0, workspace.turns[$0.originalTurn]?.finished ?? .distantPast) <
            ($1.sequence ?? 0, workspace.turns[$1.originalTurn]?.finished ?? .distantPast)
        }
        check.sideCheck = true
        if settings.origin.platform == .claudeCode {
            check.replyActivityID = terminal.evidence.last { $0.kind == "agentMessage" }?.id
        }
        check.sequence = (previous?.sequence ?? 0) + 1
        check.scopeStart = previous?.scopeStart
        check.pendingWork = previous?.pendingWork
        if let previous, previous.sequence == nil, previous.status == .awaitingApproval {
            check.pendingWork = .init(turn: previous.originalTurn,
                                      prerequisite: EvaluationPrivacy.redact(previous.answer ?? previous.status.title))
        }
        guard try await store.reserveSessionDeliveryCheck(check) else { return }
        deliveryHistory.checks[check.session, default: [:]][check.originalTurn] = check
        let result: SessionEvaluation.Terminal
        do {
            result = try await workspace.sideDeliveryCheck(check) {
                !self.changingAutomation.contains(settings.session) &&
                    self.automation(settings.session)?.enabledSince == enabledSince &&
                    workspace.latestEvaluationTurn(settings.session, ignoring: []) == terminal.turn
            }
        } catch {
            check.status = .unclear
            try await saveDeliveryCheck(check)
            return
        }
        try await finishDeliveryCheck(check, terminal: result)
    }

    private func saveDeliveryCheck(_ check: SessionEvaluation.DeliveryCheck) async throws {
        try await store.saveSessionDeliveryCheck(check)
        deliveryHistory.checks[check.session, default: [:]][check.originalTurn] = check
    }

    private func finishDeliveryCheck(_ original: SessionEvaluation.DeliveryCheck,
                                     terminal: SessionEvaluation.Terminal) async throws {
        let lateReply = original.status == .unclear && original.answer == nil &&
            terminal.status == "completed" && terminal.finalReply != nil
        guard original.status == .checking || lateReply,
              let workspace, workspace.evaluationOrigin(original.session) == original.origin else { return }
        var check = original
        if let work = check.pendingWork {
            let sources = workspace.evaluationSources(check.session)
            let messages = sources.filter { $0.turn == check.originalTurn }
            let requests = sources.filter { $0.turn == work.turn }
            let reply = workspace.evaluationTerminal(session: check.session, turn: check.originalTurn)?.finalReply
            check.receive(terminal, userMessages: messages.map(\.text), originalReply: reply,
                          pendingRequests: requests.map(\.text))
        } else {
            check.receive(terminal)
        }
        if check.origin.platform == .claudeCode { check.checkTurn = nil }
        try await saveDeliveryCheck(check)
        if check.status == .delivered {
            try await advanceAfterDeliveryCheck(check)
        } else if var task = active(check.session), task.automated == true,
                  task.pendingRepair?.turn == check.originalTurn, task.issue == nil {
            task.issue = check.answer ?? check.status.title
            _ = try await save(task)
        }
    }

    private func advanceAfterDeliveryCheck(_ check: SessionEvaluation.DeliveryCheck) async throws {
        let session = check.session
        guard let workspace, automation(session)?.enabledSince == check.enabledSince,
              workspace.latestEvaluationTurn(session, ignoring: Set((deliveryChecks[session] ?? [:]).values.compactMap(\.checkTurn))) ==
                check.originalTurn,
              let delivery = workspace.evaluationTerminal(session: session, turn: check.originalTurn) else { return }
        if let task = active(session), task.watchedTurn == delivery.turn, task.automated == true {
            try await advance(task)
        } else {
            _ = try await acceptAutomaticHandoff(delivery, session: session, confirmed: true)
        }
    }

    private func advance(_ original: SessionEvaluation) async throws {
        var value = original
        guard automaticWorkAllowed(value), !value.completed, !value.automaticStopped,
              value.destinationReviewRequired != true else { return }
        if let settings = automation(value.session), value.autoFeedback != settings.feedback {
            // Enabling session feedback does not reauthorize a manually pinned destination.
            if !settings.feedback || Self.matches(settings, task: value) {
                value.autoFeedback = settings.feedback
                value = try await save(value)
            }
        }
        if value.specification == nil, value.issue == nil,
           value.invocations.isEmpty || (value.automated == true && value.checkedHandoffTurn != value.watchedTurn) {
            try await generate(value, clarification: nil, automatic: true)
            if let prepared = active(value.session), prepared.id == value.id, prepared.specification != nil {
                try await advance(prepared)
            }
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
            if value.automated == true {
                guard terminal.status == "completed", terminal.finalReply?.isEmpty == false else {
                    if value.issue == nil {
                        value.issue = "The follow-up ended without a final delivery. Review the conversation to continue."
                        _ = try await save(value)
                    }
                    return
                }
                guard let settings = automation(value.session) else { return }
                if let check = deliveryChecks[value.session]?[terminal.turn] {
                    guard check.status == .delivered, check.enabledSince == settings.enabledSince,
                          check.sideCheck != true || workspace?.latestEvaluationTurn(value.session, ignoring: []) == terminal.turn else { return }
                } else {
                    try await beginDeliveryCheck(terminal, settings: settings)
                    return
                }
            }
        }
        if let latest = value.latestAttempt, latest.turn == terminal.turn, !latest.automatic { return }
        if let attempt = value.attempts.last(where: { $0.automatic && $0.version == version.version && $0.turn == terminal.turn }) {
            if value.canRepair(attempt),
               terminal.evidence.allSatisfy({ recorded in
                   recorded.kind == "agentMessage" || attempt.evidence.contains {
                       $0.id == recorded.id && $0.coversForFeedback(recorded)
                   }
               }) {
                try await repair(value, attempt: attempt)
            }
        } else if value.remainingAttempts > 0 && value.issue == nil {
            if value.automated == true, terminal.status != "completed" {
                var stopped = value
                stopped.issue = "The session ended without a final delivery. Review the conversation before continuing."
                _ = try await save(stopped)
                return
            }
            if value.automated == true, value.checkedHandoffTurn != terminal.turn,
               terminal.finalReply?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false { return }
            if value.requestsAvailable(for: terminal.turn, automatic: true) == 0 {
                var exhausted = value
                exhausted.issue = SessionEvaluationError.exhausted.localizedDescription
                _ = try await save(exhausted)
            } else {
                try await assess(value, terminal: terminal, automatic: true)
            }
        }
    }

    private static func matches(_ settings: SessionEvaluation.Automation, task: SessionEvaluation) -> Bool {
        settings.profiles.contains(task.generator) && settings.profiles.contains(task.evaluator) &&
        settings.targets[.generator].map { $0.matchesApprovedDestination(task.generatorTarget) } == true &&
        settings.targets[.evaluator].map { $0.matchesApprovedDestination(task.evaluatorTarget) } == true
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
                invokedSkills: skills.isEmpty ? nil : skills, executionContext: executionContext,
                finalDelivery: value.automated == true && automatic && value.origin.platform != .codex
                    ? value.terminals.last(where: { $0.turn == value.watchedTurn })?.finalReply : nil))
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
        typealias Input = SessionEvaluationDecision.GenerationInput
        let current = Self.sessionEvidence(saved + observed).compactMap { evidence -> Input.ExecutionReference? in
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
        // Adjacent turns can exist only in the generator request after a restart.
        // Never mix a stale snapshot into a turn that still has a terminal.
        let available = Set((saved + observed).map(\.turn))
        guard !allowedTurns.isSubset(of: available),
              let prior = value.invocations.last(where: { $0.role == .generator }),
              prior.matchesGeneratorTarget(value.generatorTarget),
              let recorded = try? JSONDecoder().decode(Input.RecordedExecution.self, from: Data(prior.input.utf8))
        else { return current }
        let missing = recorded.executionContext.filter { allowedTurns.contains($0.turn) && !available.contains($0.turn) }
        guard !missing.isEmpty else { return current }
        let byTurn = Dictionary(grouping: current + missing, by: \.turn)
        return turns.flatMap { byTurn[$0] ?? [] }
    }

    private func invokedSkills(for value: SessionEvaluation) async -> [SessionEvaluationDecision.GenerationInput.InvokedSkill] {
        guard value.sources.contains(where: { $0.parts?.contains(where: { $0.type == "skill" }) == true }) else {
            return []
        }
        let current = await resolvedInvokedSkills(for: value)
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

    private func resolvedInvokedSkills(for value: SessionEvaluation) async -> [SessionEvaluationDecision.GenerationInput.InvokedSkill] {
        guard let workspace, let session = workspace.sessions[value.session], session.platform == .codex else { return [] }
        var catalog: [CodexSlashCommand]?
        var resolved: [SessionEvaluationDecision.GenerationInput.InvokedSkill] = []
        for source in value.sources {
            var matchedPaths: Set<String> = []
            for part in source.parts ?? [] where part.type == "skill" {
                guard let name = part.name, let path = part.localReference, !matchedPaths.contains(path) else { continue }
                var purpose = session.submittedPurpose(for: source, name: name, path: path)
                if purpose == nil {
                    if catalog == nil { catalog = (try? await workspace.codexSlashSkills(cwd: session.cwd)) ?? [] }
                    purpose = catalog?.first { $0.skillPath == path && $0.name == name }?
                        .purpose?.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard let purpose, !purpose.isEmpty else { continue }
                matchedPaths.insert(path)
                resolved.append(.init(sourceID: source.id, name: name, purpose: EvaluationPrivacy.redact(purpose)))
            }
        }
        return resolved
    }

    private func finishGeneration(_ original: SessionEvaluation, input: String, correction: String?, automatic: Bool) async throws {
        var value = original
        do {
            let attachments = await SessionEvaluationAttachment.load(value.reviewedAttachments ?? [], target: value.generatorTarget)
            try Task.checkCancellation()
            try await invoke(&value, role: .generator, input: input, automatic: automatic,
                             attachments: attachments) { data, current in
                let delivery = ((try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? JSONObject)?.string("finalDelivery")
                if let delivery {
                    let output = try JSONSerialization.jsonObject(with: data) as? JSONObject
                    current.checkedHandoffTurn = current.watchedTurn
                    if try !SessionEvaluationDecision.confirmedDelivery(output?["deliveryClaim"], in: delivery) { return }
                }
                let draft = try SessionEvaluationDecision.validateDraft(data)
                try append(draft, to: &current, correction: correction)
                if (delivery != nil || (current.automated == true && automatic && current.checkedHandoffTurn != nil)),
                   draft.question == nil, automaticWorkAllowed(current) {
                    current.reviewedVersion = current.specification?.version
                }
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
        let origin = value.origin.nativeID == session ? value.origin : nil
        async let outputImages = SessionEvaluationAttachment.outputImages(sessionEvidence, cwd: cwd,
                                                                          target: target, origin: origin)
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
        let recordedPatchSources = Set((terminal.gitEvidence ?? []).compactMap(\.sourceActivity))
        if terminal.evidence.contains(where: { evidence in
            guard evidence.kind == "fileChange", evidence.detail == nil else { return false }
            let source = evidence.id.components(separatedBy: "#change-").first ?? evidence.id
            return !recordedPatchSources.contains(source)
        }) {
            limitations.append("Some file operations reported a path without a patch.")
        }
        if terminal.status != "completed" {
            limitations.append("The execution turn ended with status \(terminal.status).")
        }
        attempt.evidenceLimitations = limitations
        attempt.judgmentSchemaVersion = SessionEvaluation.judgmentSchemaVersion
        let delivery = value.automated == true && value.origin.platform != .codex && attempt.repairDispatchID != nil
            ? terminal.finalReply : nil
        let requestMissingEvidence = automatic && value.automated == true
        do {
            let input = try SessionEvaluationDecision.encode(SessionEvaluationDecision.JudgingInput(
                messages: value.sources + (value.clarifications ?? []), goal: version.goal, criteria: version.criteria,
                evidence: evidence, specificationVersion: version.version, evidenceLimitations: limitations,
                finalDelivery: delivery, requestMissingEvidence: requestMissingEvidence ? true : nil))
            let judgment = try await invoke(&value, role: .evaluator, input: input, automatic: automatic,
                                            attempt: attempt, attachments: attachments) { data, _ in
                try SessionEvaluationDecision.validateJudgmentEnvelope(data, criteria: version.criteria, evidence: evidence,
                    finalDelivery: delivery, requestMissingEvidence: requestMissingEvidence)
            }
            attempt.results = judgment.results
            attempt.specificationIssues = judgment.specificationIssues
            if !judgment.hasDelivery {
                attempt.issue = "The agent did not hand off a completed follow-up. Review the conversation to continue."
            } else if judgment.incomplete {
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
        guard value.canRepair(attempt), automaticFeedbackAllowed(value),
              queuedTerminals[value.session]?.isEmpty != false, let workspace, let version = value.specification else { return }
        guard canRepairCurrentConversation(value, workspace: workspace) else { return }
        if try await recordRepairBlockerIfNeeded(value, workspace: workspace) { return }
        guard value.remainingRequests > 0 else {
            value.issue = SessionEvaluationError.exhausted.localizedDescription
            _ = try await save(value)
            return
        }
        guard try await checkEvaluatorDestination(value) else { return }
        guard automaticFeedbackAllowed(value), active(value.session)?.revision == value.revision else { return }
        let lines = value.feedbackResults(in: attempt).compactMap { result -> String? in
            guard let criterion = version.criteria.first(where: { $0.id == result.criterion }),
                  let guidance = result.correctiveFeedback
            else { return nil }
            if result.verdict == .unknown {
                let missing = (result.missingEvidence ?? []).joined(separator: ", ")
                return "- Collect evidence for \(criterion.assertion): \(guidance) Missing observation: \(missing)"
            }
            return "- Fix \(criterion.assertion): \(guidance) [\(result.evidence.joined(separator: ", "))]"
        }
        guard !lines.isEmpty else { return }
        var dispatch = SessionEvaluation.Dispatch(attempt: attempt.id, version: version.version,
            prompt: "Follow up on this task within the original constraints. Fix verified failures and obtain missing evidence where requested. Ask the user if a step requires their authorization or judgment. Report the outcome and the observations that support it.\n" +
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
        if !automaticFeedbackAllowed(active(value.session) ?? value) {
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
              value.autoFeedback, automaticFeedbackAllowed(value), value.reviewedVersion == dispatch.version,
              !value.completed, !value.automaticStopped,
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
        guard automaticFeedbackAllowed(value), active(value.session)?.revision == value.revision else { return }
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
                current.autoFeedback && automaticFeedbackAllowed(current) &&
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
        guard !automatic || automaticWorkAllowed(value) else { throw SessionEvaluationError.busy }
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
        if role == .generator {
            entry.generatorTargetDigest = EvaluationPrivacy.digest(try SessionEvaluationDecision.encode(value.generatorTarget))
        }
        if !attachments.isEmpty { entry.attachments = attachments.map(\.receipt) }
        if let current = records[value.session]?.first(where: { $0.id == value.id }), current.revision != value.revision {
            if automatic && current.paused { throw SessionEvaluationError.busy }
            throw SessionEvaluationError.stale
        }
        guard !automatic || automaticWorkAllowed(value) else { throw SessionEvaluationError.busy }
        entry.ownerPID = getpid()
        if let attempt { value.attempts.append(attempt) }
        value.invocations.append(entry)
        value = try await save(value)
        let session = value.session
        let taskID = value.id
        let maySend = { [self] in
            !automatic || active(session).map { $0.id == taskID && automaticWorkAllowed($0) } == true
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
            let again = reconcileAgain.remove(session) != nil
            if again || queuedTerminals[session]?.isEmpty == false {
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
