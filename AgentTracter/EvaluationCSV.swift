import Foundation

enum EvaluationCSV {
    private enum Column: String, CaseIterable {
        case record, id, version, name, kind
        case caseID = "case_id"
        case input, original, expected, check, reviewed
        case sourceRun = "source_run"
        case sourceCheck = "source_check"
        case sourceVersion = "source_version"
        case responseDigest = "response_digest"
        case configuration, output, provider, model, rubric
        case traceID = "trace_id"
        case spanID = "span_id"
        case traceReason = "trace_reason"
        case evaluationEventID = "evaluation_event_id"
        case replyItemID = "reply_item_id"
        case replyAssociation = "reply_association"
        case replyOriginalDigest = "reply_original_sha256"
        case replyReviewedDigest = "reply_reviewed_sha256"
    }

    private enum Record: String {
        case format, dataset, example = "case", grader, candidate, output
    }

    private struct Row {
        let record: Record
        let fields: [Column: String]

        init(_ record: Record, _ fields: [Column: String]) {
            self.record = record
            self.fields = fields
        }

        subscript(_ column: Column) -> String { fields[column] ?? "" }

        func cells(in columns: [Column]) -> [String] {
            columns.map { $0 == .record ? record.rawValue : self[$0] }
        }

        func requireOnly(_ allowed: Set<Column>) throws {
            guard fields.allSatisfy({ allowed.contains($0.key) || $0.value.isEmpty })
            else { throw EvaluationDatasetError.invalidCSV }
        }

        func uuid(_ column: Column) throws -> UUID {
            guard let value = UUID(uuidString: self[column]) else { throw EvaluationDatasetError.invalidCSV }
            return value
        }

        func number(_ column: Column) throws -> Int {
            guard let value = Int(self[column]), value > 0 else { throw EvaluationDatasetError.invalidCSV }
            return value
        }
    }

    private struct Revision: Hashable {
        let id: UUID
        let version: Int

        init(_ row: Row) throws {
            id = try row.uuid(.id)
            version = try row.number(.version)
        }
    }

    static func encode(_ package: EvaluationPackage) throws -> Data {
        try package.validate()
        let dataset = package.dataset
        var rows = [
            Row(.format, [.version: String(package.format)]),
            Row(.dataset, [.id: dataset.id.uuidString, .version: String(dataset.version),
                           .name: dataset.name, .kind: dataset.kind.rawValue])
        ]
        rows += dataset.cases.map { item in
            var fields: [Column: String] = [
                .id: item.id.uuidString, .name: item.label, .input: item.input,
                .original: item.original, .expected: item.expected, .check: item.check.rawValue,
                .reviewed: String(item.reviewed)
            ]
            if let source = item.source {
                fields[.sourceRun] = source.run.uuidString
                fields[.sourceCheck] = source.check.uuidString
                fields[.sourceVersion] = String(source.checkVersion)
                fields[.responseDigest] = source.responseIdentity
            }
            if let trace = item.traceSource {
                fields[.traceID] = trace.traceID
                fields[.spanID] = trace.spanID
                fields[.traceReason] = trace.reason.rawValue
                fields[.evaluationEventID] = trace.evaluationEventID?.uuidString
                if let reply = trace.reply {
                    fields[.replyItemID] = reply.itemID
                    fields[.replyAssociation] = reply.association.rawValue
                    fields[.replyOriginalDigest] = reply.originalDigest
                    fields[.replyReviewedDigest] = reply.reviewedDigest
                }
            }
            return Row(.example, fields)
        }
        rows += package.graders.map { grader in
            var fields: [Column: String] = [.id: grader.id.uuidString, .version: String(grader.version),
                .name: grader.name, .check: grader.overrideCheck?.rawValue ?? ""]
            if let judge = grader.modelJudge {
                fields[.provider] = judge.provider
                fields[.model] = judge.model
                fields[.rubric] = judge.rubric
            }
            return Row(.grader, fields)
        }
        for candidate in package.candidates {
            let key: [Column: String] = [.id: candidate.id.uuidString, .version: String(candidate.version)]
            var fields = key
            fields[.name] = candidate.name
            fields[.configuration] = candidate.configuration
            rows.append(Row(.candidate, fields))
            for output in candidate.outputs {
                fields = key
                fields[.caseID] = output.example.uuidString
                fields[.output] = output.text
                rows.append(Row(.output, fields))
            }
        }

        let columns: [Column]
        if dataset.cases.contains(where: { $0.traceSource?.reply != nil }) { columns = Column.allCases }
        else if dataset.cases.contains(where: { $0.traceSource != nil }) { columns = Self.traceColumns }
        else { columns = Self.modelJudgeColumns }
        let header = columns.map(\.rawValue).joined(separator: ",")
        let records = rows.map { row in row.cells(in: columns).map(quote).joined(separator: ",") }
        return Data(([header] + records).joined(separator: "\r\n").appending("\r\n").utf8)
    }

