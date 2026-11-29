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

    var candidateID: String { (route ?? .api).rawValue + ":" + provider }

    func validate() throws {
        guard !provider.isEmpty, !model.isEmpty,
              [provider, model, prompt].allSatisfy({ EvaluationPrivacy.redact($0) == $0 })
        else { throw SessionEvaluationError.invalidProfile }
    }

    @MainActor
    func target(_ workspace: Workspace) async throws -> EvaluationJudgeTarget {
        try validate()
        return try await workspace.sessionEvaluationTarget(self)
    }
}

enum SessionEvaluationError: LocalizedError {
    case invalidProfile, invalidSpecification, invalidJudgment, stale, busy, exhausted, unavailable

    var errorDescription: String? {
        switch self {
        case .invalidProfile: "Configure both profiles in Settings → Evaluation Profiles."
        case .invalidSpecification: "Review the goal and required criteria before continuing."
        case .invalidJudgment: "The evaluator returned invalid verdicts or evidence references."
        case .stale: "The evaluation changed. Reload the latest record."
        case .busy: "An evaluation operation is already in progress."
        case .exhausted: "The model request allowance is exhausted."
        case .unavailable: "The original session cannot accept automatic feedback."
        }
    }
}

struct SessionEvaluation: Codable, Identifiable {
    static let attemptLimit = 3
    static let repairLimit = 2
    static let initialRequestAllowance = 5
    static let feedbackPrefix = "codeshepherd-evaluation:"

    enum Verdict: String, Codable, CaseIterable {
        case pending, pass, fail, unknown
        var title: String { rawValue.capitalized }
    }

    struct Source: Codable, Identifiable, Equatable {
        let id: String
        let turn: String
        let text: String
        let redacted: Bool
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
        enum Method: String, Codable, CaseIterable { case commandExit, semantic }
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
            guard !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !criteria.isEmpty, criteria.contains(where: \.required),
                  Set(criteria.map(\.id)).count == criteria.count,
                  criteria.allSatisfy({ criterion in
                      [criterion.id, criterion.assertion, criterion.evidence, criterion.judgment].allSatisfy {
                          !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                      } && !criterion.sources.isEmpty && Set(criterion.sources).isSubset(of: Set(sourceIDs)) &&
                      (criterion.method != .commandExit || criterion.command?.isEmpty == false)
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
    }

    struct Result: Codable, Equatable {
        let criterion: String
        let verdict: Verdict
        let evidence: [String]
        let rationale: String
        var method: String? = nil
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
    }

    struct Dispatch: Codable, Identifiable {
        enum State: String, Codable { case sending, accepted, confirmed, rejected, uncertain }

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
        let evidence: [Evidence]
        let deliveryIDs: [UUID]
        var executionTokens: Int? = nil
        var executionCost: Decimal? = nil
        var executionDuration: TimeInterval? = nil
    }

    let id: UUID
    let session: String
    let origin: SessionOrigin
    let started: Date
    let generator: SessionEvaluationProfile
    let evaluator: SessionEvaluationProfile
    let generatorTarget: EvaluationJudgeTarget
    let evaluatorTarget: EvaluationJudgeTarget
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
    var gitBaseline: SessionEvaluationGit.Snapshot?

    var specification: Specification? { specifications.last }
    var latestAttempt: Attempt? { attempts.last { $0.version == specification?.version } }
    var remainingRequests: Int { max(0, requestAllowance - invocations.count) }
    var needsEvaluatorRequest: Bool { specification?.criteria.contains { $0.method == .semantic } == true }
    var automaticAttempts: Int { attempts.filter(\.automatic).count }
    var remainingAttempts: Int { max(0, Self.attemptLimit - automaticAttempts) }
    var remainingRepairs: Int { max(0, Self.repairLimit - dispatches.count) }

    var status: String {
        if archived { return "Archived" }
        if completed { return "Completed" }
        if paused { return "Paused" }
        if !pendingSources.isEmpty { return "Task assignment required" }
        if specification?.question != nil { return "Awaiting clarification" }
        if issue != nil { return "Human review" }
        if latestAttempt?.ended == nil, latestAttempt != nil { return "Evaluating" }
        if dispatches.last.map({ [.sending, .accepted, .confirmed].contains($0.state) &&
            watchedTurn == $0.turn && terminals.last?.turn != $0.turn }) == true { return "Retrying" }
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
        return autoFeedback && !paused && !automaticStopped && !completed && !archived && pendingSources.isEmpty &&
            attempt.automatic && attempt.version == reviewedVersion && attempt.issue == nil &&
            !required.isEmpty && required.allSatisfy { [.pass, .fail].contains($0?.verdict ?? .unknown) } &&
            required.contains { $0?.verdict == .fail } && remainingRepairs > 0 && remainingAttempts > 0 &&
            !dispatches.contains { $0.attempt == attempt.id }
    }

    static func deterministic(_ criterion: Criterion, evidence: [Evidence]) -> Result? {
        guard criterion.method == .commandExit else { return nil }
        let matching = evidence.filter { $0.kind == "commandExecution" && $0.command == criterion.command }
        let locations = Set(matching.map(\.cwd))
        guard let command = matching.last, let exit = command.exitCode, locations.count == 1 else {
            return .init(criterion: criterion.id, verdict: .unknown, evidence: matching.map(\.id),
                         rationale: "The specified command has no unambiguous recorded exit status.", method: "Command exit")
        }
        return .init(criterion: criterion.id, verdict: exit == 0 ? .pass : .fail, evidence: [command.id],
                     rationale: "The latest matching command exited with status \(exit).", method: "Command exit")
    }
}
