import Foundation

struct EvaluationModelJudge: Codable, Equatable, Sendable {
    var provider: String
    var model: String
    var rubric: String

    func validate() throws {
        let fields = [provider, model, rubric]
        guard fields.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { throw EvaluationDatasetError.invalid }
        guard fields.allSatisfy({ EvaluationPrivacy.redact($0) == $0 })
        else { throw EvaluationDatasetError.privateContent }
    }
}

struct EvaluationJudgeInput: Codable, Equatable, Sendable {
    struct Revision: Codable, Equatable, Sendable {
        let id: UUID
        let version: Int

        init(_ value: some EvaluationRevision) {
            id = value.id
            version = value.version
        }
    }

    let format: Int
    let grader: Revision
    let definition: EvaluationModelJudge
    let dataset: Revision
    let candidate: Revision
    let configuration: String
    let example: UUID
    let input: String
    let expected: String
    let output: String

    init(dataset: EvaluationDataset, grader: EvaluationGrader, candidate: EvaluationCandidate,
         example id: UUID) throws {
        try dataset.validateDraft()
        try grader.validate()
        try candidate.validate(for: dataset)
        guard let definition = grader.modelJudge, let example = dataset.cases.first(where: { $0.id == id }),
              let output = candidate.outputs.first(where: { $0.example == id }) else {
            throw EvaluationDatasetError.judgeInputUnavailable
        }
        guard example.reviewed else { throw EvaluationDatasetError.notReviewed }
        format = 1
        self.grader = Revision(grader)
        self.definition = definition
        self.dataset = Revision(dataset)
        self.candidate = Revision(candidate)
        configuration = candidate.configuration
        self.example = example.id
        input = example.input
        expected = example.expected
        self.output = output.text
    }

    struct Request: Encodable {
        let input: EvaluationJudgeInput
        let inputDigest: String
    }

    func request() throws -> Request {
        let data = try Self.encoder().encode(self)
        return Request(input: self, inputDigest: EvaluationPrivacy.digest(String(decoding: data, as: UTF8.self)))
    }

    func data() throws -> Data { try Self.encoder().encode(request()) }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}

struct EvaluationJudgeMeasurement: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let inputDigest: String
    let provider: String
    let model: String
    let score: Double
    let label: String
    var explanation: String?
    var providerResponseID: String? = nil
    var servedModel: String? = nil

    func validated(for request: EvaluationJudgeInput.Request) throws -> Self {
        guard inputDigest == request.inputDigest, provider == request.input.definition.provider,
              model == request.input.definition.model, score.isFinite,
              !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              EvaluationPrivacy.redact(label) == label else { throw EvaluationDatasetError.judgeMismatch }
        if let providerResponseID, let servedModel {
            guard [providerResponseID, servedModel].allSatisfy({
                !$0.isEmpty && !$0.contains(where: \.isWhitespace) && EvaluationPrivacy.redact($0) == $0
            }) else { throw EvaluationDatasetError.judgeMismatch }
        } else if providerResponseID != nil || servedModel != nil {
            throw EvaluationDatasetError.judgeMismatch
        }
        var stored = self
        stored.explanation = explanation.map(EvaluationPrivacy.redact)
        return stored
    }
}

struct EvaluationJudgeReport: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    let savedAt: Date
    let input: EvaluationJudgeInput
    let first: EvaluationJudgeMeasurement
    let second: EvaluationJudgeMeasurement

    init(input: EvaluationJudgeInput, first: EvaluationJudgeMeasurement, second: EvaluationJudgeMeasurement,
         savedAt: Date = .now) throws {
        guard first.id != second.id else { throw EvaluationDatasetError.judgeDuplicate }
        let request = try input.request()
        self.first = try first.validated(for: request)
        self.second = try second.validated(for: request)
        if first.providerResponseID != nil || second.providerResponseID != nil {
            guard let firstID = first.providerResponseID, let secondID = second.providerResponseID,
                  firstID != secondID, first.servedModel == second.servedModel else {
                throw EvaluationDatasetError.judgeMismatch
            }
        }
        self.input = input
        self.savedAt = savedAt
    }

    var scoresAgree: Bool { first.score == second.score }
    var labelsAgree: Bool { first.label == second.label }
    var scoreDifference: Double? {
        let difference = abs(first.score - second.score)
        return difference.isFinite ? difference : nil
    }
}
