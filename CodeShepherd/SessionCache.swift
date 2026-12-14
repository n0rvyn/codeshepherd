import Darwin
import Foundation
import Synchronization

actor SessionCache {
    struct Index: Codable {
        let sessions: [Session]
        let selected: String?
        let lastRefreshed: Date?
        var unread: Set<String>? = nil
        var favorites: Set<String>? = nil
        var closedSessions: Set<String>? = nil
        var lastCodexConnectionID: String? = nil
    }

    struct History: Codable {
        struct Item: Codable {
            static let noChanges = Data("[]".utf8)
            let id: String
            let thread: String
            let turn: String
            let item: String
            let kind: String
            let messagePhase: String?
            let clientMessageID: String?
            let evaluationSynthetic: Bool?
            let evaluationSourceParts: [SessionEvaluation.Source.Part]?
            let mixedMessageText: String?
            let title: String
            let detail: String?
            let command: String?
            let commandWorkingDirectory: String?
            let fileReadPaths: [String]?
            let commandOutput: String?
            let exitCode: Int?
            let reportedDuration: TimeInterval?
            let skillReadPaths: [String]?
            let diagnostics: ActivityDiagnostics?
            let toolServer: String?
            let started: Date?
            let finished: Date?
            let finishedWithTurn: Bool?
            let result: String?
            let changes: Data
            let delegation: AgentHandoff?

            init(_ activity: Activity) throws {
                id = activity.id
                thread = activity.thread
                turn = activity.turn
                item = activity.item
                kind = activity.kind
                messagePhase = activity.messagePhase
                clientMessageID = activity.clientMessageID
                evaluationSynthetic = activity.evaluationSynthetic
                evaluationSourceParts = activity.evaluationSourceParts
                mixedMessageText = activity.mixedMessageText
                title = activity.title
                detail = activity.detail
                command = activity.command
                commandWorkingDirectory = activity.commandWorkingDirectory
                fileReadPaths = activity.fileReadPaths
                commandOutput = activity.commandOutput
                exitCode = activity.exitCode
                reportedDuration = activity.reportedDuration
                skillReadPaths = activity.skillReadPaths
                diagnostics = activity.diagnostics
                toolServer = activity.toolServer
                started = activity.started
                finished = activity.finished
                finishedWithTurn = activity.finishedWithTurn
                result = activity.result
                delegation = activity.delegation
                changes = activity.changes.isEmpty ? Self.noChanges : try JSONSerialization.data(withJSONObject: activity.changes)
            }
        }

        struct ResolvedRequest: Codable {
            let message: Data
            let origin: SessionOrigin?
            let started: Date
            let finished: Date
            let resolvedByServer: Bool?
            let endedWithTurn: Bool?
            let expired: Bool?

            init?(_ request: HumanRequest) {
                guard let finished = request.finished,
                      let data = try? JSONSerialization.data(withJSONObject: [
                        "method": request.method, "params": request.data, "id": request.wireID
                      ]) else { return nil }
                self.finished = finished
                origin = request.origin
                resolvedByServer = request.resolvedByServer
                endedWithTurn = request.endedWithTurn
                expired = request.expired ? true : nil
                started = request.started
                message = data
            }

            func restore() throws -> HumanRequest? {
                guard let wire = try JSONSerialization.jsonObject(with: message) as? JSONObject,
                      var request = HumanRequest(message: wire, received: started, origin: origin) else { return nil }
                request.finished = finished
                request.resolvedByServer = resolvedByServer ?? false
                request.endedWithTurn = endedWithTurn
                request.expired = expired ?? false
                return request
            }
        }

        let activities: [Item]
        let turns: [TurnSpan]
        let requests: [ResolvedRequest]
        let diffs: [String: String]
        let usage: Data?
        let reviewTurns: Set<String>
        let version: Date?
        let complete: Bool
        let includesPrompts: Bool?
        var sessionIssue: SessionIssue? = nil
        var versionVerified: Bool? = nil

        var changeOrder: [String]? = nil
        var diffDates: [String: Date]? = nil

        var verifiedVersion: Date? { versionVerified == true ? version : nil }
    }

    static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "AgentTracter/Sessions", directoryHint: .isDirectory)
    }

    private let directory: URL
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return encoder
    }()
    private let decoder = JSONDecoder()
    private var insightCache: [String: (Date, [SessionInsightSignal])] = [:]

    private struct InsightHistory: Decodable {
        let activities: [SessionInsightSignal.ActivityFields]
        let turns: [TurnSpan]
        let requests: [History.ResolvedRequest]
    }

    init(directory: URL) { self.directory = directory }

    // The current goal can be edited or cleared. Recover only the original goal
    // recorded before the thread's first execution, when that execution was goal-triggered.
    static func openingGoal(in url: URL, thread: String) -> SessionEvaluation.OpeningGoal? {
        guard url.pathExtension == "jsonl",
              (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let file = fopen(url.path, "r") else { return nil }
        var line: UnsafeMutablePointer<CChar>?
        var capacity = 0
        defer { free(line); fclose(file) }
        func next() -> JSONObject? {
            let count = getline(&line, &capacity, file)
            guard count > 0, let line else { return nil }
            return (try? JSONSerialization.jsonObject(with: Data(bytes: line, count: count))) as? JSONObject
        }
        guard let header = next(), header.string("type") == "session_meta",
              let metadata = header.object("payload"),
              (metadata.string("session_id") ?? metadata.string("id")) == thread else { return nil }
        var objective: String?
        while let entry = next() {
            guard entry.string("type") == "event_msg", let event = entry.object("payload") else { continue }
            switch event.string("type") {
            case "thread_goal_updated":
                if objective == nil, let goal = event.object("goal"), goal.string("threadId") == thread,
                   let text = goal.string("objective"), !text.isEmpty { objective = text }
            case "user_message", "thread_goal_cleared":
                return nil
            case "task_started":
                guard let objective, let attribution = event.object("turn_attribution"),
                      attribution.string("turn_trigger") == "goal",
                      let turn = attribution.string("turn_id"), !turn.isEmpty else { return nil }
                return .init(objective, turn: turn)
            default:
                continue
            }
        }
        return nil
    }

    func index() throws -> Index? { try read(Index.self, from: directory.appending(path: "index.json")) }

    func chatShellCommands(for id: String) throws -> [SessionShellCommand] {
        try read([SessionShellCommand].self, from: file(for: id).appendingPathExtension("shell")) ?? []
    }

    func saveChatShellCommands(_ commands: [SessionShellCommand], for id: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try encoder.encode(commands).write(to: file(for: id).appendingPathExtension("shell"), options: .atomic)
    }

    func insightSignals(for id: String) throws -> [SessionInsightSignal] {
        let file = file(for: id)
        let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if let modified, let cached = insightCache[id], cached.0 == modified { return cached.1 }
        guard let history = try read(InsightHistory.self, from: file) else {
            insightCache.removeValue(forKey: id)
            return []
        }
        let requests = try history.requests.compactMap { try $0.restore().flatMap(SessionInsightSignal.request) }
        let activityDate = history.activities.lazy.compactMap { $0.finished ?? $0.started }.max()
        let turnDate = history.turns.lazy.compactMap { $0.finished ?? $0.started }.max()
        var signals = history.activities.flatMap(\.signals) + history.turns.compactMap(SessionInsightSignal.turn) + requests
        if let latest = [activityDate, turnDate].compactMap({ $0 }).max() {
            signals.append(.observation(thread: id, at: latest))
        }
        if let modified { insightCache[id] = (modified, signals) }
        return signals
    }

    func histories(_ ids: [String]) throws -> [String: History] {
        let decoded = Mutex(Array<Result<History?, Error>?>(repeating: nil, count: ids.count))
        let files = ids.map(file(for:))
        // Schedule independent files before decoding any large activity array in parallel.
        // Waiting here keeps the cache actor occupied until every read finishes.
        let group = DispatchGroup()
        for index in files.indices {
            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                let result = Result<History?, Error> {
                    do { return try Self.decodeHistory(Data(contentsOf: files[index])) }
                    catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
                }
                decoded.withLock { $0[index] = result }
            }
        }
        group.wait()
        var result: [String: History] = [:]
        try decoded.withLock { reads in
            for (id, read) in zip(ids, reads) {
                result[id] = try read?.get()
            }
        }
        return result
    }

    private static func decodeHistory(_ data: Data) throws -> History {
        // The regular decoder handles small files and reports errors for unreadable files.
        guard data.count >= 4 * 1024 * 1024,
              let ranges = activityRanges(in: data),
              let result = try? decodeHistory(data, activityRanges: ranges) else {
            return try JSONDecoder().decode(History.self, from: data)
        }
        return result
    }

    private static func decodeHistory(_ data: Data, activityRanges: [Range<Int>]) throws -> History {
        let decoded = Mutex(Array<Result<[History.Item], Error>?>(repeating: nil, count: activityRanges.count))
        DispatchQueue.concurrentPerform(iterations: activityRanges.count) { index in
            let result = Result {
                let bytes = activityRanges[index]
                var shard = Data(capacity: bytes.count + 2)
                shard.append(91)
                shard.append(data[bytes])
                shard.append(93)
                return try JSONDecoder().decode([History.Item].self, from: shard)
            }
            decoded.withLock { $0[index] = result }
        }
        let items = try decoded.withLock { reads in
            try reads.flatMap { read -> [History.Item] in
                guard let read, case let .success(items) = read, !items.isEmpty else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return items
            }
        }
        guard let first = activityRanges.first, let last = activityRanges.last else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var remainder = Data(data[..<first.lowerBound])
        remainder.append(data[last.upperBound...])
        let header = try JSONDecoder().decode(History.self, from: remainder)
        return History(activities: items, turns: header.turns, requests: header.requests, diffs: header.diffs,
                       usage: header.usage, reviewTurns: header.reviewTurns, version: header.version,
                       complete: header.complete, includesPrompts: header.includesPrompts,
                       sessionIssue: header.sessionIssue, versionVerified: header.versionVerified,
                       changeOrder: header.changeOrder, diffDates: header.diffDates)
    }

    // Split only at commas in the top-level activities array. The JSON decoder
    // validates every resulting array and the untouched fields in the original object.
    private static func activityRanges(in data: Data) -> [Range<Int>]? {
        data.withUnsafeBytes { raw -> [Range<Int>]? in
            let bytes = raw.bindMemory(to: UInt8.self)
            guard let base = bytes.baseAddress else { return nil }
            let key = Array("\"activities\"".utf8)
            let partitionSize = data.count / 4
            var index = 0
            var depth = 0
            var arrayStart: Int?
            var end: Int?
            var start = 0
            var ranges: [Range<Int>] = []
            func afterSpace(_ position: Int) -> Int {
                var i = position
                while i < bytes.count {
                    switch bytes[i] {
                    case 9, 10, 13, 32: i += 1
                    default: return i
                    }
                }
                return i
            }
            while index < bytes.count {
                switch bytes[index] {
                case 34:
                    let first = index
                    index += 1
                    while true {
                        guard index < bytes.count,
                              let next = memchr(base + index, 34, bytes.count - index) else { return nil }
                        let quote = base.distance(to: next.assumingMemoryBound(to: UInt8.self))
                        var boundary = quote
                        while boundary > first + 1, bytes[boundary - 1] == 92 { boundary -= 1 }
                        if (quote - boundary).isMultiple(of: 2) {
                            index = quote
                            break
                        }
                        index = quote + 1
                    }
                    let escaped = depth == 1 && memchr(base + first + 1, 92, index - first - 1) != nil
                    if depth == 1 {
                        let colon = afterSpace(index + 1)
                        if colon < bytes.count, bytes[colon] == 58 {
                            guard !escaped else { return nil }
                            if index + 1 - first == key.count, bytes[first...index].elementsEqual(key) {
                                let bracket = afterSpace(colon + 1)
                                guard arrayStart == nil, bracket < bytes.count, bytes[bracket] == 91 else { return nil }
                                arrayStart = bracket + 1
                                start = bracket + 1
                            }
                        }
                    }
                case 91, 123: depth += 1
                case 93, 125:
                    if bytes[index] == 93, depth == 2, arrayStart != nil, end == nil {
                        end = index
                        ranges.append(start..<index)
                    }
                    depth -= 1
                    guard depth >= 0 else { return nil }
                case 44:
                    if depth == 2, arrayStart != nil, end == nil, index - start >= partitionSize {
                        ranges.append(start..<index)
                        start = index + 1
                    }
                default: break
                }
                index += 1
            }
            guard depth == 0, end != nil, ranges.count > 1 else { return nil }
            return ranges
        }
    }

    func save(index: Index, histories: [String: History], removing removed: Set<String>) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        for (id, history) in histories {
            try encoder.encode(history).write(to: file(for: id), options: .atomic)
            insightCache.removeValue(forKey: id)
        }
        try encoder.encode(index).write(to: directory.appending(path: "index.json"), options: .atomic)
        for id in removed {
            let file = file(for: id)
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            insightCache.removeValue(forKey: id)
        }
    }

    private func read<T: Decodable>(_ type: T.Type, from file: URL) throws -> T? {
        do { return try decoder.decode(type, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    private func file(for id: String) -> URL {
        let key = Data(id.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
        return directory.appending(path: key + ".json")
    }
}
