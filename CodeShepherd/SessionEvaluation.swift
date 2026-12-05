import Foundation

enum SessionEvaluationRole: String, Codable, CaseIterable, Identifiable {
    case generator, evaluator

    var id: Self { self }
    var title: String { self == .generator ? "Specification Generator" : "Evaluator" }
}

struct SessionEvaluationProfile: Codable, Equatable {
    let role: SessionEvaluationRole
    var version = 0
    var provider = ""
    var model = ""
    var prompt = ""
    var route: SessionEvaluationRoute? = nil
    var name: String? = nil
    var description: String? = nil
    var systemInstructions: String? = nil
    var userPromptTemplate: String? = nil
    var reasoningEffort: String? = nil
    var temperature: Double? = nil
    var maxOutputTokens: Int? = nil

    var displayName: String { name ?? role.title }
    var displayDescription: String {
        description ?? (role == .generator
            ? "Translate selected user intent into faithful, verifiable acceptance criteria."
            : "Judge approved criteria against observable evidence.")
    }

    var candidateID: String { (route ?? .api).rawValue + ":" + provider }

    func validate() throws {
        guard !provider.isEmpty, !model.isEmpty,
              [provider, model, prompt, displayName, displayDescription, systemInstructions ?? "",
               userPromptTemplate ?? ""].allSatisfy(EvaluationPrivacy.passesRedactionCheck),
              !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              maxOutputTokens.map({ $0 > 0 }) ?? true,
              temperature.map({ $0.isFinite && (0...2).contains($0) }) ?? true,
              reasoningEffort.map({ AgentLaunchProfile.efforts.contains($0) }) ?? true
        else { throw SessionEvaluationError.invalidProfile }
        try SessionEvaluationDecision.validateTemplate(self)
    }

    @MainActor
    func target(_ workspace: Workspace) async throws -> EvaluationJudgeTarget {
        try validate()
        return try await workspace.sessionEvaluationTarget(self)
    }
}

enum SessionEvaluationError: LocalizedError, Equatable {
    case invalidProfile, invalidSpecification, invalidJudgment, stale, busy, exhausted, unavailable, destinationChanged
    case feedbackBlocked(String)
    case missingRequiredCriterion

    var errorDescription: String? {
        switch self {
        case .invalidProfile: "Configure both profiles in Settings → Evaluation Profiles."
        case .invalidSpecification: "Review the goal and required criteria before continuing."
        case .missingRequiredCriterion: "The draft must contain at least one required criterion."
        case .invalidJudgment: "The evaluator returned invalid verdicts or evidence references."
        case .stale: "The evaluation changed. Reload the latest record."
        case .busy: "An evaluation operation is already in progress."
        case .exhausted: "The model request allowance is exhausted."
        case .unavailable: "This evaluation action is no longer available. Reopen Evaluation and try again."
        case .feedbackBlocked(let reason): reason
        case .destinationChanged: "Review the evaluation destinations before sending more task data."
        }
    }
}

struct SessionEvaluation: Codable, Identifiable {
    static let judgmentSchemaVersion = 2
    static let attemptLimit = 3
    static let repairLimit = 2
    static let initialRequestAllowance = 5
    static let syntheticPrefix = "codeshepherd-synthetic:"
    static let feedbackPrefix = "codeshepherd-evaluation:"
    static let deliveryCheckPrefix = "codeshepherd-delivery-check:"

    struct DeliveryCheck: Codable, Equatable {
        enum Status: String, Codable {
            case checking, delivered, awaitingApproval, inProgress, unclear

            var title: String {
                switch self {
                case .checking: "Checking delivery"
                case .delivered: "Delivery confirmed"
                case .awaitingApproval: "Waiting for your approval"
                case .inProgress: "Work still in progress"
                case .unclear: "Delivery unconfirmed"
                }
            }
        }

