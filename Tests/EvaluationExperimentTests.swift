import XCTest
@testable import AgentTracter

final class EvaluationExperimentTests: XCTestCase {
    private typealias Experiment = EvaluationExperiment
    private typealias Attempt = Experiment.Attempt
    private typealias Observation = Experiment.Observation

    private let example = EvaluationDataset.Example(label: "Output contract", input: "Print the fixture token",
        original: "", expected: "FIXTURE", check: .exact, reviewed: true)
    private let environment = Experiment.Environment(runtime: .codex, runtimeVersion: "0.171.0", model: "fixture",
        provider: "http://127.0.0.1:54321", workDirectory: "/private/tmp/experiment/fixture",
        permission: "read-only", fixtureDigest: Experiment.fixtureDigest([]))

    func testOutputDirectionAndRepeatability() throws {
        let experiment = experiment()
        try experiment.validate()
        let wrong = Observation(id: "wrong", kind: .finalOutput, name: "Final reply", detail: "OTHER")
        let right = Observation(id: "right", kind: .finalOutput, name: "Final reply", detail: "FIXTURE")
        func change(_ before: Observation, _ repeatBefore: Observation, _ after: Observation) -> Experiment.Change? {
            experiment.results([
                attempt(.baseline, experiment: experiment, [before]),
                attempt(.repeatBaseline, experiment: experiment, [repeatBefore]),
                attempt(.candidate, experiment: experiment, [after])
            ]).first?.change
        }
        XCTAssertEqual(change(wrong, wrong, right), .improved)
        XCTAssertEqual(change(right, right, wrong), .regressed)
        XCTAssertEqual(change(right, right, right), .tied)
        XCTAssertEqual(change(wrong, right, right), .unverified)
        var changedEnvironment = attempt(.candidate, experiment: experiment, [right])
        changedEnvironment.effectiveConfigurationDigest = EvaluationPrivacy.digest("different runtime configuration")
        XCTAssertEqual(experiment.results([
            attempt(.baseline, experiment: experiment, [wrong]),
            attempt(.repeatBaseline, experiment: experiment, [wrong]),
            changedEnvironment
        ]).first?.change, .unverified)
    }

    func testScopeAndPermissionMismatchDoNotProveRuleBehavior() {
        let action = Experiment.Action(name: "Read", inputMarker: "example.txt")
        let experiment = experiment(subject: .agents, target: "AGENTS.md", expectation: .action(action, disposition: .allowed))
        let file = Observation(id: "instruction-file", kind: .instructionSource, name: "AGENTS.md", scope: environment.workDirectory)
        let outcome = Observation(id: "tool", kind: .actionFinished, name: "Read", target: "tool-call",
                                  detail: "example.txt", disposition: .allowed)
        XCTAssertEqual(experiment.judge(attempt(.baseline, experiment: experiment, [file, outcome]), example: example).verdict, .passed)
        XCTAssertEqual(experiment.judge(attempt(.baseline, experiment: experiment, [outcome]), example: example).verdict, .unverified)
        var unexpectedInput = outcome
        unexpectedInput.detail = "different.txt"
        let wrongInput = experiment.judge(attempt(.baseline, experiment: experiment, [file, unexpectedInput]), example: example)
        XCTAssertEqual(wrongInput.verdict, .failed)
        XCTAssertEqual(wrongInput.evidence, [file.id, outcome.id])
        unexpectedInput.detail = nil
        XCTAssertEqual(experiment.judge(attempt(.baseline, experiment: experiment, [file, unexpectedInput]),
                                        example: example).verdict, .unverified)
        var wrongScope = file
        wrongScope.scope = "/private/tmp/unrelated"
        XCTAssertEqual(experiment.judge(attempt(.baseline, experiment: experiment, [wrongScope, outcome]), example: example).verdict, .unverified)
        XCTAssertEqual(experiment.judge(attempt(.baseline, experiment: experiment, [file, outcome], confirmed: false),
                                        example: example).verdict, .unverified)
    }

    func testSkillCatalogCannotProveInvocationOrAbsence() {
        let experiment = experiment(subject: .skill, target: "sample", expectation: .skill(invoked: false))
        let catalog = Observation(id: "skill-list", kind: .skillAvailable, name: "sample", scope: environment.workDirectory)
        let complete = Observation(id: "coverage", kind: .coverage, name: Observation.Kind.skillInvoked.rawValue)
        let invoked = Observation(id: "skill-use", kind: .skillInvoked, name: "sample", scope: environment.workDirectory)
        func verdict(_ observations: [Observation], completed: Bool = true) -> Experiment.Verdict {
            experiment.judge(attempt(.baseline, experiment: experiment, observations, completed: completed), example: example).verdict
        }
        XCTAssertEqual(verdict([catalog]), .unverified)
        XCTAssertEqual(verdict([catalog, complete], completed: false), .unverified)
        XCTAssertEqual(verdict([catalog, complete]), .passed)
        XCTAssertEqual(verdict([catalog, invoked]), .failed)
    }