    static func decode(_ data: Data) throws -> EvaluationPackage {
        let records = try CSVRecords.parse(data)
        let columns: [Column]
        let current = Column.allCases
        let legacy = Array(Self.modelJudgeColumns.prefix(while: { $0 != .provider }))
        switch records.first {
        case current.map(\.rawValue): columns = current
        case Self.traceColumns.map(\.rawValue): columns = Self.traceColumns
        case Self.modelJudgeColumns.map(\.rawValue): columns = Self.modelJudgeColumns
        case legacy.map(\.rawValue): columns = legacy
        default: throw EvaluationDatasetError.invalidCSV
        }
        let rows = try records.dropFirst().map { cells -> Row in
            guard cells.count == columns.count, let record = Record(rawValue: cells[0])
            else { throw EvaluationDatasetError.invalidCSV }
            let pairs = zip(columns.dropFirst(), cells.dropFirst().map(unprotect))
            return Row(record, Dictionary(uniqueKeysWithValues: pairs))
        }
        let grouped = Dictionary(grouping: rows, by: \.record)
        guard let formats = grouped[.format], formats.count == 1, let format = formats.first,
              let datasets = grouped[.dataset], datasets.count == 1, let entry = datasets.first,
              let kind = EvaluationDataset.Kind(rawValue: entry[.kind]) else { throw EvaluationDatasetError.invalidCSV }
        try format.requireOnly([.version])
        try entry.requireOnly([.id, .version, .name, .kind])
        let dataset = try EvaluationDataset(id: entry.uuid(.id), version: entry.number(.version),
            name: entry[.name], kind: kind, cases: (grouped[.example] ?? []).map(example))
        let graders = try (grouped[.grader] ?? []).map(grader)
        let outputRows = try Dictionary(grouping: grouped[.output] ?? [], by: Revision.init)
        let candidateRows = grouped[.candidate] ?? []
        let candidateKeys = try Set(candidateRows.map(Revision.init))
        guard Set(outputRows.keys).isSubset(of: candidateKeys) else { throw EvaluationDatasetError.invalidCSV }

        let candidates = try candidateRows.map { row in
            try row.requireOnly([.id, .version, .name, .configuration])
            let key = try Revision(row)
            let outputs = try (outputRows[key] ?? []).map { output in
                try output.requireOnly([.id, .version, .caseID, .output])
                return try EvaluationCandidate.Output(example: output.uuid(.caseID), text: output[.output])
            }
            return EvaluationCandidate(id: key.id, version: key.version, name: row[.name],
                configuration: row[.configuration], dataset: dataset.id, datasetVersion: dataset.version, outputs: outputs)
        }
        let package = try EvaluationPackage(format: format.number(.version), dataset: dataset,
                                            graders: graders, candidates: candidates)
        try package.validate()
        return package
    }

