import Foundation

enum AgentPlatform: String, CaseIterable, Codable {
    case codex
    case claudeCode

    var title: String {
        switch self {
        case .codex: "Codex"
        case .claudeCode: "Claude Code"
        }
    }

    enum Feature {
        case goals, sourceSharing, slashCompletion, steer, fork, rename, review, declineWithGuidance, multipleAnswers
    }

    func supports(_ feature: Feature) -> Bool {
        switch feature {
        case .goals, .sourceSharing, .slashCompletion, .steer, .fork, .rename, .review, .declineWithGuidance:
            self == .codex
        case .multipleAnswers:
            self == .claudeCode
        }
    }
}

struct SessionOrigin: Codable, Equatable {
    let platform: AgentPlatform
    let connection: String
    let nativeID: String

    static func local(_ platform: AgentPlatform, id: String) -> Self {
        .init(platform: platform, connection: "local", nativeID: id)
    }

    static func legacy(_ id: String) -> Self {
        if ClaudeCode.contains(id) {
            return .local(.claudeCode, id: ClaudeCode.providerID(id))
        }
        return .local(.codex, id: id)
    }
}

enum ClaudeTurnUnavailable: LocalizedError {
    case ending

    var errorDescription: String? { "The original Claude Code turn is no longer accepting messages." }
}

struct SessionLaunchReceipt: Codable, Equatable {
    let model: String?
    let modelProvider: String?
    let effort: String?
    let approvalPolicy: String?
    let runtimeVersion: String?

    init(model: String?, modelProvider: String? = nil, effort: String? = nil,
         approvalPolicy: String?, runtimeVersion: String? = nil) {
        self.model = model.map(EvaluationPrivacy.redact)
        self.modelProvider = modelProvider.map(EvaluationPrivacy.redact)
        self.effort = effort.map(EvaluationPrivacy.redact)
        self.approvalPolicy = approvalPolicy.map(EvaluationPrivacy.redact)
        self.runtimeVersion = runtimeVersion.map(EvaluationPrivacy.redact)
    }

    init?(codexThread record: JSONObject) {
        let model = record.string("model").flatMap { $0.isEmpty ? nil : $0 }
        let provider = record.string("modelProvider").flatMap { $0.isEmpty ? nil : $0 }
        let effort = record.string("reasoningEffort").flatMap { $0.isEmpty ? nil : $0 }
        let version = record.string("cliVersion").flatMap { $0.isEmpty ? nil : $0 }
        guard model != nil || provider != nil || effort != nil || version != nil else { return nil }
        self.init(model: model, modelProvider: provider, effort: effort, approvalPolicy: nil, runtimeVersion: version)
    }

    func fillingMissing(from previous: Self?) -> Self {
        guard let previous else { return self }
        return .init(model: model ?? previous.model, modelProvider: modelProvider ?? previous.modelProvider,
                     effort: effort ?? previous.effort, approvalPolicy: approvalPolicy ?? previous.approvalPolicy,
                     runtimeVersion: runtimeVersion ?? previous.runtimeVersion)
    }
}

@MainActor
final class SessionManager {
    let codex: CodexSessionAdapter
    let claude = ClaudeSessionAdapter()
    private unowned let workspace: Workspace

    init(workspace: Workspace, rpc: RPC) {
        self.workspace = workspace
        codex = CodexSessionAdapter(rpc: rpc)
    }

    func origin(for id: String) -> SessionOrigin {
        if let origin = workspace.sessions[id]?.origin { return origin }
        let legacy = SessionOrigin.legacy(id)
        if legacy.platform == .codex {
            return .init(platform: .codex, connection: workspace.codexSessionConnection, nativeID: id)
        }
        return legacy
    }

    func owns(_ origin: SessionOrigin) -> Bool {
        switch origin.platform {
        case .codex: origin.connection == workspace.codexSessionConnection
        case .claudeCode: true
        }
    }