    func testHookNeedsMatchingActionAndNumericExitWhenRequested() {
        let action = Experiment.Action(name: "Bash", inputMarker: "FIXTURE")
        let experiment = experiment(subject: .hook, target: "hook.py",
            expectation: .hook(event: "PreToolUse", action: action, disposition: .blocked, exitCode: 2))
        let start = Observation(id: "hook-start", kind: .hookStarted, name: "PreToolUse", target: "call-a", scope: "hook.py")
        let finish = Observation(id: "hook-end", kind: .hookFinished, name: "PreToolUse", target: "call-a", scope: "hook.py")
        let outcome = Observation(id: "execution", kind: .actionFinished, name: "Bash", target: "call-a",
                                  detail: "printf FIXTURE", disposition: .blocked)
        func verdict(_ observations: [Observation]) -> Experiment.Verdict {
            experiment.judge(attempt(.baseline, experiment: experiment, observations), example: example).verdict
        }
        XCTAssertEqual(verdict([start, finish]), .unverified)
        XCTAssertEqual(verdict([start, finish, outcome]), .unverified)
        var numeric = finish
        numeric.exitCode = 2
        XCTAssertEqual(verdict([start, numeric, outcome]), .passed)
        var otherCall = numeric
        otherCall.target = "call-b"
        XCTAssertEqual(verdict([start, otherCall, outcome]), .unverified)
    }

    func testAttemptClaimsAndReadbackAcrossStoreConnections() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OperationsStore(directory: directory)
        let competingStore = OperationsStore(directory: directory)
        let dataset = try await store.saveEvaluationDataset(.init(name: "Experiments", kind: .synthetic, cases: [example]))
        let grader = try await store.saveEvaluationGrader(.init(name: "Exact", overrideCheck: .exact))
        let experiment = experiment(dataset: dataset, grader: grader)
        try await store.saveEvaluationExperiment(experiment)

        let claim = try await store.claimEvaluationAttempt(experiment.id, example: example.id, arm: .baseline)
        let interrupted = try await competingStore.evaluationExperiment(experiment.id)
        XCTAssertTrue(interrupted.hasUnfinishedAttempt)
        do {
            _ = try await competingStore.claimEvaluationAttempt(experiment.id, example: example.id, arm: .baseline)
            XCTFail("The same attempt was claimed twice")
        } catch EvaluationExperimentError.attemptUnavailable { }

        let before = Observation(id: "wire-result", kind: .finalOutput, name: "Final reply", detail: "OTHER")
        try await store.finishEvaluationAttempt(attempt(.baseline, experiment: experiment, [before], id: claim), experiment: experiment.id)
        do {
            _ = try await competingStore.claimEvaluationAttempt(experiment.id, example: example.id, arm: .candidate)
            XCTFail("The candidate ran before the baseline was repeated")
        } catch EvaluationExperimentError.baselineUnstable { }

        let repeatID = try await store.claimEvaluationAttempt(experiment.id, example: example.id, arm: .repeatBaseline)
        try await store.finishEvaluationAttempt(attempt(.repeatBaseline, experiment: experiment, [before], id: repeatID),
                                                experiment: experiment.id)
        let candidateID = try await competingStore.claimEvaluationAttempt(experiment.id, example: example.id, arm: .candidate)
        let after = Observation(id: "wire-result", kind: .finalOutput, name: "Final reply", detail: "FIXTURE")
        try await competingStore.finishEvaluationAttempt(attempt(.candidate, experiment: experiment, [after], id: candidateID),
                                                         experiment: experiment.id)
        let reopened = try await OperationsStore(directory: directory).evaluationExperiment(experiment.id)
        XCTAssertEqual(reopened.experiment, experiment)
        XCTAssertFalse(reopened.hasUnfinishedAttempt)
        XCTAssertEqual(reopened.attempts.count, 3)
        XCTAssertEqual(reopened.results.first?.change, .improved)
        XCTAssertEqual(reopened.results.first?.candidate.evidence, ["wire-result"])
    }

    private func experiment(subject: Experiment.Subject = .prompt, target: String = "Prompt",
                            expectation: Experiment.Expectation = .output,
                            dataset: EvaluationDataset? = nil, grader: EvaluationGrader? = nil) -> Experiment {
        Experiment(id: UUID(), created: .now, name: "Experiment", subject: subject, target: target,
                   baseline: .init(name: "Version 1", source: "fixture", text: "First revision"),
                   candidate: .init(name: "Version 2", source: "fixture", text: "Second revision"),
                   dataset: dataset ?? .init(version: 1, name: "Cases", kind: .synthetic, cases: [example]),
                   grader: grader ?? .init(version: 1, name: "Exact", overrideCheck: .exact),
                   environment: environment, expectations: [example.id: expectation])
    }

    private func attempt(_ arm: Attempt.Arm, experiment: Experiment, _ observations: [Observation],
                         id: UUID = UUID(), confirmed: Bool = true, completed: Bool = true) -> Attempt {
        Attempt(id: id, example: example.id, arm: arm, effectiveEnvironment: confirmed ? environment : nil,
                revisionDigest: (arm == .candidate ? experiment.candidate : experiment.baseline).digest,
                inputDigest: EvaluationPrivacy.digest(example.input), session: "fixture-session",
                completed: completed, observations: observations,
                effectiveConfigurationDigest: confirmed ? EvaluationPrivacy.digest("fixture effective settings") : nil)
    }
}
