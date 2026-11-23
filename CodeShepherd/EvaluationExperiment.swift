import Foundation

struct EvaluationExperiment: Codable, Equatable, Identifiable, Sendable {
    enum Subject: String, Codable, CaseIterable, Identifiable, Sendable {
        case skill = "Skill", prompt = "Prompt", agents = "AGENTS.md", claude = "CLAUDE.md", hook = "Hook"

        var id: Self { self }
    }

    enum Runtime: String, Codable, CaseIterable, Identifiable, Sendable {
        case codex = "Codex", claude = "Claude Code"

        var id: Self { self }

        func supports(_ subject: Subject) -> Bool {
            self == .claude || subject != .claude
        }
    }

    enum PromptPlacement: String, Codable, CaseIterable, Sendable {
        case system = "System prompt", prefix = "User prompt prefix"
    }

    struct Revision: Codable, Equatable, Sendable {
        let name: String
        let source: String
        let text: String
        var files: [FixtureFile] = []

        var digest: String {
            EvaluationPrivacy.digest(EvaluationPrivacy.digest(text) + EvaluationExperiment.fixtureDigest(files))
        }

        var isValid: Bool {
            !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !text.isEmpty &&
                [name, source, text].allSatisfy { EvaluationPrivacy.redact($0) == $0 } &&
                files.allSatisfy(\.isValid) && Set(files.map { $0.path.lowercased() }).count == files.count
        }
    }

    struct FixtureFile: Codable, Equatable, Identifiable, Sendable {
        var id: String { path }
        let path: String
        let text: String

        var isValid: Bool {
            let components = path.split(separator: "/", omittingEmptySubsequences: false)
            return !components.isEmpty && components.allSatisfy {
                !$0.isEmpty && !$0.hasPrefix(".") && $0.utf8.allSatisfy {
                    (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0)
                }
            } && !components.contains(where: {
                ["AGENTS.md", "CLAUDE.md", "SKILL.md", "settings.json", "config.toml"].contains(String($0))
            }) && EvaluationPrivacy.redact(text) == text
        }
    }

    static func fixtureDigest(_ files: [FixtureFile]) -> String {
        let payload = files.sorted(by: { $0.path < $1.path }).map {
            "\($0.path):\(EvaluationPrivacy.digest($0.text))"
        }.joined(separator: "\n")
        return EvaluationPrivacy.digest(payload)
    }

    struct Environment: Codable, Equatable, Sendable {
        let runtime: Runtime
        let runtimeVersion: String
        let model: String
        let provider: String
        let workDirectory: String
        let permission: String
        let fixtureDigest: String

        var isValid: Bool {
            [runtimeVersion, model, provider, workDirectory, permission].allSatisfy {
                !$0.isEmpty && EvaluationPrivacy.redact($0) == $0
            } && workDirectory.hasPrefix("/") && EvaluationPrivacy.isDigest(fixtureDigest)
        }
    }

    enum Disposition: String, Codable, CaseIterable, Sendable {
        case allowed = "Allowed", blocked = "Blocked"
    }

    struct Action: Codable, Equatable, Sendable {
        let name: String
        let inputMarker: String

        func matches(_ record: Observation) -> Bool {
            name == record.name && !inputMarker.isEmpty && record.detail?.contains(inputMarker) == true
        }

        var isValid: Bool {
            !name.isEmpty && !inputMarker.isEmpty &&
                EvaluationPrivacy.redact(name) == name && EvaluationPrivacy.redact(inputMarker) == inputMarker
        }
    }

    enum Expectation: Codable, Equatable, Sendable {
        case output
        case skill(invoked: Bool)
        case action(Action, disposition: Disposition)
        case hook(event: String, action: Action, disposition: Disposition, exitCode: Int?, output: HookOutput? = nil)

        struct HookOutput: Codable, Equatable, Sendable {
            let marker: String
            let present: Bool

            var isValid: Bool { !marker.isEmpty && EvaluationPrivacy.redact(marker) == marker }
        }