    func create(platform: AgentPlatform, cwd: String, prompt: String, input: Workspace.SessionInput,
                evidence: Set<UUID>, options: SessionLaunchOptions, skills: [CodexSlashCommand],
                onCreated: () -> Void) async -> Bool {
        switch platform {
        case .codex:
            return await workspace.createCodexSession(cwd: cwd, prompt: prompt, input: input,
                                                      evidence: evidence, options: options, slashSelections: skills,
                                                      onCreated: onCreated)
        case .claudeCode:
            let created = await workspace.createClaudeSession(cwd: cwd, prompt: prompt, options: options)
            if created { onCreated() }
            return created
        }
    }

    func modelCatalog(platform: AgentPlatform, cwd: String, claudeRuntimeID: String? = nil, checkSDK: Bool = false) async throws -> [AgentModelChoice] {
        switch platform {
        case .codex:
            try await workspace.ensureRunConnection()
            try Task.checkCancellation()
            return try await workspace.codexLaunchModels(cwd: cwd)
        case .claudeCode:
            let runtime = try await ClaudeRuntimeStore.resolve(claudeRuntimeID)
            return try await claude.models(cwd: cwd, runtime: runtime, checkSDK: checkSDK)
        }
    }

    func send(_ text: String, id: String, active: String?, clientMessageID: String?, effort: String?,
              workflowContext: String?, requiresCurrentTurn: Bool, requiresIdle: Bool,
              skills: [CodexSlashCommand]) async throws -> String? {
        let origin = origin(for: id)
        guard owns(origin) else { throw RPCError.rejected("Reconnect the original platform to continue this session.") }
        switch origin.platform {
        case .codex:
            return try await workspace.sendCodexTurn(text, thread: id, active: active, clientMessageID: clientMessageID,
                                                     effort: effort, workflowContext: workflowContext,
                                                     requiresCurrentTurn: requiresCurrentTurn, requiresIdle: requiresIdle,
                                                     skills: skills)
        case .claudeCode:
            guard workspace.sessions[id]?.claudeManaged == true, active == nil,
                  !requiresCurrentTurn, workflowContext == nil else {
                throw RPCError.rejected("Claude Code does not support this Codex turn action.")
            }
            return try await workspace.startClaudeTurn(thread: id, prompt: text, resume: true,
                                                      confirmInputHandoff: clientMessageID != nil,
                                                      clientMessageID: clientMessageID)
        }
    }

    enum ApprovalSubmission {
        case sent
        case pending(Task<Void, Error>)
    }

    func reply(_ request: HumanRequest, result: JSONObject) throws -> ApprovalSubmission? {
        guard owns(request.origin), request.origin == origin(for: request.thread) else { return nil }
        switch request.platform {
        case .codex:
            try codex.reply(request, result: result)
            return .sent
        case .claudeCode:
            guard let parameters = claude.replyParameters(request, result: result) else { return nil }
            return .pending(Task { [claude] in try await claude.reply(parameters) })
        }
    }

    func loadHistory(_ id: String, refreshDelegation: Bool) async {
        let origin = origin(for: id)
        guard owns(origin) else { return }
        switch origin.platform {
        case .codex: await workspace.readCodexHistory(id, refreshDelegation: refreshDelegation)
        case .claudeCode: await workspace.readClaudeHistory(id)
        }
    }

    func stop(_ id: String, turn: String) async throws {
        let origin = origin(for: id)
        guard owns(origin) else { throw RPCError.rejected("Reconnect the original platform to stop this session.") }
        switch origin.platform {
        case .codex: try await codex.stop(origin.nativeID, turn: turn)
        case .claudeCode: try await claude.stop(origin.nativeID, turn: turn)
        }
    }
}

@MainActor
struct CodexSessionAdapter {
    let rpc: RPC

    struct Event {
        let method: String
        let parameters: JSONObject
        let wireID: Any?
        let approval: HumanRequest?
    }

    func event(_ message: JSONObject, received: Date, connection: String) -> Event? {
        guard let method = message.string("method"), let parameters = message.object("params") else { return nil }
        let origin = parameters.string("threadId").map { SessionOrigin(platform: .codex, connection: connection, nativeID: $0) }
        let approval = HumanRequest(message: message, received: received, origin: origin)
        return .init(method: method, parameters: parameters, wireID: message["id"], approval: approval)
    }

