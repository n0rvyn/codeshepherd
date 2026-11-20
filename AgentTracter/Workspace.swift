import Foundation
import SwiftUI

struct Session: Identifiable, Codable, Equatable {
    let id: String
    var title: String
    var cwd: String
    var parent: String?
    var alias: String?
    var status: String
    var flags: [String]
    var updated: Date?
    var conversationID: String?

    init?(_ data: JSONObject) {
        guard let id = data.string("id") else { return nil }
        self.id = id
        title = [data.string("name"), data.string("preview")].compactMap { $0 }.first { !$0.isEmpty } ?? "Untitled session"
        cwd = data.string("cwd") ?? ""
        alias = data.string("agentNickname") ?? data.string("agentRole")
        let spawn = data.object("source")?.object("subAgent")?.object("thread_spawn")
        parent = data.string("parentThreadId") ?? spawn?.string("parent_thread_id") ?? spawn?.string("parentThreadId")
        status = data.object("status")?.string("type") ?? "notLoaded"
        flags = data.object("status")?["activeFlags"] as? [String] ?? []
        updated = data.number("updatedAt").map { Date(timeIntervalSince1970: $0) }
        conversationID = data.string("sessionId")
    }

    init(id: String, title: String, cwd: String, parent: String? = nil, alias: String? = nil, status: String = "notLoaded") {
        self.id = id
        self.title = title
        self.cwd = cwd
        self.parent = parent
        self.alias = alias
        self.status = status
        flags = []
    }

    var titleForLane: String { alias ?? (parent == nil ? "Main agent" : title) }
}

struct Activity: Identifiable {
    let id: String
    let thread: String
    let turn: String
    let item: String
    let kind: String
    let messagePhase: String?
    let title: String
    let detail: String?
    let command: String?
    let commandOutput: String?
    let started: Date?
    var finished: Date?
    let result: String?
    let changes: [JSONObject]
    fileprivate(set) var delegation: AgentHandoff?
    var failed: Bool { ["failed", "declined", "errored", "interrupted"].contains(result ?? "") }

    init?(item value: JSONObject, thread: String, turn: String, started: Date?, finished: Date?) {
        guard let item = value.string("id"), let kind = value.string("type"),
              kind != "reasoning" else { return nil }
        id = thread + "/" + turn + "/" + item
        self.thread = thread
        self.turn = turn
        self.item = item
        self.kind = kind
        messagePhase = kind == "agentMessage" ? value.string("phase") : nil
        self.started = started
        self.finished = finished
        result = value.string("status")
        changes = value.objects("changes")
        delegation = AgentHandoff(value, thread: thread)
        command = kind == "commandExecution" ? value.string("command") : nil
        commandOutput = kind == "commandExecution" ? value.string("aggregatedOutput") : nil
        let arguments = value.object("arguments")
        switch kind {
        case "commandExecution":
            let action = value.objects("commandActions").first
            switch action?.string("type") {
            case "read": title = "Read " + (action?.string("name") ?? "file")
            case "search": title = "Search files"
            case "listFiles": title = "List files"
            default: title = value.string("command") ?? "Run command"
            }
            detail = nil
        case "userMessage":
            title = "Your message"
            detail = value.objects("content").compactMap { content in
                if content.string("type") == "text" { return content.string("text") }
                return content.string("name") ?? "Attachment"
            }.joined(separator: "\n\n")
        case "fileChange":
            title = changes.count == 1 ? "Edit " + URL(fileURLWithPath: changes.first?.string("path") ?? "file").lastPathComponent : "Edit files"
            detail = nil
        case "mcpToolCall", "dynamicToolCall":
            title = value.string("tool") ?? "Call tool"
            detail = [value.string("server"), arguments?.formattedJSON, value.object("result")?.formattedJSON,
                      value.object("error")?.formattedJSON].compactMap { $0 }.joined(separator: "\n\n")
        case "collabAgentToolCall", "collabToolCall":
            title = delegation?.tool.title ?? "Coordinate agents"
            detail = value.string("prompt")
        case "subAgentActivity":
            title = delegation?.tool.title ?? "Subagent activity"
            detail = value.string("agentPath")
        case "plan":
            title = "Plan"
            detail = value.string("text")
        case "agentMessage":
            title = "Agent response"
            detail = value.string("text")
        case "webSearch":
            title = "Search the web"
            detail = value.string("query") ?? value.object("action")?.formattedJSON
        case "enteredReviewMode", "exitedReviewMode":
            title = kind == "enteredReviewMode" ? "Start review" : "Review findings"
            detail = value.string("review")
        case "imageView":
            title = "View image"
            detail = value.string("path")
        case "contextCompaction":
            title = "Compact context"
            detail = nil
        default:
            title = kind.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).capitalized
            detail = nil
        }
    }

    var isRunning: Bool { kind != "userMessage" && finished == nil && ["inProgress", "running", nil].contains(result) }
}

struct TurnSpan: Identifiable, Codable, Equatable {
    let id: String
    let thread: String
    let started: Date?
    let finished: Date?
    let status: String
}

struct HumanRequest: Identifiable {
    let id: String
    let receipt = UUID()
    let wireID: Any
    let method: String
    let thread: String
    let turn: String?
    let item: String?
    let data: JSONObject
    let started: Date
    var finished: Date?

    init?(message: JSONObject, received: Date = .now) {
        guard let method = message.string("method"), let data = message.object("params"),
              let thread = data.string("threadId"), let wireID = message["id"],
              Self.methods.contains(method) else { return nil }
        self.id = [Self.key(wireID), thread, data.string("turnId") ?? "",
                   data.string("itemId") ?? ""].joined(separator: "/")
        self.wireID = wireID
        self.method = method
        self.thread = thread
        turn = data.string("turnId")
        item = data.string("itemId")
        self.data = data
        started = dateFromMilliseconds(data.number("startedAtMs")) ?? received
    }

    static let methods: Set<String> = [
        "item/commandExecution/requestApproval", "item/fileChange/requestApproval",
        "item/permissions/requestApproval", "item/tool/requestUserInput", "mcpServer/elicitation/request"
    ]

    static func key(_ id: Any) -> String {
        if let text = id as? String { return "string:" + text }
        return "number:" + String(describing: id)
    }

    var host: String? { data.object("networkApprovalContext")?.string("host") }
    var questions: [JSONObject] { data.objects("questions") }
    var details: String? {
        if let command = data.string("command") { return command }
        if let grant = data.string("grantRoot") { return grant }
        if let permissions = data.object("permissions") { return permissions.formattedJSON }
        return nil
    }
    var title: String {
        if host != nil { return "Network access" }
        switch method {
        case "item/commandExecution/requestApproval": return "Run command"
        case "item/fileChange/requestApproval": return "Change files"
        case "item/permissions/requestApproval": return "Grant access"
        case "mcpServer/elicitation/request": return data.string("serverName") ?? "MCP request"
        default: return questions.first?.string("header") ?? "Answer a question"
        }
    }
    var waitLabel: String { questions.isEmpty ? "Awaiting approval" : "Awaiting answer" }
    var approvalDecisions: [String] {
        (data["availableDecisions"] as? [Any])?.compactMap { $0 as? String } ?? ["accept", "decline"]
    }

    func decision(accept: Bool) -> JSONObject {
        switch method {
        case "item/permissions/requestApproval":
            return ["permissions": accept ? (data.object("permissions") ?? [:]) : [:], "scope": "turn"]
        case "mcpServer/elicitation/request":
            return ["action": accept ? "accept" : "decline", "content": NSNull()]
        default: return ["decision": accept ? "accept" : "decline"]
        }
    }

    func response(answers: [String: String]) -> JSONObject {
        ["answers": answers.mapValues { ["answers": [$0]] }]
    }
}

struct ProjectInventory {
    struct Entry: Identifiable {
        let title: String
        let status: String?
        let detail: String?
        var id: String { [title, status, detail].compactMap { $0 }.joined(separator: "|") }
    }

    var entries: [Entry] = []
    var issues: [String] = []

    init(category: String, result: JSONObject) {
        let records = result.objects("data")
        if category == "Skills" {
            entries = records.flatMap { $0.objects("skills") }.compactMap { item in
                guard let name = item.string("name") else { return nil }
                return Entry(title: item.object("interface")?.string("displayName") ?? name,
                             status: item["enabled"] as? Bool == true ? "Enabled" : "Disabled",
                             detail: item.string("shortDescription") ?? item.string("description"))
            }
        } else if category == "Hooks" {
            entries = records.flatMap { $0.objects("hooks") }.compactMap { item in
                guard let label = item.string("eventName") else { return nil }
                return Entry(title: label, status: item.string("trustStatus"),
                             detail: item.string("statusMessage") ?? item.string("sourcePath"))
            }
        } else {
            entries = records.compactMap { item in
                guard let name = item.string("name") else { return nil }
                let status = [item.string("runtimeStatus") ?? item.object("runtimeStatus")?.string("type"), item.string("authStatus")].compactMap { $0 }.joined(separator: " · ")
                let count = item.object("tools")?.count ?? 0
                return Entry(title: item.object("serverInfo")?.string("title") ?? name,
                             status: status, detail: item.string("toolsError") ?? "\(count) tools")
            }
        }
        issues = records.flatMap { $0.objects("errors") + $0.objects("warnings") }.compactMap { $0.string("message") }
    }

    init(error: String) { issues = [error] }
}

@MainActor
final class Workspace: ObservableObject {
    enum Page: String {
        case work = "Sessions", runs = "Runs", insights = "Insights", setup = "Project Setup", topology = "Topology"
        case workflows = "Workflows"
        case finops = "FinOps", security = "Security", evals = "Evals", approvals = "Approvals"
    }
    enum Pane: String, CaseIterable { case workflow = "Workflow", changes = "Changes", review = "Review" }
    enum SessionInput: String, CaseIterable {
        case task = "Task"
        case goal = "Codex goal"
    }

