import Darwin
import Foundation

@main
struct EvalGate {
    struct CaseResult: Encodable {
        let id: UUID
        let baseline: EvaluationComparison.Verdict
        let candidate: EvaluationComparison.Verdict
    }

    struct Report: Encodable {
        let passed: Bool
        let cases: [CaseResult]
    }

    static func main() {
        do {
            let args = CommandLine.arguments.dropFirst()
            guard args.count == 4 else { throw EvaluationDatasetError.invalid }
            let inputs = Array(args)
            let url = URL(fileURLWithPath: inputs[0])
            let package = try EvaluationPackage.read(Data(contentsOf: url), as: .init(url: url))
            let grader = try revision(inputs[1], from: package.graders)
            let baseline = try revision(inputs[2], from: package.candidates)
            let candidate = try revision(inputs[3], from: package.candidates)
            let result = try EvaluationComparison.run(dataset: package.dataset, grader: grader,
                                                      baseline: baseline, candidate: candidate)
            let rows = result.rows.map { CaseResult(id: $0.id, baseline: $0.baseline, candidate: $0.candidate) }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let data = try encoder.encode(Report(passed: result.passed, cases: rows))
            print(String(decoding: data, as: UTF8.self))
            exit(result.passed ? 0 : 1)
        } catch {
            let reason = (error as? EvaluationDatasetError)?.errorDescription ?? "Could not read the evaluation package."
            FileHandle.standardError.write(Data((reason + "\nUsage: EvalGate <package.json or package.csv> <grader UUID/version> <baseline UUID/version> <candidate UUID/version>\n").utf8))
            exit(2)
        }
    }

    private static func revision<T: EvaluationRevision>(_ input: String, from versions: [T]) throws -> T {
        let pieces = input.split(separator: "/", omittingEmptySubsequences: false)
        guard pieces.count == 2, let id = UUID(uuidString: String(pieces[0])),
              let version = Int(pieces[1]),
              let result = versions.first(where: { $0.id == id && $0.version == version }) else {
            throw EvaluationDatasetError.unavailable
        }
        return result
    }
}