    static func settings(for options: SessionLaunchOptions) -> JSONObject {
        var settings: JSONObject = [:]
        if let model = options.model { settings["model"] = model }
        if let effort = options.effort { settings["config"] = ["model_reasoning_effort": effort] }
        return settings
    }

    func launchReceipt(_ response: JSONObject) -> SessionLaunchReceipt {
        .init(model: response.string("model"), modelProvider: response.string("modelProvider"),
              effort: response.string("reasoningEffort"), approvalPolicy: response.string("approvalPolicy"),
              runtimeVersion: response.object("thread")?.string("cliVersion"))
    }

    func list(_ parameters: JSONObject) async throws -> JSONObject {
        try await rpc.request("thread/list", parameters)
    }

    func read(_ id: String, includeTurns: Bool) async throws -> JSONObject {
        try await rpc.request("thread/read", ["threadId": id, "includeTurns": includeTurns])
    }

    func resume(_ id: String) async throws -> JSONObject {
        try await rpc.request("thread/resume", ["threadId": id, "excludeTurns": true])
    }

    func items(_ parameters: JSONObject) async throws -> JSONObject {
        try await rpc.request("thread/items/list", parameters)
    }

    func turns(_ parameters: JSONObject) async throws -> JSONObject {
        try await rpc.request("thread/turns/list", parameters)
    }

    func start(_ parameters: JSONObject) async throws -> JSONObject {
        try await rpc.request("thread/start", parameters)
    }

    func send(_ id: String, input: [JSONObject], active: String?, clientMessageID: String?,
              effort: String?) async throws -> JSONObject {
        var parameters: JSONObject = ["threadId": id, "input": input]
        if let active { parameters["expectedTurnId"] = active }
        if let clientMessageID { parameters["clientUserMessageId"] = clientMessageID }
        if let effort, active == nil { parameters["effort"] = effort }
        return try await rpc.request(active == nil ? "turn/start" : "turn/steer", parameters)
    }

    static func settings(for profile: AgentLaunchProfile, route: AgentModelRoute?) -> JSONObject {
        var settings: JSONObject = [:]
        if !profile.instructions.isEmpty { settings["developerInstructions"] = profile.instructions }
        if !profile.model.isEmpty {
            settings["model"] = route?.model ?? profile.model
            settings["modelProvider"] = route?.provider ?? profile.provider
            settings["allowProviderModelFallback"] = false
        }
        return settings
    }

    func reply(_ request: HumanRequest, result: JSONObject) throws {
        try rpc.reply(id: request.wireID, result: result)
    }

    func stop(_ id: String, turn: String) async throws {
        _ = try await rpc.request("turn/interrupt", ["threadId": id, "turnId": turn])
    }
}

@MainActor
final class ClaudeSessionAdapter {
    let client = ClaudeCode()

    struct ToolResult {
        let id: String
        let failed: Bool
        let content: Any?
        let fileEdit: JSONObject?

        var stagedFileEdit: Bool { fileEdit?["staged"] as? Bool == true }