    @Published var page: Page = .work {
        didSet {
            if page != .insights, traceFocus != nil { traceFocus = nil }
            if page != .workflows, workflowFocus != nil { workflowFocus = nil }
            if page != .topology, agentFocus != nil { agentFocus = nil }
        }
    }
    @Published private(set) var traceFocus: TraceFocus?
    @Published private(set) var workflowFocus: UUID?
    @Published private(set) var agentFocus: String?
    @Published var showingCommandPalette = false
    @Published var pane: Pane = .workflow
    @Published var selectedSession: String? {
        didSet { if oldValue != selectedSession { scheduleCacheWrite() } }
    }
    @Published var selectedRequest: String?
    @Published var selectedActivity: String?
    @Published var query = ""
    @Published var error: String?
    @Published var attachmentMessage: String?
    @Published var executable = UserDefaults.standard.string(forKey: "codexExecutable") ?? RPC.executable {
        didSet { UserDefaults.standard.set(executable, forKey: "codexExecutable") }
    }
    @Published private(set) var mode: RPC.Mode? {
        didSet { workflowStructureRevision &+= 1 }
    }
    @Published private(set) var connecting = false
    @Published private(set) var startingSession = false
    @Published private(set) var lastRefreshed: Date? {
        didSet { scheduleCacheWrite() }
    }
    @Published private(set) var cacheError: String?
    @Published private(set) var sessions: [String: Session] = [:] {
        didSet { workflowStructureRevision &+= 1; scheduleCacheWrite() }
    }
    private var activities: [String: Activity] = [:]
    private var activityIDsByThread: [String: Set<String>] = [:]
    private var activityRefreshScheduled = false
    private(set) var workflowStructureRevision: UInt64 = 0
    private var activityRevisionsByThread: [String: UInt64] = [:]
    @Published private(set) var requests: [String: HumanRequest] = [:] {
        didSet { workflowStructureRevision &+= 1 }
    }
    @Published private(set) var awaitingAcknowledgement: Set<String> = []
    @Published private(set) var liveTurns: [String: String] = [:]
    @Published private(set) var turns: [String: TurnSpan] = [:] {
        didSet { workflowStructureRevision &+= 1 }
    }
    @Published private(set) var diffs: [String: [String: String]] = [:]
    @Published private(set) var usage: [String: JSONObject] = [:]
    private var observedTokenTotals: [String: UInt64] = [:]
    private var observedTokenDeltas: [Date: Double] = [:]
    @Published var executionNoticeCount: Int = 0
    @Published private(set) var setup: [String: ProjectInventory] = [:]
    @Published private(set) var mcpSetupScope = "Server configuration"
    @Published private(set) var historyCursor: String?
    @Published private(set) var telemetryStatus = "Connect an AgentTracter server to collect local telemetry."
    @Published private(set) var httpCollector: TelemetryReceiver.Endpoint?
    @Published private(set) var grpcCollector: GRPCTelemetryReceiver.Endpoint?
    private(set) var observedMethods: Set<String> = []

    let telemetry: TelemetryStore

    var managedProcessIdentity: ManagedProcessIdentity? { mode == .managed ? rpc.managedProcessIdentity : nil }

    func openTrace(_ focus: TraceFocus) {
        page = .insights
        traceFocus = focus
    }

    func returnToInsights() { traceFocus = nil }

    func openWorkflow(_ id: UUID) {
        page = .workflows
        workflowFocus = id
    }

    func openAgent(_ id: String) {
        guard sessions[id] != nil else { return }
        agentFocus = id
        page = .topology
    }

    func clearAgentFocus() { agentFocus = nil }

    var liveAgentCount: Int? {
        guard connected else { return nil }
        return Set(liveTurns.keys).union(sessions.values.lazy.filter { $0.status == "active" }.map(\.id)).count
    }

    var activeTraceTurns: Set<TelemetryTurnScope>? {
        guard connected else { return nil }
        guard !liveTurns.isEmpty else { return [] }
        let aliases = telemetryAliasOwners
        return Set(liveTurns.map { telemetryTurnScope(thread: $0.key, turn: $0.value, aliasOwners: aliases) })
    }

    func telemetryTurnScope(thread: String, turn: String) -> TelemetryTurnScope {
        telemetryTurnScope(thread: thread, turn: turn, aliasOwners: telemetryAliasOwners)
    }

    private var telemetryAliasOwners: [String: Set<String>] {
        sessions.values.reduce(into: [String: Set<String>]()) { owners, session in
            if let alias = session.conversationID, !alias.isEmpty {
                owners[alias, default: []].insert(session.id)
            }
        }
    }

    private func telemetryTurnScope(thread: String, turn: String,
                                    aliasOwners: [String: Set<String>]) -> TelemetryTurnScope {
        let candidates = [thread, sessions[thread]?.conversationID].compactMap { $0 }
        let conversations = candidates.filter { candidate in
            !candidate.isEmpty && (candidate == thread || sessions[candidate] == nil) &&
                aliasOwners[candidate, default: []].isSubset(of: [thread])
        }
        return TelemetryTurnScope(id: turn, thread: thread, conversations: Set(conversations))
    }

    func observedTokensLastMinute(at now: Date) -> Double? {
        guard connected else { return nil }
        let lowerBound = now.addingTimeInterval(-60)
        let deltas = observedTokenDeltas.filter { (lowerBound...now).contains($0.key) }.values
        return deltas.isEmpty ? nil : deltas.reduce(0, +)
    }

    private func observeTokenTotal(_ usage: JSONObject, thread: String, at date: Date) {
        guard let value = usage.object("total")?.number("totalTokens"), let count = UInt64(exactly: value) else { return }
        observedTokenDeltas = observedTokenDeltas.filter { $0.key >= date.addingTimeInterval(-60) }
        guard let previous = observedTokenTotals.updateValue(count, forKey: thread), count >= previous else { return }
        let second = Date(timeIntervalSinceReferenceDate: floor(date.timeIntervalSinceReferenceDate))
        observedTokenDeltas[second, default: 0] += Double(count - previous)
    }

    weak var operationsObserver: OperationsCoordinator?
    weak var approvalReminders: ApprovalReminders?
    struct AuditFocus: Equatable {
        let receipt: UUID
        private let invocation = UUID()
    }
    @Published private(set) var auditFocus: AuditFocus?
    private var freshExecutionThreads: Set<String> = []
    private var evidenceGrants: [String: Set<UUID>] = [:]
    @Published private var queuingDenialGuidance: Set<UUID> = []
    private var connectionRevision = UUID()
    lazy var operations = OperationsCoordinator(
        workspace: self, store: OperationsStore(directory: TelemetryArchive.defaultDirectory)
    )
    private let rpc: RPC
    private var receiver: TelemetryReceiver?
    private var telemetryStartup: Task<Void, Never>?
    private var grpcReceiver: GRPCTelemetryReceiver?
    private var grpcStartup: Task<GRPCTelemetryReceiver.Endpoint, Error>?
    private var subscribed: Set<String> = []
    private var subscribing: Set<String> = []
    private var loadedHistory: Set<String> = []
    private var delegationBackfills: Set<String> = []
    private var refreshTask: Task<Void, Never>?
    private var observationTask: Task<Void, Never>?
    private var connectionTask: Task<Void, Never>?
    private let cache: SessionCache?
    private var cacheReady = false
    private var restoreTask: Task<Void, Never>?
    private var cacheTask: Task<Void, Never>?
    private var cacheHistoryReads: Set<String> = []
    private var cachedComplete: Set<String> = []
    private var cachedPrompts: Set<String> = []
    private var historyVersions: [String: Date] = [:]
    private var serverVersions: [String: Date] = [:]
    private var refreshingHistory: Set<String> = []
    private var dirtyHistory: Set<String> = []
    private var removedHistory: Set<String> = []
    private var discovering = false
    private var historicalIssues: Set<String> = []
    private var reviewThreads: [String: String] = [:]
    private var reviewTurns: Set<String> = []
    private var lastMode: RPC.Mode?
    private var socketPath: String?

    init(telemetry: TelemetryStore? = nil, rpc: RPC? = nil, cache: SessionCache? = nil) {
        self.telemetry = telemetry ?? TelemetryStore()
        self.cache = cache ?? (telemetry == nil ? SessionCache(directory: SessionCache.defaultDirectory) : nil)
        let rpc = rpc ?? RPC()
        self.rpc = rpc
        rpc.onMessage = { [weak self] in self?.consume($0) }
        rpc.onDisconnect = { [weak self] detail in
            guard let self else { return }
            self.resetLiveConnection()
            self.attachmentMessage = detail
        }
    }

    func open(existingSocket: String? = nil) async {
        async let restoredTelemetry: Void = telemetry.restore()
        await restoreSavedData()
        await restoredTelemetry
        guard observationTask == nil else { return }
        observationTask = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                if let self, !self.connected, !self.startingSession {
                    await self.attachInBackground(socketPath: existingSocket)
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    func saveBeforeQuit() async {
        receiver?.stop()
        await stopGRPCCollector()
        await flushCache()
        await telemetry.flush()
        await operations.flushSecurityAudit()
    }

    func restoreSavedData() async {
        guard let cache, !cacheReady else { return }
        if let restoreTask { await restoreTask.value; return }
        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.cacheReady = true }
            do {
                guard let index = try await cache.index() else { return }
                self.sessions = Dictionary(index.sessions.map { session in
                    var saved = session
                    saved.status = "notLoaded"
                    saved.flags = []
                    return (saved.id, saved)
                }, uniquingKeysWith: { _, newer in newer })
                self.lastRefreshed = index.lastRefreshed
                self.selectedSession = index.selected.flatMap { self.sessions[$0]?.id }
                if let selectedSession = self.selectedSession { await self.restoreCachedHistory(selectedSession) }
            } catch { self.cacheError = "Couldn’t read saved sessions. " + error.localizedDescription }
        }
        restoreTask = task
        await task.value
        restoreTask = nil
    }

    func restoreCachedHistory(_ root: String) async {
        guard let cache else { return }
        let ids = lanes(root).map { $0.session.id }.filter { cacheHistoryReads.insert($0).inserted }
        guard !ids.isEmpty else { return }
        do {
            let histories = try await cache.histories(ids)
            activities.reserveCapacity(activities.count + histories.values.reduce(0) { $0 + $1.activities.count })
            for (id, history) in histories {
                guard sessions[id] != nil else { continue }
                try restoreActivities(history.activities, for: id)
                for turn in history.turns where turns[turn.id] == nil { turns[turn.id] = turn }
                for saved in history.requests {
                    if let request = try saved.restore(), requests[request.id] == nil { requests[request.id] = request }
                }
                diffs[id, default: [:]].merge(history.diffs) { current, _ in current }
                if usage[id] == nil, let data = history.usage {
                    usage[id] = try JSONSerialization.jsonObject(with: data) as? JSONObject
                }
                reviewTurns.formUnion(history.reviewTurns)
                if history.complete { cachedComplete.insert(id) }
                if history.includesPrompts == true { cachedPrompts.insert(id) }
                historyVersions[id] = history.version
            }
        } catch {
            cacheHistoryReads.subtract(ids)
            cacheError = "Couldn’t read saved history. " + error.localizedDescription
        }
    }

    private func restoreActivities(_ items: [SessionCache.History.Item], for thread: String) throws {
        var inserted = false
        defer {
            if inserted {
                activityRevisionsByThread[thread, default: 0] &+= 1
                if let selectedSession, reviewThreads[thread] == selectedSession || isInSession(thread, selectedSession) {
                    scheduleActivityRefresh()
                }
            }
        }
        for item in items where activities[item.id] == nil {
            let activity = try Activity(cached: item)
            if activity.thread == thread {
                activities[activity.id] = activity
                activityIDsByThread[thread, default: []].insert(activity.id)
                inserted = true
                if selectedSession != nil, item.id == selectedActivity { scheduleActivityRefresh() }
            } else {
                updateActivity(activity, save: false)
            }
        }
    }