        static let question = "Has the requested work been delivered?"
        static let instructions = """
        Automation status check only. Read the entire user request that preceded your last answer.
        Judge the full scope the user requested, including any requested execution deferred to a later turn.
        Do not do work, use tools, change anything, ask the user, or treat this message as approval.
        Apply these rules in order:
        1. WAITING if the user requested work that remains blocked on their approval, input, or choice.
           Completing an intermediate deliverable does not change this rule. Example: "Migrate the app. Give me a plan first and wait for my approval." After sending only the plan, answer WAITING.
        2. DELIVERED if the requested outcome has been provided in full. Example: "Give me a migration plan only. Do not implement." After sending the plan, answer DELIVERED. An optional offer of further help does not change this rule.
        3. IN_PROGRESS if requested work remains underway without a pending user decision. UNCLEAR if the state cannot be determined.
        Reply with exactly one code on the first line and a brief explanation on the second line.
        """

        let id: UUID
        let session: String
        let origin: SessionOrigin
        let originalTurn: String
        let enabledSince: Date
        var goalObjective: String? = nil
        var checkTurn: String? = nil
        var status: Status = .checking
        var answer: String? = nil

        var messageID: String { SessionEvaluation.deliveryCheckPrefix + id.uuidString.lowercased() }

        mutating func receive(_ terminal: Terminal) {
            checkTurn = terminal.turn
            let lines = terminal.finalReply?.split(separator: "\n", maxSplits: 1)
            if terminal.status == "completed", let code = lines?.first?.trimmingCharacters(in: .whitespaces) {
                switch code {
                case "DELIVERED": status = .delivered
                case "WAITING": status = .awaitingApproval
                case "IN_PROGRESS": status = .inProgress
                default: status = .unclear
                }
                if let lines, lines.count == 2 { answer = String(lines[1]) }
            } else {
                status = .unclear
            }
        }
    }

    enum SourceScope: String, Codable {
        case newMessages, fullSession
    }

    enum Verdict: String, Codable, CaseIterable {
        case pending, pass, fail, unknown
        var title: String { rawValue.capitalized }
    }

    struct OpeningGoal: Codable, Equatable, Sendable {
        let text: String
        let redacted: Bool
        var turn: String?

        init(_ objective: String, turn: String?) {
            text = EvaluationPrivacy.redact(objective)
            redacted = text != objective
            self.turn = turn
        }

        func source(session: String) -> Source {
            .init(id: session + "/evaluation-opening-goal", turn: turn ?? "", text: text, redacted: redacted)
        }
    }

    struct Source: Codable, Identifiable, Equatable {
        struct Part: Codable, Equatable {
            let type: String
            let text: String?
            let name: String?
            let localReference: String?
            let redacted: Bool

            init?(_ content: JSONObject) {
                guard let type = content.string("type") else { return nil }
                self.type = type
                let fields = [content.string("text"), content.string("name"), content.string("path")]
                let sanitized = fields.map { $0.map(EvaluationPrivacy.redact) }
                text = sanitized[0]
                name = sanitized[1]
                localReference = sanitized[2]
                redacted = fields != sanitized
            }
        }

        let id: String
        let turn: String
        let text: String
        let redacted: Bool
        var parts: [Part]? = nil
    }

    struct Criterion: Codable, Identifiable, Equatable {
        var id: String
        var assertion: String
        var required: Bool
        var method: Method
        var evidence: String
        var judgment: String
        var sources: [String]
        var command: String?
        var evidenceRequirements: [String]? = nil
        var passCondition: String? = nil
        var failCondition: String? = nil
        enum Method: String, Codable, CaseIterable { case commandExit, semantic, hybrid }
    }

    struct Specification: Codable, Equatable, Identifiable {
        var id: Int { version }
        var version: Int
        var goal: String
        var requirements: [String]
        var assumptions: [String]
        var criteria: [Criterion]
        var question: String?
        var sourceIDs: [String]
        var correction: String?

