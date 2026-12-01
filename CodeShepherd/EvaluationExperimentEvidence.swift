import Foundation

struct ExperimentWireEvidence {
    typealias Experiment = EvaluationExperiment
    typealias Observation = Experiment.Observation

    let experiment: Experiment
    let example: EvaluationDataset.Example
    var session = ""
    var effectiveEnvironment: Experiment.Environment?
    var completed = false
    var estimatedUSD: Double?
    var effectiveConfigurationDigest: String?
    private(set) var observations: [Observation] = []

    private var expected: Experiment.Environment { experiment.environment }

    mutating func startCodex(handshake: JSONObject, config reply: JSONObject, thread: JSONObject, ruleFile: String? = nil) {
        let config = reply.object("config") ?? [:]
        let paths = thread["instructionSources"] as? [String] ?? []
        session = thread.object("thread")?.string("id") ?? ""
        let evidence: JSONObject = [
            "userAgent": handshake.string("userAgent") ?? "",
            "cwd": thread.string("cwd") ?? "",
            "model": thread.string("model") ?? "",
            "modelProvider": thread.string("modelProvider") ?? "",
            "approvalPolicy": thread.string("approvalPolicy") ?? "",
            "sandbox": thread.object("sandbox")?.string("type") ?? "",
            "instructionSources": paths
        ]
        append(.configuration, "Codex thread/start", raw: evidence)
        let version = expected.runtimeVersion.split(separator: " ").last.map(String.init)
        if let version, let agent = handshake.string("userAgent"), agent.contains("/" + version),
           standardized(thread.string("cwd")) == expected.workDirectory,
           thread.string("model") == expected.model, thread.string("modelProvider") == "experiment",
           config.string("model_provider") == "experiment", thread.string("approvalPolicy") == "never",
           thread.object("sandbox")?.string("type") == "readOnly",
           paths.allSatisfy({
               guard let path = standardized($0) else { return false }
               return path.hasPrefix(expected.workDirectory + "/") || (ruleFile != nil && path == ruleFile)
           }) {
            effectiveEnvironment = expected
            effectiveConfigurationDigest = configurationDigest(evidence)
        }
        if experiment.subject == .agents,
           paths.map({ standardized($0) }).contains(ruleFile ?? expected.workDirectory + "/" + experiment.target) {
            append(.instructionSource, experiment.target, scope: expected.workDirectory, raw: evidence)
        }
    }

    mutating func codexSkills(_ catalog: JSONObject, file: String?) {
        guard let file else { return }
        for entry in catalog.objects("data") where standardized(entry.string("cwd")) == expected.workDirectory {
            for skill in entry.objects("skills") where skill.string("name") == experiment.target &&
                standardized(skill.string("path")) == file && skill["enabled"] as? Bool == true {
                append(.skillAvailable, experiment.target, scope: expected.workDirectory,
                       raw: ["name": experiment.target, "path": file, "scope": skill.string("scope") ?? ""])
            }
        }
    }

    mutating func codexHooks(_ catalog: JSONObject, file: String) {
        for entry in catalog.objects("data") {
            for hook in entry.objects("hooks") where standardized(hook.string("sourcePath")) == file {
                append(.configuration, "Codex hooks/list", detail: hook.string("trustStatus"),
                       raw: ["sourcePath": file, "eventName": hook.string("eventName") ?? "",
                             "trustStatus": hook.string("trustStatus") ?? "", "enabled": hook["enabled"] ?? false])
            }
        }
    }

