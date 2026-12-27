import CryptoKit
import Foundation

protocol EvaluationRevision: Codable, Equatable, Sendable {
    var id: UUID { get }
    var version: Int { get set }
}

struct EvaluationLibrary: Sendable {
    let datasets: [EvaluationDataset]
    let graders: [EvaluationGrader]
    let candidates: [EvaluationCandidate]
    let comparisons: [EvaluationComparison]
}

enum EvalTextCheck: String, CaseIterable, Codable, Sendable {
    case exact, contains

    func matches(_ text: String, expected: String) -> Bool {
        switch self {
        case .exact: text == expected
        case .contains: text.range(of: expected, options: .literal) != nil
        }
    }
}

enum EvaluationTraceReason: String, Codable, Sendable {
    case failedSpan, slowInvocation, lowScore, successfulInvocation

    var requiresScore: Bool { self == .lowScore || self == .successfulInvocation }
}

struct EvaluationDataset: EvaluationRevision, Identifiable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case golden = "Golden"
        case failures = "Bad Cases"
        case production = "Production Samples"
        case synthetic = "Synthetic"
    }

    struct Example: Codable, Equatable, Identifiable, Sendable {
        struct Source: Codable, Equatable, Sendable {
            let run: UUID
            let check: UUID
            let checkVersion: Int
            let responseIdentity: String
        }

        struct TraceSource: Codable, Equatable, Sendable {
            struct Reply: Codable, Equatable, Sendable {
                enum Association: String, Codable, Sendable {
                    case producerLinked, sameTurn
                }

                let itemID: String
                let association: Association
                let originalDigest: String
                let reviewedDigest: String

                func matches(_ text: String) -> Bool {
                    !itemID.isEmpty && !itemID.contains(where: \.isWhitespace) &&
                        EvaluationPrivacy.passesRedactionCheck(itemID) &&
                        EvaluationPrivacy.isDigest(originalDigest) && EvaluationPrivacy.digest(text) == reviewedDigest
                }
            }

            let traceID: String
            let spanID: String
            let reason: EvaluationTraceReason
            let evaluationEventID: UUID?
            var reply: Reply?

            var isValid: Bool {
                EvaluationPrivacy.hexIdentity(traceID, length: 32) == traceID &&
                    EvaluationPrivacy.hexIdentity(spanID, length: 16) == spanID &&
                    reason.requiresScore == (evaluationEventID != nil)
            }
        }

        var id = UUID()
        var label: String
        var input: String
        var original: String
        var expected: String
        var check: EvalTextCheck
        var reviewed: Bool
        var source: Source?
        var traceSource: TraceSource?
    }

    var id = UUID()
    var version = 0
    var name: String
    var kind: Kind
    var cases: [Example] = []

    var contentIsValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            Set(cases.map(\.id)).count == cases.count &&
            cases.allSatisfy { !$0.label.isEmpty && !$0.expected.isEmpty &&
                ($0.source.map { $0.checkVersion > 0 && EvaluationPrivacy.isDigest($0.responseIdentity) } ?? true) &&
                ($0.traceSource.map(\.isValid) ?? true) && ($0.source == nil || $0.traceSource == nil) &&
                ($0.traceSource?.reply?.matches($0.original) ?? true) }
    }

    func validateDraft() throws {
        guard version > 0, contentIsValid else { throw EvaluationDatasetError.invalid }
        let text = [name] + cases.flatMap { [$0.label, $0.input, $0.original, $0.expected] }
        guard text.allSatisfy(EvaluationPrivacy.passesRedactionCheck) else { throw EvaluationDatasetError.privateContent }
    }

    func validatePortable() throws {
        try validateDraft()
        guard cases.allSatisfy(\.reviewed) else { throw EvaluationDatasetError.notReviewed }
    }
}

struct EvaluationGrader: EvaluationRevision, Identifiable {
    var id = UUID()
    var version = 0
    var name: String
    var overrideCheck: EvalTextCheck?
    var modelJudge: EvaluationModelJudge?

