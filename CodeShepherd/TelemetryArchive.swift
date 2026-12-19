import Foundation
import SQLite3

struct TelemetryRollup {
    let name: String
    let outcome: String
    let tokenType: String
    let values: Int64
    let sum: Double
    let meanSum: Double
    let meanCount: Double
}

struct TelemetryPage {
    let records: [TelemetryRecord]
    let next: Int64?
    let newest: Int64?
}

actor TelemetryArchive {
    struct Summary {
        let hasRecords: Bool
        let lastArchivedSignal: Date?
        let rollups: [TelemetryRollup]
    }

    static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "AgentTracter", directoryHint: .isDirectory)
    }

    private let directory: URL
    private var database: Database?
    private var searchIndexTask: Task<Void, Never>?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(directory: URL) { self.directory = directory }

    func load() throws -> Summary {
        let database = try open()
        try migrateLegacy(into: database)
        let (cursor, target) = try searchProgress(database)
        if cursor < target { scheduleSearchBackfill() }
        return try summary(database)
    }

    func append(_ records: [TelemetryRecord]) throws -> Summary {
        let database = try open()
        let (result, needsBackfill) = try database.transaction {
            let previous = try searchProgress(database)
            try withRecordInsertion(in: database) { insert in
                for record in records { try insert(record) }
            }
            if previous.cursor == previous.target {
                let current = try searchProgress(database)
                try indexSearchRange(from: current.cursor, through: current.target, in: database)
            }
            return (try summary(database), previous.cursor < previous.target)
        }
        if needsBackfill { scheduleSearchBackfill() }
        return result
    }

    func page(kind: TelemetryRecord.Kind?, query: String, before: Int64?, after: Int64?, size: Int,
              spanFilter: TelemetrySpanFilter? = nil) throws -> TelemetryPage {
        let database = try open()
        let search = query.lowercased()
        guard search.unicodeScalars.prefix(3).count == 3 else {
            return try readPage(in: database, kind: kind, search: search, before: before, after: after, size: size,
                                useIndex: false, spanFilter: spanFilter)
        }
        return try database.transaction(write: false) {
            let progress = try searchProgress(database)
            let useIndex = progress.cursor == progress.target
            if !useIndex { scheduleSearchBackfill() }
            return try readPage(in: database, kind: kind, search: search, before: before, after: after, size: size,
                                useIndex: useIndex, spanFilter: spanFilter)
        }
    }

    private func readPage(in database: Database, kind: TelemetryRecord.Kind?, search: String,
                          before: Int64?, after: Int64?, size: Int, useIndex: Bool,
                          spanFilter: TelemetrySpanFilter?) throws -> TelemetryPage {
        let source = useIndex ? "records_search CROSS JOIN records AS r ON r.sequence = records_search.rowid" : "records AS r"
        let order = useIndex ? "records_search.rowid" : "r.sequence"
        var conditions: [String] = []
        var values: [Database.Value] = []
        if let before { conditions.append("r.sequence < ?"); values.append(.integer(before)) }
        if let after { conditions.append("r.sequence > ?"); values.append(.integer(after)) }
        if let kind { conditions.append("r.kind = ?"); values.append(.text(kind.rawValue)) }
        if let spanFilter {
            conditions.append("r.kind = 'span' AND EXISTS (SELECT 1 FROM trace_entries AS t WHERE t.record_sequence = r.sequence AND t.span_identity IS NOT NULL)")
            // Filter the archived projection, including archives written before these filters existed.
            switch spanFilter {
            case .retrieval:
                conditions.append("json_extract(CAST(r.payload AS TEXT), '$.attributes.\"gen_ai.operation.name\"') = 'retrieval'")
            case .failed:
                conditions.append("""
                    (json_extract(CAST(r.payload AS TEXT), '$.trace.status') = 2 OR (
                        coalesce(json_extract(CAST(r.payload AS TEXT), '$.trace.status'), 0) != 1
                        AND json_extract(CAST(r.payload AS TEXT), '$.attributes."error.type"') != ''
                    ))
                    """)
            }
        }
        if useIndex {
            // JSON quoting preserves embedded NULs in the tokenizer and leaves literal search semantics to instr().
            conditions.append(Self.literalSearchMatch)
            values += [.text(search), .text(search)]
        }
        if !search.isEmpty {
            conditions.append("instr(r.search, ?) > 0")
            values.append(.text(search))
        }
        let filter = conditions.isEmpty ? "" : " WHERE " + conditions.joined(separator: " AND ")
        values.append(.integer(Int64(size + 1)))
        var rows: [(Int64, TelemetryRecord)] = []
        try database.query("SELECT r.sequence, r.payload FROM " + source + filter + " ORDER BY " + order + " DESC LIMIT ?",
                           values) { row in
            try Task.checkCancellation()
            rows.append((sqlite3_column_int64(row, 0), try decoder.decode(TelemetryRecord.self, from: Database.blob(row, 1))))
        }
        return TelemetryPage(records: rows.prefix(size).map(\.1), next: rows.count > size ? rows[size - 1].0 : nil,
                             newest: rows.first?.0)
    }

    func metrics(in scope: TelemetryTurnScope) throws -> [TelemetryRecord] {
        let sessions = scope.searchIDs
        let db = try open()
        let candidates = sessions.map { _ in "instr(search, ?) > 0" }.joined(separator: " OR ")
        var records: [TelemetryRecord] = []
        try db.query("SELECT payload FROM records WHERE kind = 'metric' AND (" + candidates + ")",
                     sessions.sorted().map { .text($0.lowercased()) }) { row in
            let record = try decoder.decode(TelemetryRecord.self, from: Database.blob(row, 0))
            if scope.matches(record) { records.append(record) }
        }
        return records
    }

    func containsTrace(_ id: String) throws -> Bool {
        var found = false
        try open().query("SELECT 1 FROM trace_entries WHERE trace_id = ? LIMIT 1", [.text(id)]) { _ in found = true }
        return found
    }

    func traceRecords(_ id: String) throws -> [TelemetryRecord] {
        let db = try open()
        var records: [TelemetryRecord] = []
        try db.query("""
            SELECT r.payload FROM trace_entries AS t JOIN records AS r ON r.sequence = t.record_sequence
            WHERE t.trace_id = ? ORDER BY t.started, t.record_sequence
            """, [.text(id)]) { row in
            records.append(try decoder.decode(TelemetryRecord.self, from: Database.blob(row, 0)))
        }
        return records
    }

    func traceTimeline(_ id: String) throws -> TraceTimeline {
        TraceTimeline(id: id, records: try traceRecords(id))
    }

    private static let literalSearchMatch = """
        records_search MATCH ('"' || replace(substr(json_quote(?), 2, length(json_quote(?)) - 2), '"', '""') || '"')
        """

    func traces(on turns: Set<TelemetryTurnScope>) throws -> [TelemetryRecord] {
        let database = try open()
        return try database.transaction(write: false) {
            let progress = try searchProgress(database)
            let ready = progress.cursor == progress.target
            if !ready { scheduleSearchBackfill() }
            var newest: [String: (Int64, TelemetryRecord)] = [:]
            for turn in turns {
                let search = turn.id.lowercased()
                let indexed = ready && search.unicodeScalars.prefix(3).count == 3
                let source = indexed
                    ? "records_search CROSS JOIN records AS r ON r.sequence = records_search.rowid"
                    : "records AS r"
                let extra = indexed ? " AND " + Self.literalSearchMatch : ""
                let parameters: [Database.Value] = indexed ? [.text(search), .text(search), .text(search)] : [.text(search)]
                try database.query("""
                    SELECT r.sequence, t.trace_id, r.payload FROM \(source)
                    JOIN trace_entries AS t ON t.record_sequence = r.sequence
                    WHERE r.kind = 'span' AND t.span_identity IS NOT NULL AND instr(r.search, ?) > 0\(extra)
                    """, parameters) { row in
                    try Task.checkCancellation()
                    let sequence = sqlite3_column_int64(row, 0)
                    let traceID = Database.text(row, 1)
                    guard (newest[traceID]?.0 ?? 0) < sequence else { return }
                    let record = try decoder.decode(TelemetryRecord.self, from: Database.blob(row, 2))
                    if turn.matches(record) { newest[traceID] = (sequence, record) }
                }
            }
            return newest.sorted { ($0.value.1.at, $0.key) > ($1.value.1.at, $1.key) }.map { $0.value.1 }
        }
    }

    func evaluationRecords(in interval: DateInterval? = nil) throws -> [TelemetryRecord] {
        let bounds = interval.map { interval in
            [Database.Value.number(interval.start.timeIntervalSinceReferenceDate),
             .number(interval.end.timeIntervalSinceReferenceDate)]
        }
        let byTime = bounds == nil ? "" : """
            WHERE json_extract(CAST(r.payload AS TEXT), '$.at') >= ?
              AND json_extract(CAST(r.payload AS TEXT), '$.at') < ?
            """
        var records: [TelemetryRecord] = []
        try open().query("""
            SELECT r.payload FROM evaluation_signals AS e JOIN records AS r ON r.sequence = e.record_sequence
            \(byTime)
            ORDER BY e.record_sequence DESC
            """, bounds ?? []) { row in
            try Task.checkCancellation()
            records.append(try decoder.decode(TelemetryRecord.self, from: Database.blob(row, 0)))
        }
        return records
    }

    func evaluationTarget(for record: TelemetryRecord) throws -> EvaluationTarget {
        try EvaluationTarget.resolve(record, hasSpan: containsSpan(_:),
                                     spansForResponse: completionSpans(_:),
                                     responsesForSpan: completionResponses(for:))
    }

    func traceCandidates(matching criteria: TraceCandidateCriteria) throws -> [TraceCandidate] {
        let db = try open()
        return try db.transaction(write: false) {
            var spans: [TelemetryRecord] = []
            try db.query("""
                SELECT r.payload
                FROM records AS r JOIN trace_entries AS t ON t.record_sequence = r.sequence
                WHERE r.kind = 'span' AND t.span_identity IS NOT NULL AND t.started >= ? AND t.started < ?
                ORDER BY r.sequence ASC
                """, [.number(criteria.interval.start.timeIntervalSinceReferenceDate),
                      .number(criteria.interval.end.timeIntervalSinceReferenceDate)]) { row in
                try Task.checkCancellation()
                spans.append(try decoder.decode(TelemetryRecord.self, from: Database.blob(row, 0)))
            }
            let scores = criteria.scores.isEmpty ? [] : try evaluationRecords(in: criteria.interval)
            return try TraceCandidate.collect(spans: spans, scores: scores, criteria: criteria,
                                              resolve: evaluationTarget(for:))
        }
    }

    func verifiedSpan(for evidence: TraceCandidate.Evidence) throws -> TelemetryRecord? {
        let db = try open()
        return try db.transaction(write: false) { try verifiedSpan(for: evidence, in: db) }
    }

    private func verifiedSpan(for evidence: TraceCandidate.Evidence, in db: Database) throws -> TelemetryRecord? {
        let span = try traceSpan(evidence.focus, in: db)
        let matched = try evidence.matchesCurrent(span: span, score: {
            var score: TelemetryRecord?
            try db.query("""
                SELECT r.payload FROM records AS r JOIN evaluation_signals AS e ON e.record_sequence = r.sequence
                WHERE r.id = ?
                """, [.text(evidence.record.id.uuidString)]) { row in
                score = try decoder.decode(TelemetryRecord.self, from: Database.blob(row, 0))
            }
            return score
        }, resolve: evaluationTarget(for:))
        return matched ? span : nil
    }

    func exactTraceOutput(for evidence: TraceCandidate.Evidence) throws -> (TelemetryRecord, String)? {
        guard evidence.focus.spanID != nil else { return nil }
        let db = try open()
        return try db.transaction(write: false) {
            guard let span = try verifiedSpan(for: evidence, in: db) else {
                throw EvaluationDatasetError.traceEvidenceUnavailable
            }
            let reported = try traceItemClaims(evidence.focus, in: db).filter { $0.traceOutputLink != nil }
            let completions = try completionResponses(for: evidence.focus)
            return TraceOutputLink.exactItem(in: reported, for: span, completions: completions).map { (span, $0) }
        }
    }

    func traceActivity(for focus: TraceFocus) throws -> TraceActivityLink.Target? {
        let db = try open()
        return try db.transaction(write: false) {
            let claims = try traceItemClaims(focus, in: db)
            guard !claims.isEmpty, let span = try traceSpan(focus, in: db) else { return nil }
            return try TraceActivityLink.target(for: span, claims: claims, completions: completionResponses(for: focus))
        }
    }

    private func traceSpan(_ focus: TraceFocus, in db: Database) throws -> TelemetryRecord? {
        guard let spanID = focus.spanID else { return nil }
        var span: TelemetryRecord?
        try db.query("""
            SELECT r.payload FROM trace_entries AS t JOIN records AS r ON r.sequence = t.record_sequence
            WHERE t.trace_id = ? AND t.span_identity = ?
            """, [.text(focus.traceID), .text(spanID)]) { row in
            span = try decoder.decode(TelemetryRecord.self, from: Database.blob(row, 0))
        }
        return span
    }

    private func traceItemClaims(_ focus: TraceFocus, in db: Database) throws -> [TelemetryRecord] {
        guard let spanID = focus.spanID else { return [] }
        var records: [TelemetryRecord] = []
        try db.query("""
            SELECT r.payload FROM trace_output_records AS t JOIN records AS r ON r.sequence = t.record_sequence
            WHERE t.trace_id = ? AND t.span_id = ?
            """, [.text(focus.traceID), .text(spanID)]) { row in
            records.append(try decoder.decode(TelemetryRecord.self, from: Database.blob(row, 0)))
        }
        return records
    }

    private func containsSpan(_ focus: TraceFocus) throws -> Bool {
        guard let spanID = focus.spanID else { return false }
        var found = false
        try open().query("""
            SELECT 1 FROM trace_entries WHERE trace_id = ? AND span_identity = ?
            """, [.text(focus.traceID), .text(spanID)]) { row in
            found = true
        }
        return found
    }

    private func completionSpans(_ responseID: String) throws -> Set<TraceFocus> {
        var matches: Set<TraceFocus> = []
        try open().query("SELECT trace_id, span_id FROM completion_spans WHERE response_id = ?", [.text(responseID)]) { row in
            matches.insert(TraceFocus(traceID: Database.text(row, 0), spanID: Database.text(row, 1)))
        }
        return matches
    }

    private func completionResponses(for focus: TraceFocus) throws -> Set<String> {
        guard let spanID = focus.spanID else { return [] }
        var responses: Set<String> = []
        try open().query("SELECT response_id FROM completion_spans WHERE trace_id = ? AND span_id = ?",
                         [.text(focus.traceID), .text(spanID)]) { row in
            responses.insert(Database.text(row, 0))
        }
        return responses
    }

    func exchangeParticipants(_ exchange: TraceExchange) throws -> [TelemetryRecord] {
        var participants: [TelemetryRecord] = []
        try open().query("""
            SELECT r.payload FROM trace_exchanges AS x JOIN records AS r ON r.sequence = x.record_sequence
            WHERE x.exchange_id = ? AND x.protocol = ?
            """, [.text(exchange.id.uuidString), .text(exchange.transport.rawValue)]) { row in
            participants.append(try decoder.decode(TelemetryRecord.self, from: Database.blob(row, 0)))
        }
        return participants
    }

    func finOpsUsage() throws -> [FinOpsUsage] {
        let db = try open()
        var records: [TelemetryRecord] = []
        let prefix = FinOpsUsage.metric + "\n"
        try db.query("SELECT payload FROM records WHERE kind = 'metric' AND substr(search, 1, length(?)) = ?",
                     [.text(prefix), .text(prefix)]) { row in
            try Task.checkCancellation()
            records.append(try decoder.decode(TelemetryRecord.self, from: Database.blob(row, 0)))
        }
        return FinOpsUsage.windows(records)
    }

    func inferenceTokenUsage() throws -> InferenceTokenUsage {
        let names = InferenceTokenUsage.Category.allCases.map(\.rawValue)
        let parameters = names.map { _ in "?" }.joined(separator: ",")
        var records: [TelemetryRecord] = []
        try open().query("""
            SELECT payload FROM records WHERE kind = 'metric'
              AND substr(search, 1, instr(search, char(10)) - 1) IN (\(parameters))
            """, names.map(Database.Value.text)) { row in
            try Task.checkCancellation()
            records.append(try decoder.decode(TelemetryRecord.self, from: Database.blob(row, 0)))
        }
        return InferenceTokenUsage(records: records)
    }

    func latencyReport(_ metric: LatencyMetric) throws -> LatencyReport {
        let database = try open()
        return try database.transaction(write: false) {
            let progress = try searchProgress(database)
            let indexed = progress.cursor == progress.target
            if !indexed { scheduleSearchBackfill() }
            let source = indexed ? "records_search CROSS JOIN records AS r ON r.sequence = records_search.rowid" : "records AS r"
            let matches = indexed ? "AND records_search MATCH ?" : ""
            let prefix = metric.rawValue + "\n"
            var parameters: [Database.Value] = [.text(prefix), .text(prefix)]
            if indexed { parameters.append(.text("\"\(metric.rawValue)\"")) }
            var samples: [TelemetryRecord] = []
            try database.query("""
                SELECT r.payload FROM \(source)
                WHERE r.kind = 'metric' AND substr(r.search, 1, length(?)) = ? \(matches)
                """, parameters) { row in
                try Task.checkCancellation()
                let record = try decoder.decode(TelemetryRecord.self, from: Database.blob(row, 0))
                if record.name == metric.rawValue, record.histogram != nil { samples.append(record) }
            }
            return LatencyReport(metric: metric, records: samples)
        }
    }

    private func summary(_ database: Database) throws -> Summary {
        var hasRecords = false
        var lastArchivedSignal: Date?
        try database.query("SELECT payload FROM records ORDER BY sequence DESC LIMIT 1") { row in
            hasRecords = true
            lastArchivedSignal = (try? decoder.decode(TelemetryRecord.self, from: Database.blob(row, 0)))?.at
        }
        var rollups: [TelemetryRollup] = []
        try database.query("SELECT name, outcome, token_type, value_count, total, mean_sum, mean_count FROM metric_rollups") { row in
            rollups.append(TelemetryRollup(name: Database.text(row, 0), outcome: Database.text(row, 1),
                                          tokenType: Database.text(row, 2), values: sqlite3_column_int64(row, 3),
                                          sum: sqlite3_column_double(row, 4), meanSum: sqlite3_column_double(row, 5),
                                          meanCount: sqlite3_column_double(row, 6)))
        }
        return Summary(hasRecords: hasRecords, lastArchivedSignal: lastArchivedSignal, rollups: rollups)
    }

    private func withRecordInsertion(in database: Database, _ work: ((TelemetryRecord) throws -> Void) throws -> Void) throws {
        let sql = "INSERT INTO records(id, kind, search, payload) VALUES (?, ?, ?, ?) ON CONFLICT(id) DO NOTHING"
        try database.withPreparedStatement(sql) { statement in
            // Event-only batches never need to compile the metric rollup triggers.
            var metricStatement: OpaquePointer?
            defer { sqlite3_finalize(metricStatement) }
            try work {
                try self.insert($0, into: database, recordStatement: statement, metricStatement: &metricStatement)
            }
        }
    }

    private func insert(_ record: TelemetryRecord, into database: Database,
                        recordStatement: OpaquePointer, metricStatement: inout OpaquePointer?) throws {
        let id = record.id.uuidString
        let search = ([record.name, record.session ?? ""] + record.attributes.values).joined(separator: "\n").lowercased()
        let inserted = try database.write(recordStatement, [
            .text(id), .text(record.kind.rawValue), .text(search), .blob(try encoder.encode(record))
        ])
        guard inserted > 0 else { return }
        if let trace = record.trace {
            try database.query("""
                INSERT INTO trace_entries(record_sequence, trace_id, span_identity, started)
                VALUES (last_insert_rowid(), ?, ?, ?) ON CONFLICT(trace_id, span_identity) DO NOTHING
                """, [.text(trace.traceID),
                      (record.kind == .span ? trace.spanID : nil).map(Database.Value.text) ?? .null,
                      .number(record.at.timeIntervalSinceReferenceDate)])
            if record.kind == .span, let spanID = trace.spanID, let responseID = record.completionID {
                try database.query("INSERT OR IGNORE INTO completion_spans VALUES (?, ?, ?)",
                                   [.text(responseID), .text(trace.traceID), .text(spanID)])
            }
            if record.kind == .span, let spanID = trace.spanID,
               record.traceOutputLink != nil || record.traceActivityLink != nil {
                try database.query("""
                    INSERT INTO trace_output_records VALUES (?, ?, (SELECT sequence FROM records WHERE id = ?))
                    """, [.text(trace.traceID), .text(spanID), .text(id)])
            }
            if record.kind == .span, let spanID = trace.spanID, let exchange = record.exchange {
                try database.query("""
                    INSERT OR IGNORE INTO trace_exchanges VALUES (?, ?, ?, ?, ?, (SELECT sequence FROM records WHERE id = ?))
                    """, [.text(exchange.id.uuidString), .text(exchange.transport.rawValue), .text(exchange.side.rawValue),
                          .text(trace.traceID), .text(spanID), .text(id)])
            }
        }
        if record.kind == .event, record.evaluation != nil {
            try database.query("INSERT INTO evaluation_signals VALUES ((SELECT sequence FROM records WHERE id = ?))", [.text(id)])
        }
        guard record.kind == .metric else { return }
        let key = record.cumulative == true ? "series:" + record.seriesKey : "sample:" + id
        let outcome = (record.attributes["success"] ?? record.attributes["status"] ?? record.attributes["result"] ?? "").lowercased()
        let counted = record.count != nil && record.sum != nil
        let statement = try metricStatement ?? database.prepare("""
            INSERT INTO metric_heads(key, date, name, outcome, token_type, value_count, total, mean_sum, mean_count)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET date = excluded.date, value_count = excluded.value_count,
                total = excluded.total, mean_sum = excluded.mean_sum, mean_count = excluded.mean_count
            WHERE excluded.date >= metric_heads.date
            """)
        metricStatement = statement
        _ = try database.write(statement, [
            .text(key), .number(record.at.timeIntervalSinceReferenceDate), .text(record.name), .text(outcome),
            .text(record.attributes["token_type"] ?? ""), .integer(record.sum == nil ? 0 : 1),
            .number(record.sum ?? 0), .number(counted ? record.sum ?? 0 : 0), .number(counted ? record.count ?? 0 : 0)
        ])
    }

    private func migrateLegacy(into database: Database) throws {
        let legacy = directory.appending(path: "telemetry.jsonl")
        guard FileManager.default.fileExists(atPath: legacy.path) else { return }
        let input = try FileHandle(forReadingFrom: legacy)
        defer { try? input.close() }
        let end = try input.seekToEnd()
        try database.transaction {
            var offset: UInt64 = 0
            try database.query("SELECT offset FROM legacy_import WHERE id = 1") { offset = UInt64(sqlite3_column_int64($0, 0)) }
            if offset > end { offset = 0 }
            guard offset < end else { return }
            try input.seek(toOffset: offset)
            var position = offset
            var pending = Data()
            try withRecordInsertion(in: database) { insert in
                while position < end, let data = try input.read(upToCount: Int(min(64 * 1024, end - position))), !data.isEmpty {
                    position += UInt64(data.count)
                    pending.append(data)
                    while let newline = pending.firstIndex(of: 10) {
                        let line = pending[..<newline]
                        if let record = try? decoder.decode(TelemetryRecord.self, from: line) { try insert(record) }
                        offset += UInt64(line.count + 1)
                        pending = pending[pending.index(after: newline)...]
                    }
                }
                if !pending.isEmpty, let record = try? decoder.decode(TelemetryRecord.self, from: pending) {
                    try insert(record)
                    offset += UInt64(pending.count)
                }
            }
            try database.query("INSERT INTO legacy_import(id, offset) VALUES(1, ?) ON CONFLICT(id) DO UPDATE SET offset=excluded.offset",
                               [.integer(Int64(offset))])
        }
    }

    private func prepareSearchIndex(_ database: Database) throws {
        try database.execute("""
                CREATE VIEW IF NOT EXISTS telemetry_search_documents AS
                    SELECT sequence, json_quote(search) AS search FROM records;
                CREATE VIRTUAL TABLE IF NOT EXISTS records_search USING fts5(
                    search, content='telemetry_search_documents', content_rowid='sequence',
                    tokenize='trigram case_sensitive 1', columnsize=0);
                CREATE TABLE IF NOT EXISTS records_search_progress (
                    id INTEGER PRIMARY KEY CHECK (id = 1), cursor INTEGER NOT NULL);
                INSERT OR IGNORE INTO records_search_progress VALUES (1, 0);
                """)
    }

    private func searchProgress(_ database: Database) throws -> (cursor: Int64, target: Int64) {
        var progress: (Int64, Int64) = (0, 0)
        try database.query("""
            SELECT cursor, (SELECT COALESCE(MAX(sequence), 0) FROM records) FROM records_search_progress WHERE id = 1
            """) { progress = (sqlite3_column_int64($0, 0), sqlite3_column_int64($0, 1)) }
        return progress
    }

    private func indexSearchRange(from cursor: Int64, through end: Int64, in database: Database) throws {
        guard cursor < end else { return }
        try database.query("""
            INSERT INTO records_search(rowid, search)
            SELECT sequence, search FROM telemetry_search_documents WHERE sequence > ? AND sequence <= ?
            """, [.integer(cursor), .integer(end)])
        try database.query("UPDATE records_search_progress SET cursor = ? WHERE id = 1", [.integer(end)])
    }

    private func scheduleSearchBackfill() {
        guard searchIndexTask == nil else { return }
        searchIndexTask = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled, await self?.backfillSearchBatch() == true {
                await Task.yield()
            }
        }
    }

    private func backfillSearchBatch() -> Bool {
        guard let database else { return false }
        do {
            let done = try database.transaction {
                let (cursor, target) = try searchProgress(database)
                guard cursor < target else { return true }
                var end = target
                try database.query("""
                    SELECT MAX(sequence) FROM (
                        SELECT sequence FROM records WHERE sequence > ? AND sequence <= ? ORDER BY sequence LIMIT 2048
                    )
                    """, [.integer(cursor), .integer(target)]) {
                    if sqlite3_column_type($0, 0) != SQLITE_NULL { end = sqlite3_column_int64($0, 0) }
                }
                try indexSearchRange(from: cursor, through: end, in: database)
                return end == target
            }
            if !done { return true }
        } catch {
            // The archive remains searchable during backfill. The persisted cursor resumes on the next open.
        }
        searchIndexTask = nil
        return false
    }

    private func open() throws -> Database {
        if let database { return database }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let database = try Database(url: directory.appending(path: "telemetry.sqlite3"))
        try database.execute("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE IF NOT EXISTS records (
                sequence INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE, kind TEXT NOT NULL,
                search TEXT NOT NULL, payload BLOB NOT NULL);
            CREATE INDEX IF NOT EXISTS records_kind ON records(kind, sequence DESC);
            CREATE TABLE IF NOT EXISTS trace_entries (
                record_sequence INTEGER PRIMARY KEY REFERENCES records(sequence),
                trace_id TEXT NOT NULL, span_identity TEXT, started REAL NOT NULL,
                UNIQUE(trace_id, span_identity));
            CREATE INDEX IF NOT EXISTS trace_entries_timeline ON trace_entries(trace_id, started, record_sequence);
            CREATE TABLE IF NOT EXISTS evaluation_signals (record_sequence INTEGER PRIMARY KEY REFERENCES records(sequence));
            CREATE TABLE IF NOT EXISTS trace_exchanges (
                exchange_id TEXT NOT NULL, protocol TEXT NOT NULL, side TEXT NOT NULL,
                trace_id TEXT NOT NULL, span_id TEXT NOT NULL, record_sequence INTEGER NOT NULL REFERENCES records(sequence),
                PRIMARY KEY(exchange_id, protocol, side, trace_id, span_id)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS completion_spans (
                response_id TEXT NOT NULL, trace_id TEXT NOT NULL, span_id TEXT NOT NULL,
                PRIMARY KEY(response_id, trace_id, span_id)) WITHOUT ROWID;
            CREATE INDEX IF NOT EXISTS completion_spans_span ON completion_spans(trace_id, span_id);
            CREATE TABLE IF NOT EXISTS trace_output_records (
                trace_id TEXT NOT NULL, span_id TEXT NOT NULL,
                record_sequence INTEGER NOT NULL REFERENCES records(sequence),
                PRIMARY KEY(trace_id, span_id, record_sequence)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS legacy_import (id INTEGER PRIMARY KEY, offset INTEGER NOT NULL);
            CREATE TABLE IF NOT EXISTS metric_heads (
                key TEXT PRIMARY KEY, date REAL NOT NULL, name TEXT NOT NULL, outcome TEXT NOT NULL,
                token_type TEXT NOT NULL, value_count INTEGER NOT NULL, total REAL NOT NULL,
                mean_sum REAL NOT NULL, mean_count REAL NOT NULL);
            CREATE TABLE IF NOT EXISTS metric_rollups (
                name TEXT, outcome TEXT, token_type TEXT, value_count INTEGER NOT NULL, total REAL NOT NULL,
                mean_sum REAL NOT NULL, mean_count REAL NOT NULL, PRIMARY KEY(name, outcome, token_type));
            CREATE TRIGGER IF NOT EXISTS metric_added AFTER INSERT ON metric_heads BEGIN
                INSERT INTO metric_rollups VALUES (NEW.name, NEW.outcome, NEW.token_type,
                    NEW.value_count, NEW.total, NEW.mean_sum, NEW.mean_count)
                ON CONFLICT(name, outcome, token_type) DO UPDATE SET
                    value_count = value_count + excluded.value_count, total = total + excluded.total,
                    mean_sum = mean_sum + excluded.mean_sum, mean_count = mean_count + excluded.mean_count;
            END;
            CREATE TRIGGER IF NOT EXISTS metric_replaced AFTER UPDATE ON metric_heads BEGIN
                UPDATE metric_rollups SET value_count = value_count + NEW.value_count - OLD.value_count,
                    total = total + NEW.total - OLD.total, mean_sum = mean_sum + NEW.mean_sum - OLD.mean_sum,
                    mean_count = mean_count + NEW.mean_count - OLD.mean_count
                WHERE name = NEW.name AND outcome = NEW.outcome AND token_type = NEW.token_type;
            END;
            """)
        try prepareSearchIndex(database)
        self.database = database
        return database
    }
}

final class Database {
    enum Value {
        case integer(Int64), number(Double), text(String), blob(Data), null
    }

    private let handle: OpaquePointer
    private let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL) throws {
        var connection: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard result == SQLITE_OK, let connection else {
            let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite open failed"
            if let connection { sqlite3_close(connection) }
            throw failure(message)
        }
        handle = connection
        sqlite3_busy_timeout(handle, 5_000)
    }

    deinit { sqlite3_close(handle) }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw error }
    }

    @discardableResult
    func transaction<Result>(write: Bool = true, _ work: () throws -> Result) throws -> Result {
        try execute(write ? "BEGIN IMMEDIATE" : "BEGIN")
        do {
            let result = try work()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    @discardableResult
    func query(_ sql: String, _ values: [Value] = [], each: (OpaquePointer) throws -> Void = { _ in }) throws -> Int32 {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        return try run(statement, values, each: each)
    }

    fileprivate func withPreparedStatement(_ sql: String, _ work: (OpaquePointer) throws -> Void) throws {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try work(statement)
    }

    fileprivate func write(_ statement: OpaquePointer, _ values: [Value]) throws -> Int32 {
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        return try run(statement, values, each: { _ in })
    }

    fileprivate func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw error }
        return statement
    }

    private func run(_ statement: OpaquePointer, _ values: [Value], each: (OpaquePointer) throws -> Void) throws -> Int32 {
        for (index, value) in values.enumerated() {
            let i = Int32(index + 1)
            let result: Int32
            switch value {
            case .null: result = sqlite3_bind_null(statement, i)
            case .integer(let value): result = sqlite3_bind_int64(statement, i, value)
            case .number(let value): result = sqlite3_bind_double(statement, i, value)
            case .text(let value): result = sqlite3_bind_text(statement, i, value, Int32(value.utf8.count), copy)
            case .blob(let value):
                result = value.withUnsafeBytes { sqlite3_bind_blob(statement, i, $0.baseAddress, Int32($0.count), copy) }
            }
            guard result == SQLITE_OK else { throw error }
        }
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            try each(statement)
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw error }
        return sqlite3_changes(handle)
    }

    static func text(_ row: OpaquePointer, _ index: Int32) -> String {
        sqlite3_column_text(row, index).map { String(cString: $0) } ?? ""
    }

    static func blob(_ row: OpaquePointer, _ index: Int32) -> Data {
        guard let bytes = sqlite3_column_blob(row, index) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, index)))
    }

    private var error: NSError { failure(String(cString: sqlite3_errmsg(handle))) }
}

private func failure(_ message: String) -> NSError {
    NSError(domain: "CodeShepherd.TelemetryArchive", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}