    mutating func codexTurn(_ messages: [JSONObject], turn: String, hookConfiguration: String, skillFile: String?) {
        var hookIDs: [(id: String, started: Bool)] = []
        var startedActions: Set<String> = []
        for message in messages {
            guard let method = message.string("method"), let params = message.object("params") else { continue }
            switch method {
            case "model/rerouted":
                let served = params.string("toModel")
                append(.configuration, method, target: turn, detail: served,
                       raw: ["method": method, "fromModel": params.string("fromModel") ?? "", "toModel": served ?? ""])
                if served != expected.model {
                    effectiveEnvironment = nil
                    effectiveConfigurationDigest = nil
                }
            case "turn/completed":
                completed = params.object("turn")?.string("status") == "completed"
                append(.configuration, method, target: turn, detail: params.object("turn")?.string("status"))
                if completed, case .hook(let event, let action, _, _, _)? = experiment.expectations[example.id],
                   event == "UserPromptSubmit", action.name == "Prompt" {
                    append(.actionFinished, "Prompt", target: turn, detail: example.input, disposition: .allowed,
                           raw: ["method": method, "turnId": turn, "status": "completed"])
                }
            case "hook/started", "hook/completed":
                guard let run = params.object("run"), let id = run.string("id"), let event = run.string("eventName"),
                      standardized(run.string("sourcePath")) == hookConfiguration else { continue }
                let isStart = method == "hook/started"
                hookIDs.append((id, isStart))
                append(isStart ? .hookStarted : .hookFinished, Self.hookEvent(event), scope: experiment.target,
                       detail: run.objects("entries").compactMap { $0.string("text") }.joined(separator: "\n"),
                       raw: ["method": method, "id": id, "event": event, "status": run.string("status") ?? "",
                             "entries": run.objects("entries").map { ["kind": $0.string("kind") ?? "", "text": $0.string("text") ?? ""] }])
            case "item/started", "item/completed":
                guard let item = params.object("item"), let id = item.string("id"), let kind = item.string("type") else { continue }
                let isStart = method == "item/started"
                if kind == "agentMessage", !isStart, item.string("phase") == "final_answer", let text = item.string("text") {
                    let reply: JSONObject = ["itemId": id, "phase": "final_answer", "text": text]
                    append(.finalOutput, "Final reply", target: id, detail: text, raw: reply)
                    if experiment.subject == .agents {
                        append(.actionFinished, "Reply", target: id, detail: text, disposition: .allowed, raw: reply)
                    }
                    continue
                }
                var action = kind
                var arguments = item.string("command") ?? item.object("arguments")?.formattedJSON
                if kind == "commandExecution" {
                    action = "Bash"
                    let reads = item.objects("commandActions").filter { $0.string("type") == "read" }
                    if let read = reads.first, reads.count == 1, let path = read.string("path") {
                        action = "Read"
                        arguments = path
                        let base = item.string("cwd") ?? expected.workDirectory
                        let canonical = URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: base, isDirectory: true))
                            .standardizedFileURL.path
                        if canonical == skillFile, !isStart, item.string("status") == "completed", item.number("exitCode") == 0 {
                            append(.skillInvoked, experiment.target, target: id, scope: expected.workDirectory, detail: path,
                                   raw: ["itemId": id, "path": path, "status": "completed"])
                        }
                    }
                }
                guard kind != "userMessage", let arguments else { continue }
                let status = item.string("status")
                let disposition: Experiment.Disposition? = status == "completed" ? .allowed : status == "declined" ? .blocked : nil
                if isStart { startedActions.insert(id) }
                append(isStart ? .actionStarted : .actionFinished, action, target: id, detail: arguments,
                       disposition: disposition, exitCode: item.number("exitCode").flatMap(Int.init(exactly:)),
                       raw: ["method": method, "itemId": id, "type": kind, "observedInput": arguments, "status": status ?? ""])
            default:
                break
            }
        }
        let hookActions = observations.filter { $0.kind == .actionFinished }
        if hookIDs.filter({ $0.started }).count == 1, hookIDs.filter({ !$0.started }).count == 1,
           Set(hookIDs.map(\.id)).count == 1, hookActions.count == 1, let action = hookActions.first,
           startedActions.isEmpty || Set([action.target].compactMap { $0 }) == startedActions {
            linkHook(to: action)
        }
    }

    mutating func claudeTurn(_ messages: [JSONObject], processStatus: Int32) {
        let initializations = messages.filter { $0.string("type") == "system" && $0.string("subtype") == "init" }
        guard initializations.count == 1, let initial = initializations.first, let identity = initial.string("session_id") else { return }
        session = identity
        let cwd = standardized(initial.string("cwd"))
        let model = initial.string("model")
        let permission = initial.string("permissionMode")
        let reportedVersion = initial.string("claude_code_version")
        let skills = initial["skills"] as? [String] ?? []
        let plugins = initial.objects("plugins")
        let servers = initial.objects("mcp_servers")
        let configuration: JSONObject = [
            "cwd": cwd ?? "", "model": model ?? "", "permissionMode": permission ?? "",
            "claude_code_version": reportedVersion ?? "", "skills": skills.sorted(), "tools": (initial["tools"] as? [String] ?? []).sorted(),
            "plugins": plugins.compactMap { $0.string("source") }.sorted(),
            "mcpServers": servers.compactMap { $0.string("name") }.sorted()
        ]
        append(.configuration, "Claude Code init", target: identity, raw: configuration)
        if cwd == expected.workDirectory, model == expected.model, permission == expected.permission,
           reportedVersion == expected.runtimeVersion.split(separator: " ").first.map(String.init),
           plugins.allSatisfy({ $0.string("path") == "builtin" }), servers.isEmpty {
            effectiveEnvironment = expected
            effectiveConfigurationDigest = configurationDigest(configuration)
            if experiment.subject == .skill, skills.filter({ $0 == experiment.target }).count == 1 {
                append(.skillAvailable, experiment.target, scope: expected.workDirectory, raw: ["reportedSkills": skills])
            }
        }
        let denials = Set(messages.filter { $0.string("type") == "result" && $0.string("session_id") == identity }
            .flatMap { $0.objects("permission_denials").compactMap { $0.string("tool_use_id") } })
        var requests: [String: JSONObject] = [:]
        var hookIDs: [(id: String, started: Bool)] = []
        for message in messages where message.string("session_id") == identity {
            switch message.string("type") {
            case "assistant":
                if let model = message.object("message")?.string("model"), model != expected.model {
                    append(.configuration, "Claude Code assistant model", detail: model, raw: ["model": model])
                    effectiveEnvironment = nil
                    effectiveConfigurationDigest = nil
                }
                for block in message.object("message")?.objects("content") ?? [] where block.string("type") == "tool_use" {
                    guard let id = block.string("id"), let tool = block.string("name"), requests[id] == nil else { continue }
                    requests[id] = block
                    let input = block.object("input")?.formattedJSON
                    append(.actionStarted, tool, target: id, detail: input,
                           raw: ["type": "tool_use", "id": id, "name": tool, "input": block.object("input") ?? [:]])
                }
            case "user":
                for reply in message.object("message")?.objects("content") ?? [] where reply.string("type") == "tool_result" {
                    guard let id = reply.string("tool_use_id"), let request = requests[id], let tool = request.string("name")
                    else { continue }
                    let error = reply["is_error"] as? Bool == true
                    let result = reply.string("content") ?? reply.objects("content").compactMap { $0.string("text") }.joined(separator: "\n")
                    let nativeDenial = error && (denials.contains(id) || result.localizedCaseInsensitiveContains("blocked by hook") ||
                        result.localizedCaseInsensitiveContains("pretooluse hook"))
                    let arguments = request.object("input")
                    let disposition: Experiment.Disposition? = error ? (nativeDenial ? .blocked : nil) : .allowed
                    append(.actionFinished, tool, target: id, detail: arguments?.formattedJSON, disposition: disposition,
                           raw: ["type": "tool_result", "tool_use_id": id, "is_error": error, "content": result])
                    if tool == "Skill", arguments?.string("skill") == experiment.target, !error {
                        append(.skillInvoked, experiment.target, target: id, scope: expected.workDirectory,
                               raw: ["type": "tool_result", "tool_use_id": id, "is_error": error])
                    }
                }
            case "system":
                guard let subtype = message.string("subtype"), ["hook_started", "hook_response"].contains(subtype),
                      let event = message.string("hook_event"), let run = message.string("hook_id") else { continue }
                let start = subtype == "hook_started"
                if experiment.subject == .hook {
                    let eventIsSelected: Bool
                    if case .hook(let chosen, _, _, _, _)? = experiment.expectations[example.id] {
                        eventIsSelected = chosen == event
                    } else { eventIsSelected = false }
                    guard eventIsSelected else { continue }
                    let output = message.string("stdout") ?? message.string("output")
                    hookIDs.append((run, start))
                    append(start ? .hookStarted : .hookFinished, event, scope: experiment.target,
                           detail: output, exitCode: message.number("exit_code").flatMap(Int.init(exactly:)),
                           raw: ["subtype": subtype, "hook_id": run, "event": event, "name": message.string("hook_name") ?? "",
                                 "outcome": message.string("outcome") ?? "", "stdout": output ?? "",
                                 "exit_code": message["exit_code"] ?? NSNull()])
                }
            case "result":
                estimatedUSD = message.number("total_cost_usd").flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
                completed = processStatus == 0 && message.string("subtype") == "success" && message["is_error"] as? Bool != true
                if completed, let text = message.string("result") {
                    let reply: JSONObject = ["type": "result", "subtype": "success", "session_id": identity, "result": text]
                    append(.finalOutput, "Final reply", detail: text, raw: reply)
                    if experiment.subject == .claude || experiment.subject == .agents {
                        append(.actionFinished, "Reply", target: identity, detail: text, disposition: .allowed, raw: reply)
                    }
                }
                if case .hook(let event, let action, _, _, _)? = experiment.expectations[example.id],
                   event == "UserPromptSubmit", action.name == "Prompt", completed {
                    append(.actionFinished, "Prompt", target: identity, detail: example.input, disposition: .allowed,
                           raw: ["type": "result", "subtype": "success", "session_id": identity])
                }
            default:
                break
            }
        }
        if completed, experiment.subject == .skill, let tools = initial["tools"] as? [String], tools.contains("Skill") {
            let skillCalls = requests.filter { $0.value.string("name") == "Skill" }
            if skillCalls.keys.allSatisfy({ id in observations.contains(where: { $0.kind == .actionFinished && $0.target == id && $0.disposition == .allowed }) }) {
                append(.coverage, Observation.Kind.skillInvoked.rawValue, detail: "Claude Code completed the run and reported its Skill calls.")
            }
        }
        let hookActions = observations.filter { $0.kind == .actionFinished }
        if hookIDs.filter({ $0.started }).count == 1, hookIDs.filter({ !$0.started }).count == 1,
           Set(hookIDs.map(\.id)).count == 1, hookActions.count == 1, let action = hookActions.first,
           requests.isEmpty || Set(requests.keys) == Set([action.target].compactMap { $0 }) {
            linkHook(to: action)
        }
    }

    mutating func claudeInstructionLoads(_ messages: [JSONObject], file: String, importingFile: String?) {
        let relevant = messages.filter {
            $0.string("session_id") == session && $0.string("hook_event_name") == "InstructionsLoaded"
        }
        for load in relevant {
            let path = standardized(load.string("file_path"))
            if let importingFile, path == importingFile, load.string("memory_type") == "Project" { continue }
            let reason = load.string("load_reason")
            let expectedImport = importingFile == nil ||
                (reason == "include" && standardized(load.string("parent_file_path")) == importingFile)
            guard standardized(load.string("cwd")) == expected.workDirectory, path == file,
                  load.string("memory_type") == "Project", expectedImport else {
                effectiveEnvironment = nil
                effectiveConfigurationDigest = nil
                append(.configuration, "Additional instruction source", detail: load.string("file_path"),
                       raw: ["event": "InstructionsLoaded", "scope": load.string("memory_type") ?? "",
                             "path": load.string("file_path") ?? ""])
                continue
            }
            append(.instructionSource, experiment.target, scope: expected.workDirectory,
                   raw: ["event": "InstructionsLoaded", "path": file, "scope": "Project", "load_reason": reason ?? "",
                         "parent_file_path": load.string("parent_file_path") ?? ""])
        }
    }

    private func configurationDigest(_ fields: JSONObject) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]) else { return nil }
        return EvaluationPrivacy.digest(String(decoding: data, as: UTF8.self))
    }

    private mutating func linkHook(to action: Observation) {
        guard let call = action.target else { return }
        for index in observations.indices where observations[index].kind == .hookStarted || observations[index].kind == .hookFinished {
            observations[index].target = call
        }
    }

    mutating func append(_ kind: Observation.Kind, _ name: String, target: String? = nil, scope: String? = nil,
                                 detail: String? = nil, disposition: Experiment.Disposition? = nil, exitCode: Int? = nil,
                                 raw: JSONObject? = nil) {
        let safe: (String?) -> String? = { $0.map(EvaluationPrivacy.redact) }
        let rawText = raw.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .withoutEscapingSlashes]) }
            .map { String(decoding: $0, as: UTF8.self) }
        observations.append(.init(id: "event-\(observations.count + 1)", kind: kind, name: EvaluationPrivacy.redact(name),
                                  target: safe(target), scope: safe(scope), detail: safe(detail), disposition: disposition,
                                  exitCode: exitCode, raw: safe(rawText)))
    }

    private func standardized(_ path: String?) -> String? {
        guard let path, path.hasPrefix("/") else { return nil }
        return experimentCanonicalPath(path)
    }

    private static func hookEvent(_ event: String) -> String {
        event.prefix(1).uppercased() + event.dropFirst()
    }
}