    private static func example(_ row: Row) throws -> EvaluationDataset.Example {
        let sourceFields: Set<Column> = [.sourceRun, .sourceCheck, .sourceVersion, .responseDigest]
        let replyFields: Set<Column> = [.replyItemID, .replyAssociation, .replyOriginalDigest, .replyReviewedDigest]
        let traceFields: Set<Column> = [.traceID, .spanID, .traceReason, .evaluationEventID]
        let traceColumns = traceFields.union(replyFields)
        try row.requireOnly(sourceFields.union(traceColumns).union([.id, .name, .input, .original, .expected, .check, .reviewed]))
        guard let check = EvalTextCheck(rawValue: row[.check]), let reviewed = Bool(row[.reviewed])
        else { throw EvaluationDatasetError.invalidCSV }
        var source: EvaluationDataset.Example.Source?
        if sourceFields.contains(where: { !row[$0].isEmpty }) {
            source = try .init(run: row.uuid(.sourceRun), check: row.uuid(.sourceCheck),
                               checkVersion: row.number(.sourceVersion), responseIdentity: row[.responseDigest])
        }
        var traceSource: EvaluationDataset.Example.TraceSource?
        if traceColumns.contains(where: { !row[$0].isEmpty }) {
            guard let reason = EvaluationTraceReason(rawValue: row[.traceReason]) else { throw EvaluationDatasetError.invalidCSV }
            let eventID = row[.evaluationEventID].isEmpty ? nil : try row.uuid(.evaluationEventID)
            var reply: EvaluationDataset.Example.TraceSource.Reply?
            if replyFields.contains(where: { !row[$0].isEmpty }) {
                guard let association = EvaluationDataset.Example.TraceSource.Reply.Association(rawValue: row[.replyAssociation])
                else { throw EvaluationDatasetError.invalidCSV }
                reply = .init(itemID: row[.replyItemID], association: association,
                              originalDigest: row[.replyOriginalDigest], reviewedDigest: row[.replyReviewedDigest])
            }
            traceSource = .init(traceID: row[.traceID], spanID: row[.spanID], reason: reason,
                                evaluationEventID: eventID, reply: reply)
        }
        return try .init(id: row.uuid(.id), label: row[.name], input: row[.input], original: row[.original],
                         expected: row[.expected], check: check, reviewed: reviewed, source: source, traceSource: traceSource)
    }

    private static let modelJudgeColumns = Array(Column.allCases.prefix(while: { $0 != .traceID }))
    private static let traceColumns = Array(Column.allCases.prefix(while: { $0 != .replyItemID }))

    private static func grader(_ row: Row) throws -> EvaluationGrader {
        try row.requireOnly([.id, .version, .name, .check, .provider, .model, .rubric])
        let check = EvalTextCheck(rawValue: row[.check])
        guard row[.check].isEmpty || check != nil else { throw EvaluationDatasetError.invalidCSV }
        let judge = [Column.provider, .model, .rubric].contains { !row[$0].isEmpty }
            ? EvaluationModelJudge(provider: row[.provider], model: row[.model], rubric: row[.rubric]) : nil
        return try .init(id: row.uuid(.id), version: row.number(.version), name: row[.name],
                         overrideCheck: check, modelJudge: judge)
    }

    private static func needsPrefix(_ text: String) -> Bool {
        if let byte = text.utf8.first, [9, 10, 13].contains(byte) { return true }
        let first = text.drop(while: \.isWhitespace).first
        return first.map { "=+-@＝＋－＠".contains($0) } ?? false
    }

    private static func quote(_ value: String) -> String {
        let text = value.hasPrefix("'") || needsPrefix(value) ? "'" + value : value
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static func unprotect(_ value: String) -> String {
        guard value.hasPrefix("'") else { return value }
        let rest = String(value.dropFirst())
        return rest.hasPrefix("'") || needsPrefix(rest) ? rest : value
    }
}

private enum CSVRecords {
    // Read bytes so a CRLF inside a quoted field survives unchanged.
    private enum FieldState { case start, unquoted, quoted, afterQuote }

    static func parse(_ data: Data) throws -> [[String]] {
        var bytes = data[...]
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
        var records: [[String]] = []
        var row: [String] = []
        var field: [UInt8] = []
        var state = FieldState.start
        var skipLF = false

        func closeField() throws {
            guard let text = String(bytes: field, encoding: .utf8) else { throw EvaluationDatasetError.invalidCSV }
            row.append(text)
            field.removeAll(keepingCapacity: true)
            state = .start
        }

        for byte in bytes {
            if skipLF {
                skipLF = false
                if byte == 10 { continue }
            }
            switch (state, byte) {
            case (.start, 34):
                state = .quoted
            case (.quoted, 34):
                state = .afterQuote
            case (.afterQuote, 34):
                field.append(byte)
                state = .quoted
            case (.quoted, _):
                field.append(byte)
            case (_, 44):
                try closeField()
            case (_, 13), (_, 10):
                try closeField()
                records.append(row)
                row.removeAll(keepingCapacity: true)
                skipLF = byte == 13
            case (.afterQuote, _), (_, 34):
                throw EvaluationDatasetError.invalidCSV
            case (.start, _), (.unquoted, _):
                field.append(byte)
                state = .unquoted
            }
        }
        guard state != .quoted else { throw EvaluationDatasetError.invalidCSV }
        if state != .start || !row.isEmpty {
            try closeField()
            records.append(row)
        }
        return records
    }
}