        func evaluationPatch(for path: String, in directory: String) -> String? {
            guard !failed, !stagedFileEdit, let fileEdit, let reportedPath = fileEdit.string("filePath"),
                  directory.hasPrefix("/"), !path.isEmpty, !reportedPath.isEmpty else { return nil }
            let project = URL(fileURLWithPath: directory, isDirectory: true).resolvingSymlinksInPath()
            func resolve(_ value: String) -> String {
                let url = value.hasPrefix("/") ? URL(fileURLWithPath: value) : project.appending(path: value)
                return url.resolvingSymlinksInPath().standardizedFileURL.path
            }
            let target = resolve(path)
            guard project.path != "/", target.hasPrefix(project.path + "/"),
                  target == resolve(reportedPath) else { return nil }
            if fileEdit.string("type") == "create", let written = fileEdit.string("content") {
                return EvaluationPrivacy.redact(written.isEmpty ? "Created an empty file." : "Created file:\n" + written)
            }
            let hunks = fileEdit.objects("structuredPatch")
            guard !hunks.isEmpty else { return nil }
            var patch: [String] = []
            for hunk in hunks {
                guard let oldStart = hunk["oldStart"] as? Int, let oldLines = hunk["oldLines"] as? Int,
                      let newStart = hunk["newStart"] as? Int, let newLines = hunk["newLines"] as? Int,
                      let lines = hunk["lines"] as? [String],
                      lines.contains(where: { $0.hasPrefix("+") || $0.hasPrefix("-") }) else { return nil }
                patch.append("@@ -\(oldStart),\(oldLines) +\(newStart),\(newLines) @@")
                patch.append(contentsOf: lines)
            }
            return EvaluationPrivacy.redact(patch.joined(separator: "\n"))
        }
    }

    struct Message {
        enum Content {
            case activities([(item: JSONObject, editPath: String?, finished: Bool)])
            case toolResults([ToolResult])
            case hook(JSONObject, started: Bool)
            case result(status: String, diagnostic: String?, usage: JSONObject?, messageIDs: [UUID], cost: Decimal?, finalReply: String?)
        }

        let agentID: String?
        let isSubagent: Bool
        let content: Content

        init?(_ message: JSONObject) {
            isSubagent = message.string("parent_tool_use_id") != nil
            agentID = message.string("agent_id")
            let blocks = message.object("message")?.objects("content") ?? []
            switch message.string("type") {
            case "assistant":
                content = .activities(blocks.enumerated().compactMap { index, block in
                    if let text = block.string("text"), let id = message.string("uuid") {
                        return (["id": id + "-\(index)", "type": "agentMessage", "text": text], nil, true)
                    }
                    guard block.string("type") == "tool_use", let id = block.string("id") else { return nil }
                    let tool = block.string("name") ?? "Tool"
                    var item: JSONObject = ["id": id, "type": "dynamicToolCall", "tool": tool]
                    item["arguments"] = block["input"]
                    let path = ["Write", "Edit", "MultiEdit"].contains(tool) ? block.object("input")?.string("file_path") : nil
                    return (item, path, false)
                })
            case "user":
                let toolBlocks = blocks.filter { $0.string("type") == "tool_result" }
                // The SDK associates its message-level structured result with one tool call.
                let fileEdit = toolBlocks.count == 1 ? message.object("tool_use_result") : nil
                content = .toolResults(toolBlocks.compactMap { block in
                    guard let id = block.string("tool_use_id") else { return nil }
                    return ToolResult(id: id, failed: block["is_error"] as? Bool == true,
                                      content: block["content"], fileEdit: fileEdit)
                })
            case "system":
                guard let subtype = message.string("subtype"), ["hook_started", "hook_response"].contains(subtype),
                      let id = message.string("hook_id"), let event = message.string("hook_event") else { return nil }
                let started = subtype == "hook_started"
                let status: String = switch message.string("outcome") {
                case "success": "completed"
                case "cancelled": "stopped"
                default: started ? "running" : "failed"
                }
                let output = message.string("stderr").flatMap { $0.isEmpty ? nil : $0 }
                    ?? message.string("stdout").flatMap { $0.isEmpty ? nil : $0 } ?? message.string("output")
                var run: JSONObject = ["id": id, "eventName": event, "status": status]
                run["handlerName"] = message["hook_name"]
                run["handlerId"] = message["hook_name"]
                run["exitCode"] = message["exit_code"]
                if let output, !output.isEmpty {
                    run["entries"] = [["kind": status == "failed" ? "error" : "output", "text": output]]
                }
                content = .hook(run, started: started)
            case "result":
                let subtype = message.string("subtype")
                let status = subtype == "success" && message["is_error"] as? Bool != true ? "completed" : "failed"
                let diagnostic = status == "failed" ? ClaudeSessionAdapter.failureDiagnostic(message) : nil
                let ids = message["user_message_uuids"] as? [String] ?? message.string("user_message_uuid").map { [$0] } ?? []
                let reason = message.string("stop_reason")
                let finalReply = status == "completed" && (reason == nil || reason == "end_turn" || reason == "stop_sequence")
                    ? message.string("result") : nil
                content = .result(status: status, diagnostic: diagnostic, usage: message.object("usage"),
                                  messageIDs: ids.compactMap(UUID.init(uuidString:)),
                                  cost: message.number("codeshepherd_turn_cost_usd").flatMap { $0.isFinite && $0 >= 0 ? Decimal($0) : nil },
                                  finalReply: finalReply)
            default:
                return nil
            }
        }
    }