        func validate() throws {
            guard criteria.contains(where: \.required) else { throw SessionEvaluationError.missingRequiredCriterion }
            guard !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  Set(criteria.map(\.id)).count == criteria.count,
                  criteria.allSatisfy({ criterion in
                      [criterion.id, criterion.assertion, criterion.evidence, criterion.judgment].allSatisfy {
                          !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                      } && !criterion.sources.isEmpty && Set(criterion.sources).isSubset(of: Set(sourceIDs)) &&
                      (criterion.method == .semantic || criterion.command?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) &&
                      (criterion.evidenceRequirements.map { !$0.isEmpty && $0.allSatisfy { !$0.isEmpty } } ?? true) &&
                      (criterion.passCondition.map { !$0.isEmpty } ?? true) &&
                      (criterion.failCondition.map { !$0.isEmpty } ?? true)
                  })
            else { throw SessionEvaluationError.invalidSpecification }
        }
    }

    struct Evidence: Codable, Identifiable, Equatable {
        let id: String
        let turn: String
        let kind: String
        let title: String
        let detail: String?
        let command: String?
        let exitCode: Int?
        var cwd: String? = nil
        var capturedAt: Date? = nil
        var sourceActivity: String? = nil
    }

    struct Result: Codable, Equatable {
        let criterion: String
        let verdict: Verdict
        let evidence: [String]
        let rationale: String
        var method: String? = nil
        var missingEvidence: [String]? = nil
        var correctiveFeedback: String? = nil

        var hasFeedback: Bool {
            correctiveFeedback?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }

        var canRequestEvidence: Bool {
            verdict == .unknown && hasFeedback &&
                missingEvidence?.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } == true
        }
    }

    struct Attempt: Codable, Identifiable {
        var id = UUID()
        let version: Int
        let turn: String
        let automatic: Bool
        let started: Date
        var ended: Date?
        var evidence: [Evidence]
        var results: [Result] = []
        var issue: String?
        var specificationIssues: [String]? = nil
        var repairDispatchID: UUID? = nil
        var evidenceLimitations: [String]? = nil
        var judgmentSchemaVersion: Int? = nil
        var announcesResult: Bool? = nil

        var specificationWarning: String? {
            guard let specificationIssues, !specificationIssues.isEmpty else { return nil }
            return "Review specification issues: " + specificationIssues.joined(separator: " ")
        }
    }

    struct Dispatch: Codable, Identifiable {
        enum State: String, Codable { case reserved, sending, accepted, confirmed, rejected, uncertain }

        var id = UUID()
        let attempt: UUID
        let version: Int
        let prompt: String
        let started: Date
        var state: State = .sending
        var turn: String?
        var receipt: Date?
        var issue: String?
        var ownerPID: Int32? = nil
    }

    struct Invocation: Codable, Identifiable {
        var id = UUID()
        let role: SessionEvaluationRole
        let profileVersion: Int
        let promptVersion: Int
        let provider: String
        let route: String
        let model: String
        let version: Int?
        let attempt: UUID?
        let input: String
        let started: Date
        var runtime: SessionEvaluationRoute? = nil
        var schemaVersion: Int? = nil
        var servedModel: String?
        var responseID: String?
        var output: String?
        var inputTokens: Int?
        var outputTokens: Int?
        var cost: Decimal?
        var costEstimated: Bool? = nil
        var ended: Date?
        var ownerPID: Int32? = nil
        var issue: String?
        var timedOut: Bool? = nil
        var attachments: [SessionEvaluationAttachment.Receipt]? = nil

        var requestTimedOut: Bool {
            if let timedOut { return timedOut }
            guard let issue else { return false }
            return issue.hasPrefix("The request timed out. Request idle limit: ") ||
                issue.hasPrefix("OpenAI request timed out after ")
        }

        var usesRequestAllowance: Bool { role != .generator || !requestTimedOut }

        var specificationRejection: String? {
            guard role == .generator, ended != nil, !requestTimedOut, let output else { return nil }
            if let issue { return issue }
            // Earlier builds stored this rejection on the evaluation only.
            guard let draft = try? SessionEvaluationDecision.validateDraft(Data(output.utf8)),
                  draft.question == nil, !draft.criteria.contains(where: \.required) else { return nil }
            return SessionEvaluationError.missingRequiredCriterion.localizedDescription
        }
    }

    struct SpecificationRetry {
        struct Context: Decodable {
            let clarification: String?
            let followUp: [Source]?
        }

        let request: Invocation
        let context: Context
    }

    struct Outcome: Codable, Identifiable {
        var id = UUID()
        let attempt: UUID
        let version: Int
        let resolved: Bool
        let date: Date
    }

    struct Terminal: Codable, Equatable {
        let turn: String
        let status: String
        let ended: Date
        var evidence: [Evidence]
        var deliveryIDs: [UUID]
        var executionTokens: Int? = nil
        var executionCost: Decimal? = nil
        var executionCostEstimated: Bool? = nil
        var executionDuration: TimeInterval? = nil
        var gitEvidence: [Evidence]? = nil
        var gitLimitation: String? = nil
        var finalReply: String? = nil
        var started: Date? = nil
        var deliveryCheckID: String? = nil
    }

    struct Automation: Codable, Equatable {
        let session: String
        let origin: SessionOrigin
        let profiles: [SessionEvaluationProfile]
        let targets: [SessionEvaluationRole: EvaluationJudgeTarget]
        var enabledSince: Date?
        var feedback = false

        var enabled: Bool { enabledSince != nil }
    }

    let id: UUID
    let session: String
    let origin: SessionOrigin
    let started: Date
    var generator: SessionEvaluationProfile
    var evaluator: SessionEvaluationProfile
    var generatorTarget: EvaluationJudgeTarget
    var evaluatorTarget: EvaluationJudgeTarget
    var revision = 0
    var sources: [Source]
    var specifications: [Specification] = []
    var reviewedVersion: Int?
    var autoFeedback = false
    var paused = false
    var archived = false
    var completed = false
    var automaticStopped = false
    var issue: String?
    var requestAllowance = Self.initialRequestAllowance
    var watchedTurn: String?
    var terminals: [Terminal] = []
    var pendingSources: [Source] = []
    var attempts: [Attempt] = []
    var dispatches: [Dispatch] = []
    var invocations: [Invocation] = []
    var outcomes: [Outcome] = []
    var excludedSourceIDs: Set<String>? = nil
    var referenceSources: [Source]? = nil
    var clarifications: [Source]? = nil
    var reviewedAttachments: [SessionEvaluationAttachment.Review]? = nil
    var destinationReviewRequired: Bool? = nil
    var sourceScope: SourceScope? = nil
    var generationContextTurns: [String]? = nil
    var automated: Bool? = nil
    var checkedHandoffTurn: String? = nil
    var needsAttachmentReview: Bool? = nil

    var intentSourceIDs: [String] { sources.map(\.id) + (clarifications ?? []).map(\.id) }

    var needsSpecificationConfirmation: Bool {
        guard !archived, !completed, let specification, reviewedVersion != specification.version,
              Set(sources.map(\.id)).isSubset(of: Set(specification.sourceIDs)) else { return false }
        return (try? specification.validate()) != nil
    }

    var canReEvaluate: Bool {
        guard let specification, reviewedVersion == specification.version,
              terminals.contains(where: { $0.turn == watchedTurn }),
              !attempts.contains(where: { $0.ended == nil }),
              destinationReviewRequired != true else { return false }
        return remainingRequests > 0
    }

    var canResume: Bool {
        autoFeedback && paused && !archived && !completed && !automaticStopped && destinationReviewRequired != true &&
            specification?.question == nil && reviewedVersion != nil &&
            reviewedVersion == specification?.version && remainingAttempts > 0 &&
            requestsAvailable(for: watchedTurn, automatic: true) > 0
    }

    var specification: Specification? { specifications.last }
    var latestAttempt: Attempt? { attempts.last { $0.version == specification?.version } }
    var usedRequestCount: Int { invocations.count(where: \.usesRequestAllowance) }
    var remainingRequests: Int { requestsAvailable(for: nil, automatic: false) }
    var specificationRetry: SpecificationRetry? {
        guard !archived, !completed, !automaticStopped, destinationReviewRequired != true,
              let request = invocations.last(where: { $0.role == .generator }),
              request.ended != nil, let issue,
              (request.requestTimedOut || request.specificationRejection != nil),
              request.issue == issue || (request.issue == nil &&
                  issue == SessionEvaluationError.invalidSpecification.localizedDescription),
              request.version == specification?.version,
              let context = try? JSONDecoder().decode(SpecificationRetry.Context.self, from: Data(request.input.utf8)),
              context.followUp == nil else { return nil }
        return .init(request: request, context: context)
    }
    var automaticAttempts: Int { attempts.filter(\.automatic).count }
    var remainingAttempts: Int { max(0, Self.attemptLimit - automaticAttempts) }
    var repairRounds: Int { dispatches.count { $0.state != .rejected } }
    var remainingRepairs: Int { max(0, Self.repairLimit - repairRounds) }

    var pendingRepair: Dispatch? {
        dispatches.last { dispatch in
            dispatch.state != .rejected && !attempts.contains {
                $0.automatic && ($0.repairDispatchID == dispatch.id || $0.turn == dispatch.turn)
            }
        }
    }

    func requestsAvailable(for turn: String?, automatic: Bool) -> Int {
        let held = pendingRepair.map { dispatch in
            !(automatic && dispatch.state == .confirmed && dispatch.turn == turn)
        } == true
        return max(0, requestAllowance - usedRequestCount - (held ? 1 : 0))
    }

    mutating func cancelUnsentRepair() {
        guard let index = dispatches.lastIndex(where: { $0.state == .reserved }) else { return }
        dispatches[index].state = .rejected
        dispatches[index].issue = "Feedback was canceled before sending because the task changed."
    }

    var status: String {
        if archived { return "Archived" }
        if completed { return "Completed" }
        if paused { return "Paused" }
        if needsSpecificationConfirmation { return "Review specification" }
        if specification?.question != nil, reviewedVersion != specification?.version { return "Awaiting clarification" }
        if issue != nil { return "Human review" }
        if latestAttempt?.ended == nil, latestAttempt != nil { return "Evaluating" }
        if pendingRepair.map({ $0.state != .uncertain }) == true { return "Retrying" }
        if automated == true, specification == nil, let watchedTurn, checkedHandoffTurn == watchedTurn {
            return "Waiting for delivery"
        }
        if specification == nil { return "Preparing specification" }
        if reviewedVersion != specification?.version { return "Review specification" }
        return latestAttempt == nil ? "Executing" : "Evaluated"
    }

    func requiredResults(in attempt: Attempt) -> [Result?] {
        guard let version = specifications.first(where: { $0.version == attempt.version }) else { return [] }
        return version.criteria.filter(\.required).map { criterion in
            attempt.results.first { $0.criterion == criterion.id }
        }
    }

    func passes(_ attempt: Attempt) -> Bool {
        let required = requiredResults(in: attempt)
        return attempt.issue == nil && !required.isEmpty && required.allSatisfy { $0?.verdict == .pass }
    }

    func canRepair(_ attempt: Attempt) -> Bool {
        let required = requiredResults(in: attempt)
        return autoFeedback && !paused && !automaticStopped && !completed && !archived && specification?.question == nil &&
            destinationReviewRequired != true && pendingRepair == nil &&
            attempt.automatic && attempt.version == reviewedVersion && attempt.issue == nil &&
            attempt.judgmentSchemaVersion == Self.judgmentSchemaVersion && attempt.ended != nil &&
            !required.isEmpty && required.allSatisfy {
                [.pass, .fail].contains($0?.verdict ?? .unknown) ||
                    (automated == true && $0?.canRequestEvidence == true && attempt.specificationIssues?.isEmpty != false)
            } &&
            feedbackResults(in: attempt).isEmpty == false &&
            remainingRepairs > 0 && remainingAttempts > 0 &&
            !dispatches.contains { $0.attempt == attempt.id }
    }

    func feedbackResults(in attempt: Attempt) -> [Result] {
        requiredResults(in: attempt).compactMap { $0 }.filter {
            ($0.verdict == .fail && !$0.evidence.isEmpty && $0.hasFeedback) ||
                (automated == true && $0.canRequestEvidence && attempt.specificationIssues?.isEmpty != false)
        }
    }

}