    private func scheduleCacheWrite(history id: String? = nil, checkpoint: Bool = true) {
        guard cacheReady, cache != nil else { return }
        if let id { dirtyHistory.insert(id) }
        guard checkpoint else { return }
        guard cacheTask == nil else { return }
        cacheTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled else { return }
            self.cacheTask = nil
            await self.flushCache()
        }
    }

    func flushCache() async {
        guard let cache, cacheReady else { return }
        for id in dirtyHistory where !cacheHistoryReads.contains(id) && sessions[id] != nil {
            await restoreCachedHistory(id)
        }
        let dirty = dirtyHistory
        let removed = removedHistory
        dirtyHistory.removeAll()
        removedHistory.removeAll()
        let index = SessionCache.Index(sessions: Array(sessions.values), selected: selectedSession,
                                       lastRefreshed: lastRefreshed)
        do {
            let histories = try Dictionary(uniqueKeysWithValues: dirty.subtracting(removed).map { id in
                let values = turns.values.filter { $0.thread == id }
                let snapshot = SessionCache.History(
                    activities: try activities(in: id).map(SessionCache.History.Item.init),
                    turns: values,
                    requests: requests.values.filter { $0.thread == id }.compactMap(SessionCache.History.ResolvedRequest.init),
                    diffs: diffs[id] ?? [:],
                    usage: try usage[id].map { try JSONSerialization.data(withJSONObject: $0) },
                    reviewTurns: Set(values.map(\.id)).intersection(reviewTurns),
                    version: historyVersions[id],
                    complete: cachedComplete.contains(id),
                    includesPrompts: cachedPrompts.contains(id))
                return (id, snapshot)
            })
            try await cache.save(index: index, histories: histories, removing: removed)
        } catch {
            dirtyHistory.formUnion(dirty)
            removedHistory.formUnion(removed)
            cacheError = "Couldn’t save sessions. " + error.localizedDescription
        }
    }

    private func attachInBackground(socketPath: String?) async {
        if let connectionTask { await connectionTask.value; return }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.connect(.existing, socketPath: socketPath, quietly: true)
        }
        connectionTask = task
        await task.value
        connectionTask = nil
    }

    var connected: Bool { mode != nil }
    var selected: Session? { selectedSession.flatMap { sessions[$0] } }
    var request: HumanRequest? { selectedRequest.flatMap { requests[$0] } }
    var activity: Activity? { selectedActivity.flatMap { activities[$0] } }

    var pending: [HumanRequest] {
        requests.values.filter { $0.finished == nil }.sorted { $0.started < $1.started }
    }

    var roots: [Session] {
        sessions.values.filter { session in
            session.parent == nil && (query.isEmpty || (session.title + " " + session.cwd).localizedCaseInsensitiveContains(query))
        }.sorted {
            if ($0.status == "active") != ($1.status == "active") { return $0.status == "active" }
            return ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast)
        }
    }

    var topologyRoots: [Session] {
        sessions.values.filter { session in
            session.parent.map { sessions[$0] == nil || $0 == session.id } ?? true
        }.sorted {
            if ($0.status == "active") != ($1.status == "active") { return $0.status == "active" }
            return ($0.updated ?? .distantPast, $0.id) > ($1.updated ?? .distantPast, $1.id)
        }
    }

    func loadAgentTopology(_ root: String) async {
        await restoreCachedHistory(root)
        await history(root, refreshDelegation: true)
    }

    func lanes(_ root: String) -> [(session: Session, depth: Int)] {
        var seen: Set<String> = []
        func walk(_ id: String, _ level: Int) -> [(Session, Int)] {
            guard seen.insert(id).inserted, let row = sessions[id] else { return [] }
            let children = sessions.values.filter { $0.parent == id }.sorted { ($0.updated ?? .distantPast, $0.id) < ($1.updated ?? .distantPast, $1.id) }
            return [(row, level)] + children.flatMap { walk($0.id, level + 1) }
        }
        return walk(root, 0)
    }

    func root(for id: String) -> String {
        var current = id
        var seen: Set<String> = [id]
        while let parent = sessions[current]?.parent, sessions[parent] != nil, seen.insert(parent).inserted { current = parent }
        return current
    }

    func status(_ session: Session) -> String {
        if pending.contains(where: { $0.thread == session.id }) { return "Needs you" }
        switch session.status {
        case "active":
            if session.flags.contains("waitingOnApproval") { return "Awaiting approval" }
            if session.flags.contains("waitingOnUserInput") { return "Awaiting answer" }
            return "Running"
        case "idle": return "Idle"
        case "systemError", "errored": return "Failed"
        case "pendingInit": return "Starting"
        case "completed": return "Completed"
        case "interrupted": return "Interrupted"
        case "shutdown": return "Closed"
        case "notFound": return "Unavailable"
        case "notLoaded": return "History"
        default: return session.status
        }
    }

    func activities(in thread: String) -> [Activity] {
        activityIDsByThread[thread]?.compactMap { activities[$0] } ?? []
    }

    func workflowActivityRevision(for thread: String) -> UInt64 {
        activityRevisionsByThread[thread, default: 0]
    }

    func activity(for thread: String) -> [Activity] {
        activities(in: thread).sorted { $0.timelineDate < $1.timelineDate }
    }

    func activity(for request: HumanRequest) -> Activity? {
        guard let turn = request.turn, let item = request.item else { return nil }
        return activities[[request.thread, turn, item].joined(separator: "/")]
    }

    func changeItems(for root: String) -> [Activity] {
        lanes(root).flatMap { activity(for: $0.session.id).filter { !$0.changes.isEmpty } }
    }

    func changeCount(for root: String) -> Int {
        lanes(root).reduce(into: 0) { count, lane in
            for id in activityIDsByThread[lane.session.id] ?? [] {
                count += activities[id]?.changes.count ?? 0
            }
        }
    }

    func reviewItems(for root: String) -> [Activity] {
        let threads = [root] + reviewThreads.compactMap { $0.value == root && $0.key != root ? $0.key : nil }
        return threads.flatMap { activities(in: $0) }.filter {
            $0.kind == "exitedReviewMode" || ($0.kind == "agentMessage" && reviewTurns.contains($0.turn))
        }.sorted { ($0.finished ?? .distantPast) < ($1.finished ?? .distantPast) }
    }

    func connect(_ target: RPC.Mode, socketPath: String? = nil, quietly: Bool = false) async {
        guard !connecting else { return }
        if mode == .managed && (!liveTurns.isEmpty || !pending.isEmpty) {
            error = "Finish or stop the active turns before switching this server connection."
            return
        }
        if target == .existing && quietly && !connected {
            let path = RPC.existingSocketPath(override: socketPath)
            if UnixWebSocket.isMissing(at: path) {
                let message = "No existing Codex socket at \(path)."
                if attachmentMessage != message { attachmentMessage = message }
                lastMode = target
                self.socketPath = socketPath
                return
            }
        }
        resetLiveConnection()
        rpc.close()
        connecting = true
        if !quietly { error = nil }
        attachmentMessage = nil
        lastMode = target
        self.socketPath = socketPath
        defer { connecting = false }
        do {
            if target == .managed { await startTelemetry() }
            _ = try await rpc.connect(mode: target, executable: executable,
                                      telemetry: target == .managed ? httpCollector : nil, socketPath: socketPath)
            mode = target
            if target == .existing {
                telemetryStatus = "Existing Codex sessions keep their own export settings."
            } else if httpCollector != nil {
                telemetryStatus = "Receiving Codex telemetry on this Mac."
            }
            await loadSessions(quietly: quietly)
            await discoverLoaded()
            if let selectedSession { await history(selectedSession) }
            refreshTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3))
                    guard let self, !Task.isCancelled else { break }
                    await self.discoverLoaded()
                }
            }
        } catch {
            if target == .existing {
                attachmentMessage = "Couldn't attach to the existing Codex server. " + (attachmentMessage ?? error.localizedDescription)
            } else {
                self.error = attachmentMessage ?? error.localizedDescription
            }
        }
    }

    func reconnect() async {
        if let lastMode { await connect(lastMode, socketPath: socketPath) }
    }

    private func resetLiveConnection() {
        evidenceGrants.removeAll()
        connectionRevision = UUID()
        for request in pending { approvalReminders?.clear(request.receipt) }
        freshExecutionThreads.removeAll()
        operationsObserver?.resetExecutionConnection()
        if let operationsObserver {
            let disconnected = Date.now
            for request in pending {
                operationsObserver.recordSecurityEvent(SecurityAuditEvent(request, phase: .disconnected, time: disconnected))
            }
        }
        refreshTask?.cancel()
        refreshTask = nil
        mode = nil
        liveTurns.removeAll()
        observedTokenTotals.removeAll()
        observedTokenDeltas.removeAll()
        queuingDenialGuidance.removeAll()
        subscribed.removeAll()
        subscribing.removeAll()
        loadedHistory.removeAll()
        delegationBackfills.removeAll()
        serverVersions.removeAll()
        if let selectedRequest, requests[selectedRequest]?.finished == nil { self.selectedRequest = nil }
        for id in requests.keys where requests[id]?.finished == nil { requests.removeValue(forKey: id) }
        awaitingAcknowledgement.removeAll()
        for id in sessions.keys { sessions[id]?.status = "notLoaded"; sessions[id]?.flags = [] }
    }

    private func startTelemetry() async {
        if let telemetryStartup {
            await telemetryStartup.value
            return
        }
        guard receiver == nil else { return }
        let startup = Task {
            do {
                let receiver = try TelemetryReceiver { [telemetry] records in
                    try await telemetry.acceptExport(records)
                }
                self.receiver = receiver
                httpCollector = try await withCheckedThrowingContinuation { continuation in
                    receiver.start { result in continuation.resume(with: result) }
                }
            } catch {
                receiver?.stop()
                receiver = nil
                telemetryStatus = "Local telemetry listener failed: " + error.localizedDescription
            }
        }
        telemetryStartup = startup
        await startup.value
        telemetryStartup = nil
    }

    func preparePropagationCollector() async -> TelemetryReceiver.Endpoint? {
        await startTelemetry()
        return httpCollector
    }

    func startGRPCCollector() async throws {
        if grpcCollector != nil { return }
        if let grpcStartup {
            _ = try await grpcStartup.value
            return
        }
        let receiver = GRPCTelemetryReceiver { [telemetry] records in
            try await telemetry.acceptExport(records)
        }
        grpcReceiver = receiver
        let startup = Task { try await receiver.start() }
        grpcStartup = startup
        do {
            let endpoint = try await startup.value
            guard grpcReceiver === receiver else { throw CancellationError() }
            grpcStartup = nil
            grpcCollector = endpoint
        } catch {
            if grpcReceiver === receiver {
                grpcStartup = nil
                grpcReceiver = nil
            }
            throw error
        }
    }

    func stopGRPCCollector() async {
        let receiver = grpcReceiver
        grpcReceiver = nil
        grpcCollector = nil
        grpcStartup?.cancel()
        grpcStartup = nil
        await receiver?.stop()
    }

    func loadSessions(more: Bool = false, quietly: Bool = false) async {
        guard connected else { return }
        do {
            var params: JSONObject = ["sourceKinds": Self.sessionSources]
            params["sortKey"] = "updated_at"
            if cacheReady, !sessions.isEmpty { params["useStateDbOnly"] = true }
            if more, let historyCursor { params["cursor"] = historyCursor }
            let result = try await rpc.request("thread/list", params)
            for record in result.objects("data") { upsert(record) }
            historyCursor = result.string("nextCursor")
            lastRefreshed = .now
        } catch {
            if quietly { attachmentMessage = "Couldn’t refresh Sessions. " + error.localizedDescription }
            else { self.error = error.localizedDescription }
        }
    }

    private static let sessionSources = ["cli", "vscode", "exec", "appServer", "subAgent", "subAgentThreadSpawn", "subAgentReview", "subAgentOther"]

    func configurationSessions(archived: Bool, cursor: String? = nil) async throws -> ConfigurationSessionPage {
        guard connected else { throw RPCError.offline }
        var request: JSONObject = ["archived": archived, "sourceKinds": Self.sessionSources, "sortKey": "updated_at"]
        if let cursor { request["cursor"] = cursor }
        let result = try await rpc.request("thread/list", request)
        return ConfigurationSessionPage(sessions: result.objects("data").compactMap(Session.init), nextCursor: result.string("nextCursor"))
    }

    func readRuntimeConfiguration(thread id: String) async throws -> AgentRuntimeConfiguration {
        let connection = connectionRevision
        let record = try await configurationThread(id)
        var request: JSONObject = ["includeLayers": false]
        if let cwd = record.string("cwd"), !cwd.isEmpty { request["cwd"] = cwd }
        let response = try await rpc.request("config/read", request)
        guard connection == connectionRevision, connected else { throw RPCError.offline }
        return AgentRuntimeConfiguration(thread: record, defaults: response.object("config"))
    }

    func renameConfiguredSession(_ id: String, name: String) async throws -> Session {
        guard connected else { throw RPCError.offline }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw AgentConfigurationError.invalidName }
        _ = try await rpc.request("thread/name/set", ["threadId": id, "name": name])
        let record = try await configurationThread(id)
        guard record.string("name") == name, let saved = Session(record)
        else { throw AgentConfigurationError.savedValueUnavailable }
        upsert(record)
        return saved
    }

    func resumeConfiguredSession(_ id: String) async throws -> Session {
        guard connected else { throw RPCError.offline }
        await subscribe(id, quiet: true)
        let loaded = try await rpc.request("thread/loaded/list")
        guard (loaded["data"] as? [String])?.contains(id) == true else { throw AgentConfigurationError.savedValueUnavailable }
        let record = try await configurationThread(id)
        guard let session = Session(record) else { throw AgentConfigurationError.missingSession }
        upsert(record)
        return session
    }

    func setConfigurationArchived(_ archived: Bool, id: String) async throws {
        guard connected else { throw RPCError.offline }
        guard !archived || (liveTurns[id] == nil && !pending.contains(where: { $0.thread == id }))
        else { throw AgentConfigurationError.activeSession }
        let reply = try await rpc.request(archived ? "thread/archive" : "thread/unarchive", ["threadId": id])
        let restored = reply.object("thread")
        if !archived, restored?.string("id") != id { throw AgentConfigurationError.savedValueUnavailable }
        var cursor: String?
        var seen: Set<String> = []
        repeat {
            let page = try await configurationSessions(archived: true, cursor: cursor)
            if page.sessions.contains(where: { $0.id == id }) {
                guard archived else { throw AgentConfigurationError.savedValueUnavailable }
                sessions.removeValue(forKey: id)
                subscribed.remove(id)
                return
            }
            cursor = page.nextCursor
            if let cursor, !seen.insert(cursor).inserted { throw AgentConfigurationError.savedValueUnavailable }
        } while cursor != nil
        if !archived, let restored {
            upsert(restored)
            return
        }
        throw AgentConfigurationError.savedValueUnavailable
    }

    private func configurationThread(_ id: String) async throws -> JSONObject {
        guard connected else { throw RPCError.offline }
        let reply = try await rpc.request("thread/read", ["threadId": id, "includeTurns": false])
        guard let record = reply.object("thread"), record.string("id") == id else { throw AgentConfigurationError.missingSession }
        return record
    }

    private func discoverLoaded() async {
        guard connected, !discovering else { return }
        discovering = true
        defer { discovering = false }
        guard let result = try? await rpc.request("thread/loaded/list") else { return }
        for id in result["data"] as? [String] ?? [] where !subscribed.contains(id) {
            await subscribe(id, quiet: true)
        }
    }

    func select(_ session: String) async {
        await select(session, activity: nil)
    }

    private func select(_ session: String, activity: Activity?) async {
        let root = root(for: session)
        selectedSession = root
        selectedRequest = nil
        selectedActivity = activity?.id
        page = .work
        pane = .workflow
        await restoreCachedHistory(root)
        await history(root)
    }

    func select(_ request: HumanRequest) {
        selectedSession = root(for: request.thread)
        selectedRequest = request.id
        selectedActivity = nil
        page = .approvals
        pane = .workflow
    }

    func select(_ activity: Activity) {
        selectedActivity = activity.id
        selectedRequest = nil
    }

    func openTelemetrySession(_ identifier: String) async {
        await openSessionIdentifier(identifier, revealAgent: false)
    }

    func openTelemetrySession(for record: TelemetryRecord) async {
        await restoreSavedData()
        guard let thread = telemetryThread(for: record, allowsLookup: true) else {
            error = "The telemetry does not identify a single session."
            return
        }
        if sessions[thread] != nil { await select(thread) }
        else { await readSessionIdentifier(thread, revealAgent: false) }
    }

    func openSessionIdentifier(_ identifier: String, revealAgent: Bool = true) async {
        let aliases = sessions.values.filter { $0.conversationID == identifier }
        if let match = sessions[identifier] ?? (aliases.count == 1 ? aliases.first : nil) {
            if revealAgent, match.parent != nil { openAgent(match.id) }
            else { await select(match.id) }
            return
        }
        if aliases.count > 1 { error = "More than one session uses this conversation ID."; return }
        await readSessionIdentifier(identifier, revealAgent: revealAgent)
    }

    private func readSessionIdentifier(_ identifier: String, revealAgent: Bool) async {
        guard connected else { error = "Connect to Codex to look up this session."; return }
        do {
            let result = try await rpc.request("thread/read", ["threadId": identifier, "includeTurns": false])
            guard let thread = result.object("thread"), let returned = thread.string("id"),
                  returned.caseInsensitiveCompare(identifier) == .orderedSame else { throw AgentConfigurationError.missingSession }
            upsert(thread)
            if revealAgent, sessions[returned]?.parent != nil { openAgent(returned) }
            else { await select(returned) }
        } catch { self.error = error.localizedDescription }
    }

    private func history(_ root: String, refreshDelegation: Bool = false) async {
        guard connected else { return }
        let needsRefresh = refreshDelegation ? true : await historyNeedsRefresh(root)
        if needsRefresh {
            var cursor: String?
            repeat {
                var params: JSONObject = ["ancestorThreadId": root, "sourceKinds": ["subAgent", "subAgentThreadSpawn", "subAgentReview", "subAgentOther"]]
                if let cursor { params["cursor"] = cursor }
                let children = try? await rpc.request("thread/list", params)
                for child in children?.objects("data") ?? [] { upsert(child) }
                cursor = children?.string("nextCursor")
            } while cursor != nil
        }

        for lane in lanes(root) {
            let id = lane.session.id
            guard !Task.isCancelled else { return }
            let missingDelegation = refreshDelegation && !delegationBackfills.contains(id) &&
                activities(in: id).contains {
                    ["collabAgentToolCall", "collabToolCall", "subAgentActivity"].contains($0.kind) && $0.delegation == nil
                }
            let refresh = missingDelegation ? true : await historyNeedsRefresh(id)
            if refresh {
                if refreshDelegation {
                    await subscribe(id, quiet: true)
                    guard subscribed.contains(id) else { continue }
                }
                await loadHistory(id, full: missingDelegation)
            }
        }
    }

    private func historyNeedsRefresh(_ thread: String) async -> Bool {
        if loadedHistory.contains(thread) { return false }
        guard cachedComplete.contains(thread), !needsPromptBackfill(thread),
              let saved = historyVersions[thread] else { return true }
        if serverVersions[thread] == nil {
            guard let result = try? await rpc.request("thread/read", ["threadId": thread, "includeTurns": false]),
                  let record = result.object("thread") else { return false }
            upsert(record)
        }
        return serverVersions[thread] != saved || sessions[thread]?.status == "active"
    }

    private func needsPromptBackfill(_ thread: String) -> Bool {
        sessions[thread]?.parent == nil && !cachedPrompts.contains(thread)
    }

    private func loadHistory(_ thread: String, full: Bool = false) async {
        guard connected, refreshingHistory.insert(thread).inserted else { return }
        defer { refreshingHistory.remove(thread) }
        do {
            if !full, cachedComplete.contains(thread), !needsPromptBackfill(thread), try await loadChangedTurns(thread) {
                await historyLoaded(thread)
                return
            }
            var cursor: String?
            repeat {
                var params: JSONObject = ["threadId": thread]
                if let cursor { params["cursor"] = cursor }
                let result = try await rpc.request("thread/items/list", params)
                for entry in result.objects("data") {
                    if let item = entry.object("item"), let turn = entry.string("turnId") {
                        add(item, thread: thread, turn: turn, start: dateFromMilliseconds(entry.number("startedAtMs")),
                            end: dateFromMilliseconds(entry.number("completedAtMs")))
                    }
                }
                cursor = result.string("nextCursor")
            } while cursor != nil
            try await loadTurnHistory(thread)
            await historyLoaded(thread, completedDelegationBackfill: full)
        } catch {
            // Older rollout stores differ in which history interface they expose.
            if await loadTimeline(thread) {
                await historyLoaded(thread, completedDelegationBackfill: full)
                return
            }
            do {
                let result = try await rpc.request("thread/read", ["threadId": thread, "includeTurns": true])
                if let record = result.object("thread") { upsert(record, historical: true) }
                await historyLoaded(thread, completedDelegationBackfill: full)
            } catch {
                if historicalIssues.insert(thread).inserted { self.error = error.localizedDescription }
            }
        }
    }

    private func historyLoaded(_ thread: String, completedDelegationBackfill: Bool = false) async {
        loadedHistory.insert(thread)
        if completedDelegationBackfill { delegationBackfills.insert(thread) }
        cachedComplete.insert(thread)
        cachedPrompts.insert(thread)
        historyVersions[thread] = sessions[thread]?.status == "active" ? nil : serverVersions[thread]
        scheduleCacheWrite(history: thread)
    }

    private func loadChangedTurns(_ thread: String) async throws -> Bool {
        let known = turns.values.filter { $0.thread == thread }
        guard !known.isEmpty else { return false }
        let knownByID = Dictionary(uniqueKeysWithValues: known.map { ($0.id, $0) })
        var cursor: String?
        repeat {
            var query: JSONObject = ["threadId": thread, "itemsView": "notLoaded", "sortDirection": "desc"]
            if let cursor { query["cursor"] = cursor }
            let page = try await rpc.request("thread/turns/list", query)
            for turn in page.objects("data") {
                guard let id = turn.string("id") else { continue }
                if let prior = knownByID[id], prior.status != "inProgress" {
                    recordTurn(turn, thread: thread)
                    return true
                }
                recordTurn(turn, thread: thread)
                try await loadTurnItems(thread: thread, turn: id)
            }
            cursor = page.string("nextCursor")
        } while cursor != nil
        return true
    }

    private func loadTurnItems(thread: String, turn: String) async throws {
        var cursor: String?
        repeat {
            var params: JSONObject = ["threadId": thread, "turnId": turn]
            if let cursor { params["cursor"] = cursor }
            let page = try await rpc.request("thread/items/list", params)
            for entry in page.objects("data") {
                guard let item = entry.object("item") else { continue }
                add(item, thread: thread, turn: turn, start: dateFromMilliseconds(entry.number("startedAtMs")),
                    end: dateFromMilliseconds(entry.number("completedAtMs")))
            }
            cursor = page.string("nextCursor")
        } while cursor != nil
    }

    private func loadTurnHistory(_ thread: String) async throws {
        var cursor: String?
        repeat {
            var query: JSONObject = ["threadId": thread, "itemsView": "notLoaded"]
            if let cursor { query["cursor"] = cursor }
            let page = try await rpc.request("thread/turns/list", query)
            for turn in page.objects("data") { recordTurn(turn, thread: thread) }
            cursor = page.string("nextCursor")
        } while cursor != nil
    }

    private func loadTimeline(_ thread: String) async -> Bool {
        do {
            var cursor: String?
            repeat {
                var params: JSONObject = ["threadId": thread]
                if let cursor { params["cursor"] = cursor }
                let result = try await rpc.request("thread/timeline/list", params)
                for entry in result.objects("data") {
                    if let item = entry.object("item"), let turn = entry.string("turnId") {
                        add(item, thread: thread, turn: turn, start: nil, end: nil)
                    }
                }
                cursor = result.string("nextCursor")
            } while cursor != nil
            return true
        } catch {
            return false
        }
    }

    func subscribe(_ id: String, quiet: Bool = false) async {
        guard connected, !subscribed.contains(id), subscribing.insert(id).inserted else { return }
        let connection = connectionRevision
        defer {
            if connection == connectionRevision { subscribing.remove(id) }
        }
        do {
            let result = try await rpc.request("thread/resume", ["threadId": id, "excludeTurns": true])
            guard connected, connection == connectionRevision else { return }
            if let thread = result.object("thread") { upsert(thread) }
            subscribed.insert(id)
            if sessions[id]?.status == "active", liveTurns[id] == nil,
               let page = try? await rpc.request("thread/turns/list", ["threadId": id, "itemsView": "notLoaded"]),
               connected, connection == connectionRevision, sessions[id]?.status == "active",
               let active = page.objects("data").first(where: { $0.string("status") == "inProgress" }),
               let turn = active.string("id"), turns[turn]?.finished == nil,
               liveTurns[id] == nil || liveTurns[id] == turn {
                recordTurn(active, thread: id)
                liveTurns[id] = turn
                operationsObserver?.observeExecutionStart(thread: id, turn: turn, fresh: false)
            }
        } catch {
            if !quiet, connection == connectionRevision { self.error = error.localizedDescription }
        }
    }

    @discardableResult
    func newSession(cwd: String, prompt: String, input: SessionInput = .task, evidence: Set<UUID> = []) async -> Bool {
        guard !startingSession else { return false }
        let submission = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        error = nil
        if input == .goal, submission.isEmpty {
            error = "Enter a Codex goal."
            return false
        }
        startingSession = true
        defer { startingSession = false }
        var created = false
        do {
            try await ensureRunConnection()
            let id = try await createSession(cwd: cwd, evidence: evidence)
            created = true
            selectedSession = id
            selectedRequest = nil
            selectedActivity = nil
            page = .work
            pane = .workflow
            await historyLoaded(id)
            if input == .goal {
                _ = try await rpc.request("thread/goal/set", ["threadId": id, "objective": submission,
                                                              "status": "active", "origin": "user"])
                if liveTurns[id] == nil {
                    try await send("Continue working toward the active goal.", thread: id)
                }
            } else if !submission.isEmpty {
                try await send(submission, thread: id)
            }
        } catch { self.error = error.localizedDescription }
        return created
    }

    func ensureRunConnection() async throws {
        await restoreSavedData()
        if !connected, let connectionTask { await connectionTask.value }
        if !connected { await connect(.managed) }
        guard connected else { throw RPCError.offline }
    }

    func createSession(cwd: String, settings: JSONObject = [:], executionTemplate: UUID? = nil,
                       evidence: Set<UUID> = []) async throws -> String {
        try await startSession(cwd: cwd, settings: settings, executionTemplate: executionTemplate, evidence: evidence).id
    }

    func createRunSession(template: RunTemplate, settings: JSONObject) async throws -> (id: String, profile: AgentProfileLaunch?) {
        let (route, fallbackReason) = try await resolveModelRoute(template.profile)
        let overrides = template.profile?.threadSettings(route: route) ?? [:]
        let launch = try await startSession(cwd: template.directory, settings: settings.merging(overrides) { _, profile in profile },
                                            executionTemplate: template.id, evidence: [])
        let profile = try template.profile.map {
            try AgentProfileLaunch(profile: $0, response: launch.response, route: route, fallbackReason: fallbackReason)
        }
        return (launch.id, profile)
    }

    func configuredProviders() async throws -> [AgentProviderChoice] {
        guard connected else { throw RPCError.offline }
        let connection = connectionRevision
        let result: JSONObject
        do { result = try await rpc.request("modelProvider/list") }
        catch { throw AgentModelRouteError.providerListUnavailable }
        guard connected, connection == connectionRevision else { throw RPCError.offline }
        guard let rows = result["data"] as? [JSONObject] else { throw AgentModelRouteError.providerListUnavailable }
        let providers = rows.compactMap(AgentProviderChoice.init)
        guard Set(providers.map(\.id)).count == providers.count else { throw AgentModelRouteError.providerListUnavailable }
        return providers.sorted { $0.id < $1.id }
    }

    func configuredModels(provider: String) async throws -> [AgentModelChoice] {
        guard connected else { throw RPCError.offline }
        let connection = connectionRevision
        var params: JSONObject = ["modelProvider": provider, "includeHidden": true]
        var seen: Set<String> = []
        var models: [AgentModelChoice] = []
        repeat {
            let result: JSONObject
            do { result = try await rpc.request("model/list", params) }
            catch { throw AgentModelRouteError.modelListUnavailable(provider) }
            guard connected, connection == connectionRevision else { throw RPCError.offline }
            guard let rows = result["data"] as? [JSONObject] else { throw AgentModelRouteError.modelListUnavailable(provider) }
            models += rows.compactMap(AgentModelChoice.init)
            guard let cursor = result.string("nextCursor") else { break }
            guard seen.insert(cursor).inserted else { throw AgentModelRouteError.modelListUnavailable(provider) }
            params["cursor"] = cursor
        } while true
        guard Set(models.map(\.id)).count == models.count else { throw AgentModelRouteError.modelListUnavailable(provider) }
        return models.sorted { $0.id < $1.id }
    }

    func confirmModelEndpoint(_ route: AgentModelRoute) async throws {
        try confirmModelEndpoint(route, providers: await configuredProviders())
    }

    private func confirmModelEndpoint(_ route: AgentModelRoute, providers: [AgentProviderChoice]) throws {
        guard let provider = providers.first(where: { $0.id == route.provider }) else {
            throw AgentModelRouteError.providerMissing(route.provider)
        }
        guard provider.endpoint == route.endpoint else { throw AgentModelRouteError.endpointChanged(route.provider) }
    }

    private func resolveModelRoute(_ profile: AgentLaunchProfile?) async throws -> (AgentModelRoute?, String?) {
        guard let profile, let primary = profile.primaryRoute else { return (nil, nil) }
        try profile.validate()
        let providers = try await configuredProviders()
        func validate(_ route: AgentModelRoute) async throws {
            try confirmModelEndpoint(route, providers: providers)
            guard let model = try await configuredModels(provider: route.provider).first(where: { $0.id == route.model }) else {
                throw AgentModelRouteError.modelMissing(route)
            }
            if !profile.effort.isEmpty, !model.efforts.contains(profile.effort) {
                throw AgentModelRouteError.unsupportedEffort(route, profile.effort)
            }
        }
        do {
            try await validate(primary)
            return (primary, nil)
        } catch let failure as AgentModelRouteError {
            guard failure.permitsFallback, let fallback = profile.fallback else { throw failure }
            try await validate(fallback)
            return (fallback, failure.localizedDescription)
        }
    }

    private func startSession(cwd: String, settings: JSONObject, executionTemplate: UUID?,
                              evidence: Set<UUID>) async throws -> (id: String, response: JSONObject) {
        let connection = connectionRevision
        var params = settings.merging(["cwd": cwd, "historyMode": "paginated"]) { _, required in required }
        if !evidence.isEmpty {
            let snapshots = try await operations.evidenceForSharing(evidence)
            guard connection == connectionRevision, connected else { throw RPCError.offline }
            params["dynamicTools"] = params.objects("dynamicTools") + [EvidenceTool.specification(for: snapshots)]
        }
        if operationsObserver?.wantsExecutionResponses(template: executionTemplate) == true {
            params["experimentalRawEvents"] = true
        }
        let result = try await rpc.request("thread/start", params)
        guard let thread = result.object("thread"), let id = thread.string("id") else {
            throw RPCError.rejected("Codex did not return the new session.")
        }
        if !evidence.isEmpty {
            guard connection == connectionRevision else { throw RPCError.offline }
            evidenceGrants[id] = evidence
        }
        subscribed.insert(id)
        if operationsObserver != nil { freshExecutionThreads.insert(id) }
        upsert(thread)
        return (id, result)
    }

    @discardableResult
    func send(_ input: String, thread: String, active: String? = nil,
              clientMessageID: String? = nil, effort: String? = nil, workflowContext: String? = nil,
              requiresCurrentTurn: Bool = false) async throws -> String? {
        let cleaned = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if requiresCurrentTurn {
            guard connected, let active, liveTurns[thread] == active, turns[active]?.finished == nil else {
                throw RPCError.rejected("The original turn is no longer active.")
            }
        } else if !subscribed.contains(thread) {
            await subscribe(thread)
            guard subscribed.contains(thread) else { throw RPCError.rejected("Codex could not resume this session.") }
        }
        var texts = [cleaned]
        if let workflowContext, active == nil { texts.append(workflowContext) }
        let items: [JSONObject] = texts.map { ["type": "text", "text": $0, "text_elements": []] }
        var params: JSONObject = ["threadId": thread, "input": items]
        if let active { params["expectedTurnId"] = active }
        if let clientMessageID { params["clientUserMessageId"] = clientMessageID }
        if let effort, active == nil { params["effort"] = effort }
        let result = try await rpc.request(active == nil ? "turn/start" : "turn/steer", params)
        if let turn = result.object("turn"), let id = turn.string("id"), turn.string("status") == "inProgress" {
            if turns[id]?.finished == nil { liveTurns[thread] = id }
        }
        return result.object("turn")?.string("id") ?? result.string("turnId")
    }

    func refreshOperationTurn(thread: String, turn: String?, clientMessageID: String) async throws -> TurnSpan? {
        var cursor: String?
        repeat {
            var params: JSONObject = ["threadId": thread, "itemsView": turn == nil ? "full" : "notLoaded"]
            if let cursor { params["cursor"] = cursor }
            let page = try await rpc.request("thread/turns/list", params)
            for record in page.objects("data") {
                guard let id = record.string("id") else { continue }
                let matchesMessage = turn == nil && record.objects("items").contains {
                    $0.string("type") == "userMessage" && $0.string("clientId") == clientMessageID
                }
                guard id == turn || matchesMessage else { continue }
                if record.string("status") != "inProgress" || turns[id]?.finished == nil {
                    recordTurn(record, thread: thread)
                }
                if turns[id]?.status == "inProgress" {
                    await subscribe(thread, quiet: true)
                } else {
                    try await loadTurnItems(thread: thread, turn: id)
                }
                return turns[id]
            }
            cursor = page.string("nextCursor")
        } while cursor != nil
        return nil
    }

    func operationResponses(thread: String, turn: String) -> [RunResponse] {
        activities(in: thread).filter {
            $0.turn == turn && $0.messagePhase == "final_answer" && $0.finished != nil
        }.sorted { ($0.finished ?? .distantPast, $0.item) < ($1.finished ?? .distantPast, $1.item) }
            .compactMap { activity in
                activity.detail.map { RunResponse(id: activity.item, thread: thread, turn: turn, text: $0) }
            }
    }

    func evidenceResponses(thread: String, turn: String) async throws -> [RunResponse] {
        await restoreCachedHistory(thread)
        if operationResponses(thread: thread, turn: turn).isEmpty, connected {
            try await loadTurnItems(thread: thread, turn: turn)
        }
        return operationResponses(thread: thread, turn: turn)
    }

    func finalResponsesInTraceTurn(for evidence: TraceCandidate.Evidence) async throws -> [RunResponse] {
        await restoreSavedData()
        let span = try await telemetry.verifiedTraceSpan(for: evidence)
        return try await finalResponses(inTraceSpan: span)
    }

    func exactFinalResponse(for evidence: TraceCandidate.Evidence) async throws -> RunResponse? {
        await restoreSavedData()
        guard let (span, itemID) = try await telemetry.exactTraceOutput(for: evidence) else { return nil }
        let matches = try await finalResponses(inTraceSpan: span).filter { $0.id == itemID }
        return matches.count == 1 ? matches.first : nil
    }

    private func finalResponses(inTraceSpan span: TelemetryRecord) async throws -> [RunResponse] {
        guard let scope = traceScope(for: span) else { return [] }
        return try await evidenceResponses(thread: scope.thread, turn: scope.turn)
    }

    private func traceScope(for span: TelemetryRecord) -> (thread: String, turn: String)? {
        let turns = Set(OTLP.turnDimensions.compactMap { span.attributes[$0] })
        guard turns.count == 1, let turn = turns.first, !turn.isEmpty,
              let thread = telemetryThread(for: span) else { return nil }
        return (thread, turn)
    }

    private func telemetryThread(for record: TelemetryRecord, allowsLookup: Bool = false) -> String? {
        var owners = Set(OTLP.threadDimensions.compactMap { record.attributes[$0] })
        guard owners.count <= 1, !owners.contains("") else { return nil }
        var aliases = Set(OTLP.conversationDimensions.compactMap { record.attributes[$0] })
        if allowsLookup, owners.isEmpty, aliases.isEmpty, let session = record.session {
            aliases.insert(session)
        }
        guard !aliases.contains("") else { return nil }
        if !aliases.isEmpty {
            let aliasOwners = telemetryAliasOwners
            for alias in aliases {
                var matches = aliasOwners[alias, default: []]
                if sessions[alias] != nil { matches.insert(alias) }
                if matches.isEmpty, allowsLookup { matches.insert(alias) }
                guard matches.count == 1 else { return nil }
                owners.formUnion(matches)
            }
        }
        guard owners.count == 1, let thread = owners.first,
              allowsLookup || sessions[thread] != nil else { return nil }
        return thread
    }

    func activity(inTrace focus: TraceFocus) async throws -> Activity? {
        await restoreSavedData()
        guard let target = try await telemetry.traceActivity(for: focus),
              let scope = traceScope(for: target.span) else { return nil }
        let id = [scope.thread, scope.turn, target.itemID].joined(separator: "/")
        await restoreCachedHistory(scope.thread)
        if activities[id] == nil, connected {
            try await loadTurnItems(thread: scope.thread, turn: scope.turn)
        }
        guard let activity = activities[id], activity.thread == scope.thread, activity.turn == scope.turn,
              activity.item == target.itemID,
              !target.requiresFinalResponse || (activity.messagePhase == "final_answer" && activity.finished != nil),
              !Task.isCancelled else { return nil }
        return activity
    }

    func openTraceActivity(_ focus: TraceFocus, expectedID: String) async throws -> Bool {
        guard let activity = try await activity(inTrace: focus), activity.id == expectedID else { return false }
        await select(activity.thread, activity: activity)
        return true
    }

    func stop(_ thread: String) async {
        guard let turn = liveTurns[thread] else { return }
        await perform("turn/interrupt", ["threadId": thread, "turnId": turn])
    }

    func applyExecutionAction(_ action: ExecutionRule.Action, thread: String, turn: String,
                              authorized: () -> Bool) async throws {
        func requireLiveTurn() throws {
            guard connected, liveTurns[thread] == turn, turns[turn]?.finished == nil else {
                throw ExecutionRuleError.inactiveTurn
            }
            guard authorized() else { throw ExecutionRuleError.changed }
        }
        try requireLiveTurn()
        switch action {
        case .alert: return
        case .stop:
            _ = try await rpc.request("turn/interrupt", ["threadId": thread, "turnId": turn])
        case .changeModel(let model):
            guard try await supportsLiveModelSwitch(thread: thread) else {
                throw ExecutionRuleError.modelSwitchUnavailable
            }
            try requireLiveTurn()
            let reply = try await rpc.request("turn/settings/update", ["threadId": thread, "turnId": turn, "model": model])
            switch reply.string("status") {
            case "applied": break
            case "targetUnavailable": throw ExecutionRuleError.inactiveTurn
            default: throw ExecutionRuleError.unknownModelSwitchOutcome
            }
        }
    }

    private func supportsLiveModelSwitch(thread: String) async throws -> Bool {
        var cursor: String?
        repeat {
            var params: JSONObject = ["threadId": thread]
            if let cursor { params["cursor"] = cursor }
            let page = try await rpc.request("experimentalFeature/list", params)
            if let feature = page.objects("data").first(where: { $0.string("name") == "step_model_switching" }) {
                return feature["enabled"] as? Bool == true
            }
            cursor = page.string("nextCursor")
        } while cursor != nil
        return false
    }

    func fork(_ thread: String) async {
        do {
            let result = try await rpc.request("thread/fork", ["threadId": thread])
            if let record = result.object("thread"), let id = record.string("id") {
                upsert(record)
                subscribed.insert(id)
                await select(id)
            }
        } catch { self.error = error.localizedDescription }
    }

    func review(_ thread: String, target: JSONObject) async {
        await subscribe(thread)
        guard subscribed.contains(thread) else { return }
        do {
            let result = try await rpc.request("review/start", ["threadId": thread, "target": target, "delivery": "inline"])
            if let reviewThread = result.string("reviewThreadId"), reviewThread != thread { reviewThreads[reviewThread] = thread }
            if let turn = result.object("turn")?.string("id") { reviewTurns.insert(turn) }
            pane = .review
        } catch { self.error = error.localizedDescription }
    }

    @discardableResult
    func reply(_ request: HumanRequest, result: JSONObject) -> Bool {
        guard canReply(to: request) else { return false }
        do {
            try rpc.reply(id: request.wireID, result: result)
            awaitingAcknowledgement.insert(request.id)
            approvalReminders?.clear(request.receipt)
            operationsObserver?.recordSecurityEvent(SecurityAuditEvent(request, phase: .submitted, time: .now, response: result))
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func decline(_ request: HumanRequest, guidance: String) async -> Bool {
        guard request.method != "item/tool/requestUserInput", request.method != "mcpServer/elicitation/request",
              request.approvalDecisions.contains("decline"), canReply(to: request) else { return false }
        guard let turn = request.turn, liveTurns[request.thread] == turn, turns[turn]?.finished == nil else {
            error = "The original turn is no longer active."
            return false
        }
        let text = guidance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        let connection = connectionRevision
        queuingDenialGuidance.insert(request.receipt)
        do {
            // The pending approval holds the turn while Codex queues the guidance.
            guard try await send(text, thread: request.thread, active: turn, requiresCurrentTurn: true) == turn else {
                throw RPCError.rejected("Codex did not confirm the original turn.")
            }
        } catch {
            queuingDenialGuidance.remove(request.receipt)
            self.error = "Codex did not confirm the guidance. " + error.localizedDescription
            return false
        }
        queuingDenialGuidance.remove(request.receipt)
        guard connection == connectionRevision, reply(request, result: request.decision(accept: false)) else {
            error = "Codex accepted the guidance. The approval could not be declined."
            return false
        }
        return true
    }

    func canReply(to request: HumanRequest) -> Bool {
        guard connected, let live = requests[request.id], live.finished == nil else { return false }
        return live.receipt == request.receipt && !awaitingAcknowledgement.contains(request.id) &&
            !queuingDenialGuidance.contains(request.receipt)
    }

    func openApprovalReminder(_ receipt: UUID) {
        if let request = pending.first(where: { $0.receipt == receipt }) {
            select(request)
        } else {
            auditFocus = AuditFocus(receipt: receipt)
            page = .security
        }
    }

    func inspectProject(cwd: String) async {
        guard connected else { return }
        setup.removeAll()
        let standardized = URL(fileURLWithPath: cwd).standardized.path
        let scope = sessions.values.first(where: {
            subscribed.contains($0.id) && !$0.cwd.isEmpty && URL(fileURLWithPath: $0.cwd).standardized.path == standardized
        })
        mcpSetupScope = scope == nil ? "Server configuration" : "Connected session"
        var mcp: JSONObject = ["detail": "toolsAndAuthOnly"]
        if let scope { mcp["threadId"] = scope.id }
        let commands: [(String, String, JSONObject)] = [
            ("Skills", "skills/list", ["cwds": [cwd]]),
            ("Hooks", "hooks/list", ["cwds": [cwd]]),
            ("MCP connections", "mcpServerStatus/list", mcp)
        ]
        for (label, method, params) in commands {
            do {
                var request = params
                var records: [JSONObject] = []
                var cursor: String?
                repeat {
                    if let cursor { request["cursor"] = cursor }
                    let result = try await rpc.request(method, request)
                    records += result.objects("data")
                    cursor = result.string("nextCursor")
                } while cursor != nil
                setup[label] = ProjectInventory(category: label, result: ["data": records])
            } catch { setup[label] = ProjectInventory(error: error.localizedDescription) }
        }
    }

    var mcpLoadedSessions: [Session] {
        sessions.values.filter { subscribed.contains($0.id) }.sorted {
            ($0.title.lowercased(), $0.id) < ($1.title.lowercased(), $1.id)
        }
    }

    func readMCPServers() async throws -> [ConfiguredMCPServer] {
        let snapshot = try await mcpConfiguration()
        return try snapshot.servers.keys.sorted().map { name in
            guard let settings = snapshot.servers.object(name) else { throw MCPManagementError.invalidResponse }
            try SourceEvidence.checkShareable(name)
            return ConfiguredMCPServer(name: name, settings: settings)
        }
    }

    func testMCPConnection(_ name: String) async throws -> MCPConnectionCheck {
        let connection = connectionRevision
        let snapshot = try await mcpConfiguration()
        guard let settings = snapshot.servers.object(name) else { throw MCPManagementError.changed }
        guard ConfiguredMCPServer(name: name, settings: settings).enabled else {
            throw RPCError.rejected("This server is disabled in the effective configuration.")
        }
        let reply: JSONObject
        do {
            reply = try await rpc.request("mcpServerStatus/list", ["detail": "toolsAndAuthOnly", "serverName": name])
        } catch {
            throw MCPManagementError.testFailed
        }
        guard connected, connection == connectionRevision else { throw MCPManagementError.changed }
        let rows = reply.objects("data")
        guard rows.count == 1, let row = rows.first, row.string("name") == name else {
            throw MCPManagementError.invalidResponse
        }
        return MCPConnectionCheck(row)
    }

    func reviewMCPRegistration(_ registration: MCPRegistration) async throws -> MCPRegistrationReview {
        let connection = connectionRevision
        let snapshot = try await mcpConfiguration(layers: true)
        guard snapshot.servers[registration.name] == nil else { throw MCPManagementError.alreadyConfigured }
        guard let user = snapshot.user, let version = user.string("version"), !version.isEmpty,
              let file = user.object("name")?.string("file"), file.hasPrefix("/") else {
            throw MCPManagementError.noWritableVersion
        }
        return MCPRegistrationReview(registration: registration, connection: connection, version: version, file: file)
    }

    func registerMCPServer(_ reviewed: MCPRegistrationReview) async throws {
        guard connected, reviewed.connection == connectionRevision else { throw MCPManagementError.changed }
        let registration = reviewed.registration
        let current = try await reviewMCPRegistration(registration)
        guard current.connection == reviewed.connection, current.file == reviewed.file, current.version == reviewed.version else {
            throw MCPManagementError.changed
        }
        let acknowledgement: JSONObject
        do {
            acknowledgement = try await rpc.request("config/batchWrite", [
                "edits": [["keyPath": "mcp_servers." + registration.name, "mergeStrategy": "replace", "value": registration.settings]],
                "expectedVersion": reviewed.version, "filePath": reviewed.file
            ])
        } catch {
            throw MCPManagementError.saveUnconfirmed
        }
        guard connected, reviewed.connection == connectionRevision, acknowledgement.string("version") != nil,
              acknowledgement.string("filePath") == reviewed.file else { throw MCPManagementError.saveUnconfirmed }
        if acknowledgement.string("status") == "okOverridden" { throw MCPManagementError.savedButNotEffective }
        guard acknowledgement.string("status") == "ok" else { throw MCPManagementError.saveUnconfirmed }
        guard let snapshot = try? await mcpConfiguration(), registration.matches(snapshot.servers.object(registration.name)),
              connected, reviewed.connection == connectionRevision else { throw MCPManagementError.savedButNotEffective }
        do {
            _ = try await rpc.request("config/mcpServer/reload")
            guard connected, reviewed.connection == connectionRevision else { throw MCPManagementError.reloadUnconfirmed }
        } catch {
            throw MCPManagementError.reloadUnconfirmed
        }
    }

    private func mcpConfiguration(layers: Bool = false) async throws -> (servers: JSONObject, user: JSONObject?) {
        guard connected else { throw RPCError.offline }
        let connection = connectionRevision
        let reply: JSONObject
        do {
            reply = try await rpc.request("config/read", ["includeLayers": layers])
        } catch {
            throw MCPManagementError.readFailed
        }
        guard connected, connection == connectionRevision else { throw MCPManagementError.changed }
        guard let config = reply.object("config") else { throw MCPManagementError.invalidResponse }
        let servers = config.object("mcp_servers")
        guard servers != nil || config["mcp_servers"] == nil || config["mcp_servers"] is NSNull else {
            throw MCPManagementError.invalidResponse
        }
        let user = reply.objects("layers").first { $0.object("name")?.string("type") == "user" }
        return (servers ?? [:], user)
    }

    func mcpIntegrityScope(thread: String?) -> MCPIntegrityScope? {
        guard let mode else { return nil }
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"] ??
            FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex").path
        let locator: String
        switch mode {
        case .managed: locator = executable + "\n" + home
        case .existing: locator = RPC.existingSocketPath(override: socketPath)
        }
        return MCPIntegrityScope(endpoint: SourceEvidence.hash(Data((mode.rawValue + "\n" + locator).utf8)),
                                 connection: mode.rawValue, thread: thread)
    }

    func collectMCPIntegrity(thread: String?) async throws -> MCPIntegritySnapshot {
        guard let scope = mcpIntegrityScope(thread: thread) else { throw RPCError.offline }
        if let thread, !subscribed.contains(thread) {
            throw RPCError.rejected("Open the session before checking its connected MCP tools.")
        }
        let connection = connectionRevision
        var params: JSONObject = ["detail": "toolsAndAuthOnly"]
        if let thread { params["threadId"] = thread }
        var cursor: String?
        var seen: Set<String> = []
        var records: [JSONObject] = []
        repeat {
            if let cursor { params["cursor"] = cursor }
            let result = try await rpc.request("mcpServerStatus/list", params)
            guard connection == connectionRevision, mcpIntegrityScope(thread: thread) == scope else {
                throw MCPIntegrityError.connectionChanged
            }
            guard let page = result["data"] as? [JSONObject] else { throw MCPIntegrityError.invalidResponse }
            records += page
            cursor = result.string("nextCursor")
            if let cursor, !seen.insert(cursor).inserted { throw MCPIntegrityError.invalidResponse }
        } while cursor != nil
        return try MCPIntegritySnapshot(scope: scope, records: records)
    }

    private func perform(_ method: String, _ params: JSONObject) async {
        do { _ = try await rpc.request(method, params) }
        catch { self.error = error.localizedDescription }
    }

    private func upsert(_ record: JSONObject, knownParent: String? = nil, historical: Bool = false) {
        guard var session = Session(record) else { return }
        if let version = session.updated {
            if serverVersions[session.id] != version {
                loadedHistory.remove(session.id)
                delegationBackfills.remove(session.id)
            }
            serverVersions[session.id] = version
        }
        if let previous = sessions[session.id] {
            if session.title == "Untitled session" { session.title = previous.title }
            if session.cwd.isEmpty { session.cwd = previous.cwd }
            session.alias = session.alias ?? previous.alias
            session.parent = session.parent ?? previous.parent
            if historical { session.status = previous.status; session.flags = previous.flags }
        }
        session.parent = session.parent ?? knownParent
        sessions[session.id] = session
        for turn in record.objects("turns") {
            guard let id = turn.string("id") else { continue }
            recordTurn(turn, thread: session.id)
            if turn.string("status") == "inProgress", !historical { liveTurns[session.id] = id }
            for item in turn.objects("items") {
                add(item, thread: session.id, turn: id, start: nil, end: nil)
            }
        }
    }

    private func recordTurn(_ turn: JSONObject, thread: String, began: Date? = nil, ended: Date? = nil) {
        guard let id = turn.string("id"), let status = turn.string("status") else { return }
        let previous = turns[id]
        if previous?.finished != nil && status == "inProgress" { return }
        let start = turn.number("startedAt").map { Date(timeIntervalSince1970: $0) }
        let end = turn.number("completedAt").map { Date(timeIntervalSince1970: $0) }
        turns[id] = TurnSpan(id: id, thread: thread, started: previous?.started ?? start ?? began,
                             finished: end ?? ended ?? previous?.finished, status: status)
        scheduleCacheWrite(history: thread, checkpoint: false)
    }

    private func ensure(_ id: String) {
        if sessions[id] == nil { sessions[id] = Session(id: id, title: "Untitled session", cwd: "") }
    }

    func consume(_ message: JSONObject, received: Date = .now) {
        guard let method = message.string("method"), let params = message.object("params") else { return }
        observedMethods.insert(method)
        if method == "item/tool/call", params.string("tool") == EvidenceTool.name,
           params.string("namespace") == nil, let wireID = message["id"] {
            receiveEvidenceRequest(params, wireID: wireID)
            return
        }
        if let request = HumanRequest(message: message, received: received) {
            ensure(request.thread)
            if let turn = request.turn { liveTurns[request.thread] = turn }
            if requests[request.id] == nil || requests[request.id]?.finished != nil {
                requests[request.id] = request
                operationsObserver?.recordSecurityEvent(SecurityAuditEvent(request, phase: .received, time: received))
                approvalReminders?.remind(request)
            }
            return
        }
        switch method {
        case "thread/started":
            if let thread = params.object("thread") { upsert(thread) }
        case "thread/status/changed":
            guard let thread = params.string("threadId"), let state = params.object("status") else { return }
            ensure(thread)
            let status = state.string("type") ?? "notLoaded"
            sessions[thread]?.status = status
            sessions[thread]?.flags = state["activeFlags"] as? [String] ?? []
            if status == "active", mode == .existing, !subscribed.contains(thread), !subscribing.contains(thread) {
                let connection = connectionRevision
                Task { [weak self] in
                    guard let self, connectionRevision == connection, sessions[thread]?.status == "active" else { return }
                    await subscribe(thread, quiet: true)
                }
            }
        case "thread/name/updated":
            if let thread = params.string("threadId"), let name = params.string("threadName") ?? params.string("name") {
                ensure(thread)
                sessions[thread]?.title = name
            }
        case "turn/started", "turn/completed":
            guard let thread = params.string("threadId"), let turn = params.object("turn"), let id = turn.string("id") else { return }
            ensure(thread)
            recordTurn(turn, thread: thread, began: method == "turn/started" ? received : nil,
                       ended: method == "turn/completed" ? received : nil)
            if method == "turn/started" {
                sessions[thread]?.status = "active"
                liveTurns[thread] = id
                operationsObserver?.observeExecutionStart(thread: thread, turn: id,
                                                         fresh: freshExecutionThreads.remove(thread) != nil)
                historyVersions.removeValue(forKey: thread)
                if let started = turn.number("startedAt") {
                    serverVersions[thread] = Date(timeIntervalSince1970: started)
                }
            } else {
                operationsObserver?.observeExecutionEnd(thread: thread, turn: id)
                if liveTurns[thread] == id { liveTurns.removeValue(forKey: thread) }
                sessions[thread]?.status = turn.string("status") == "failed" ? "systemError" : "idle"
                for request in pending where request.thread == thread && request.turn == id {
                    requests[request.id]?.finished = received
                    awaitingAcknowledgement.remove(request.id)
                    approvalReminders?.clear(request.receipt)
                    operationsObserver?.recordSecurityEvent(SecurityAuditEvent(request, phase: .turnEnded, time: received))
                }
                for value in activities(in: thread) where value.turn == id && value.finished == nil {
                    updateActivity(value.ending(at: received))
                }
                if let completed = turn.number("completedAt") {
                    serverVersions[thread] = Date(timeIntervalSince1970: completed)
                }
                if cachedComplete.contains(thread) {
                    historyVersions[thread] = serverVersions[thread]
                }
            }
            sessions[thread]?.updated = received
            if cacheReady { lastRefreshed = received }
        case "item/started", "item/completed":
            guard let thread = params.string("threadId"), let turn = params.string("turnId"),
                  let item = params.object("item") else { return }
            ensure(thread)
            let isStart = method == "item/started"
            if isStart, sessions[thread]?.status == "active", liveTurns[thread] != turn { liveTurns[thread] = turn }
            if item.string("type") == "userMessage", sessions[thread]?.title == "Untitled session",
               let text = item.objects("content").first(where: { $0.string("type") == "text" })?.string("text"),
               let title = text.split(whereSeparator: \.isNewline).first {
                sessions[thread]?.title = String(title)
            }
            add(item, thread: thread, turn: turn,
                start: dateFromMilliseconds(params.number("startedAtMs")) ?? (isStart ? received : nil),
                end: dateFromMilliseconds(params.number("completedAtMs")) ?? (isStart ? nil : received))
            if !isStart {
                operationsObserver?.observeExecutionTool(thread: thread, turn: turn, item: item, at: received)
            }
        case "serverRequest/resolved":
            if let id = params["requestId"] {
                let thread = params.string("threadId")
                let matches = pending.filter {
                    HumanRequest.key($0.wireID) == HumanRequest.key(id) && (thread == nil || $0.thread == thread)
                }
                if matches.count == 1, let request = matches.first {
                    requests[request.id]?.finished = received
                    awaitingAcknowledgement.remove(request.id)
                    approvalReminders?.clear(request.receipt)
                    operationsObserver?.recordSecurityEvent(SecurityAuditEvent(request, phase: .resolved, time: received))
                    scheduleCacheWrite(history: request.thread)
                }
            }
        case "turn/diff/updated":
            if let thread = params.string("threadId"), let turn = params.string("turnId"), let diff = params.string("diff") {
                diffs[thread, default: [:]][turn] = diff
                scheduleCacheWrite(history: thread, checkpoint: false)
            }
        case "thread/tokenUsage/updated":
            if let thread = params.string("threadId"), let tokens = params.object("tokenUsage") {
                observeTokenTotal(tokens, thread: thread, at: received)
                usage[thread] = tokens
                scheduleCacheWrite(history: thread, checkpoint: false)
                if let turn = params.string("turnId") {
                    operationsObserver?.observeExecutionTokens(thread: thread, turn: turn, usage: tokens, at: received)
                }
            }
        case "rawResponse/completed":
            if let thread = params.string("threadId"), let turn = params.string("turnId"),
               let response = params.string("responseId") {
                operationsObserver?.observeExecutionResponse(thread: thread, turn: turn, response: response, at: received)
            }
        case "error":
            if params["willRetry"] as? Bool == false, let error = params.object("error")?.string("message") {
                self.error = error
            }
        case "thread/archived", "thread/deleted":
            if let thread = params.string("threadId") {
                evidenceGrants.removeValue(forKey: thread)
                sessions.removeValue(forKey: thread)
                if cacheReady {
                    removedHistory.insert(thread)
                    scheduleCacheWrite()
                }
                if selectedSession == thread { selectedSession = nil; selectedRequest = nil; selectedActivity = nil }
            }
        case "thread/closed":
            if let thread = params.string("threadId") {
                evidenceGrants.removeValue(forKey: thread)
                subscribed.remove(thread)
                freshExecutionThreads.remove(thread)
                operationsObserver?.forgetExecutionThread(thread)
            }
        default: break
        }
    }

    private func receiveEvidenceRequest(_ params: JSONObject, wireID: Any) {
        guard let thread = params.string("threadId"), let turn = params.string("turnId"),
              let call = params.string("callId"), !call.isEmpty,
              let arguments = params.object("arguments"), Set(arguments.keys) == ["evidence_id"],
              let value = arguments.string("evidence_id"), let id = UUID(uuidString: value),
              let allowed = evidenceGrants[thread], allowed.contains(id),
              connected, liveTurns[thread] == turn else {
            try? rpc.reply(id: wireID, result: EvidenceTool.failure(SourceEvidenceError.unavailable.localizedDescription))
            return
        }
        let connection = connectionRevision
        Task { [weak self] in
            guard let self else { return }
            do {
                let (snapshot, read) = try await operations.prepareEvidenceRead(id, thread: thread, turn: turn, call: call)
                guard connectionRevision == connection else { return }
                guard connected, liveTurns[thread] == turn, evidenceGrants[thread]?.contains(id) == true else {
                    try rpc.reply(id: wireID, result: EvidenceTool.failure(SourceEvidenceError.unavailable.localizedDescription))
                    return
                }
                try rpc.reply(id: wireID, result: EvidenceTool.result(snapshot, read: read))
                do { try await operations.finishEvidenceRead(read) }
                catch { self.error = "The evidence was returned. Its delivery record could not be saved." }
            } catch {
                guard connectionRevision == connection else { return }
                let issue = error as? SourceEvidenceError ?? .unavailable
                try? rpc.reply(id: wireID, result: EvidenceTool.failure(issue.localizedDescription))
            }
        }
    }

    private func add(_ item: JSONObject, thread: String, turn: String, start: Date?, end: Date?) {
        guard let id = item.string("id") else { return }
        let previous = activities[thread + "/" + turn + "/" + id]
        // History can arrive while a live subscription is delivering a newer snapshot.
        if end == nil, var previous, previous.finished != nil {
            guard previous.delegation == nil, let handoff = AgentHandoff(item, thread: thread) else { return }
            previous.delegation = handoff
            updateActivity(previous)
            applyHandoff(handoff, item: item)
            return
        }
        let inferredStart = end.flatMap { date in item.number("durationMs").map { date.addingTimeInterval(-$0 / 1000) } }
        guard let activity = Activity(item: item, thread: thread, turn: turn,
                                      started: previous?.started ?? start ?? inferredStart, finished: end) else { return }
        updateActivity(activity)
        if activity.kind == "enteredReviewMode" { reviewTurns.insert(turn) }
        if let handoff = activity.delegation { applyHandoff(handoff, item: item) }
    }

    private func applyHandoff(_ handoff: AgentHandoff, item: JSONObject) {
        let thread = handoff.sender
        for receiver in handoff.recipients {
            let peer = receiver.thread
            guard handoff.tool.createsChild || sessions[peer]?.parent == thread else { continue }
            guard sessions[peer]?.parent == nil || sessions[peer]?.parent == thread,
                  !isInSession(thread, peer) else { continue }
            var child = sessions[peer] ?? Session(id: peer, title: "Subagent", cwd: sessions[thread]?.cwd ?? "", parent: thread)
            child.parent = child.parent ?? thread
            if let status = receiver.status, liveTurns[peer] == nil { child.status = status == "running" ? "active" : status }
            let info = item.object("agentsStates")?.object(peer)
            if let nickname = info?.string("nickname") ?? item.string("agentNickname") { child.alias = nickname }
            if child.alias == nil { child.alias = receiver.path?.split(separator: "/").last.map(String.init) }
            if sessions[peer] != child { sessions[peer] = child }
        }
    }

    private func updateActivity(_ activity: Activity, save: Bool = true) {
        activityRevisionsByThread[activity.thread, default: 0] &+= 1
        if activities.updateValue(activity, forKey: activity.id) == nil {
            activityIDsByThread[activity.thread, default: []].insert(activity.id)
        }
        if save { scheduleCacheWrite(history: activity.thread, checkpoint: false) }
        guard let selectedSession,
              activity.id == selectedActivity || reviewThreads[activity.thread] == selectedSession ||
              isInSession(activity.thread, selectedSession) else { return }
        scheduleActivityRefresh()
    }

    private func scheduleActivityRefresh() {
        // A page of history or one burst of wire messages can replace many items at once.
        guard !activityRefreshScheduled else { return }
        activityRefreshScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.activityRefreshScheduled = false
            self.objectWillChange.send()
        }
    }

    private func isInSession(_ thread: String, _ selected: String) -> Bool {
        var next: String? = thread
        var seen: Set<String> = []
        while let id = next, seen.insert(id).inserted {
            if id == selected { return true }
            next = sessions[id]?.parent
        }
        return false
    }
}

extension Activity {
    var timelineDate: Date { started ?? finished ?? .distantPast }

    fileprivate init(cached: SessionCache.History.Item) throws {
        id = cached.id
        thread = cached.thread
        turn = cached.turn
        item = cached.item
        kind = cached.kind
        messagePhase = cached.messagePhase
        title = cached.title
        detail = cached.detail
        command = cached.command
        commandOutput = cached.commandOutput
        started = cached.started
        finished = cached.finished
        result = cached.result
        delegation = cached.delegation
        changes = cached.changes == SessionCache.History.Item.noChanges
            ? [] : (try JSONSerialization.jsonObject(with: cached.changes) as? [JSONObject] ?? [])
    }

    fileprivate func ending(at date: Date) -> Activity {
        var copy = self
        copy.finished = date
        return copy
    }
}