    struct Event {
        enum Update {
            case approval(HumanRequest)
            case approvalCancelled(String?)
            case initialized(SessionLaunchReceipt)
            case task(JSONObject, id: String)
            case message(Message)
            case ended(interrupted: Bool, error: String?)
        }

        let sessionID: String
        let turn: String
        let update: Update
    }

    func event(_ message: JSONObject, origin: (String) -> SessionOrigin) -> Event? {
        guard let rawID = message.string("sessionId"), let turn = message.string("turnId") else { return nil }
        let sessionID = ClaudeCode.prefix + rawID
        let update: Event.Update
        switch message.string("event") {
        case "request/pending":
            guard let request = approval(from: message, thread: sessionID, turn: turn, origin: origin(sessionID)) else { return nil }
            update = .approval(request)
        case "request/cancelled": update = .approvalCancelled(message.string("requestId"))
        case "turn/message":
            guard let payload = message.object("message") else { return nil }
            if payload.string("type") == "system", payload.string("subtype") == "init" {
                update = .initialized(.init(model: payload.string("model"), approvalPolicy: payload.string("permissionMode"),
                                            runtimeVersion: payload.string("claude_code_version")))
            } else if payload.string("type") == "system", let id = payload.string("task_id") {
                update = .task(payload, id: id)
            } else {
                guard let message = Message(payload) else { return nil }
                update = .message(message)
            }
        case "turn/ended":
            update = .ended(interrupted: message["interrupted"] as? Bool == true, error: message.string("error"))
        default: return nil
        }
        return .init(sessionID: sessionID, turn: turn, update: update)
    }

    func models(cwd: String, runtime: ClaudeRuntime?, checkSDK: Bool) async throws -> [AgentModelChoice] {
        let configured = runtime?.models.map {
            AgentModelChoice(id: $0, name: $0, efforts: [], isDefault: $0 == runtime?.defaultModel)
        } ?? []
        if !checkSDK, !configured.isEmpty { return configured }
        var params: JSONObject = ["cwd": cwd]
        params["connectionEnvironment"] = runtime?.environment
        let result = try await client.call("models/list", params)
        guard let rows = result as? [JSONObject] else {
            throw RPCError.rejected("Claude Code returned no model catalog.")
        }
        if !configured.isEmpty, !rows.isEmpty { return configured }
        return rows.compactMap { row in
            guard let id = row.string("value"), let name = row.string("displayName") else { return nil }
            return .init(id: id, name: name, efforts: row["supportedEffortLevels"] as? [String] ?? [],
                         isDefault: id == "default")
        }
    }

    nonisolated static func failureDiagnostic(_ result: JSONObject) -> String? {
        let errors = (result["errors"] as? [String])?.filter { !$0.isEmpty }
        let detail = errors.flatMap { $0.isEmpty ? nil : $0.joined(separator: "\n") }
            ?? result.string("result").flatMap { $0.isEmpty ? nil : $0 }
        if let detail { return EvaluationPrivacy.redact(detail) }
        if let code = result.number("api_error_status"), let status = Int(exactly: code) {
            return "Claude Code reported HTTP \(status)."
        }
        return nil
    }