    func validate() throws {
        guard version > 0, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw EvaluationDatasetError.invalid }
        guard EvaluationPrivacy.passesRedactionCheck(name) else { throw EvaluationDatasetError.privateContent }
        if let modelJudge {
            guard overrideCheck == nil else { throw EvaluationDatasetError.invalid }
            try modelJudge.validate()
        }
    }
}

struct EvaluationCandidate: EvaluationRevision, Identifiable {
    struct Output: Codable, Equatable, Identifiable, Sendable {
        var id: UUID { example }
        let example: UUID
        let text: String
    }

    var id = UUID()
    var version = 0
    var name: String
    var configuration: String
    var dataset: UUID
    var datasetVersion: Int
    var outputs: [Output]

    func validate(for snapshot: EvaluationDataset) throws {
        let identities = Set(outputs.map(\.example))
        guard version > 0, self.dataset == snapshot.id, datasetVersion == snapshot.version,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !configuration.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              identities.count == outputs.count,
              identities.isSubset(of: Set(snapshot.cases.map(\.id))) else { throw EvaluationDatasetError.invalid }
        let strings = [name, configuration] + outputs.map(\.text)
        guard strings.allSatisfy(EvaluationPrivacy.passesRedactionCheck) else { throw EvaluationDatasetError.privateContent }
    }
}

struct EvaluationComparison: Codable, Identifiable, Sendable {
    enum Verdict: String, Codable, Sendable {
        case passed = "Passed"
        case failed = "Failed"
        case missing = "Missing output"
    }

    struct Row: Codable, Identifiable, Sendable {
        var id: UUID { example.id }
        let example: EvaluationDataset.Example
        let baselineOutput: String?
        let candidateOutput: String?
        let baseline: Verdict
        let candidate: Verdict
    }

    var id = UUID()
    let time: Date
    let dataset: EvaluationDataset
    let grader: EvaluationGrader
    let baseline: EvaluationCandidate
    let candidate: EvaluationCandidate
    let rows: [Row]

    var passed: Bool { !rows.isEmpty && rows.allSatisfy { $0.candidate == .passed } }

    static func run(dataset: EvaluationDataset, grader: EvaluationGrader,
                    baseline: EvaluationCandidate, candidate: EvaluationCandidate) throws -> Self {
        try dataset.validatePortable()
        try grader.validate()
        guard grader.modelJudge == nil else { throw EvaluationDatasetError.requiresModelMeasurements }
        try baseline.validate(for: dataset)
        try candidate.validate(for: dataset)
        guard !dataset.cases.isEmpty,
              baseline.id != candidate.id || baseline.version != candidate.version else { throw EvaluationDatasetError.invalid }
        let before = Dictionary(uniqueKeysWithValues: baseline.outputs.map { ($0.example, $0.text) })
        let after = Dictionary(uniqueKeysWithValues: candidate.outputs.map { ($0.example, $0.text) })
        let results = dataset.cases.map { example in
            let check = grader.overrideCheck ?? example.check
            func verdict(_ text: String?) -> Verdict {
                guard let text else { return .missing }
                return check.matches(text, expected: example.expected) ? .passed : .failed
            }
            let a = before[example.id]
            let b = after[example.id]
            return Row(example: example, baselineOutput: a, candidateOutput: b, baseline: verdict(a), candidate: verdict(b))
        }
        return Self(time: .now, dataset: dataset, grader: grader, baseline: baseline, candidate: candidate, rows: results)
    }
}

struct EvaluationPackage: Codable, Sendable {
    enum FileFormat: String, CaseIterable, Identifiable {
        case json = "JSON", csv = "CSV"
        var id: Self { self }

        init(url: URL) {
            self = url.pathExtension.lowercased() == "csv" ? .csv : .json
        }
    }