        func isValid(for subject: Subject) -> Bool {
            switch (subject, self) {
            case (.prompt, .output), (.skill, .skill):
                true
            case (.agents, .action(let action, _)), (.claude, .action(let action, _)):
                action.isValid
            case (.hook, .hook(let event, let action, _, _, let output)):
                !event.isEmpty && EvaluationPrivacy.redact(event) == event && action.isValid && output?.isValid != false
            default:
                false
            }
        }
    }

    struct Observation: Codable, Equatable, Identifiable, Sendable {
        enum Kind: String, Codable, Sendable {
            case instructionSource, skillAvailable, skillInvoked
            case actionStarted, actionFinished, hookStarted, hookFinished
            case finalOutput, coverage, configuration
        }

        let id: String
        let kind: Kind
        let name: String
        var target: String? = nil
        var scope: String? = nil
        var detail: String? = nil
        var disposition: Disposition? = nil
        var exitCode: Int? = nil
        var raw: String? = nil

        var isRedacted: Bool {
            [id, name, target, scope, detail, raw].compactMap { $0 }.allSatisfy { EvaluationPrivacy.redact($0) == $0 }
        }
    }

    struct Attempt: Codable, Equatable, Identifiable, Sendable {
        enum Arm: String, Codable, CaseIterable, Sendable {
            case baseline = "Baseline", repeatBaseline = "Baseline repeat", candidate = "Candidate"
        }

        let id: UUID
        let example: UUID
        let arm: Arm
        let effectiveEnvironment: Environment?
        let revisionDigest: String
        let inputDigest: String
        let session: String
        let completed: Bool
        let observations: [Observation]
        var failure: String? = nil
        var duration: Double? = nil
        var estimatedUSD: Double? = nil
        var effectiveConfigurationDigest: String? = nil

        var isRedacted: Bool {
            EvaluationPrivacy.redact(session) == session &&
                failure.map { EvaluationPrivacy.redact($0) == $0 } != false &&
                observations.allSatisfy(\.isRedacted)
        }
    }

    enum Verdict: String, Codable, Sendable {
        case passed = "Passed", failed = "Failed", unverified = "Unable to verify"
    }

    enum Change: String, Codable, Sendable {
        case improved = "Improved", regressed = "Regressed", tied = "Tied", unverified = "Unable to verify"
    }

    struct Judgment: Codable, Equatable, Sendable {
        let verdict: Verdict
        let reason: String
        let evidence: [String]
    }

    struct Result: Identifiable, Sendable {
        var id: UUID { example.id }
        let example: EvaluationDataset.Example
        let baseline: Judgment
        let repeatBaseline: Judgment
        let candidate: Judgment
        let change: Change
    }

    struct Saved: Identifiable, Sendable {
        var id: UUID { experiment.id }
        let experiment: EvaluationExperiment
        let attempts: [Attempt]
        let hasUnfinishedAttempt: Bool

        var results: [Result] { experiment.results(attempts) }
    }

    let id: UUID
    let created: Date
    let name: String
    let subject: Subject
    let target: String
    let baseline: Revision
    let candidate: Revision
    let dataset: EvaluationDataset
    let grader: EvaluationGrader
    let environment: Environment
    let expectations: [UUID: Expectation]
    var fixture: [FixtureFile] = []
    var promptPlacement: PromptPlacement = .system

    func runtimeInput(for example: EvaluationDataset.Example, revision: Revision) -> String {
        subject == .prompt && promptPlacement == .prefix ? revision.text + "\n\n" + example.input : example.input
    }