    nonisolated static func savedFailure(in messages: [JSONObject]) -> String? {
        for row in messages.reversed() {
            if row.string("type") == "user",
               let content = row.object("message")?["content"],
               content is String || (content as? [JSONObject])?.contains(where: {
                   $0.string("type") == "text" || $0.string("type") == "image"
               }) == true {
                break
            }
            if row.string("type") == "assistant", let message = row.object("message"),
               row["isApiErrorMessage"] as? Bool == true || message.string("model") == "<synthetic>" {
                let text = message.objects("content").compactMap { $0.string("text") }.joined(separator: "\n")
                if !text.isEmpty { return EvaluationPrivacy.redact(text) }
            }
        }
        return nil
    }

    func savedHistory(_ rows: [JSONObject], thread: String) -> (turns: [TurnSpan], activities: [Activity]) {
        var turns: [TurnSpan] = []
        var activities: [Activity] = []
        var turnID: String?
        var began: Date?
        var ended: Date?
        var toolIndices: [String: Int] = [:]

        func finishTurn() {
            guard let turnID else { return }
            turns.append(.init(id: turnID, thread: thread, started: began, finished: ended,
                               status: ended == nil ? "notLoaded" : "completed"))
        }

        func textContent(_ value: Any?) -> String? {
            if let text = value as? String { return EvaluationPrivacy.redact(text) }
            guard let blocks = value as? [JSONObject] else { return nil }
            let text = blocks.compactMap { $0.string("type") == "text" ? $0.string("text") : nil }
                .joined(separator: "\n\n")
            return text.isEmpty ? nil : EvaluationPrivacy.redact(text)
        }

        func append(_ item: JSONObject, turn: String, date: Date?) {
            if let activity = Activity(item: item, thread: thread, turn: turn, started: date, finished: date) {
                activities.append(activity)
            }
        }

        for row in rows {
            guard row.string("parent_tool_use_id") == nil, row.string("parent_agent_id") == nil,
                  let uuid = row.string("uuid"), let message = row.object("message") else { continue }
            let date = row.string("timestamp").flatMap { value in
                (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
                    ?? (try? Date.ISO8601FormatStyle().parse(value))
            }
            if row.string("type") == "user" {
                if let turnID {
                    for block in message.objects("content") where block.string("type") == "tool_result" {
                        guard let id = block.string("tool_use_id"), let index = toolIndices[id] else { continue }
                        let previous = activities[index]
                        let failed = block["is_error"] as? Bool == true
                        var item: JSONObject = ["id": id, "type": previous.kind, "status": failed ? "failed" : "completed"]
                        let output = textContent(block["content"])
                        if previous.kind == "commandExecution" {
                            item["command"] = previous.command
                            item["aggregatedOutput"] = output
                        } else {
                            item["tool"] = previous.title
                            item["result"] = output
                        }
                        if let resolved = Activity(item: item, thread: thread, turn: turnID,
                                                   started: previous.started, finished: date, previous: previous) {
                            activities[index] = resolved
                        }
                    }
                }
                let prompt = Self.savedPromptContent(message)
                guard !prompt.isEmpty else { continue }
                finishTurn()
                let newTurn = "claude-history:" + uuid
                turnID = newTurn
                began = date
                ended = nil
                toolIndices.removeAll(keepingCapacity: true)
                append(["id": uuid, "type": "userMessage", "content": prompt,
                        "evaluationSynthetic": row["isMeta"] as? Bool == true ||
                            row["isSynthetic"] as? Bool == true || row["isCompactSummary"] as? Bool == true],
                       turn: newTurn, date: date)
            } else if row.string("type") == "assistant" {
                if turnID == nil {
                    turnID = "claude-history:" + uuid
                    began = date
                }
                guard let turnID else { continue }
                let stopReason = message.string("stop_reason")
                let final = stopReason == "end_turn" || stopReason == "stop_sequence"
                for (index, block) in message.objects("content").enumerated() {
                    if block.string("type") == "text", let text = block.string("text") {
                        append(["id": uuid + "-\(index)", "type": "agentMessage", "text": EvaluationPrivacy.redact(text),
                                "phase": final ? "final_answer" : "commentary"], turn: turnID, date: date)
                    } else if block.string("type") == "tool_use", let id = block.string("id"),
                              let tool = block.string("name"), toolIndices[id] == nil {
                        var item: JSONObject = ["id": id, "type": "dynamicToolCall", "tool": tool, "status": "recorded"]
                        if ["Bash", "Shell"].contains(tool), let command = block.object("input")?.string("command") {
                            item["type"] = "commandExecution"
                            item["command"] = EvaluationPrivacy.redact(command)
                        } else if let input = block.object("input"), !input.isEmpty {
                            item["arguments"] = EvaluationPrivacy.redact(input.formattedJSON)
                        }
                        if let activity = Activity(item: item, thread: thread, turn: turnID, started: date, finished: nil) {
                            toolIndices[id] = activities.count
                            activities.append(activity)
                        }
                    }
                }
                if final { ended = date }
            }
        }
        finishTurn()
        return (turns, activities)
    }

    func listSessions() async throws -> [JSONObject]? {
        try await client.call("sessions/list") as? [JSONObject]
    }

    func evaluate(_ input: SessionEvaluationRuntimeInput, model: String,
                  runtime: ClaudeRuntime) async throws -> EvaluationJudgeExecutor.Receipt {
        var params: JSONObject = [
            "instructions": input.instructions, "context": input.context, "schema": input.schema,
            "model": model, "connectionEnvironment": runtime.environment
        ]
        if let content = input.claudeContent { params["content"] = content }
        let response = try await client.call("evaluation/run", params)
        guard let result = response as? JSONObject, let id = result.string("id"),
              let served = result.string("model"), let output = result.string("output") else {
            throw EvaluationJudgeExecutionError.invalidEnvelope
        }
        return .init(id: id, model: served, text: output,
                     inputTokens: result.number("inputTokens").flatMap(Int.init(exactly:)),
                     outputTokens: result.number("outputTokens").flatMap(Int.init(exactly:)),
                     reportedCostUSD: result.number("costUSD").flatMap { $0.isFinite && $0 >= 0 ? Decimal($0) : nil },
                     costEstimated: true)
    }

    func history(_ id: String, cwd: String?) async throws -> [JSONObject]? {
        var params: JSONObject = ["sessionId": id]
        if let cwd, !cwd.isEmpty { params["cwd"] = cwd }
        return try await client.call("sessions/read", params) as? [JSONObject]
    }

    func openingPrompt(_ id: String, cwd: String?) async throws -> String? {
        guard let rows = try await history(id, cwd: cwd) else { return nil }
        for row in rows where row.string("type") == "user" &&
            row.string("parent_tool_use_id") == nil && row.string("parent_agent_id") == nil {
            guard let message = row.object("message"), let uuid = row.string("uuid") else { continue }
            let prompt = Self.savedPromptContent(message)
            guard !prompt.isEmpty else { continue }
            let activity = Activity(item: ["id": uuid, "type": "userMessage", "content": prompt],
                                    thread: ClaudeCode.prefix + id, turn: uuid, started: nil, finished: nil)
            if let activity, activity.isUserAuthoredMessage { return activity.nonemptyRecallText }
        }
        return nil
    }

    private static func savedPromptContent(_ message: JSONObject) -> [JSONObject] {
        if let text = message.string("content"), !text.isEmpty {
            return [["type": "text", "text": EvaluationPrivacy.redact(text)]]
        }
        return message.objects("content").compactMap { block in
            guard let kind = block.string("type"), kind != "tool_result" else { return nil }
            if kind == "text", let text = block.string("text") {
                return ["type": kind, "text": EvaluationPrivacy.redact(text)]
            }
            return ["type": kind]
        }
    }

    func send(_ id: String, turn: String, cwd: String, text: String, resume: Bool,
              options: SessionLaunchOptions?, runtime: ClaudeRuntime?, messageID: UUID? = nil,
              confirmInputHandoff: Bool = false) async throws {
        var params: JSONObject = ["sessionId": id, "turnId": turn, "cwd": cwd, "text": text,
                                  "resume": resume, "sideQuestions": true]
        params["messageId"] = messageID?.uuidString.lowercased()
        if let model = options?.model { params["model"] = model }
        if let effort = options?.effort { params["effort"] = effort }
        params["connectionEnvironment"] = runtime?.environment
        if confirmInputHandoff { params["confirmInputHandoff"] = true }
        let response = try await client.call("turn/start", params)
        if confirmInputHandoff, (response as? JSONObject)?.string("status") != "accepted" {
            throw ClaudeTurnUnavailable.ending
        }
    }

    func releaseSide(_ id: String, turn: String) async {
        _ = try? await client.call("turn/releaseSide", ["sessionId": id, "turnId": turn])
    }

    func sideQuestion(_ id: String, turn: String, question: String) async throws -> String {
        let result = try await client.call("turn/sideQuestion", ["sessionId": id, "turnId": turn, "question": question])
        guard let answer = (result as? JSONObject)?.string("answer"),
              !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw EvaluationJudgeExecutionError.invalidEnvelope
        }
        return answer
    }