    var format = 1
    let dataset: EvaluationDataset
    let graders: [EvaluationGrader]
    let candidates: [EvaluationCandidate]

    func validate() throws {
        guard format == 1, Set(graders.map { "\($0.id)/\($0.version)" }).count == graders.count,
              Set(candidates.map { "\($0.id)/\($0.version)" }).count == candidates.count
        else { throw EvaluationDatasetError.invalid }
        try dataset.validatePortable()
        for grader in graders { try grader.validate() }
        for item in candidates { try item.validate(for: dataset) }
    }

    func data(as fileFormat: FileFormat = .json) throws -> Data {
        if fileFormat == .csv { return try EvaluationCSV.encode(self) }
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(self)
    }

    static func read(_ data: Data, as fileFormat: FileFormat = .json) throws -> Self {
        if fileFormat == .csv { return try EvaluationCSV.decode(data) }
        let value = try JSONDecoder().decode(Self.self, from: data)
        try value.validate()
        return value
    }
}

enum EvaluationPrivacy {
    static func hexIdentity(_ text: String?, length: Int) -> String? {
        guard let text, text.utf8.count == length,
              text.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              text.utf8.contains(where: { $0 != 48 }) else { return nil }
        return text.lowercased()
    }

    private static let credentialPattern: NSRegularExpression? = {
        let credentials = [
            #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z0-9 ]*PRIVATE KEY-----|\z)"#,
            #"\b(?:sk-(?:proj-)?[A-Za-z0-9_-]{12,}|gh[pousr]_[A-Za-z0-9]{16,}|github_pat_[A-Za-z0-9_]{18,}|AKIA[A-Z0-9]{16}|xox[baprs]-[A-Za-z0-9-]{12,})\b"#,
            #"\bAuthorization\b["']?\s*:\s*["']?(?:Bearer|Basic)\s+[^\s"',;}]+"#,
            #"\b(?:password|secret|access[_-]?token|api[_-]?key)\b["']?\s*[:=]\s*(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^\s"',;}]+)"#
        ].joined(separator: "|")
        return try? NSRegularExpression(pattern: credentials, options: .caseInsensitive)
    }()

    static func redact(_ text: String) -> String {
        guard let credentialPattern else { return "[redacted]" }
        return credentialPattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                          withTemplate: "[redacted]")
    }

    static func passesRedactionCheck(_ text: String) -> Bool {
        redact(text) == text
    }

    static func containsRecognizedCredential(_ text: String) -> Bool {
        credentialPattern?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func digest(_ text: String) -> String {
        digest(Data(text.utf8))
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

enum EvaluationDatasetError: LocalizedError {
    case invalid, invalidCSV, notReviewed, privateContent, conflictingImport, unavailable
    case traceEvidenceUnavailable, traceReplyChanged, traceContentUnapproved
    case requiresModelMeasurements, judgeInputUnavailable, judgeMismatch, judgeDuplicate

    var errorDescription: String? {
        switch self {
        case .invalid: "The dataset, revision, or output format is invalid."
        case .invalidCSV: "The CSV does not match the evaluation package format."
        case .notReviewed: "Review each case before running or exporting this dataset."
        case .privateContent: "The text still contains a recognized credential."
        case .conflictingImport: "An existing record has the same ID and version with different content."
        case .unavailable: "Choose a saved dataset, grader and two different output versions."
        case .traceEvidenceUnavailable: "The selected trace evidence is missing or its response association has changed."
        case .traceReplyChanged: "The selected reply has changed. Open its preview again before saving."
        case .traceContentUnapproved: "Review and approve run content before saving this trace case."
        case .requiresModelMeasurements: "A model grader requires recorded measurements."
        case .judgeInputUnavailable: "Choose a reviewed case and a saved response to evaluate."
        case .judgeMismatch: "The measurement must match the exact input, provider and model in the exported request."
        case .judgeDuplicate: "Choose two distinct attempts at scoring the same input."
        }
    }
}