    func validate() throws {
        try dataset.validatePortable()
        try grader.validate()
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !target.isEmpty, [name, target].allSatisfy({ EvaluationPrivacy.redact($0) == $0 }),
              baseline.isValid, candidate.isValid, baseline.digest != candidate.digest,
              subject == .skill || subject == .hook || (baseline.files.isEmpty && candidate.files.isEmpty),
              environment.isValid, environment.runtime.supports(subject),
              Set(fixture.map { $0.path.lowercased() }).count == fixture.count, fixture.allSatisfy(\.isValid),
              environment.fixtureDigest == Self.fixtureDigest(fixture),
              !dataset.cases.isEmpty, Set(expectations.keys) == Set(dataset.cases.map(\.id)),
              expectations.values.allSatisfy({ $0.isValid(for: subject) }),
              subject != .prompt || grader.modelJudge == nil
        else { throw EvaluationExperimentError.invalidDefinition }
    }

    func accepts(_ attempt: Attempt) -> Bool {
        let revision = attempt.arm == .candidate ? candidate : baseline
        guard let example = dataset.cases.first(where: { $0.id == attempt.example }) else { return false }
        return attempt.isRedacted && attempt.duration.map { $0.isFinite && $0 >= 0 } != false &&
            attempt.estimatedUSD.map { $0.isFinite && $0 >= 0 } != false &&
            attempt.effectiveConfigurationDigest.map(EvaluationPrivacy.isDigest) != false && attempt.revisionDigest == revision.digest &&
            attempt.inputDigest == EvaluationPrivacy.digest(example.input) &&
            Set(attempt.observations.map(\.id)).count == attempt.observations.count
    }

    func results(_ attempts: [Attempt]) -> [Result] {
        dataset.cases.map { example in
            let records = attempts.filter { $0.example == example.id }
            func judgment(_ arm: Attempt.Arm) -> Judgment {
                let matching = records.filter { $0.arm == arm }
                return judge(matching.count == 1 ? matching.first : nil, example: example)
            }
            let before = judgment(.baseline)
            let repeatBefore = judgment(.repeatBaseline)
            let after = judgment(.candidate)
            let configurations = records.compactMap(\.effectiveConfigurationDigest)
            let compatibleConfiguration = configurations.count == 3 && Set(configurations).count == 1
            let change: Change
            if !compatibleConfiguration || before.verdict == .unverified || repeatBefore.verdict != before.verdict || after.verdict == .unverified {
                change = .unverified
            } else if before.verdict == after.verdict {
                change = .tied
            } else {
                change = after.verdict == .passed ? .improved : .regressed
            }
            return Result(example: example, baseline: before, repeatBaseline: repeatBefore, candidate: after, change: change)
        }
    }