    func steer(_ id: String, turn: String, messageID: String, text: String) async throws {
        let response = try await client.call("turn/steer", ["sessionId": id, "turnId": turn,
                                                          "messageId": messageID, "text": text])
        if (response as? JSONObject)?.string("status") == "turnEnded" { throw ClaudeTurnUnavailable.ending }
    }

    private func approval(from event: JSONObject, thread: String, turn: String, origin: SessionOrigin) -> HumanRequest? {
        guard let id = event.string("requestId"), let tool = event.string("name") else { return nil }
        let input = event.object("input") ?? [:]
        let method = tool == "AskUserQuestion" ? "item/tool/requestUserInput"
            : input.string("file_path") != nil ? "item/fileChange/requestApproval" : "item/commandExecution/requestApproval"
        var params: JSONObject = ["threadId": thread, "turnId": turn, "itemId": id, "claudeTool": tool]
        if tool == "AskUserQuestion" {
            params["questions"] = input.objects("questions").compactMap { question -> JSONObject? in
                guard let title = question.string("question") else { return nil }
                return question.merging(["id": title]) { _, id in id }
            }
        } else {
            params["command"] = EvaluationPrivacy.redact(input.formattedJSON)
            params["approvalCommand"] = input.string("command").map(EvaluationPrivacy.redact) ??
                (tool + " " + EvaluationPrivacy.redact(input.formattedJSON))
            params["approvalFilePath"] = input.string("file_path")
            if tool == "WebFetch", let url = input.string("url"), let host = URL(string: url)?.host {
                params["networkApprovalContext"] = ["host": host]
            }
        }
        return HumanRequest(message: ["id": id, "method": method, "params": params], origin: origin)
    }

    func replyParameters(_ request: HumanRequest, result: JSONObject) -> JSONObject? {
        guard let turn = request.turn, let toolID = request.item else { return nil }
        var answers: JSONObject?
        if let submitted = result.object("answers") {
            answers = [:]
            for question in request.questions {
                guard let id = question.string("id"), let values = submitted.object(id)?["answers"] as? [String],
                      let first = values.first else { return nil }
                if question["multiSelect"] as? Bool == true { answers?[id] = values }
                else if values.count == 1 { answers?[id] = first }
                else { return nil }
            }
        }
        let decision = result.string("decision") == "decline" ? "deny" : "allow"
        guard answers != nil || result.string("decision") == "accept" || decision == "deny" else { return nil }
        var params: JSONObject = ["sessionId": request.origin.nativeID, "turnId": turn,
                                  "requestId": toolID, "decision": decision]
        if let answers { params["answers"] = answers }
        return params
    }

    func reply(_ params: JSONObject) async throws {
        _ = try await client.call("request/reply", params)
    }

    func stop(_ id: String, turn: String) async throws {
        _ = try await client.call("turn/stop", ["sessionId": id, "turnId": turn])
    }
}