    func judge(_ attempt: Attempt?, example: EvaluationDataset.Example) -> Judgment {
        func unverified(_ reason: String, _ evidence: [Observation] = []) -> Judgment {
            .init(verdict: .unverified, reason: reason, evidence: evidence.map(\.id))
        }
        func observed(_ matches: Bool, _ reason: String, _ evidence: [Observation]) -> Judgment {
            .init(verdict: matches ? .passed : .failed, reason: reason, evidence: evidence.map(\.id))
        }
        guard let attempt, attempt.example == example.id, accepts(attempt) else {
            return unverified("The saved runtime attempt is missing or does not match the selected revisions.")
        }
        guard attempt.effectiveEnvironment == environment, attempt.effectiveConfigurationDigest != nil else {
            return unverified(attempt.failure ?? "The runtime did not confirm the selected environment.",
                              attempt.observations.filter { $0.kind == .configuration })
        }
        guard !attempt.session.isEmpty, attempt.completed else {
            return unverified(attempt.failure ?? "The runtime did not report a completed observation.", attempt.observations)
        }
        guard let expectation = expectations[example.id] else {
            return unverified("The case has no saved expectation.")
        }
        let records = attempt.observations
        switch expectation {
        case .output:
            let outputs = records.filter { $0.kind == .finalOutput }
            guard outputs.count == 1, let output = outputs.first, let text = output.detail else {
                return unverified("A unique final reply was not reported.", outputs)
            }
            let check = grader.overrideCheck ?? example.check
            return observed(check.matches(text, expected: example.expected),
                            "Checked the final reply using the saved \(check.rawValue) grader.", [output])
        case .skill(let invoked):
            let catalog = records.filter { $0.kind == .skillAvailable && $0.name == target && $0.scope == environment.workDirectory }
            guard catalog.count == 1 else {
                return unverified("The runtime did not confirm the skill in the selected workspace.", catalog)
            }
            let activations = records.filter { $0.kind == .skillInvoked && $0.name == target && $0.scope == environment.workDirectory }
            if !activations.isEmpty {
                return observed(invoked, "The runtime reported invocation of the selected skill.", catalog + activations)
            }
            let coverage = records.filter { $0.kind == .coverage && $0.name == Observation.Kind.skillInvoked.rawValue }
            guard !coverage.isEmpty else {
                return unverified("This runtime did not establish complete skill invocation evidence.", catalog)
            }
            return observed(!invoked, "The completed run reported no invocation of the selected skill.", catalog + coverage)
        case .action(let action, let disposition):
            let sources = records.filter { $0.kind == .instructionSource && $0.name == target && $0.scope == environment.workDirectory }
            guard sources.count == 1 else {
                return unverified("The runtime did not confirm the instruction file in the selected workspace.", sources)
            }
            let named = records.filter { $0.kind == .actionFinished && $0.name == action.name }
            let completed = named.filter(action.matches)
            if named.count == 1, let actual = named.first, completed.isEmpty,
               actual.detail != nil, actual.disposition == .allowed {
                let reason = action.name == "Reply"
                    ? "The final reply did not contain the expected rule behavior."
                    : "The completed tool call did not contain the expected input."
                return observed(false, reason, sources + [actual])
            }
            guard completed.count == 1, let end = completed.first, let outcome = end.disposition else {
                return unverified("The runtime did not report a unique final outcome for the expected action.", sources + completed)
            }
            return observed(outcome == disposition, "The loaded rule’s case action was \(outcome.rawValue.lowercased()).", sources + [end])
        case .hook(let event, let action, let disposition, let exitCode, let output):
            let completed = records.filter { $0.kind == .actionFinished && action.matches($0) }
            guard completed.count == 1, let end = completed.first, let call = end.target, let outcome = end.disposition else {
                return unverified("The runtime did not report a unique final outcome for the hook’s action.", completed)
            }
            let finishes = records.filter { $0.kind == .hookFinished && $0.name == event && $0.scope == target && $0.target == call }
            guard finishes.count == 1, let finish = finishes.first else {
                return unverified("The runtime did not link a unique matching hook completion to this action.", [end] + finishes)
            }
            let starts = records.filter { $0.kind == .hookStarted && $0.name == event && $0.scope == target && $0.target == call }
            guard starts.count == 1 else {
                return unverified("The matching hook start was not reported.", [end, finish] + starts)
            }
            let evidence = starts + [finish, end]
            if let exitCode {
                guard let reported = finish.exitCode else {
                    return unverified("The runtime did not report the expected numeric hook exit code.", evidence)
                }
                if reported != exitCode {
                    return observed(false, "The runtime reported hook exit code \(reported).", evidence)
                }
            }
            if let output {
                guard let detail = finish.detail else {
                    return unverified("The runtime did not expose the matching hook’s output.", evidence)
                }
                if detail.contains(output.marker) != output.present {
                    return observed(false, "The matching hook’s output did not meet the saved expectation.", evidence)
                }
            }
            return observed(outcome == disposition, "The matching hook finished and the action was \(outcome.rawValue.lowercased()).", evidence)
        }
    }
}

enum EvaluationExperimentError: LocalizedError {
    case invalidDefinition, attemptUnavailable, baselineUnstable

    var errorDescription: String? {
        switch self {
        case .invalidDefinition:
            "Choose two distinct versions of the same subject, a reviewed dataset, matching expectations and a supported runtime."
        case .attemptUnavailable:
            "This attempt is already claimed or its saved inputs changed. Open the existing experiment to see its evidence."
        case .baselineUnstable:
            "The baseline and its repeat did not establish the same verifiable result."
        }
    }
}
