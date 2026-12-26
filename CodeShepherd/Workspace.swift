import Foundation
import SwiftUI

struct SessionLaunchOptions: Codable, Equatable {
    var model: String?
    var effort: String?
    var claudeRuntimeID: String?
}

struct SessionShellCommand: Codable, Identifiable, Sendable {
    struct Result: Codable, Sendable {
        let output: String
        let exitStatus: Int32
        let signal: Bool
    }

    let id: UUID
    let command: String
    let started: Date
    var result: Result?
    var launchError: String?

    static func run(_ command: String, directory: String) async throws -> Result {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Swift.Result { try runProcess(command, directory: directory) })
            }
        }
    }

    private static func runProcess(_ command: String, directory: String) throws -> Result {
        let files = FileManager.default
        let temporary = files.temporaryDirectory.appending(path: UUID().uuidString)
        try files.createDirectory(at: temporary, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: temporary) }
        let output = temporary.appending(path: "output")
        try Data().write(to: output)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }

        let process = Process()
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh"
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-c", command]
        process.currentDirectoryURL = URL(fileURLWithPath: directory, isDirectory: true)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = handle
        try process.run()
        process.waitUntilExit()
        return try Result(output: String(decoding: Data(contentsOf: output), as: UTF8.self),
                          exitStatus: process.terminationStatus, signal: process.terminationReason == .uncaughtSignal)
    }
}

struct CodexSlashCommand: Identifiable, Equatable {
    static let goal = Self(name: "goal", detail: "Set a Codex goal", skillPath: nil)

    let name: String
    let detail: String
    let skillPath: String?
    var purpose: String? = nil

    var id: String { skillPath ?? name }

    var shortName: Substring? {
        name.firstIndex(of: ":").map { name[name.index(after: $0)...] }
    }

    func matchesPrefix(_ prefix: String) -> Bool {
        let skill = shortName ?? name[...]
        return name.hasPrefix(prefix) || skill.hasPrefix(prefix) ||
            (!prefix.contains(":") && skill.split(separator: "-").contains { $0.hasPrefix(prefix) })
    }

    var skillInput: JSONObject? {
        skillPath.map { ["type": "skill", "name": name, "path": $0] }
    }

    static func token(in text: String) -> (name: String, rest: Substring)? {
        let firstLine = text.drop(while: { $0 == " " || $0 == "\t" })
        guard firstLine.first == "/" else { return nil }
        let input = firstLine.dropFirst()
        let name = input.prefix(while: { !$0.isWhitespace })
        guard name.allSatisfy(isNameCharacter) else { return nil }
        return (String(name), input.dropFirst(name.count))
    }

    struct Mention: Equatable {
        let query: String
        let range: NSRange
        let leading: Bool
    }

    static func mention(in text: String, at offset: Int) -> Mention? {
        guard offset >= 0, let caret = Range(NSRange(location: offset, length: 0), in: text)?.lowerBound else { return nil }
        let run = text[..<caret].reversed().prefix { !$0.isWhitespace }
        guard let slash = run.firstIndex(of: "/").map({ text.index(before: $0.base) }) else { return nil }
        let prefix = text[text.index(after: slash)..<caret]
        guard prefix.allSatisfy(isNameCharacter) else { return nil }
        let startOfRun = run.endIndex.base
        guard !text[startOfRun..<slash].contains("/") else { return nil }
        let suffix = text[caret...].prefix(while: isNameCharacter)
        guard suffix.endIndex == text.endIndex || text[suffix.endIndex] != "/" else { return nil }
        return Mention(query: String(prefix), range: NSRange(slash..<suffix.endIndex, in: text),
                       leading: text[..<slash].allSatisfy { $0 == " " || $0 == "\t" })
    }

    func ranges(in text: String) -> [NSRange] {
        var matches: [NSRange] = []
        var cursor = text.startIndex
        while let range = text.range(of: "/" + name, range: cursor..<text.endIndex) {
            if range.upperBound == text.endIndex ||
                (!Self.isNameCharacter(text[range.upperBound]) && text[range.upperBound] != "/") {
                matches.append(NSRange(range, in: text))
            }
            cursor = range.upperBound
        }
        return matches
    }

    // Reserve Codex CLI slash commands even when a plugin has a matching short name.
    // https://developers.openai.com/codex/cli/slash-commands/
    private static let builtins = Set("""
        quit exit permissions approve config tui export recap compact cd pwd cwd worktree daemon
        warnings model status presets fast statusline daybreak voice plan goal experimental memories
        skills import clear archive delete ide vim setup-default-sandbox copy raw usage debug-config
        title theme pets pet keymap ps stop clean diff mention new rename resume fork app side init
        review mcp apps plugins hooks agents subagents feedback logout cloud cloud-environment
        ide-context local project reasoning
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    // Keep replacements tied to the original ranges, including repeated mentions.
    // Skip literal code and quoted examples. Never match a path component.
    static func skillTokens(in text: String) -> [(range: Range<String.Index>, name: String, slash: Bool)] {
        var tokens: [(Range<String.Index>, String, Bool)] = []
        var cursor = text.startIndex
        while cursor < text.endIndex {
            let start = cursor
            let character = text[cursor]
            text.formIndex(after: &cursor)
            let previous = start == text.startIndex ? nil : text[text.index(before: start)]
            let boundary = previous.map {
                $0.isWhitespace || "，。：！？（、".contains($0) || (!$0.isASCII && $0.isLetter)
            } ?? true
            if character == "`" || (boundary && (character == "\"" || character == "'")) {
                let delimiter = character == "`" ? String(text[start...].prefix { $0 == character }) : String(character)
                let end = text.index(start, offsetBy: delimiter.count)
                if let close = text.range(of: delimiter, range: end..<text.endIndex) {
                    cursor = close.upperBound
                }
                continue
            }
            guard boundary, character == "/" || character == "$" else { continue }
            let nameStart = cursor
            while cursor < text.endIndex && isNameCharacter(text[cursor]) {
                text.formIndex(after: &cursor)
            }
            while cursor > nameStart, ".:".contains(text[text.index(before: cursor)]) {
                text.formIndex(before: &cursor)
            }
            guard nameStart < cursor, cursor == text.endIndex || text[cursor].isWhitespace ||
                    ".:,!?;)]}，。！？、；）".contains(text[cursor]) else { continue }
            let name = String(text[nameStart..<cursor])
            if character == "/" && builtins.contains(name) { continue }
            tokens.append((start..<cursor, name, character == "/"))
        }
        return tokens
    }

    private static func isNameCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || "-_.:".contains(character)
    }
}

struct Session: Identifiable, Codable, Equatable {
    private static let guardianTitle = "Guardian review"

    let id: String
    var title: String
    var cwd: String
    var parent: String?
    var alias: String?
    var status: String
    var flags: [String]
    var created: Date?
    var updated: Date?
    var conversationID: String?
    var origin: SessionOrigin?
    var launchReceipt: SessionLaunchReceipt?
    var evaluationOpeningGoal: SessionEvaluation.OpeningGoal?
    // Local only. A steer can share its turn with a different skill invocation.
    fileprivate(set) var submittedSkillPurposes: [String: String]?

    private static func skillKey(turn: String, texts: [String], name: String, path: String) -> String {
        let fields = [turn, name, path] + texts
        return EvaluationPrivacy.digest(fields.map { "\($0.utf8.count):\($0)" }.joined())
    }

    mutating func rememberSkills(_ skills: [CodexSlashCommand], turn: String, texts: [String]) {
        let redacted = texts.map(EvaluationPrivacy.redact)
        for skill in skills {
            guard let path = skill.skillPath,
                  let purpose = skill.purpose?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !purpose.isEmpty else { continue }
            let key = Self.skillKey(turn: turn, texts: redacted, name: skill.name, path: path)
            if submittedSkillPurposes == nil { submittedSkillPurposes = [:] }
            submittedSkillPurposes?[key] = EvaluationPrivacy.redact(purpose)
        }
    }

    func submittedPurpose(for source: SessionEvaluation.Source, name: String, path: String) -> String? {
        guard let submittedSkillPurposes else { return nil }
        let texts = (source.parts ?? []).filter { $0.type == "text" }.compactMap(\.text)
        return submittedSkillPurposes[Self.skillKey(turn: source.turn, texts: texts, name: name, path: path)]
    }
    var platform: AgentPlatform { (origin ?? .legacy(id)).platform }
    var claudeManaged: Bool?
    var isIdleClaudeTerminal: Bool { status == "terminalIdle" || status == "terminalOpen" }
    var claudeLaunchOptions: SessionLaunchOptions?
    var claudeRuntimeEndpoint: String?
    var claudeRuntimeName: String?
    var guardianReview: Bool?

    init?(_ data: JSONObject) {
        guard let id = data.string("id") else { return nil }
        self.id = id
        origin = .local(.codex, id: id)
        title = [data.string("name"), data.string("preview")].compactMap { $0 }.first { !$0.isEmpty } ?? "Untitled session"
        cwd = data.string("cwd") ?? ""
        alias = data.string("agentNickname") ?? data.string("agentRole")
        let source = data.object("source")
        let subagent = source?.object("subAgent")
        let spawn = subagent?.object("thread_spawn")
        parent = data.string("parentThreadId") ?? spawn?.string("parent_thread_id") ?? spawn?.string("parentThreadId")
        if data.string("threadSource") == "guardian_review" {
            guardianReview = true
        } else if source != nil || data.string("source") != nil {
            guardianReview = subagent?.string("other") == "guardian"
        }
        status = data.object("status")?.string("type") ?? "notLoaded"
        flags = data.object("status")?["activeFlags"] as? [String] ?? []
        created = data.number("createdAt").map { Date(timeIntervalSince1970: $0) }
        updated = data.number("updatedAt").map { Date(timeIntervalSince1970: $0) }
        conversationID = data.string("sessionId")
        launchReceipt = SessionLaunchReceipt(codexThread: data)
    }

    init(id: String, title: String, cwd: String, parent: String? = nil, alias: String? = nil, status: String = "notLoaded") {
        self.id = id
        origin = .legacy(id)
        self.title = title
        self.cwd = cwd
        self.parent = parent
        self.alias = alias
        self.status = status
        flags = []
    }

    var hasLegacyGuardianTitle: Bool {
        title.caseInsensitiveCompare(Self.guardianTitle) == .orderedSame ||
            alias?.caseInsensitiveCompare(Self.guardianTitle) == .orderedSame
    }

    var isGuardianReview: Bool { guardianReview ?? (parent != nil && hasLegacyGuardianTitle) }
    var titleForLane: String { isGuardianReview ? Self.guardianTitle : alias ?? (parent == nil ? "Main agent" : title) }
}

struct ActivityDiagnostics: Codable {
    struct Message: Codable {
        let kind: String
        let text: String
    }

    var label: String? = nil
    var handler: String? = nil
    var linkedItem: String? = nil
    var messages: [Message] = []
    var input: String? = nil
    var output: String? = nil

    static func hook(_ value: JSONObject, id: String) -> Self {
        let source = value.string("sourcePath") ?? ""
        let marker = ":" + source
        let split = source.isEmpty ? nil : id.range(of: marker + ":")
        let identity = split ?? (source.isEmpty || !id.hasSuffix(marker) ? nil :
            id.index(id.endIndex, offsetBy: -marker.count)..<id.endIndex)
        let handler = identity.map {
            String(id[..<(split == nil ? $0.upperBound : id.index(before: $0.upperBound))])
        } ?? value.string("handlerId") ?? id
        let suffix = split.map { String(id[$0.upperBound...]) }
        let linkedItem = value.string("toolUseId") ?? suffix.flatMap { suffix in
            guard !suffix.isEmpty else { return nil }
            if let slash = suffix.lastIndex(of: "/"),
               UUID(uuidString: String(suffix[suffix.index(after: slash)...])) != nil {
                return String(suffix[..<slash])
            }
            return suffix
        }
        return .init(label: value.string("handlerName") ?? value.string("statusMessage"), handler: handler, linkedItem: linkedItem,
                     messages: value.objects("entries").compactMap {
            guard let kind = $0.string("kind"), let text = $0.string("text"), !text.isEmpty else { return nil }
            return Message(kind: kind, text: text)
        })
    }

    static func cachedHook(source: String?, item: String) -> Self {
        let id = item.hasPrefix("hook:") ? String(item.dropFirst(5)) : item
        return hook(["sourcePath": source ?? ""], id: id)
    }

    static func hookTitle(_ title: String, source: String?, label: String?, handler: String?) -> String {
        if let label, !label.isEmpty { return title + " · " + label }
        if let handler, let source, !source.isEmpty,
           let index = handler.split(separator: ":", maxSplits: 2).dropFirst().first.flatMap({ Int($0) }),
           index >= 0, index < Int.max {
            return title + " · " + URL(fileURLWithPath: source).lastPathComponent + " #" + String(index + 1)
        }
        return title
    }
}

struct SessionIssue: Codable {
    let title: String
    let message: String
    let turn: String?
}

struct Activity: Identifiable {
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
    let toolServer: String?
    let skillReadPaths: [String]?
    let diagnostics: ActivityDiagnostics?
    let started: Date?
    var finished: Date?
    fileprivate(set) var finishedWithTurn: Bool?
    let result: String?
    let changes: [JSONObject]
    fileprivate(set) var delegation: AgentHandoff?
    var failed: Bool {
        switch result {
        case "failed", "declined", "errored", "interrupted", "blocked", "stopped": true
        default: false
        }
    }
    var diagnosticTitle: String {
        if kind == "hookRun" {
            return ActivityDiagnostics.hookTitle(title, source: detail, label: diagnostics?.label,
                                                 handler: diagnostics?.handler)
        }
        if let toolServer, !toolServer.isEmpty { return toolServer + " / " + title }
        return title
    }
    var statusLabel: String? {
        if isRunning { return "Running" }
        if finishedWithTurn == true, result == "running" || result == "inProgress" { return "Ended with turn" }
        if let exitCode, exitCode != 0, result == nil || result == "completed" { return "Failed" }
        return result?.capitalized
    }
    var isSteeredUserMessage: Bool {
        clientMessageID?.hasPrefix(Self.steeredMessagePrefix) == true
    }
    var deliveryCheckID: String? {
        guard kind == "userMessage" else { return nil }
        let prefix = SessionEvaluation.deliveryCheckPrefix
        let marker = clientMessageID?.hasPrefix(prefix) == true ? clientMessageID :
            detail?.split(separator: "\n", maxSplits: 1).first.map(String.init)
        guard let marker, marker.hasPrefix(prefix),
              UUID(uuidString: String(marker.dropFirst(prefix.count))) != nil else { return nil }
        return marker
    }
    fileprivate static let steeredMessagePrefix = "codeshepherd-steer:"
    fileprivate static let queuedMessagePrefix = "codeshepherd-queue:"

    var workflowMessageID: UUID? {
        guard let clientMessageID else { return nil }
        if isSteeredUserMessage {
            return UUID(uuidString: String(clientMessageID.dropFirst(Self.steeredMessagePrefix.count)))
        }
        return queuedMessageID ?? UUID(uuidString: clientMessageID)
    }

    var queuedMessageID: UUID? {
        guard let clientMessageID, clientMessageID.hasPrefix(Self.queuedMessagePrefix) else { return nil }
        return UUID(uuidString: String(clientMessageID.dropFirst(Self.queuedMessagePrefix.count)))
    }

    var claudeMessageQualifier: String? {
        guard kind == "userMessage", ClaudeCode.contains(thread) else { return nil }
        if isSteeredUserMessage { return "Steer" }
        return queuedMessageID == nil ? nil : "Queue"
    }

    init?(item value: JSONObject, thread: String, turn: String, started: Date?, finished: Date?,
          previous: Activity? = nil) {
        guard let item = value.string("id"), let kind = value.string("type"),
              kind != "reasoning" else { return nil }
        id = thread + "/" + turn + "/" + item
        self.thread = thread
        self.turn = turn
        self.item = item
        self.kind = kind
        messagePhase = kind == "agentMessage" ? value.string("phase") : nil
        clientMessageID = kind == "userMessage" ? (value.string("clientId") ?? previous?.clientMessageID) : nil
        evaluationSynthetic = value["evaluationSynthetic"] as? Bool ?? previous?.evaluationSynthetic
        let messageContent = kind == "userMessage" ? value.objects("content") : []
        evaluationSourceParts = kind == "userMessage" ? messageContent.compactMap(SessionEvaluation.Source.Part.init) : nil
        mixedMessageText = messageContent.contains { $0.string("type") != "text" }
            ? messageContent.filter { $0.string("type") == "text" }.compactMap { $0.string("text") }.joined(separator: "\n\n")
            : nil
        self.started = started
        self.finished = finished
        finishedWithTurn = nil
        result = value.string("status") ?? (value["success"] as? Bool).map { $0 ? "completed" : "failed" }
        changes = value.objects("changes")
        delegation = AgentHandoff(value, thread: thread)
        command = kind == "commandExecution" ? value.string("command") ?? previous?.command : nil
        commandWorkingDirectory = kind == "commandExecution"
            ? value.string("cwd") ?? previous?.commandWorkingDirectory : nil
        fileReadPaths = kind == "commandExecution"
            ? (value["commandActions"] as? [JSONObject])?.compactMap { action in
                guard action.string("type") == "read", let path = action.string("path"), !path.isEmpty else {
                    return nil
                }
                return path
            } ?? previous?.fileReadPaths : nil
        if kind == "commandExecution", let output = value.string("aggregatedOutput") {
            // Wire JSON strings can be backed by NSString. Convert once before cache checkpoints.
            if !output.isContiguousUTF8, let bytes = (output as NSString).data(using: String.Encoding.utf8.rawValue) {
                commandOutput = String(decoding: bytes, as: UTF8.self)
            } else {
                commandOutput = output
            }
        } else {
            commandOutput = nil
        }
        exitCode = kind == "commandExecution" || kind == "hookRun"
            ? value.number("exitCode").flatMap { Int(exactly: $0) } : nil
        reportedDuration = value.number("durationMs").flatMap { $0.isFinite && $0 >= 0 ? $0 / 1000 : nil }
        toolServer = kind == "mcpToolCall" ? value.string("server") : nil
        let skillPaths = fileReadPaths?.filter { ($0 as NSString).lastPathComponent == "SKILL.md" }
            ?? previous?.skillReadPaths ?? []
        skillReadPaths = skillPaths.isEmpty ? nil : skillPaths
        switch kind {
        case "hookRun":
            diagnostics = ActivityDiagnostics.hook(value, id: value.string("runtimeHookId") ?? item)
        case "mcpToolCall", "dynamicToolCall", "imageGeneration", "runtimeIssue":
            let arguments = value["arguments"].flatMap(Self.diagnosticJSON) ?? value.string("savedDiagnosticInput")
            let error = value.object("error")?.string("message") ?? value.string("error")
                ?? value["failure"].flatMap(Self.diagnosticJSON)
            let output = value["contentItems"].flatMap { content -> String? in
                if let items = content as? [JSONObject] {
                    let text = items.compactMap { $0.string("text") }.joined(separator: "\n")
                    if !text.isEmpty { return text }
                    return items.isEmpty ? nil : items.compactMap { $0.string("type") }.joined(separator: ", ")
                }
                return Self.diagnosticJSON(content)
            } ?? value["result"].flatMap(Self.diagnosticJSON)
            diagnostics = .init(messages: error.map { [.init(kind: "error", text: $0)] } ?? [],
                                input: arguments, output: output)
        default:
            diagnostics = nil
        }
        switch kind {
        case "commandExecution":
            let action = value.objects("commandActions").first
            if let path = skillPaths.first {
                let skill = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
                title = skill.isEmpty ? "Read SKILL.md" : "Read skill · " + skill
            } else {
                switch action?.string("type") {
                case "read": title = "Read " + (action?.string("name") ?? "file")
                case "search": title = "Search files"
                case "listFiles": title = "List files"
                default:
                    title = value["commandActions"] == nil ? previous?.title ?? command ?? "Run command"
                        : command ?? "Run command"
                }
            }
            detail = nil
        case "hookRun":
            title = "Hook · " + (value.string("eventName") ?? "Run")
            detail = value.string("sourcePath")
        case "userMessage":
            title = "Your message"
            var markers: Set<String> = []
            if messageContent.contains(where: { $0.string("type") == "skill" }) {
                for text in messageContent.compactMap({ $0.string("text") }) {
                    for token in CodexSlashCommand.skillTokens(in: text) where !token.slash {
                        markers.insert(token.name)
                    }
                }
            }
            detail = messageContent.compactMap { content in
                if content.string("type") == "text" { return content.string("text") }
                if content.string("type") == "skill", let name = content.string("name"), markers.contains(name) { return nil }
                return content.string("name") ?? "Attachment"
            }.joined(separator: "\n\n")
        case "fileChange":
            title = changes.count == 1 ? "Edit " + URL(fileURLWithPath: changes.first?.string("path") ?? "file").lastPathComponent : "Edit files"
            detail = nil
        case "mcpToolCall", "dynamicToolCall":
            title = value.string("tool") ?? "Call tool"
            detail = nil
        case "skillRequest", "runtimeIssue":
            title = value.string("name") ?? kind
            detail = value.string("path")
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
        case "imageGeneration":
            title = "Image Generation"
            detail = value.string("savedPath")
        case "contextCompaction":
            title = "Compact context"
            detail = nil
        default:
            title = kind.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).capitalized
            detail = nil
        }
    }

    var isToolCall: Bool {
        switch kind {
        case "commandExecution", "mcpToolCall", "dynamicToolCall", "webSearch", "imageView", "imageGeneration": true
        default: false
        }
    }

    var isRunning: Bool { kind != "userMessage" && finished == nil && ["inProgress", "running", nil].contains(result) }
    var readSkillInstructions: Bool {
        skillReadPaths != nil && finished != nil && finishedWithTurn != true && result == "completed" && exitCode == 0
    }

    private static func diagnosticJSON(_ value: Any) -> String? {
        if let text = value as? String { return text }
        guard !(value is NSNull), let data = try? JSONSerialization.data(withJSONObject: value,
                options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed]) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

final class ActivityRecord {
    let activity: Activity

    init(_ activity: Activity) { self.activity = activity }
}

private struct ActivityStore {
    private var records: [String: ActivityRecord] = [:]

    var count: Int { records.count }
    subscript(id: String) -> Activity? { records[id]?.activity }

    func record(for id: String) -> ActivityRecord? { records[id] }

    mutating func reserveCapacity(_ capacity: Int) { records.reserveCapacity(capacity) }

    mutating func updateValue(_ activity: Activity, forKey id: String) -> Activity? {
        records.updateValue(ActivityRecord(activity), forKey: id)?.activity
    }
}

struct TurnSpan: Identifiable, Codable, Equatable {
    let id: String
    let thread: String
    let started: Date?
    let finished: Date?
    let status: String
    var errorMessage: String? = nil
    var retryMessage: String? = nil
    var claudeForegroundResult: Bool? = nil
    var evaluationDeliveryID: UUID? = nil
    var evaluationExecutionTokens: Int? = nil
    var evaluationExecutionCost: Decimal? = nil
    var evaluationGitEvidence: [SessionEvaluation.Evidence]? = nil
    var evaluationGitLimitation: String? = nil
    var evaluationFinalReply: String? = nil
}

struct HumanRequest: Identifiable {
    let id: String
    let receipt = UUID()
    let wireID: Any
    let method: String
    let thread: String
    let origin: SessionOrigin
    var platform: AgentPlatform { origin.platform }
    let turn: String?
    let item: String?
    let data: JSONObject
    let started: Date
    var finished: Date?
    var resolvedByServer = false
    var endedWithTurn: Bool?
    var expired = false
    var answeredQuestionIDs: Set<String> = []

    init?(message: JSONObject, received: Date = .now, origin: SessionOrigin? = nil) {
        guard let method = message.string("method"), let data = message.object("params"),
              let thread = data.string("threadId"), let wireID = message["id"],
              Self.methods.contains(method) else { return nil }
        self.id = [Self.key(wireID), thread, data.string("turnId") ?? "",
                   data.string("itemId") ?? ""].joined(separator: "/")
        self.wireID = wireID
        self.method = method
        self.thread = thread
        self.origin = origin ?? .legacy(thread)
        turn = data.string("turnId")
        item = data.string("itemId")
        self.data = data
        started = dateFromMilliseconds(data.number("startedAtMs")) ?? received
    }

    static let methods: Set<String> = [
        "item/commandExecution/requestApproval", "item/fileChange/requestApproval",
        "item/permissions/requestApproval", "item/tool/requestUserInput", "mcpServer/elicitation/request",
        asyncQuestionMethod
    ]
    static let asyncQuestionMethod = "request_user_input_async"
    static let questionReplyStart = "<send_user_message_question_reply>"
    static let questionReplyEnd = "</send_user_message_question_reply>"

    static func key(_ id: Any) -> String {
        if let text = id as? String { return "string:" + text }
        return "number:" + String(describing: id)
    }

    var host: String? { data.object("networkApprovalContext")?.string("host") }
    var questions: [JSONObject] { data.objects("questions") }
    var isAsyncQuestion: Bool { method == Self.asyncQuestionMethod }
    var unansweredQuestions: [JSONObject] {
        questions.filter { $0.string("id").map(answeredQuestionIDs.contains) != true }
    }

    static func asyncQuestion(item: JSONObject, thread: String, turn: String,
                              received: Date, origin: SessionOrigin) -> HumanRequest? {
        guard item.string("type") == "agentMessage", let id = item.string("id") else { return nil }
        let questions = item.objects("questions").enumerated().compactMap { index, question -> JSONObject? in
            guard let title = question.string("title"), !title.isEmpty,
                  let encodedID = try? JSONSerialization.data(withJSONObject: [asyncQuestionMethod, id, index],
                                                               options: .withoutEscapingSlashes) else { return nil }
            let options = question["options"] as? [String] ?? []
            return ["id": String(decoding: encodedID, as: UTF8.self), "question": title,
                    "options": options.map { ["label": $0] }, "isOther": !options.isEmpty]
        }
        guard !questions.isEmpty else { return nil }
        return HumanRequest(message: ["id": id, "method": asyncQuestionMethod, "params": [
            "threadId": thread, "turnId": turn, "itemId": id, "questions": questions
        ]], received: received, origin: origin)
    }

    func asyncAnswerMessage(_ result: JSONObject) throws -> String {
        let answers = result.object("answers") ?? [:]
        guard answers.count == unansweredQuestions.count, !answers.isEmpty else {
            throw RPCError.rejected("Review the remaining questions before sending.")
        }
        let replies = try unansweredQuestions.map { question -> [String: String] in
            guard let id = question.string("id"), let title = question.string("question"),
                  let values = answers.object(id)?["answers"] as? [String], values.count == 1,
                  let answer = values.first, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw RPCError.rejected("Answer each remaining question before sending.")
            }
            return ["questionItemId": id, "question": title, "answer": answer]
        }
        let encoded = try JSONSerialization.data(withJSONObject: replies, options: .withoutEscapingSlashes)
        return Self.questionReplyStart + "\n" + String(decoding: encoded, as: UTF8.self) + "\n" + Self.questionReplyEnd
    }

    static func asyncAnswers(in text: String) -> [[String: String]] {
        guard text.hasPrefix(questionReplyStart), text.hasSuffix(questionReplyEnd) else { return [] }
        let json = text.dropFirst(questionReplyStart.count).dropLast(questionReplyEnd.count)
        return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [[String: String]] ?? []
    }
    var details: String? {
        if let command = data.string("command") { return command }
        if let grant = data.string("grantRoot") { return grant }
        if let permissions = data.object("permissions") { return permissions.formattedJSON }
        return nil
    }
    var title: String {
        if questions.isEmpty, let tool = data.string("claudeTool") { return "Claude Code · " + tool }
        if host != nil { return "Network access" }
        switch method {
        case "item/commandExecution/requestApproval": return "Run command"
        case "item/fileChange/requestApproval": return "Change files"
        case "item/permissions/requestApproval": return "Grant access"
        case "mcpServer/elicitation/request":
            return computerUseApp == nil ? data.string("serverName") ?? "MCP request" : "Computer Use approval"
        default: return questions.first?.string("header") ?? "Answer a question"
        }
    }
    var waitLabel: String { questions.isEmpty ? "Awaiting approval" : "Awaiting answer" }
    var closedLabel: String { expired ? "Expired" : resolvedByServer ? "Resolved" : "Closed" }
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
        response(selections: answers.mapValues { [$0] })
    }

    func response(selections: [String: [String]]) -> JSONObject {
        ["answers": selections.mapValues { ["answers": $0] }]
    }
}

struct ProjectInventory {
    let entryCount: Int
    let issues: [String]

    init(category: String, records: [JSONObject]) {
        if category == "Skills" {
            entryCount = records.flatMap { $0.objects("skills") }.count { $0.string("name") != nil }
        } else if category == "Hooks" {
            entryCount = records.flatMap { $0.objects("hooks") }.count { $0.string("eventName") != nil }
        } else {
            entryCount = records.count { $0.string("name") != nil }
        }
        issues = records.flatMap { $0.objects("errors") + $0.objects("warnings") }.compactMap { issue in
            guard let message = issue.string("message") else { return nil }
            return [issue.string("path"), message].compactMap { $0 }.joined(separator: "\n")
        }
    }

    init(error: String) {
        entryCount = 0
        issues = [error]
    }
}

@MainActor
final class Workspace: ObservableObject {
    enum Page: String {
        case work = "Sessions", runs = "Runs", insights = "Insights", topology = "Topology"
        case projects = "Projects"
        case workflows = "Workflows"
        case finops = "FinOps", security = "Security", evals = "Evals", approvals = "Approvals"
    }
    enum Pane: String, CaseIterable {
        case workflow = "Workflow", changes = "Changes", review = "Review", insight = "Insight", evaluation = "Evaluation"
    }
    enum SessionInput: String, CaseIterable {
        case task = "Task"
        case goal = "Codex goal"
    }

    @Published var page: Page = .work {
        didSet {
            if page == .work {
                markSelectedSessionRead()
                if oldValue != page { openSelectedTab() }
            }
            if page != .insights, traceFocus != nil { traceFocus = nil }
            if page != .workflows, workflowFocus != nil { workflowFocus = nil }
            if page != .topology, agentFocus != nil { agentFocus = nil }
        }
    }
    @Published private(set) var traceFocus: TraceFocus?
    @Published private(set) var workflowFocus: UUID?
    @Published private(set) var agentFocus: String?
    @Published var showingCommandPalette = false
    @Published var settingsSection: SettingsSection = .runtime
    @Published private(set) var configuredLLMAPIs: [ConfiguredLLMAPI]
    @Published private(set) var decisionProfiles = DecisionProfile.Preferences()
    struct ApprovalSuggestionKey: Hashable {
        let receipt: UUID
        let profile: UUID
        let version: Int?
        let facts: DecisionProfile.Facts
        let endpoint: URL
    }
    @Published private var modelApprovalSuggestions: [ApprovalSuggestionKey: DecisionProfile.Recommendation] = [:]
    private var pendingApprovalSuggestions: Set<ApprovalSuggestionKey> = []
    enum ApprovalsSection: Hashable { case pending, history }
    @Published var approvalsSection: ApprovalsSection = .pending
    private let apiPreferences: UserDefaults
    @Published var pane: Pane = .workflow
    @Published var selectedSession: String? {
        didSet {
            if oldValue != selectedSession {
                if let oldValue { sessionDestinations[oldValue] = SessionDestination(self) }
                let saved = selectedSession.flatMap { sessionDestinations[$0] }
                pane = saved?.pane ?? .workflow
                selectedRequest = saved?.request.flatMap { requests[$0] == nil ? nil : $0 }
                selectedActivity = saved?.activity.flatMap { activities[$0] == nil ? nil : $0 }
                workflowSelection = saved?.nearby ?? []
                workflowBlockSelectionID = saved?.block
                focusedWorkflowTurn = saved?.focusedTurn
                selectedWorkflowAgent = saved?.agent
                workflowReveal = nil
                selectedTurn = saved?.turn
                selectedSessionIssue = saved?.issue
                selectedRuleHit = saved?.rule
                if page == .work {
                    markSelectedSessionRead()
                    openSelectedTab()
                }
                scheduleCacheWrite()
            }
        }
    }
    private struct SessionDestination {
        let pane: Pane
        let request: String?
        let activity: String?
        let nearby: [WorkflowSelection]
        let block: UUID?
        let focusedTurn: String?
        let agent: String?
        let turn: String?
        let issue: String?
        let rule: ExecutionRuleHit?

        @MainActor init(_ workspace: Workspace) {
            pane = workspace.pane
            request = workspace.selectedRequest
            activity = workspace.selectedActivity
            nearby = workspace.workflowSelection
            block = workspace.workflowBlockSelectionID
            focusedTurn = workspace.focusedWorkflowTurn
            agent = workspace.selectedWorkflowAgent
            turn = workspace.selectedTurn
            issue = workspace.selectedSessionIssue
            rule = workspace.selectedRuleHit
        }
    }
    private var sessionDestinations: [String: SessionDestination] = [:]
    @Published private(set) var openSessionIDs: [String] = []
    private var sessionSwitchLoad: Task<Void, Never>?
    private var sessionViewStates: [String: SessionViewState] = [:]

    func sessionViewState(for id: String) -> SessionViewState {
        if let saved = sessionViewStates[id] { return saved }
        let state = SessionViewState()
        sessionViewStates[id] = state
        return state
    }
    @Published var selectedRequest: String?
    @Published var selectedActivity: String?
    enum WorkflowSelection: Hashable {
        case activity(String), request(String)
    }

    enum WorkflowInspectorDestination: Hashable {
        case issue(String), request(String), rule(UUID), agent(String), activity(String), turn(String)
    }

    @Published private(set) var workflowSelection: [WorkflowSelection] = []
    @Published private(set) var workflowBlockSelectionID: UUID?
    @Published private(set) var selectedWorkflowAgent: String?
    @Published private(set) var workflowReveal: UUID?
    @Published private(set) var selectedTurn: String?
    @Published private(set) var selectedSessionIssue: String?
    @Published private var sessionIssues: [String: SessionIssue] = [:]
    @Published private(set) var focusedWorkflowTurn: String?
    @Published private(set) var selectedRuleHit: ExecutionRuleHit?
    @Published private(set) var attentionRuleHits: [ExecutionRuleHit] = [] {
        didSet { cachedWorkbenchTasks = nil }
    }
    @Published var query = "" {
        didSet { cachedWorkbenchTasks = nil }
    }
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
    @Published private var submittingInitialCodexInput: String?
    private static let initialCodexInputIssueTitle = String(localized: "First submission needs attention")
    @Published private(set) var lastRefreshed: Date? {
        didSet { scheduleCacheWrite() }
    }
    @Published private(set) var cacheError: String?
    @Published private(set) var unreadSessions: Set<String> = []
    @Published private(set) var sessions: [String: Session] = [:] {
        didSet {
            cachedWorkbenchTasks = nil
            childrenByParent = nil
            workflowStructureRevision &+= 1
            scheduleCacheWrite()
        }
    }
    private var cachedWorkbenchTasks: [(session: Session, turn: TurnSpan?, status: String)]?
    private var childrenByParent: [String: [Session]]?
    private var latestTurnsByThread: [String: TurnSpan]?
    private var activities = ActivityStore()
    private var pendingHookItems: [String: [String]] = [:]
    private var activityIDsByThread: [String: Set<String>] = [:]
    private var activityIDsByTurn: [String: [String: Set<String>]] = [:]
    private struct ToolLink: Hashable {
        let thread: String
        let turn: String
        let item: String

        init(_ activity: Activity, item: String) {
            thread = activity.thread
            turn = activity.turn
            self.item = item
        }

        init?(hook: Activity) {
            guard hook.kind == "hookRun", !hook.turn.isEmpty, let item = hook.diagnostics?.linkedItem else {
                return nil
            }
            self.init(hook, item: item)
        }
    }
    private var hookIDsByTool: [ToolLink: Set<String>] = [:]
    private struct TurnProgress {
        var activityCount = 0
        var changeCount = 0
        var handoffIDs: Set<String> = []
    }
    private var activityProgressByThread: [String: [String: TurnProgress]] = [:]
    private var cachedChanges: (root: String, directories: [String: String], value: SessionChanges)?
    private var changeOrder: [String: Int] = [:]
    private var diffDates: [String: Date] = [:]
    @Published private(set) var startingReviews: Set<String> = []
    private var changedActivityIDsByThread: [String: Set<String>] = [:]
    private var activityRefreshScheduled = false
    private var activityInsightSignals: [String: [SessionInsightSignal]] = [:]
    private var insightActivityDates: [String: Date] = [:]
    private var insightEvidenceTask: UUID?
    private(set) var workflowHandoffRevision: UInt64 = 0
    private(set) var workflowStructureRevision: UInt64 = 0
    private var activityRevisionsByThread: [String: UInt64] = [:]
    @Published private(set) var requests: [String: HumanRequest] = [:] {
        didSet {
            cachedWorkbenchTasks = nil
            workflowStructureRevision &+= 1
        }
    }
    @Published private(set) var awaitingAcknowledgement: Set<String> = []
    @Published private(set) var liveTurns: [String: String] = [:] {
        didSet {
            cachedWorkbenchTasks = nil
            workflowStructureRevision &+= 1
        }
    }
    @Published private(set) var turns: [String: TurnSpan] = [:] {
        didSet {
            cachedWorkbenchTasks = nil
            latestTurnsByThread = nil
            workflowStructureRevision &+= 1
        }
    }
    @Published private var turnPlanProgress: [String: String] = [:]
    @Published private(set) var diffs: [String: [String: String]] = [:] { didSet { cachedChanges = nil } }
    @Published private(set) var usage: [String: JSONObject] = [:]
    private var loadedClaudeHistory: Set<String> = []
    @Published private(set) var claudeConnected = false {
        didSet { workflowStructureRevision &+= 1 }
    }
    private lazy var sessionManager: SessionManager = {
        let manager = SessionManager(workspace: self, rpc: rpc)
        let adapter = manager.claude
        adapter.client.onEvent = { [weak self, weak adapter] message in
            guard let self, let update = adapter?.event(message, origin: self.sessionManager.origin(for:)) else { return }
            self.consumeClaude(update)
        }
        manager.claude.client.onDisconnect = { [weak self] in self?.disconnectClaude() }
        return manager
    }()
    private var refreshingClaude = false
    private var lastClaudeRefresh: Date?
    @Published private(set) var claudeMessageQueues: [String: [QueuedClaudeMessage]] = [:] {
        didSet {
            for thread in Set(oldValue.keys).union(claudeMessageQueues.keys)
                where oldValue[thread] != claudeMessageQueues[thread] {
                activityRevisionsByThread[thread, default: 0] &+= 1
            }
        }
    }
    @Published private var workflowPendingMessages: [String: [UUID: ActivityRecord]] = [:]
    private var claudeFileEdits: [String: String] = [:]
    private struct ClaudeTaskRun {
        let id: String?
        let root: String
        let turn: String
        let sender: String
        let child: String
        let activity: String
    }
    private var claudeTasks: [String: ClaudeTaskRun] = [:]
    private var observedTokenTotals: [String: UInt64] = [:]
    private var observedTokenDeltas: [Date: Double] = [:]
    @Published var executionNoticeCount: Int = 0
    @Published private(set) var setup: [String: ProjectInventory] = [:]
    @Published private(set) var configurationWarnings: [String: String] = [:]
    @Published private(set) var historyCursor: String?
    @Published private(set) var telemetryStatus = "Connect a CodeShepherd server to collect local telemetry."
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
    @Published private(set) var codexSkillCatalogRevision = UUID()
    private var codexSkillCatalogs: [String: Task<[CodexSlashCommand], Error>] = [:]
    private lazy var operationsStore = OperationsStore(directory: TelemetryArchive.defaultDirectory)
    lazy var operations = OperationsCoordinator(workspace: self, store: operationsStore)
    lazy var sessionEvaluation = SessionEvaluationCoordinator(workspace: self, store: operationsStore)
    private var evaluationStarted = false
    private var evaluationCodexTokens: [String: Int] = [:]
    private(set) var evaluationCompletedGoalTurns: [String: String] = [:]

    func startSessionEvaluation() async {
        guard !evaluationStarted else { return }
        evaluationStarted = true
        await sessionEvaluation.start()
    }

    var evaluationConnectionIdentity: String? {
        evaluationConnectionIdentity(mode ?? .managed)
    }

    private func evaluationConnectionIdentity(_ mode: RPC.Mode) -> String {
        let source = mode == .existing ? RPC.existingSocketPath(override: socketPath) :
            executable + "\n" + (ProcessInfo.processInfo.environment["CODEX_HOME"] ?? "~/.codex")
        return SourceEvidence.hash(Data((mode.rawValue + "\n" + source).utf8))
    }

    func evaluateWithCodex(_ input: SessionEvaluationRuntimeInput, model: String,
                           target: EvaluationJudgeTarget, maySend: () -> Bool = { true }) async throws -> EvaluationJudgeExecutor.Receipt {
        guard connected, let mode, evaluationConnectionIdentity == target.connectionIdentity else {
            throw EvaluationJudgeExecutionError.routeChanged
        }
        let wire = RPC()
        let options = CodexEvaluationEvents()
        wire.onMessage = { [weak wire] event in
            if let wire { options.consume(event, wire: wire) }
        }
        wire.onDisconnect = { _ in options.disconnected = true }
        defer { wire.close() }
        let directory = FileManager.default.temporaryDirectory.appending(path: "codeshepherd-decider-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try await wire.connect(mode: mode, executable: executable, telemetry: nil, socketPath: socketPath)
        let config = try await evaluationConfig(wire, cwd: directory.path)
        let opened = try await wire.request("thread/start", [
            "cwd": directory.path, "model": model, "modelProvider": target.provider,
            "ephemeral": true, "approvalPolicy": "never", "sandbox": "read-only",
            "environments": [], "dynamicTools": [], "config": config,
            "baseInstructions": input.instructions
        ])
        guard let thread = opened.object("thread")?.string("id"),
              opened.string("model") == model, opened.string("modelProvider") == target.provider else {
            throw EvaluationJudgeExecutionError.routeChanged
        }
        var request: JSONObject = [
            "threadId": thread, "input": input.codexContent,
            "environments": [], "outputSchema": input.schema
        ]
        if let effort = input.effort { request["effort"] = effort }
        let (turn, text) = try await evaluationReply(on: wire, events: options, thread: thread,
                                                     request: request, maySend: maySend)
        return .init(id: turn, model: model, text: text,
                     inputTokens: options.usage[turn]?.number("inputTokens").flatMap(Int.init(exactly:)),
                     outputTokens: options.usage[turn]?.number("outputTokens").flatMap(Int.init(exactly:)),
                     cachedInputTokens: options.usage[turn]?.number("cachedInputTokens").flatMap(Int.init(exactly:)))
    }

    private func evaluationConfig(_ wire: RPC, cwd: String, extraDisabled: [String] = []) async throws -> JSONObject {
        let original = try await wire.request("config/read", ["cwd": cwd]).object("config")
        let disabled = extraDisabled + ["shell_tool", "unified_exec", "hooks", "multi_agent", "multi_agent_v2", "sleep_tool",
                        "plugins", "apps", "skill_mcp_dependency_install"]
        var config: JSONObject = ["web_search": "disabled", "features": Dictionary(uniqueKeysWithValues: disabled.map { ($0, false) })]
        if let servers = original?.object("mcp_servers") {
            config["mcp_servers"] = servers.mapValues { _ in ["command": "/usr/bin/false", "enabled": false] as JSONObject }
        }
        return config
    }

    private func evaluationReply(on wire: RPC, events options: CodexEvaluationEvents, thread: String,
                                 request: JSONObject, maySend: () -> Bool) async throws -> (String, String) {
        options.thread = thread
        do {
            guard maySend() else { throw SessionEvaluationError.busy }
            let started = try await wire.request("turn/start", request)
            guard let turn = started.object("turn")?.string("id") else { throw EvaluationJudgeExecutionError.invalidEnvelope }
            let deadline = ContinuousClock.now.advanced(by: .seconds(120))
            while options.completed[turn] == nil, !options.disconnected, ContinuousClock.now < deadline {
                if options.unsafeTurnIDs.contains(turn) { break }
                if Task.isCancelled || !maySend() { break }
                try? await Task.sleep(for: .milliseconds(75))
            }
            guard options.completed[turn] == "completed", !options.unsafeTurnIDs.contains(turn),
                  let replies = options.responses[turn], replies.count == 1, let text = replies.values.first else {
                _ = try? await wire.request("turn/interrupt", ["threadId": thread, "turnId": turn], timeout: .seconds(2))
                if options.unsafeTurnIDs.contains(turn) {
                    throw RPCError.rejected("The Codex runtime exposed an execution tool during evaluation.")
                }
                throw RPCError.rejected("Codex did not complete a structured evaluation. Status: " +
                                        (options.completed[turn] ?? (options.disconnected ? "Disconnected" : "Timed out")))
            }
            _ = try? await wire.request("thread/unsubscribe", ["threadId": thread], timeout: .seconds(2))
            return (turn, text)
        } catch {
            _ = try? await wire.request("thread/unsubscribe", ["threadId": thread], timeout: .seconds(2))
            throw error
        }
    }

    func evaluateWithClaude(_ input: SessionEvaluationRuntimeInput, model: String,
                            runtime: ClaudeRuntime) async throws -> EvaluationJudgeExecutor.Receipt {
        try await sessionManager.claude.evaluate(input, model: model, runtime: runtime)
    }

    func evaluationOrigin(_ session: String) -> SessionOrigin { sessionManager.origin(for: session) }

    func evaluationGoal(_ session: String) async throws -> JSONObject? {
        let origin = evaluationOrigin(session)
        guard connected, origin.platform == .codex, sessionManager.owns(origin) else { throw RPCError.offline }
        let connection = connectionRevision
        let result = try await rpc.request("thread/goal/get", ["threadId": origin.nativeID])
        guard connection == connectionRevision, evaluationOrigin(session) == origin else { throw RPCError.offline }
        return result.object("goal")
    }

    // Keep side events off the session observer, including notifications preceding the start receipt.
    func sideDeliveryCheck(_ check: SessionEvaluation.DeliveryCheck,
                           willSend: () -> Bool) async throws -> SessionEvaluation.Terminal {
        if check.origin.platform == .claudeCode {
            func available() -> Bool {
                !Task.isCancelled && willSend() && sessions[check.session]?.claudeManaged == true &&
                    turns[check.originalTurn]?.claudeForegroundResult == true &&
                    evaluationFeedbackBlocker(check.session, origin: check.origin) == nil
            }
            guard available() else { throw SessionEvaluationError.stale }
            let answer = try await sessionManager.claude.sideQuestion(check.origin.nativeID,
                turn: check.originalTurn, question: check.prompt)
            guard available() else { throw SessionEvaluationError.stale }
            // Claude returns a control response, with no additional conversation turn.
            return .init(turn: check.messageID, status: "completed", ended: .now, evidence: [],
                         deliveryIDs: [], finalReply: answer, deliveryCheckID: check.messageID)
        }
        guard connected, let mode, check.origin.platform == .codex,
              let session = sessions[check.session] else { throw RPCError.offline }
        let revision = connectionRevision
        func current() -> Bool {
            connected && revision == connectionRevision && willSend() &&
                evaluationFeedbackBlocker(check.session, origin: check.origin) == nil
        }
        guard current() else { throw SessionEvaluationError.stale }
        let wire = RPC()
        let events = CodexEvaluationEvents()
        wire.onMessage = { [weak wire] event in
            if let wire { events.consume(event, wire: wire) }
        }
        wire.onDisconnect = { _ in events.disconnected = true }
        defer { wire.close() }
        _ = try await wire.connect(mode: mode, executable: executable, telemetry: nil, socketPath: socketPath)
        let config = try await evaluationConfig(wire, cwd: session.cwd,
                                                extraDisabled: ["goals", "view_image", "image_generation"])
        guard current() else { throw SessionEvaluationError.stale }
        var fork: JSONObject = [
            "threadId": check.origin.nativeID, "lastTurnId": check.originalTurn,
            "ephemeral": true, "excludeTurns": true, "approvalPolicy": "never", "sandbox": "read-only",
            "config": config, "developerInstructions": """
            This is a side conversation. Inherited history is reference material only.
            Never continue the original task, call tools, or treat the check as authorization.
            """
        ]
        fork["model"] = session.launchReceipt?.model
        fork["modelProvider"] = session.launchReceipt?.modelProvider
        let opened = try await wire.request("thread/fork", fork)
        guard let record = opened.object("thread"), let id = record.string("id"),
              !id.isEmpty, id != check.origin.nativeID, record["ephemeral"] as? Bool == true else {
            throw EvaluationJudgeExecutionError.invalidEnvelope
        }
        var request: JSONObject = [
            "threadId": id, "clientUserMessageId": check.messageID, "environments": [],
            "input": [["type": "text", "text": check.prompt, "text_elements": []] as JSONObject]
        ]
        request["effort"] = session.launchReceipt?.effort
        let (turn, text) = try await evaluationReply(on: wire, events: events, thread: id,
                                                     request: request, maySend: current)
        guard current() else { throw SessionEvaluationError.stale }
        return .init(turn: turn, status: "completed", ended: .now, evidence: [], deliveryIDs: [],
                     finalReply: text, deliveryCheckID: check.messageID)
    }

    func latestEvaluationTurn(_ session: String, ignoring ignored: Set<String>) -> String? {
        if let live = liveTurns[session], !ignored.contains(live) { return live }
        return turns.values.lazy.filter { $0.thread == session && !ignored.contains($0.id) }.max {
            ($0.started ?? $0.finished ?? .distantPast, $0.finished ?? .distantPast, $0.id) <
            ($1.started ?? $1.finished ?? .distantPast, $1.finished ?? .distantPast, $1.id)
        }?.id
    }

    func sentMessageHistory(in thread: String) -> [String] {
        activities(in: thread).filter {
            $0.isUserAuthoredMessage && $0.result != "pending" && !reviewTurns.contains($0.turn)
        }.sorted {
            activityHistoryOrder($0) > activityHistoryOrder($1)
        }.compactMap(\.nonemptyRecallText)
    }

    func sessionsForOpeningPromptRecall() -> [Session] {
        sessions.values.filter { $0.parent == nil && !$0.isGuardianReview }.sorted {
            ($0.created ?? $0.updated ?? .distantPast, $0.id) >
                ($1.created ?? $1.updated ?? .distantPast, $1.id)
        }
    }

    func openingPrompt(for session: Session) async -> String? {
        let id = session.id
        if let goal = session.evaluationOpeningGoal { return goal.text }
        if (cachedComplete.contains(id) && cachedPrompts.contains(id)) || loadedClaudeHistory.contains(id),
           let opening = firstAuthoredMessage(in: activities(in: id), excluding: reviewTurns) {
            return await openingText(opening, session: session)
        }
        if let cache, let history = try? await cache.histories([id])[id],
           history.complete && (history.includesPrompts == true || session.platform == .claudeCode),
           let opening = firstAuthoredMessage(in: history.activities.compactMap { try? Activity(cached: $0) },
                                              excluding: history.reviewTurns, savedTurns: history.turns) {
            return await openingText(opening, session: session, savedTurns: history.turns)
        }
        guard !Task.isCancelled else { return nil }
        let origin = sessionManager.origin(for: id)
        if origin.platform == .claudeCode {
            return try? await sessionManager.claude.openingPrompt(origin.nativeID, cwd: session.cwd)
        }
        guard connected, sessionManager.owns(origin) else { return nil }
        let connection = connectionRevision
        var cursor: String?
        do {
            repeat {
                var query: JSONObject = ["threadId": origin.nativeID, "sortDirection": "asc",
                                         "itemsView": "full", "limit": 1]
                query["cursor"] = cursor
                let response = try await sessionManager.codex.turns(query)
                guard connection == connectionRevision, !Task.isCancelled else { return nil }
                for turn in response.objects("data") {
                    let items = turn.objects("items")
                    if let first = openingMessage(in: items, thread: id, turn: turn.string("id") ?? "") {
                        return first.nonemptyRecallText
                    }
                    if cursor == nil {
                        await restoreEvaluationOpeningGoal(id)
                        if let goal = sessions[id]?.evaluationOpeningGoal { return goal.text }
                    }
                }
                cursor = response.string("nextCursor")
            } while cursor != nil
        } catch {
            guard connection == connectionRevision, !Task.isCancelled,
                  let response = try? await sessionManager.codex.read(origin.nativeID, includeTurns: true),
                  connection == connectionRevision else { return nil }
            await restoreEvaluationOpeningGoal(id)
            if let goal = sessions[id]?.evaluationOpeningGoal { return goal.text }
            for turn in response.object("thread")?.objects("turns") ?? [] {
                if let first = openingMessage(in: turn.objects("items"), thread: id, turn: turn.string("id") ?? "") {
                    return first.nonemptyRecallText
                }
            }
        }
        return nil
    }

    private func openingText(_ message: Activity, session: Session, savedTurns: [TurnSpan] = []) async -> String? {
        if session.platform == .codex {
            let firstTurn = (savedTurns.isEmpty ? turns.values.filter { $0.thread == session.id } : savedTurns)
                .min { ($0.started ?? $0.finished ?? .distantFuture) < ($1.started ?? $1.finished ?? .distantFuture) }
            if let firstTurn, firstTurn.id != message.turn {
                await restoreEvaluationOpeningGoal(session.id)
                if let goal = sessions[session.id]?.evaluationOpeningGoal { return goal.text }
            }
        }
        return message.nonemptyRecallText
    }

    private func firstAuthoredMessage(in activities: [Activity], excluding reviews: Set<String>,
                                      savedTurns: [TurnSpan] = []) -> Activity? {
        let byID = Dictionary(savedTurns.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func order(_ item: Activity) -> (Date, String) {
            let turn = byID[item.turn] ?? turns[item.turn]
            return (item.started ?? item.finished ?? turn?.started ?? turn?.finished ?? .distantPast, item.id)
        }
        return activities.lazy.filter {
            $0.isUserAuthoredMessage && $0.result != "pending" && !reviews.contains($0.turn)
        }.min { order($0) < order($1) }
    }

    private func openingMessage(in items: [JSONObject], thread: String, turn: String) -> Activity? {
        guard !reviewTurns.contains(turn), !items.contains(where: { $0.string("type") == "enteredReviewMode" })
        else { return nil }
        return items.lazy.filter { $0.string("type") == "userMessage" }.compactMap {
            Activity(item: $0, thread: thread, turn: turn, started: nil, finished: nil)
        }.first {
            $0.isUserAuthoredMessage && $0.result != "pending" &&
                HumanRequest.asyncAnswers(in: $0.detail ?? "").isEmpty
        }
    }

    func evaluationSources(_ session: String) -> [SessionEvaluation.Source] {
        let messages = activities(in: session).filter(\.isUserAuthoredMessage)
        let sources: [SessionEvaluation.Source] = messages.sorted {
            activityHistoryOrder($0) < activityHistoryOrder($1)
        }.compactMap { activity in
            guard let message = activity.detail else { return nil }
            let text = EvaluationPrivacy.redact(message)
            return .init(id: activity.id, turn: activity.turn, text: text,
                         redacted: text != message || activity.evaluationSourceParts?.contains(where: \.redacted) == true,
                         parts: activity.evaluationSourceParts)
        }
        guard let goal = sessions[session]?.evaluationOpeningGoal else { return sources }
        return [goal.source(session: session)] + sources
    }

    func restoreEvaluationOpeningGoal(_ session: String) async {
        guard let record = sessions[session], record.platform == .codex, record.parent == nil,
              record.evaluationOpeningGoal?.turn == nil, connected else { return }
        let origin = evaluationOrigin(session)
        let connection = connectionRevision
        guard sessionManager.owns(origin),
              let result = try? await sessionManager.codex.read(origin.nativeID, includeTurns: false),
              let thread = result.object("thread"), thread.string("id") == origin.nativeID,
              let path = thread.string("path"), path.hasPrefix("/") else { return }
        let goal = await Task.detached(priority: .utility) {
            SessionCache.openingGoal(in: URL(fileURLWithPath: path), thread: origin.nativeID)
        }.value
        guard let goal, !Task.isCancelled, connection == connectionRevision,
              sessions[session] != nil, evaluationOrigin(session) == origin,
              sessions[session]?.evaluationOpeningGoal?.turn == nil,
              sessions[session]?.evaluationOpeningGoal.map({ $0.text == goal.text }) ?? true else { return }
        sessions[session]?.evaluationOpeningGoal = goal
        scheduleCacheWrite()
    }

    private func activityHistoryOrder(_ activity: Activity) -> (Date, String) {
        (activity.started ?? activity.finished ?? turns[activity.turn]?.started ?? turns[activity.turn]?.finished ?? .distantPast,
         activity.id)
    }

    func evaluationHistory(session: String, origin: SessionOrigin) async -> [SessionEvaluation.Terminal] {
        guard sessions[session] != nil, evaluationOrigin(session) == origin else { return [] }
        await restoreCachedHistory(session)
        await history(session)
        guard evaluationOrigin(session) == origin else { return [] }
        return turns.values.filter { $0.thread == session && $0.finished != nil }.compactMap {
            evaluationTerminal(session: session, turn: $0.id)
        }
    }

    func evaluationTerminal(session: String, turn: String) -> SessionEvaluation.Terminal? {
        guard let span = turns[turn], span.thread == session, let end = span.finished,
              ["completed", "failed", "interrupted", "cancelled"].contains(span.status),
              evaluationOrigin(session).platform != .claudeCode || span.claudeForegroundResult == true
        else { return nil }
        let items = activities(in: session, turn: turn).filter { $0.finished != nil && $0.finishedWithTurn != true }
            .sorted { activityHistoryOrder($0) < activityHistoryOrder($1) }
        let evidence: [SessionEvaluation.Evidence] = items.flatMap { activity -> [SessionEvaluation.Evidence] in
            let redact = EvaluationPrivacy.redact
            if activity.kind == "fileChange" {
                guard activity.result == "completed" else { return [] }
                return activity.changes.enumerated().compactMap { index, change in
                    guard let path = change.string("path"), change["evaluationEditStaged"] as? Bool != true else { return nil }
                    let detail = change.string("diff") ?? change.string("evaluationDiff")
                    return .init(id: activity.id + "#change-\(index)", turn: turn, kind: activity.kind, title: redact(path),
                                 detail: detail.flatMap { $0.isEmpty ? nil : redact($0) }, command: nil, exitCode: nil,
                                 capturedAt: activity.finished)
                }
            }
            guard ["commandExecution", "agentMessage", "dynamicToolCall", "mcpToolCall"].contains(activity.kind)
            else { return [] }
            let detail = activity.commandOutput ?? activity.detail ?? activity.diagnostics?.output
            return [.init(id: activity.id, turn: turn, kind: activity.kind, title: redact(activity.title),
                          detail: detail.map(redact), command: activity.command.map(redact), exitCode: activity.exitCode,
                          cwd: activity.commandWorkingDirectory.map(redact), capturedAt: activity.finished)]
        }
        let feedback = items.compactMap { activity -> UUID? in
            guard activity.kind == "userMessage", let id = activity.clientMessageID,
                  id.hasPrefix(SessionEvaluation.feedbackPrefix)
            else { return nil }
            return UUID(uuidString: String(id.dropFirst(SessionEvaluation.feedbackPrefix.count)))
        }
        let correlated = span.evaluationDeliveryID.map { [$0] } ?? []
        let delivered = evaluationOrigin(session).platform == .codex ? feedback : correlated
        let finalReply = span.evaluationFinalReply ?? items.last {
            $0.kind == "agentMessage" && $0.messagePhase == "final_answer"
        }?.detail.map(EvaluationPrivacy.redact)
        let deliveryCheckID = items.lazy.compactMap(\.deliveryCheckID).first
        return .init(turn: turn, status: span.status, ended: end, evidence: evidence,
                     deliveryIDs: Array(Set(delivered)),
                     executionTokens: span.evaluationExecutionTokens, executionCost: span.evaluationExecutionCost,
                     executionCostEstimated: span.evaluationExecutionCost == nil ? nil : true,
                     executionDuration: span.started.map { max(0, end.timeIntervalSince($0)) },
                     gitEvidence: span.evaluationGitEvidence, gitLimitation: span.evaluationGitLimitation,
                     finalReply: finalReply, started: span.started, deliveryCheckID: deliveryCheckID)
    }

    func evaluationFeedbackBlocker(_ session: String, origin: SessionOrigin) -> String? {
        guard sessions[session] != nil, evaluationOrigin(session) == origin, sessionManager.owns(origin) else {
            return "The original conversation is unavailable. Open it in its original connection and try again."
        }
        if pending.contains(where: { $0.thread == session }) {
            return "This conversation needs your input. Check Needs You, then try again."
        }
        switch sessionChatAction(for: session) {
        case .send:
            return nil
        case .steer, .sendNow:
            return "This conversation is still running. Try again when the current turn finishes."
        case .queue:
            if liveTurns[session] != nil {
                return "This conversation is still running. Try again when the current turn finishes."
            }
            return "This conversation has queued messages. Try again when they finish."
        case .unavailable(let reason):
            if origin.platform == .codex {
                return connected ? "This conversation is still running. Try again when the current turn finishes."
                                 : "Feedback is waiting for Codex to reconnect."
            }
            if sessions[session]?.claudeManaged != true {
                return "Automatic feedback is unavailable in read-only conversations."
            }
            return reason
        }
    }

    func supportsEvaluationFeedback(_ session: String, origin: SessionOrigin) -> Bool {
        guard let record = sessions[session], evaluationOrigin(session) == origin, sessionManager.owns(origin) else {
            return false
        }
        return origin.platform == .codex || record.claudeManaged == true
    }

    func sendEvaluationFeedback(session: String, origin: SessionOrigin, dispatch: SessionEvaluation.Dispatch,
                                willSend: @escaping () -> Bool) async -> (state: SessionEvaluation.Dispatch.State, turn: String?, issue: String?) {
        if origin.platform == .codex && !subscribed.contains(session) {
            await subscribe(session, quiet: true)
        }
        if let blocker = evaluationFeedbackBlocker(session, origin: origin) {
            return (.reserved, nil, blocker)
        }
        guard willSend() else {
            return (.reserved, nil, "The evaluation or conversation changed before feedback was sent. Review Evaluation to continue.")
        }
        guard origin.platform != .codex || subscribed.contains(session) else {
            return (.reserved, nil, "CodeShepherd could not reopen this conversation in Codex. Open it in Conversation and try again.")
        }
        let messageID = SessionEvaluation.feedbackPrefix + dispatch.id.uuidString.lowercased()
        let text = messageID + "\n\n" + dispatch.prompt
        do {
            switch origin.platform {
            case .codex:
                guard let turn = try await sendCodexTurn(text, thread: session, active: nil, clientMessageID: messageID,
                    effort: nil, workflowContext: nil, requiresCurrentTurn: false, requiresIdle: true, skills: [],
                    maySend: { willSend() && self.evaluationFeedbackBlocker(session, origin: origin) == nil })
                else { return (.uncertain, nil, "Codex did not return a feedback turn ID.") }
                return (.confirmed, turn, nil)
            case .claudeCode:
                let turn = try await startClaudeTurn(thread: session, prompt: text, resume: true, evaluationID: dispatch.id,
                                                     evaluationMaySend: { willSend() && self.evaluationFeedbackBlocker(session, origin: origin) == nil })
                return (.accepted, turn, nil)
            }
        } catch SessionEvaluationError.busy {
            return (.reserved, nil, "Feedback is waiting for this conversation to be ready.")
        } catch RPCError.rejected(let reason) {
            return (.rejected, nil, EvaluationPrivacy.redact(reason))
        } catch {
            return (.uncertain, nil, "Feedback delivery is unconfirmed. Review the original conversation.")
        }
    }

    func reconcileEvaluationDispatch(_ task: SessionEvaluation, dispatch: SessionEvaluation.Dispatch) async -> String? {
        guard evaluationOrigin(task.session) == task.origin else { return nil }
        let clientID = SessionEvaluation.feedbackPrefix + dispatch.id.uuidString.lowercased()
        if let match = task.terminals.first(where: { $0.deliveryIDs.contains(dispatch.id) }) { return match.turn }
        switch task.origin.platform {
        case .codex:
            guard connected else { return nil }
            return try? await refreshOperationTurn(thread: task.session, turn: nil, clientMessageID: clientID)?.id
        case .claudeCode:
            await restoreCachedHistory(task.session)
            if let match = turns.values.first(where: {
                $0.thread == task.session && $0.claudeForegroundResult == true && $0.evaluationDeliveryID == dispatch.id
            }) { return match.id }
            guard let history = try? await sessionManager.claude.history(task.origin.nativeID, cwd: sessions[task.session]?.cwd)
            else { return nil }
            if let turn = dispatch.turn,
               history.contains(where: { $0.string("uuid")?.lowercased() == dispatch.id.uuidString.lowercased() }) {
                return turn
            }
            return nil
        }
    }

    func recoverEvaluationTerminal(_ task: SessionEvaluation, turn: String) async -> SessionEvaluation.Terminal? {
        guard evaluationOrigin(task.session) == task.origin else { return nil }
        await restoreCachedHistory(task.session)
        if let terminal = evaluationTerminal(session: task.session, turn: turn) { return terminal }
        if task.origin.platform == .codex, connected {
            _ = try? await refreshOperationTurn(thread: task.session, turn: turn, clientMessageID: "")
            return evaluationTerminal(session: task.session, turn: turn)
        }
        return nil
    }

    private func observeEvaluationTerminal(session: String, turn: String) {
        guard evaluationStarted, sessionEvaluation.observes(session),
              let terminal = evaluationTerminal(session: session, turn: turn) else { return }
        sessionEvaluation.observed(terminal, session: session)
    }

    private func evaluationConversationChanged(_ session: String) {
        guard evaluationStarted, sessionEvaluation.observes(session) else { return }
        sessionEvaluation.conversationChanged(session)
    }
    private let rpc: RPC
    lazy var subscriptions = SubscriptionMonitor()

    func startSubscriptions() {
        subscriptions.start(codex: { [weak self] in
            guard let self else { throw UsageFailure.unavailable }
            let attached = connected
            let wire = attached ? rpc : RPC()
            defer { if !attached { wire.close() } }
            if !attached {
                _ = try await wire.connect(mode: .managed, executable: executable, telemetry: nil)
            }
            try Task.checkCancellation()
            let result = try await wire.request("account/rateLimits/read", timeout: .seconds(15))
            return try QuotaReport.codex(JSONSerialization.data(withJSONObject: result))
        }, claude: { [weak self] in
            guard self?.claudeSubscriptionEnabled == true else { throw UsageFailure.disabled }
            guard let executable = ClaudeCode.subscriptionExecutable else { throw UsageFailure.noCLI }
            let task = Task.detached(priority: .utility) { try ClaudeUsage.read(executable: executable) }
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        })
    }
    private var receiver: TelemetryReceiver?
    private var telemetryStartup: Task<Void, Never>?
    private var grpcReceiver: GRPCTelemetryReceiver?
    private var grpcStartup: Task<GRPCTelemetryReceiver.Endpoint, Error>?
    private var subscribed: Set<String> = []
    private var subscribing: Set<String> = []
    private var titleJobs: Set<String> = []
    private var observedQuestionAnswers: [String: [String: Date]] = [:]
    private static let asyncQuestionReplyMinutesKey = "asyncQuestionReplyMinutes"
    private static let defaultAsyncQuestionReplyMinutes = 5
    @Published private(set) var asyncQuestionReplyMinutes: Int
    private var asyncQuestionExpiryTask: Task<Void, Never>?
    private var asyncQuestionRefreshQueued = false
    private var hiddenCachedSessions: [String: Session] = [:]
    private var loadedHistory: Set<String> = []
    private var delegationBackfills: Set<String> = []
    private var refreshTask: Task<Void, Never>?
    private var observationTask: Task<Void, Never>?
    private var connectionTask: Task<Void, Never>?
    private let cache: SessionCache?
    @Published private(set) var chatShellCommands: [String: [SessionShellCommand]] = [:]
    private var loadedChatShells: Set<String> = []
    private var runningChatShells: Set<String> = []
    @Published private(set) var closedSessions: Set<String> = []
    @Published private(set) var favoriteSessions: Set<String> = [] {
        didSet { cachedWorkbenchTasks = nil }
    }
    private var cacheReady = false
    private var restoredSessionIDs: Set<String> = []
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
    private var lastCodexConnectionID: String?
    private var socketPath: String?

    init(telemetry: TelemetryStore? = nil, rpc: RPC? = nil, cache: SessionCache? = nil,
         apiPreferences: UserDefaults = .standard) {
        self.apiPreferences = apiPreferences
        let savedReplyMinutes = apiPreferences.integer(forKey: Self.asyncQuestionReplyMinutesKey)
        asyncQuestionReplyMinutes = savedReplyMinutes > 0 ? savedReplyMinutes : Self.defaultAsyncQuestionReplyMinutes
        configuredLLMAPIs = ConfiguredLLMAPI.load(from: apiPreferences, hasOpenAIKey: {
            (try? SessionTurnJudgeKeychain.contains($0)) == true
        }, hasOpenAIEnvironment: EvaluationJudgeTarget.environmentKey(ConfiguredLLMAPI.legacyOpenAIEnvironment) != nil)
        self.telemetry = telemetry ?? TelemetryStore()
        self.cache = cache ?? (telemetry == nil ? SessionCache(directory: SessionCache.defaultDirectory) : nil)
        if let data = apiPreferences.data(forKey: DecisionProfile.Preferences.key),
           let saved = try? JSONDecoder().decode(DecisionProfile.Preferences.self, from: data) {
            decisionProfiles = saved
        }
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
                if let self, self.lastClaudeRefresh.map({ Date.now.timeIntervalSince($0) >= 30 }) ?? true {
                    Task { [weak self] in await self?.refreshClaudeSessions() }
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    func saveBeforeQuit() async {
        subscriptions.stop()
        observationTask?.cancel()
        connectionTask?.cancel()
        asyncQuestionExpiryTask?.cancel()
        sessionManager.claude.client.close()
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
                if lastMode == nil {
                    lastCodexConnectionID = index.lastCodexConnectionID
                    if lastCodexConnectionID == evaluationConnectionIdentity(.managed) { lastMode = .managed }
                }
                restoredSessionIDs = Set(index.sessions.map(\.id))
                self.sessions = Dictionary(index.sessions.map { session in
                    var saved = session
                    saved.status = "notLoaded"
                    saved.flags = []
                    return (saved.id, saved)
                }, uniquingKeysWith: { _, newer in newer })
                self.lastRefreshed = index.lastRefreshed
                self.unreadSessions.formUnion(index.unread ?? [])
                self.favoriteSessions = index.favorites ?? []
                self.closedSessions = index.closedSessions ?? []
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
                for key in history.changeOrder ?? [] where changeOrder[key] == nil { changeOrder[key] = changeOrder.count }
                diffDates.merge(history.diffDates ?? [:]) { current, _ in current }
                try restoreActivities(history.activities, for: id)
                if sessionIssues[id] == nil { sessionIssues[id] = history.sessionIssue }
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
                historyVersions[id] = history.verifiedVersion
            }
            queueAsyncQuestionExpiryRefresh()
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
                if page == .insights { scheduleActivityRefresh() }
                if let selected = selectedSession,
                   reviewThreads[thread] == selected || isInSession(thread, selected) {
                    scheduleActivityRefresh()
                }
            }
        }
        for item in items where activities[item.id] == nil {
            let activity = try Activity(cached: item)
            if activity.thread == thread {
                recordActivity(activity)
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
        let savedSessions = sessions.merging(hiddenCachedSessions) { visible, _ in visible }
        let index = SessionCache.Index(sessions: Array(savedSessions.values), selected: selectedSession,
                                       lastRefreshed: lastRefreshed, unread: unreadSessions, favorites: favoriteSessions,
                                       closedSessions: closedSessions,
                                       lastCodexConnectionID: lastCodexConnectionID)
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
                    includesPrompts: cachedPrompts.contains(id), sessionIssue: sessionIssues[id],
                    versionVerified: historyVersions[id] != nil ? true : nil,
                    changeOrder: changedActivityIDsByThread[id]?.sorted { changeOrder[$0, default: 0] < changeOrder[$1, default: 0] },
                    diffDates: diffs[id].map { snapshot in diffDates.filter { snapshot[$0.key] != nil } })
                return (id, snapshot)
            })
            try await cache.save(index: index, histories: histories, removing: removed)
        } catch {
            dirtyHistory.formUnion(dirty)
            removedHistory.formUnion(removed)
            cacheError = "Couldn’t save sessions. " + error.localizedDescription
        }
    }

    private var shouldRestoreManagedServer: Bool {
        if let lastCodexConnectionID {
            return lastCodexConnectionID == evaluationConnectionIdentity(.managed)
        }
        // Older indexes have no transport record. Prefer a reachable independent server.
        // Only recover an unfinished local session when its socket is absent.
        guard let id = selectedSession, restoredSessionIDs.contains(id),
              sessions[id]?.origin == .local(.codex, id: id),
              workbenchTurn(for: id)?.status == "inProgress" else { return false }
        return UnixWebSocket.isMissing(at: RPC.existingSocketPath(override: nil))
    }

    private func attachInBackground(socketPath: String?) async {
        if let connectionTask { await connectionTask.value; return }
        let task = Task { [weak self] in
            guard let self, !Task.isCancelled, !self.connected, !self.startingSession else { return }
            if socketPath == nil, self.shouldRestoreManagedServer {
                await self.connect(.managed, quietly: true)
            } else {
                await self.connect(.existing, socketPath: socketPath ?? self.socketPath, quietly: true)
            }
        }
        connectionTask = task
        await task.value
        connectionTask = nil
    }

    var connected: Bool { mode != nil }
    var codexSessionConnection: String {
        guard lastMode == .existing, let socketPath,
              socketPath != RPC.existingSocketPath(override: nil) else { return "local" }
        return "socket:" + URL(fileURLWithPath: socketPath).standardizedFileURL.path
    }

    func supports(_ feature: AgentPlatform.Feature, for id: String) -> Bool {
        sessionManager.origin(for: id).platform.supports(feature)
    }

    func sessionControlsAvailable(for id: String) -> Bool {
        let origin = sessionManager.origin(for: id)
        guard sessionManager.owns(origin) else { return false }
        return switch origin.platform {
        case .codex: connected
        case .claudeCode: ClaudeCode.available
        }
    }

    func canRenameSession(_ id: String) -> Bool {
        supports(.rename, for: id) && sessionControlsAvailable(for: id)
    }

    func runtimeConnected(for thread: String) -> Bool {
        let origin = sessionManager.origin(for: thread)
        guard sessionManager.owns(origin) else { return false }
        return origin.platform == .claudeCode ? claudeConnected : connected
    }
    var selected: Session? { selectedSession.flatMap { sessions[$0] } }

    private func markSelectedSessionRead() {
        guard let id = selectedSession, unreadSessions.contains(id) else { return }
        unreadSessions.remove(id)
        scheduleCacheWrite()
    }

    private func markSessionUnread(_ id: String) {
        guard sessions[id]?.parent == nil, page != .work || selectedSession != id,
              !unreadSessions.contains(id) else { return }
        unreadSessions.insert(id)
        scheduleCacheWrite()
    }
    var request: HumanRequest? { selectedRequest.flatMap { requests[$0] } }
    var activity: Activity? { selectedActivity.flatMap { activities[$0] } }

    var pending: [HumanRequest] {
        requests.values.filter { $0.finished == nil }.sorted { $0.started < $1.started }
    }

    func decisionFacts(for request: HumanRequest) -> DecisionProfile.Facts? {
        guard let cwd = sessions[request.thread]?.cwd, cwd.hasPrefix("/") else { return nil }
        return request.decisionFacts(project: cwd, changedFiles: activity(for: request)?.changes ?? [])
    }

    func approvalContext(for request: HumanRequest) -> ApprovalContext? {
        guard request.supportsDecisionRecommendation, let facts = decisionFacts(for: request),
              !facts.actions.isEmpty else { return nil }
        var paths = activity(for: request)?.changes.compactMap { $0.string("path") } ?? []
        if let path = request.data.string("approvalFilePath") { paths.append(path) }
        let project = URL(fileURLWithPath: facts.project, isDirectory: true)
        paths = paths.map { URL(fileURLWithPath: $0, relativeTo: project).standardizedFileURL.path }
        let workingDirectory: String?
        if let cwd = request.data.string("cwd") {
            workingDirectory = cwd
        } else {
            workingDirectory = facts.kind == .command ? facts.project : nil
        }
        return .init(facts: facts, runtime: request.platform.title,
                     reason: request.data.string("reason") ?? request.data.string("message"), targetPaths: paths,
                     workingDirectory: workingDirectory)
    }

    func approvalSuggestionKey(for request: HumanRequest) -> ApprovalSuggestionKey? {
        guard request.finished == nil, let profile = decisionProfiles.active, let llm = profile.llm,
              let facts = approvalContext(for: request)?.facts, profile.effectiveScope.includes(facts),
              profile.recommendation(for: facts) == .noMatch,
              let api = configuredLLMAPIs.first(where: { $0.id == llm.connectionId }),
              api.supportsModel(llm.modelId) else { return nil }
        return .init(receipt: request.receipt, profile: profile.id, version: profile.version, facts: facts, endpoint: api.endpoint)
    }

    func approvalRecommendation(for request: HumanRequest) -> DecisionProfile.Recommendation? {
        guard request.finished == nil, request.supportsDecisionRecommendation, let profile = decisionProfiles.active else { return nil }
        let facts = approvalContext(for: request)?.facts
        if let facts, !profile.effectiveScope.includes(facts) { return nil }
        let exact = profile.recommendation(for: facts)
        if exact != .noMatch { return exact }
        if let key = approvalSuggestionKey(for: request), let result = modelApprovalSuggestions[key] { return result }
        if profile.llm != nil && facts != nil && approvalSuggestionKey(for: request) == nil {
            return .manual("The configured model connection is unavailable.")
        }
        return .noMatch
    }

    func approvalModelRequest(profile: DecisionProfile, context: ApprovalContext) async throws -> (ApprovalModelRequest, EvaluationJudgeTarget) {
        guard let llm = profile.llm,
              let api = configuredLLMAPIs.first(where: { $0.id == llm.connectionId }), api.supportsModel(llm.modelId) else {
            throw EvaluationJudgeExecutionError.unsupportedProvider
        }
        let target = api.target
        let projectContext = profile.effectiveProjectContext
        let excerpts = projectContext.permits(target)
            ? await Task.detached { context.projectInstructions(sources: projectContext.sources) }.value : []
        try Task.checkCancellation()
        guard configuredLLMAPIs.first(where: { $0.id == api.id }) == api else {
            throw EvaluationJudgeExecutionError.routeChanged
        }
        return (try ApprovalModelRequest(profile: profile, context: context, excerpts: excerpts, target: target), target)
    }

    func requestApprovalRecommendation(for request: HumanRequest) async {
        guard let live = requests[request.id], canReply(to: request),
              let key = approvalSuggestionKey(for: live), modelApprovalSuggestions[key] == nil,
              let profile = decisionProfiles.active, let context = approvalContext(for: live),
              pendingApprovalSuggestions.insert(key).inserted else { return }
        defer { pendingApprovalSuggestions.remove(key) }
        let recommendation: DecisionProfile.Recommendation
        do {
            let (payload, target) = try await approvalModelRequest(profile: profile, context: context)
            guard let current = requests[request.id], canReply(to: current),
                  approvalSuggestionKey(for: current) == key else { return }
            let response = try await EvaluationJudgeExecutor.requestDecision(body: payload.body, model: payload.model, target: target)
            recommendation = try payload.recommendation(response.text)
        } catch {
            guard !Task.isCancelled else { return }
            recommendation = .manual("Couldn’t get a valid recommendation from the configured model.")
        }
        guard !Task.isCancelled, let current = requests[request.id], canReply(to: current),
              approvalSuggestionKey(for: current) == key else { return }
        let pendingReceipts = Set(pending.map(\.receipt))
        modelApprovalSuggestions = modelApprovalSuggestions.filter { pendingReceipts.contains($0.key.receipt) }
        modelApprovalSuggestions[key] = recommendation
    }

    @discardableResult
    func saveDecisionProfile(_ profile: DecisionProfile) -> Bool {
        guard profile.isValid else { return false }
        var preferences = decisionProfiles
        var saved = profile
        saved.name = saved.name.trimmingCharacters(in: .whitespacesAndNewlines)
        saved.version = (preferences.profiles.first { $0.id == saved.id }?.version ?? 0) + 1
        if let index = preferences.profiles.firstIndex(where: { $0.id == saved.id }) {
            preferences.profiles[index] = saved
        } else {
            preferences.profiles.append(saved)
        }
        return saveDecisionProfiles(preferences)
    }

    func selectDecisionProfile(_ id: UUID?) {
        guard id == nil || decisionProfiles.profiles.contains(where: { $0.id == id }) else { return }
        var preferences = decisionProfiles
        preferences.activeID = id
        _ = saveDecisionProfiles(preferences)
    }

    func removeDecisionProfile(_ id: UUID) {
        var preferences = decisionProfiles
        preferences.profiles.removeAll { $0.id == id }
        if preferences.activeID == id { preferences.activeID = nil }
        _ = saveDecisionProfiles(preferences)
    }

    private func saveDecisionProfiles(_ preferences: DecisionProfile.Preferences) -> Bool {
        do {
            apiPreferences.set(try JSONEncoder().encode(preferences), forKey: DecisionProfile.Preferences.key)
            decisionProfiles = preferences
            return true
        } catch {
            self.error = "Couldn’t save Decision Profiles. " + error.localizedDescription
            return false
        }
    }

    func setAsyncQuestionReplyMinutes(_ minutes: Int) {
        guard minutes > 0, minutes != asyncQuestionReplyMinutes else { return }
        asyncQuestionReplyMinutes = minutes
        apiPreferences.set(minutes, forKey: Self.asyncQuestionReplyMinutesKey)
        refreshAsyncQuestionExpiry()
    }

    private func asyncQuestionDeadline(_ request: HumanRequest) -> Date? {
        guard request.isAsyncQuestion, let turnID = request.turn,
              let turn = turns[turnID], turn.thread == request.thread, let finished = turn.finished else { return nil }
        return finished.addingTimeInterval(Double(asyncQuestionReplyMinutes) * 60)
    }

    private func queueAsyncQuestionExpiryRefresh() {
        guard !asyncQuestionRefreshQueued else { return }
        asyncQuestionRefreshQueued = true
        Task { [weak self] in
            guard let self else { return }
            self.asyncQuestionRefreshQueued = false
            self.refreshAsyncQuestionExpiry()
        }
    }

    private func refreshAsyncQuestionExpiry() {
        asyncQuestionExpiryTask?.cancel()
        asyncQuestionExpiryTask = nil
        let now = Date.now
        var nextDeadline: Date?
        for request in requests.values where request.isAsyncQuestion && request.finished == nil {
            guard let deadline = asyncQuestionDeadline(request) else { continue }
            if deadline <= now {
                var expired = request
                expired.finished = max(request.started, deadline)
                expired.expired = true
                requests[request.id] = expired
                scheduleCacheWrite(history: request.thread)
                evaluationConversationChanged(request.thread)
            } else {
                nextDeadline = min(nextDeadline ?? deadline, deadline)
            }
        }
        guard let nextDeadline else { return }
        let interval = min(nextDeadline.timeIntervalSince(now), 24 * 60 * 60)
        asyncQuestionExpiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(interval))
            guard !Task.isCancelled else { return }
            self?.refreshAsyncQuestionExpiry()
        }
    }

    struct ProjectActivity {
        var running = 0
        var needsYou = 0
        var latest: Session?
    }

    func projectActivity(for paths: Set<String>) -> [String: ProjectActivity] {
        let projectSessions = sessions.values.filter {
            $0.parent == nil && !$0.isGuardianReview && paths.contains($0.cwd)
        }
        guard !projectSessions.isEmpty else { return [:] }
        let waiting = Set(requests.values.lazy.filter { $0.finished == nil }.map { self.root(for: $0.thread) })
            .union(attentionRuleHits.map { root(for: $0.thread) })
        var summaries: [String: ProjectActivity] = [:]
        for session in projectSessions {
            var summary = summaries[session.cwd, default: ProjectActivity()]
            let state = sessionStatus(session)
            if waiting.contains(session.id) || state.hasPrefix("Awaiting") {
                summary.needsYou += 1
            } else if state == "Running" {
                summary.running += 1
            }
            let latest = summary.latest
            if (session.updated ?? .distantPast, session.id) > (latest?.updated ?? .distantPast, latest?.id ?? "") {
                summary.latest = session
            }
            summaries[session.cwd] = summary
        }
        return summaries
    }

    private var matchingRoots: [Session] {
        sessions.values.filter { session in
            session.parent == nil && !session.isGuardianReview &&
                (query.isEmpty || (session.title + " " + session.cwd).localizedCaseInsensitiveContains(query))
        }
    }

    var roots: [Session] {
        matchingRoots.sorted {
            if ($0.status == "active") != ($1.status == "active") { return $0.status == "active" }
            return ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast)
        }
    }

    var workbenchTasks: [(session: Session, turn: TurnSpan?, status: String)] {
        if let cachedWorkbenchTasks { return cachedWorkbenchTasks }
        let roots = matchingRoots
        let waiting = Set(requests.values.lazy.filter { $0.finished == nil }.map { self.root(for: $0.thread) })
        let rules = Set(attentionRuleHits.map { root(for: $0.thread) })
        let tasks = roots.map { session in
            let turn = workbenchTurn(for: session.id)
            let status = waiting.contains(session.id) ? "Needs you" : workbenchStatus(session, turn: turn)
            return (session: session, turn: turn, status: status)
        }
        let keys = tasks.map { task -> (favorite: Bool, priority: Int, updated: Date, id: String) in
            let priority: Int
            if task.status == "Needs you" || task.status.hasPrefix("Awaiting") { priority = 0 }
            else if rules.contains(task.session.id) || task.status == "Failed" { priority = 1 }
            else { priority = task.status == "Running" ? 2 : 3 }
            return (favoriteSessions.contains(task.session.id), priority, task.session.updated ?? .distantPast, task.session.id)
        }
        let ordered = keys.indices.sorted {
            let a = keys[$0], b = keys[$1]
            if a.favorite != b.favorite { return a.favorite }
            if a.priority != b.priority { return a.priority < b.priority }
            return (a.updated, a.id) > (b.updated, b.id)
        }.map { tasks[$0] }
        cachedWorkbenchTasks = ordered
        return ordered
    }

    func sessionLastActivity(_ id: String) -> Date? {
        let turn = workbenchTurn(for: id)
        return [sessions[id]?.updated, insightActivityDates[id], turn?.finished ?? turn?.started]
            .compactMap { $0 }.max()
    }

    func setSessionClosed(_ closed: Bool, for id: String) async {
        await restoreSavedData()
        guard let session = sessions[id], session.parent == nil, !session.isGuardianReview,
              closedSessions.contains(id) != closed else { return }
        if closed { closedSessions.insert(id) }
        else { closedSessions.remove(id) }
        await flushCache()
    }

    func setSessionFavorite(_ favorite: Bool, for id: String) async {
        await restoreSavedData()
        guard let session = sessions[id], session.parent == nil, !session.isGuardianReview,
              favoriteSessions.contains(id) != favorite else { return }
        if favorite { favoriteSessions.insert(id) }
        else { favoriteSessions.remove(id) }
        scheduleCacheWrite()
    }

    func workbenchStatus(_ session: Session) -> String {
        if requests.values.contains(where: { $0.finished == nil && root(for: $0.thread) == session.id }) {
            return "Needs you"
        }
        return workbenchStatus(session, turn: workbenchTurn(for: session.id))
    }

    private func workbenchTurn(for thread: String) -> TurnSpan? {
        if let turn = liveTurns[thread].flatMap({ turns[$0] }) { return turn }
        if let latestTurnsByThread { return latestTurnsByThread[thread] }
        var latest: [String: TurnSpan] = [:]
        for turn in turns.values {
            if let current = latest[turn.thread], turnOrder(current) >= turnOrder(turn) { continue }
            latest[turn.thread] = turn
        }
        latestTurnsByThread = latest
        return latest[thread]
    }

    private func workbenchStatus(_ session: Session, turn: TurnSpan?) -> String {
        let state = sessionStatus(session)
        if session.isIdleClaudeTerminal || state == "Running" || state.hasPrefix("Awaiting") { return state }
        if turn?.status == "failed" { return "Failed" }
        if turn?.status == "interrupted" { return "Interrupted" }
        if turn?.status == "completed", state == "Idle" || state == "History" { return "Completed" }
        if turn?.status == "inProgress", state == "History" { return "Last seen running" }
        return state
    }

    func taskProgress(_ turn: TurnSpan) -> String? {
        let rootCount = activityProgressByThread[turn.thread]?[turn.id]?.activityCount ?? 0
        var changes = 0
        var handoffs = 0
        var visitedThreads: Set<String> = [turn.thread]
        var threads = [turn.thread]
        while let thread = threads.popLast() {
            guard let summary = activityProgressByThread[thread]?[turn.id] else { continue }
            changes += summary.changeCount
            handoffs += summary.handoffIDs.count
            for id in summary.handoffIDs {
                guard let handoff = activities[id]?.delegation else { continue }
                for recipient in handoff.recipients where sessions[recipient.thread]?.parent == thread {
                    if visitedThreads.insert(recipient.thread).inserted { threads.append(recipient.thread) }
                }
            }
        }
        var parts: [String] = []
        if let plan = turnPlanProgress[turn.id] { parts.append(plan) }
        else if rootCount > 0 {
            parts.append(rootCount.formatted() + (rootCount == 1 ? " activity" : " activities"))
        }
        if changes > 0 { parts.append(changes.formatted() + (changes == 1 ? " change" : " changes")) }
        if handoffs > 0 { parts.append(handoffs.formatted() + (handoffs == 1 ? " handoff" : " handoffs")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func turnOrder(_ turn: TurnSpan) -> (Date, Date, String) {
        (turn.started ?? turn.finished ?? .distantPast, turn.finished ?? .distantFuture, turn.id)
    }

    func traces(forSession root: String) async throws -> [TelemetryRecord] {
        let threads = Set(lanes(root).map { $0.session.id })
        let aliases = telemetryAliasOwners
        let scopes = Set(turns.values.lazy.filter { threads.contains($0.thread) }.map {
            self.telemetryTurnScope(thread: $0.thread, turn: $0.id, aliasOwners: aliases)
        })
        return try await telemetry.traces(on: scopes)
    }

    var topologyRoots: [Session] {
        sessions.values.filter { session in
            !session.isGuardianReview && (session.parent.map { sessions[$0] == nil || $0 == session.id } ?? true)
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
        if childrenByParent == nil {
            var children: [String: [Session]] = [:]
            for session in sessions.values {
                if let parent = session.parent { children[parent, default: []].append(session) }
            }
            childrenByParent = children.mapValues { siblings in
                siblings.sorted { ($0.updated ?? .distantPast, $0.id) < ($1.updated ?? .distantPast, $1.id) }
            }
        }
        var seen: Set<String> = []
        func walk(_ id: String, _ level: Int) -> [(Session, Int)] {
            guard seen.insert(id).inserted, let row = sessions[id] else { return [] }
            let children = childrenByParent?[id] ?? []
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
        if requests.values.contains(where: { $0.finished == nil && $0.thread == session.id }) { return "Needs you" }
        return sessionStatus(session)
    }

    private func sessionStatus(_ session: Session) -> String {
        switch session.status {
        case "active":
            if session.flags.contains("waitingOnApproval") { return "Awaiting approval" }
            if session.flags.contains("waitingOnUserInput") { return "Awaiting answer" }
            return "Running"
        case "idle", "terminalIdle": return "Idle"
        case "terminalOpen": return "Open in Terminal"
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

    func activities(in thread: String, turn: String) -> [Activity] {
        activityIDsByTurn[thread]?[turn]?.compactMap { activities[$0] } ?? []
    }

    func hasActivities(in thread: String) -> Bool { activityIDsByThread[thread]?.isEmpty == false }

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
        lanes(root).flatMap { lane in
            (changedActivityIDsByThread[lane.session.id] ?? []).compactMap { activities[$0] }
        }.sorted {
            let lhs = $0.started ?? $0.finished ?? turns[$0.turn]?.started ?? .distantPast
            let rhs = $1.started ?? $1.finished ?? turns[$1.turn]?.started ?? .distantPast
            return (lhs, changeOrder[$0.id] ?? 0) < (rhs, changeOrder[$1.id] ?? 0)
        }
    }

    func sessionChanges(for root: String) -> SessionChanges {
        let members = lanes(root).map { $0.session }
        let directories = Dictionary(uniqueKeysWithValues: members.map { ($0.id, $0.cwd) })
        if let cachedChanges, cachedChanges.root == root, cachedChanges.directories == directories {
            return cachedChanges.value
        }
        let items = Dictionary(grouping: changeItems(for: root).filter { !$0.failed && $0.result != "inProgress" },
                               by: { $0.thread })
        var reports: [SessionChanges.Report] = []
        for session in members {
            let byTurn = Dictionary(grouping: items[session.id] ?? [], by: \.turn)
            let combined = diffs[session.id] ?? [:]
            for turn in Set(byTurn.keys).union(combined.keys) {
                let edits = byTurn[turn] ?? []
                let first = edits.first
                let time = turns[turn]?.started ?? first?.started ?? first?.finished ?? diffDates[turn] ?? .distantPast
                reports.append(.init(turn: turn, time: time, directory: session.cwd,
                                     changes: edits.flatMap(\.changes), combined: combined[turn]))
            }
        }
        let result = SessionChanges(reports: reports.sorted { ($0.time, $0.turn) < ($1.time, $1.turn) })
        cachedChanges = (root, directories, result)
        return result
    }

    func changeCount(for root: String) -> Int { sessionChanges(for: root).files.count }

    func reviews(for root: String) -> [SessionReview] {
        let threads = [root] + reviewThreads.compactMap { $0.value == root && $0.key != root ? $0.key : nil }
        var runs: [SessionReview] = []
        for thread in threads {
            let groups = Dictionary(grouping: activities(in: thread).filter {
                $0.kind == "enteredReviewMode" || $0.kind == "exitedReviewMode" ||
                    ($0.kind == "agentMessage" && reviewTurns.contains($0.turn))
            }, by: \.turn)
            let ids = reviewTurns.filter { turns[$0]?.thread == thread }
            for id in Set(groups.keys).union(ids) {
                let items = (groups[id] ?? []).sorted { ($0.timelineDate, $0.id) < ($1.timelineDate, $1.id) }
                let span = turns[id]
                let exit = items.last { $0.kind == "exitedReviewMode" && $0.result != "inProgress" }
                runs.append(.init(id: id, date: span?.started ?? items.first?.timelineDate ?? span?.finished ?? .distantPast,
                                  status: span?.status, exited: exit?.detail,
                                  messages: items.filter { $0.kind == "agentMessage" }.compactMap(\.detail)))
            }
        }
        return runs.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    func connect(_ target: RPC.Mode, socketPath: String? = nil, quietly: Bool = false) async {
        guard !connecting else { return }
        if mode == .managed && (liveTurns.keys.contains { self.sessionManager.origin(for: $0).platform == .codex } || pending.contains { self.sessionManager.origin(for: $0.thread).platform == .codex }) {
            error = "Finish or stop the active turns before switching this server connection."
            return
        }
        if target == .existing && quietly && !connected {
            let path = RPC.existingSocketPath(override: socketPath)
            if UnixWebSocket.isMissing(at: path) {
                let message = "No existing Codex socket at \(path)."
                if attachmentMessage != message { attachmentMessage = message }
                return
            }
        }
        resetLiveConnection()
        rpc.close()
        connecting = true
        if !quietly { error = nil }
        attachmentMessage = nil
        defer { connecting = false }
        do {
            if target == .managed { await startTelemetry() }
            try Task.checkCancellation()
            _ = try await rpc.connect(mode: target, executable: executable,
                                      telemetry: target == .managed ? httpCollector : nil, socketPath: socketPath)
            lastMode = target
            self.socketPath = socketPath
            lastCodexConnectionID = evaluationConnectionIdentity(target)
            mode = target
            subscriptions.codexChanged(account: true)
            scheduleCacheWrite()
            if target == .existing {
                telemetryStatus = "Existing Codex sessions keep their own export settings."
            } else if httpCollector != nil {
                telemetryStatus = "Receiving Codex telemetry on this Mac."
            }
            await loadSessions(quietly: quietly)
            if let loaded = await discoverLoaded() { await hideUnavailableCachedSessions(loaded: loaded) }
            let selected = selectedSession
            if let selected { await history(selected) }
            let connection = connectionRevision
            let questionRoots = Set(pending.lazy.filter {
                $0.isAsyncQuestion && self.asyncQuestionDeadline($0) == nil && self.sessionManager.owns($0.origin)
            }.map { self.root(for: $0.thread) })
            for root in questionRoots where root != selected && connection == connectionRevision {
                await history(root)
            }
            if evaluationStarted {
                for session in sessionEvaluation.observedSessions where evaluationOrigin(session).platform == .codex {
                    await sessionEvaluation.recoverDeliveryChecks(session)
                    evaluationConversationChanged(session)
                }
            }
            refreshTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3))
                    guard let self, !Task.isCancelled else { break }
                    _ = await self.discoverLoaded()
                }
            }
        } catch {
            if target == .existing {
                attachmentMessage = "Couldn't attach to the existing Codex server. " + (attachmentMessage ?? error.localizedDescription)
            } else if quietly {
                attachmentMessage = attachmentMessage ?? error.localizedDescription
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
        evaluationCompletedGoalTurns.removeAll()
        connectionRevision = UUID()
        invalidateCodexSkillCatalogs()
        let codexPending = pending.filter { $0.platform == .codex && !$0.isAsyncQuestion }
        for request in codexPending { approvalReminders?.clear(request.receipt) }
        freshExecutionThreads.removeAll()
        operationsObserver?.resetExecutionConnection()
        if let operationsObserver {
            let disconnected = Date.now
            for request in codexPending {
                operationsObserver.recordSecurityEvent(SecurityAuditEvent(request, phase: .disconnected, time: disconnected))
            }
        }
        refreshTask?.cancel()
        refreshTask = nil
        if mode != nil { subscriptions.codex.reset() }
        mode = nil
        liveTurns = liveTurns.filter { self.sessionManager.origin(for: $0.key).platform == .claudeCode }
        observedTokenTotals.removeAll()
        observedTokenDeltas.removeAll()
        queuingDenialGuidance.removeAll()
        subscribed.removeAll()
        subscribing.removeAll()
        titleJobs.removeAll()
        loadedHistory.removeAll()
        delegationBackfills.removeAll()
        serverVersions.removeAll()
        for request in codexPending {
            if selectedRequest == request.id { selectedRequest = nil }
            requests.removeValue(forKey: request.id)
            awaitingAcknowledgement.remove(request.id)
        }
        for id in sessions.keys where sessionManager.origin(for: id).platform == .codex { sessions[id]?.status = "notLoaded"; sessions[id]?.flags = [] }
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
        let connection = connectionRevision
        do {
            var params: JSONObject = ["sourceKinds": Self.sessionSources]
            params["sortKey"] = "updated_at"
            if cacheReady, !sessions.isEmpty { params["useStateDbOnly"] = true }
            if more, let historyCursor { params["cursor"] = historyCursor }
            let result = try await sessionManager.codex.list(params)
            guard connection == connectionRevision else { return }
            for record in result.objects("data") { upsert(record) }
            historyCursor = result.string("nextCursor")
            lastRefreshed = .now
            await restoreGuardianParents(connection: connection, candidates: sessions.values.filter {
                if $0.isGuardianReview { return $0.parent.map { sessions[$0] == nil } ?? true }
                return $0.guardianReview == nil && $0.parent == nil && $0.hasLegacyGuardianTitle
            })
        } catch {
            guard connection == connectionRevision else { return }
            if quietly { attachmentMessage = "Couldn’t refresh Sessions. " + error.localizedDescription }
            else { self.error = error.localizedDescription }
        }
    }

    private static let sessionSources = ["cli", "vscode", "exec", "appServer", "subAgent", "subAgentThreadSpawn", "subAgentReview", "subAgentOther"]

    private func restoreGuardianParents(connection: UUID, candidates: [Session]) async {
        for candidate in candidates {
            guard connection == connectionRevision, !Task.isCancelled else { return }
            var review = sessions[candidate.id] ?? candidate
            if review.parent == nil,
               review.isGuardianReview || (review.guardianReview == nil && review.hasLegacyGuardianTitle) {
                // The state-DB-only list can omit the rollout parent. Read the exact
                // thread without loading turns or resuming the reviewer.
                guard let record = try? await configurationThread(review.id),
                      connection == connectionRevision else { continue }
                upsert(record, historical: true)
                review = sessions[review.id] ?? review
            }
            guard review.isGuardianReview, let parent = review.parent, parent != review.id else { continue }
            if sessions[parent] == nil,
               let result = try? await sessionManager.codex.list(["includedThreadIds": [parent],
                                                                  "sourceKinds": Self.sessionSources]),
               connection == connectionRevision,
               let owner = result.objects("data").first(where: { $0.string("id") == parent }) {
                upsert(owner, historical: true)
            }
        }
        if connection == connectionRevision, let selected = selectedSession,
           sessions[selected]?.isGuardianReview == true {
            let root = root(for: selected)
            if root != selected { selectedSession = root }
        }
    }

    func configurationSessions(archived: Bool, cursor: String? = nil) async throws -> ConfigurationSessionPage {
        guard connected else { throw RPCError.offline }
        var request: JSONObject = ["archived": archived, "sourceKinds": Self.sessionSources, "sortKey": "updated_at"]
        if let cursor { request["cursor"] = cursor }
        let result = try await sessionManager.codex.list(request)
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
        guard canRenameSession(id) else { throw RPCError.offline }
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
                closeSessionTab(id)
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
        let reply = try await sessionManager.codex.read(id, includeTurns: false)
        guard let record = reply.object("thread"), record.string("id") == id else { throw AgentConfigurationError.missingSession }
        return record
    }

    private func discoverLoaded() async -> Set<String>? {
        guard connected, !discovering else { return nil }
        discovering = true
        defer { discovering = false }
        let connection = connectionRevision
        guard let result = try? await rpc.request("thread/loaded/list"), connection == connectionRevision,
              let ids = result["data"] as? [String] else { return nil }
        for id in ids where !subscribed.contains(id) && !titleJobs.contains(id) {
            guard connection == connectionRevision else { return nil }
            await subscribe(id, quiet: true, inspectBeforeResume: true)
        }
        return connection == connectionRevision ? Set(ids) : nil
    }

    private func hideUnavailableCachedSessions(loaded: Set<String>) async {
        guard let cache, cacheReady else { return }
        let connection = connectionRevision
        let candidateIDs = sessions.values.filter { session in
            restoredSessionIDs.contains(session.id) && session.platform == .codex && session.title == "Untitled session" &&
            session.status == "notLoaded" && !loaded.contains(session.id) &&
            sessionManager.owns(sessionManager.origin(for: session.id))
        }.map(\.id)
        for id in candidateIDs {
            guard connection == connectionRevision, !Task.isCancelled else { return }
            guard let history = try? await cache.histories([id])[id],
                  history.sessionIssue?.message == "no rollout found for thread id \(id)",
                  !history.complete, history.activities.isEmpty, history.turns.isEmpty,
                  history.requests.isEmpty, history.diffs.isEmpty, history.usage == nil,
                  history.reviewTurns.isEmpty, let candidate = sessions[id],
                  candidate.status == "notLoaded", candidate.title == "Untitled session" else { continue }
            guard connection == connectionRevision else { return }
            do {
                _ = try await sessionManager.codex.read(id, includeTurns: false)
            } catch RPCError.rejected(let message) where message == "thread not loaded: \(id)" {
                guard connection == connectionRevision, sessions[id] == candidate,
                      !subscribed.contains(id), !subscribing.contains(id), liveTurns[id] == nil,
                      !dirtyHistory.contains(id), !unreadSessions.contains(id), !hasActivities(in: id),
                      !turns.values.contains(where: { $0.thread == id }),
                      !requests.values.contains(where: { $0.thread == id }),
                      !sessions.values.contains(where: { $0.parent == id }) else { continue }
                closeSessionTab(id)
                hiddenCachedSessions[id] = sessions.removeValue(forKey: id)
                if selectedSession == id { selectedSession = nil; selectedRequest = nil; selectedActivity = nil }
                if error == message { error = nil }
            } catch RPCError.timedOut(_), RPCError.offline {
                return
            } catch {
                continue
            }
        }
    }

    func select(_ session: String) async {
        await select(session, activity: nil)
    }

    private func select(_ session: String, activity: Activity?, failedTurn: TurnSpan? = nil) async {
        let root = root(for: session)
        if selectedSession == root, page == .work { openSelectedTab() }
        let openFailure = showSession(root, activity: activity, failedTurn: failedTurn)
        await loadSelectedSession(root, openFailure: openFailure)
    }

    private func showSession(_ root: String, activity: Activity? = nil, failedTurn: TurnSpan? = nil) -> TurnSpan? {
        let returning = selectedSession == root || sessionDestinations[root] != nil
        selectedSession = root
        page = .work
        let openFailure = returning && activity == nil ? nil : failedTurn
        if activity != nil || openFailure != nil {
            clearInspectorSelection()
            pane = .workflow
            selectedActivity = activity?.id
            selectedTurn = openFailure?.id
            focusedWorkflowTurn = openFailure?.id
            if let openFailure { selectFailedActivity(openFailure) }
        }
        return openFailure
    }

    private func loadSelectedSession(_ root: String, openFailure: TurnSpan? = nil) async {
        await restoreCachedHistory(root)
        guard !Task.isCancelled else { return }
        await history(root)
        if let failedTurn = openFailure, page == .work, selectedSession == root,
           selectedTurn == failedTurn.id, selectedActivity == nil {
            selectFailedActivity(failedTurn)
        }
    }

    private func openSelectedTab() {
        guard let id = selectedSession, sessions[id] != nil, !openSessionIDs.contains(id) else { return }
        openSessionIDs.append(id)
    }

    func switchSessionTab(backward: Bool) {
        guard openSessionIDs.count > 1, let current = selectedSession,
              let index = openSessionIDs.firstIndex(of: current) else { return }
        let count = openSessionIDs.count
        activateSessionTab(openSessionIDs[(index + (backward ? -1 : 1) + count) % count])
    }

    func closeSessionTab(_ id: String) {
        guard let index = openSessionIDs.firstIndex(of: id) else { return }
        openSessionIDs.remove(at: index)
        guard selectedSession == id else { return }
        if openSessionIDs.isEmpty {
            sessionSwitchLoad?.cancel()
            selectedSession = nil
        } else {
            activateSessionTab(openSessionIDs[min(index, openSessionIDs.count - 1)])
        }
    }

    func activateSessionTab(_ target: String) {
        guard openSessionIDs.contains(target), sessions[target] != nil else { return }
        // Archive notifications can remove the active tab while another page is open.
        selectedSession = target
        sessionSwitchLoad?.cancel()
        sessionSwitchLoad = Task { [weak self] in
            guard let self, self.selectedSession == target, !Task.isCancelled else { return }
            await self.loadSelectedSession(target)
        }
    }

    func selectTask(_ session: String, failedTurn: TurnSpan?) async {
        let scopedTurn = failedTurn.flatMap { $0.thread == session && $0.status == "failed" ? $0 : nil }
        await select(session, activity: nil, failedTurn: scopedTurn)
    }

    private func selectFailedActivity(_ turn: TurnSpan) {
        selectedActivity = activities(in: turn.thread, turn: turn.id).filter(\.failed)
            .max { $0.timelineDate < $1.timelineDate }?.id
    }

    func recordRuleAttention(_ hit: ExecutionRuleHit, isNew: Bool = false) {
        if let index = attentionRuleHits.firstIndex(where: { $0.id == hit.id }) {
            attentionRuleHits[index] = hit
        } else if isNew {
            attentionRuleHits.append(hit)
        }
        if selectedRuleHit?.id == hit.id { selectedRuleHit = hit }
    }

    func selectRuleHit(_ hit: ExecutionRuleHit) {
        selectedSession = root(for: hit.thread)
        selectedWorkflowAgent = nil
        selectedRequest = nil
        selectedActivity = nil
        selectedTurn = hit.turn
        workflowSelection = []
        selectedRuleHit = hit
        page = .work
        pane = .workflow
    }

    func dismissRuleAttention(_ id: UUID) { attentionRuleHits.removeAll { $0.id == id } }

    func turnStatus(_ id: String, thread: String) -> String? {
        guard let turn = turns[id], turn.thread == thread else { return nil }
        switch turn.status {
        case "inProgress":
            return runtimeConnected(for: thread) && liveTurns[thread] == id ? "Running" : "Last seen running"
        case "completed": return "Completed"
        case "failed": return "Failed"
        case "interrupted": return "Interrupted"
        default: return turn.status
        }
    }

    func select(_ request: HumanRequest) {
        select(request, on: .approvals)
    }

    func selectWorkflowRequest(_ request: HumanRequest) {
        select(request, on: .work)
    }

    private func select(_ request: HumanRequest, on destination: Page) {
        if destination == .approvals { approvalsSection = .pending }
        selectedSession = root(for: request.thread)
        selectedWorkflowAgent = nil
        workflowSelection = []
        selectedRequest = request.id
        selectedActivity = nil
        selectedTurn = nil
        selectedSessionIssue = nil
        selectedRuleHit = nil
        page = destination
        pane = .workflow
    }

    func clearInspectorSelection() {
        workflowSelection = []
        selectedWorkflowAgent = nil
        selectedActivity = nil
        selectedRequest = nil
        selectedTurn = nil
        selectedSessionIssue = nil
        selectedRuleHit = nil
    }

    func select(_ activity: Activity) {
        workflowSelection = []
        selectedWorkflowAgent = nil
        selectedActivity = activity.id
        selectedRequest = nil
        selectedTurn = nil
        selectedSessionIssue = nil
        selectedRuleHit = nil
    }

    func selectWorkflowBlock(_ primary: WorkflowSelection, nearby: [WorkflowSelection]) {
        switch primary {
        case .activity(let id):
            guard let item = activities[id] else { return }
            select(item)
        case .request(let id):
            guard let request = requests[id] else { return }
            selectWorkflowRequest(request)
        }
        var seen = Set([primary])
        workflowSelection = nearby.filter { seen.insert($0).inserted }
        workflowBlockSelectionID = UUID()
    }

    func workflowActivity(_ id: String) -> Activity? { activities[id] }

    func linkedTool(for hook: Activity) -> Activity? {
        guard let item = hook.diagnostics?.linkedItem, !hook.turn.isEmpty else { return nil }
        let match = activities[hook.thread + "/" + hook.turn + "/" + item]
        return match?.isToolCall == true || match?.kind == "fileChange" ? match : nil
    }

    func linkedHooks(for tool: Activity) -> [Activity] {
        guard !tool.turn.isEmpty else { return [] }
        let ids = hookIDsByTool[ToolLink(tool, item: tool.item)] ?? []
        return ids.compactMap { activities[$0] }.sorted { ($0.timelineDate, $0.id) < ($1.timelineDate, $1.id) }
    }

    func workflowCommandRecovery(for item: Activity) -> WorkflowCommandRecovery? {
        guard item.kind == "commandExecution", item.command?.isEmpty == false,
              item.finishedWithTurn != true, item.finished != nil else { return nil }
        return WorkflowCommandRecovery.matching(item, in: activities(in: item.thread, turn: item.turn))
    }

    func workflowRelatedActivity(to destination: WorkflowInspectorDestination?) -> [WorkflowSelection] {
        switch destination {
        case .activity(let id):
            guard let item = activities[id] else { return [] }
            var related: [WorkflowSelection] = []
            if item.kind == "hookRun", let tool = linkedTool(for: item) {
                related.append(.activity(tool.id))
            }
            if item.isToolCall || item.kind == "fileChange" {
                related += linkedHooks(for: item).map { .activity($0.id) }
            }
            if !item.turn.isEmpty {
                related += requests.values.filter {
                    $0.thread == item.thread && $0.turn == item.turn && $0.item == item.item
                }.sorted { ($0.started, $0.id) < ($1.started, $1.id) }.map { .request($0.id) }
            }
            if let handoff = item.delegation, !handoff.recipients.isEmpty {
                related += workflowHandoffs(in: root(for: item.thread), involving: Set(handoff.recipients.map(\.thread)))
                    .map { .activity($0.id) }
            }
            var seen: Set<WorkflowSelection> = [.activity(id)]
            return related.filter { seen.insert($0).inserted }
        case .request(let id):
            return requests[id].flatMap { activity(for: $0) }.map { [.activity($0.id)] } ?? []
        case .agent(let thread):
            return workflowHandoffs(in: root(for: thread), involving: [thread]).map { .activity($0.id) }
        default:
            return []
        }
    }

    func sessionIssue(for thread: String) -> SessionIssue? {
        if let issue = sessionIssues[thread] { return issue }
        if liveTurns[thread] != nil { return nil }
        if let turn = turns.values.lazy.filter({ $0.thread == thread }).max(by: {
            ($0.finished ?? $0.started ?? .distantPast, $0.id) < ($1.finished ?? $1.started ?? .distantPast, $1.id)
        }), turn.status == "failed" {
            return SessionIssue(title: "Turn failed", message: turn.errorMessage ?? "No diagnostic was saved.", turn: turn.id)
        }
        return nil
    }

    func revealSessionIssue(_ thread: String) {
        guard sessionIssue(for: thread) != nil else { return }
        clearInspectorSelection()
        selectedSessionIssue = thread
        pane = .workflow
    }

    private func recordSessionIssue(_ issue: SessionIssue?, thread: String) {
        sessionIssues[thread] = issue
        if issue == nil, selectedSessionIssue == thread { selectedSessionIssue = nil }
        scheduleCacheWrite(history: thread)
    }

    func showWorkflowAgent(_ thread: String, reveal: Bool = true) {
        guard sessions[thread] != nil else { return }
        selectedSession = root(for: thread)
        clearInspectorSelection()
        selectedWorkflowAgent = thread
        page = .work
        pane = .workflow
        if reveal { workflowReveal = UUID() }
    }

    func revealWorkflowTurn(_ turn: TurnSpan, reveal: Bool = true) {
        selectedSession = root(for: turn.thread)
        clearInspectorSelection()
        selectedTurn = turn.id
        focusedWorkflowTurn = turn.id
        page = .work
        pane = .workflow
        if reveal { workflowReveal = UUID() }
    }

    func closeWorkflowTurn() {
        if selectedTurn == focusedWorkflowTurn { selectedTurn = nil }
        focusedWorkflowTurn = nil
    }

    func workflowTurnDetail(_ turn: TurnSpan, liveEnd: Date? = nil) -> WorkflowTurnDetail {
        WorkflowTurnDetail(turn: turn, activities: activities(in: turn.thread, turn: turn.id),
            requests: requests.values.filter { $0.thread == turn.thread && $0.turn == turn.id },
            liveEnd: runtimeConnected(for: turn.thread) && liveTurns[turn.thread] == turn.id ? liveEnd : nil)
    }

    func revealWorkflowActivity(_ item: Activity) {
        selectedSession = root(for: item.thread)
        select(item)
        page = .work
        pane = .workflow
        workflowReveal = UUID()
    }

    func revealWorkflowRequest(_ request: HumanRequest) {
        selectWorkflowRequest(request)
        workflowReveal = UUID()
    }

    func locateWorkflowEntry(_ entry: WorkflowSelection) {
        var nearby = workflowSelection
        if let selectedActivity { nearby.insert(.activity(selectedActivity), at: 0) }
        if let selectedRequest { nearby.insert(.request(selectedRequest), at: 0) }
        selectWorkflowBlock(entry, nearby: nearby)
        workflowReveal = UUID()
    }

    var workflowInspectorDestination: WorkflowInspectorDestination? {
        if let id = selectedSessionIssue { return .issue(id) }
        if let id = selectedRequest { return .request(id) }
        if let id = selectedRuleHit?.id { return .rule(id) }
        if let id = selectedWorkflowAgent { return .agent(id) }
        if let id = selectedActivity { return .activity(id) }
        return selectedTurn.map { .turn($0) }
    }

    func focusWorkflowInspector(_ destination: WorkflowInspectorDestination, focusedTurn: String?) -> Bool {
        let nearby = workflowSelection
        switch destination {
        case .activity(let id):
            guard let item = activities[id], selectedSession == root(for: item.thread) else { return false }
            select(item)
        case .request(let id):
            guard let request = requests[id], selectedSession == root(for: request.thread) else { return false }
            selectWorkflowRequest(request)
        case .turn(let id):
            guard let turn = turns[id], selectedSession == root(for: turn.thread) else { return false }
            revealWorkflowTurn(turn, reveal: false)
        case .agent(let id):
            guard sessions[id] != nil, selectedSession == root(for: id) else { return false }
            showWorkflowAgent(id, reveal: false)
        case .issue(let id):
            guard selectedSession == root(for: id), sessionIssue(for: id) != nil else { return false }
            revealSessionIssue(id)
        case .rule(let id):
            guard let hit = attentionRuleHits.first(where: { $0.id == id }),
                  selectedSession == root(for: hit.thread) else { return false }
            selectRuleHit(hit)
        }
        workflowSelection = nearby
        focusedWorkflowTurn = focusedTurn.flatMap { turns[$0]?.id }
        workflowReveal = UUID()
        return true
    }

    func savedInsightSignals(for threads: [String]) async -> (signals: [SessionInsightSignal], incomplete: Bool) {
        guard let cache else { return ([], false) }
        var signals: [SessionInsightSignal] = []
        var incomplete = false
        for thread in threads {
            guard !Task.isCancelled else { break }
            do { signals += try await cache.insightSignals(for: thread) }
            catch { incomplete = true }
        }
        return (signals, incomplete)
    }

    func insightSignals(merging saved: [SessionInsightSignal]) -> [SessionInsightSignal] {
        var signals = saved.filter { !hasInsightEvidence($0) }
        signals.append(contentsOf: activityInsightSignals.values.joined())
        signals.append(contentsOf: turns.values.lazy.compactMap(SessionInsightSignal.turn))
        signals.append(contentsOf: insightActivityDates.map { SessionInsightSignal.observation(thread: $0.key, at: $0.value) })
        signals.append(contentsOf: turns.values.lazy.compactMap { turn in
            (turn.finished ?? turn.started).map { SessionInsightSignal.observation(thread: turn.thread, at: $0) }
        })
        for request in requests.values where request.finished != nil || runtimeConnected(for: request.thread) {
            if let signal = SessionInsightSignal.request(request) { signals.append(signal) }
        }
        return signals
    }

    func openInsightEvidence(_ signal: SessionInsightSignal) async {
        guard signal.kind != .observed else { return }
        let action = UUID()
        insightEvidenceTask = action
        let root = root(for: signal.thread)
        guard sessions[root] != nil else { return }
        if !hasInsightEvidence(signal) { await restoreCachedHistory(root) }
        guard insightEvidenceTask == action, page == .insights else { return }
        switch signal.evidence {
        case .activity:
            if let activity = activities[signal.id] { revealWorkflowActivity(activity); return }
        case .request:
            if let request = requests[signal.id] { revealWorkflowRequest(request); return }
        case .turn:
            if let turn = turns[signal.id] { revealWorkflowTurn(turn); return }
        }
        error = "This record is no longer available."
    }

    private func hasInsightEvidence(_ signal: SessionInsightSignal) -> Bool {
        switch signal.evidence {
        case .activity: activities[signal.id] != nil
        case .request: requests[signal.id] != nil
        case .turn: turns[signal.id] != nil
        }
    }

    func workflowHandoffs(in root: String, involving agents: Set<String>) -> [Activity] {
        guard !agents.isEmpty else { return [] }
        return lanes(root).flatMap { activities(in: $0.session.id) }.filter { activity in
            guard let handoff = activity.delegation, !handoff.recipients.isEmpty else { return false }
            return agents.contains(handoff.sender) || handoff.recipients.contains { agents.contains($0.thread) }
        }.sorted { ($0.timelineDate, $0.id) < ($1.timelineDate, $1.id) }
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
            let result = try await sessionManager.codex.read(identifier, includeTurns: false)
            guard let thread = result.object("thread"), let returned = thread.string("id"),
                  returned.caseInsensitiveCompare(identifier) == .orderedSame else { throw AgentConfigurationError.missingSession }
            upsert(thread)
            if revealAgent, sessions[returned]?.parent != nil { openAgent(returned) }
            else { await select(returned) }
        } catch { self.error = error.localizedDescription }
    }

    private func history(_ root: String, refreshDelegation: Bool = false) async {
        await sessionManager.loadHistory(root, refreshDelegation: refreshDelegation)
    }

    func readCodexHistory(_ root: String, refreshDelegation: Bool) async {
        guard connected else { return }
        let needsRefresh = refreshDelegation ? true : await historyNeedsRefresh(root)
        if needsRefresh {
            var cursor: String?
            repeat {
                guard !Task.isCancelled else { return }
                var params: JSONObject = ["ancestorThreadId": root, "sourceKinds": ["subAgent", "subAgentThreadSpawn", "subAgentReview", "subAgentOther"]]
                if let cursor { params["cursor"] = cursor }
                let children = try? await sessionManager.codex.list(params)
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
        // A disconnected turn can end within the same server timestamp as the cached snapshot.
        if workbenchTurn(for: thread)?.status == "inProgress", liveTurns[thread] == nil { return true }
        guard cachedComplete.contains(thread), !needsPromptBackfill(thread),
              let saved = historyVersions[thread] else { return true }
        if serverVersions[thread] == nil {
            guard let result = try? await sessionManager.codex.read(thread, includeTurns: false),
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
        let connection = connectionRevision
        let version = sessions[thread]?.status == "active" ? nil : serverVersions[thread]
        do {
            if !full, !needsPromptBackfill(thread), let checkpoint = historyVersions[thread],
               try await loadChangedTurns(thread, through: checkpoint) {
                guard connection == connectionRevision else { return }
                await historyLoaded(thread, verifiedVersion: version)
                return
            }
            try await loadActivityPages(thread: thread, turn: nil, legacyTimeline: false)
            try await loadTurnHistory(thread)
            guard connection == connectionRevision else { return }
            await historyLoaded(thread, verifiedVersion: version, completedDelegationBackfill: full)
        } catch {
            guard connection == connectionRevision else { return }
            // Older rollout stores differ in which history interface they expose.
            if await loadTimeline(thread) {
                guard connection == connectionRevision else { return }
                await historyLoaded(thread, verifiedVersion: version, completedDelegationBackfill: full)
                return
            }
            do {
                let result = try await sessionManager.codex.read(thread, includeTurns: true)
                guard connection == connectionRevision, let record = result.object("thread") else { return }
                upsert(record, historical: true)
                await historyLoaded(thread, verifiedVersion: version, completedDelegationBackfill: full)
            } catch {
                if sessions[thread] != nil, historicalIssues.insert(thread).inserted { self.error = error.localizedDescription }
            }
        }
    }

    private func historyLoaded(_ thread: String, verifiedVersion: Date? = nil,
                               completedDelegationBackfill: Bool = false) async {
        loadedHistory.insert(thread)
        if completedDelegationBackfill { delegationBackfills.insert(thread) }
        cachedComplete.insert(thread)
        cachedPrompts.insert(thread)
        if let verifiedVersion, verifiedVersion == serverVersions[thread], sessions[thread]?.status != "active" {
            historyVersions[thread] = verifiedVersion
        }
        scheduleCacheWrite(history: thread)
    }

    private func loadChangedTurns(_ thread: String, through checkpoint: Date) async throws -> Bool {
        let known = turns.values.filter { $0.thread == thread }
        guard !known.isEmpty else { return false }
        let knownByID = Dictionary(uniqueKeysWithValues: known.map { ($0.id, $0) })
        var cursor: String?
        repeat {
            var query: JSONObject = ["threadId": thread, "itemsView": "notLoaded", "sortDirection": "desc"]
            if let cursor { query["cursor"] = cursor }
            let page = try await sessionManager.codex.turns(query)
            for turn in page.objects("data") {
                guard let id = turn.string("id") else { continue }
                recordTurn(turn, thread: thread)
                // A live completion can arrive for a turn whose earlier items we missed.
                // Only a turn covered by a persisted-history fetch can end the scan.
                if Self.historyTurnIsCovered(turn, prior: knownByID[id], through: checkpoint) {
                    return true
                }
                try await loadTurnItems(thread: thread, turn: id)
            }
            cursor = page.string("nextCursor")
        } while cursor != nil
        return true
    }

    static func historyTurnIsCovered(_ turn: JSONObject, prior: TurnSpan?, through checkpoint: Date) -> Bool {
        guard let prior, prior.status != "inProgress", turn.string("status") == prior.status,
              let finished = turn.number("completedAt") else { return false }
        return Date(timeIntervalSince1970: finished) <= checkpoint
    }

    private func loadTurnItems(thread: String, turn: String) async throws {
        try await loadActivityPages(thread: thread, turn: turn, legacyTimeline: false)
    }

    private func loadActivityPages(thread: String, turn: String?, legacyTimeline: Bool) async throws {
        var params: JSONObject = ["threadId": thread]
        if let turn { params["turnId"] = turn }
        var cursor: String?
        repeat {
            if let cursor { params["cursor"] = cursor }
            let page = if legacyTimeline {
                try await rpc.request("thread/timeline/list", params)
            } else {
                try await sessionManager.codex.items(params)
            }
            for entry in page.objects("data") {
                guard let item = entry.object("item"), let itemTurn = turn ?? entry.string("turnId") else { continue }
                let start = entry.number("startedAtMs") ?? (legacyTimeline ? item.number("startedAtMs") : nil)
                let end = entry.number("completedAtMs") ?? (legacyTimeline ? item.number("completedAtMs") : nil)
                add(item, thread: thread, turn: itemTurn, start: dateFromMilliseconds(start), end: dateFromMilliseconds(end))
            }
            cursor = page.string("nextCursor")
        } while cursor != nil
    }

    private func loadTurnHistory(_ thread: String) async throws {
        var cursor: String?
        repeat {
            var query: JSONObject = ["threadId": thread, "itemsView": "notLoaded"]
            if let cursor { query["cursor"] = cursor }
            let page = try await sessionManager.codex.turns(query)
            for turn in page.objects("data") { recordTurn(turn, thread: thread) }
            cursor = page.string("nextCursor")
        } while cursor != nil
    }

    private func loadTimeline(_ thread: String) async -> Bool {
        do {
            try await loadActivityPages(thread: thread, turn: nil, legacyTimeline: true)
            return true
        } catch {
            return false
        }
    }

    func subscribe(_ id: String, quiet: Bool = false, inspectBeforeResume: Bool = false) async {
        let origin = sessionManager.origin(for: id)
        guard connected, origin.platform == .codex, sessionManager.owns(origin),
              !titleJobs.contains(id), !subscribed.contains(id), subscribing.insert(id).inserted else { return }
        let connection = connectionRevision
        defer {
            if connection == connectionRevision { subscribing.remove(id) }
        }
        do {
            if inspectBeforeResume {
                let metadata = try? await sessionManager.codex.read(id, includeTurns: false)
                guard connected, connection == connectionRevision, !titleJobs.contains(id) else { return }
                if let thread = metadata?.object("thread"), thread.string("id") == id, ignoreTitleJob(thread) { return }
            }
            let result = try await sessionManager.codex.resume(id)
            guard connected, connection == connectionRevision, !titleJobs.contains(id) else { return }
            if let thread = result.object("thread") { upsert(thread) }
            guard !titleJobs.contains(id) else { return }
            subscribed.insert(id)
            if sessionIssues[id]?.title == "Couldn’t resume session" { recordSessionIssue(nil, thread: id) }
            if sessions[id]?.status == "active", liveTurns[id] == nil,
               let page = try? await sessionManager.codex.turns(["threadId": id, "itemsView": "notLoaded"]),
               connected, connection == connectionRevision, sessions[id]?.status == "active",
               let active = page.objects("data").first(where: { $0.string("status") == "inProgress" }),
               let turn = active.string("id"), turns[turn]?.finished == nil,
               liveTurns[id] == nil || liveTurns[id] == turn {
                recordTurn(active, thread: id)
                liveTurns[id] = turn
                operationsObserver?.observeExecutionStart(thread: id, turn: turn, fresh: false)
            }
        } catch {
            guard connection == connectionRevision, !titleJobs.contains(id) else { return }
            if sessions[id] != nil {
                recordSessionIssue(.init(title: "Couldn’t resume session", message: error.localizedDescription, turn: nil),
                                   thread: id)
            } else if !quiet {
                self.error = error.localizedDescription
            }
        }
    }

    @discardableResult
    func newSession(platform: AgentPlatform = .codex, cwd: String, prompt: String, input: SessionInput = .task,
                    evidence: Set<UUID> = [], options: SessionLaunchOptions = .init(),
                    slashSelections: [CodexSlashCommand] = [], onCreated: () -> Void = {}) async -> Bool {
        await sessionManager.create(platform: platform, cwd: cwd, prompt: prompt, input: input,
                                    evidence: evidence, options: options, skills: slashSelections, onCreated: onCreated)
    }

    func createCodexSession(cwd: String, prompt: String, input: SessionInput, evidence: Set<UUID>,
                            options: SessionLaunchOptions, slashSelections: [CodexSlashCommand],
                            onCreated: () -> Void) async -> Bool {
        guard !startingSession else { return false }
        let submission = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        error = nil
        if input == .goal, submission.isEmpty {
            error = "Enter a Codex goal."
            return false
        }
        startingSession = true
        defer {
            submittingInitialCodexInput = nil
            startingSession = false
        }
        var created: String?
        do {
            try await ensureRunConnection()
            let (text, skills, startsGoal) = try await prepareCodexInput(submission, cwd: cwd,
                selections: slashSelections, goalOnly: input == .goal)
            let settings = CodexSessionAdapter.settings(for: options)
            let launch = try await startSession(cwd: cwd, settings: settings, executionTemplate: nil, evidence: evidence)
            let id = launch.id
            created = id
            submittingInitialCodexInput = id
            selectedSession = id
            selectedRequest = nil
            selectedActivity = nil
            page = .work
            pane = .workflow
            onCreated()
            guard options.model.map({ $0 == launch.response.string("model") }) ?? true,
                  options.effort.map({ $0 == launch.response.string("reasoningEffort") }) ?? true else {
                throw RPCError.rejected("Codex did not apply the selected model or reasoning effort.")
            }
            await historyLoaded(id)
            if startsGoal {
                try await startCodexGoal(text, thread: id, effort: options.effort, opening: true)
            } else {
                try await send(text, thread: id, effort: options.effort, skills: skills)
            }
        } catch {
            if let created {
                let message: String
                switch error as? RPCError {
                case .timedOut, .offline:
                    message = String(localized: "\(error.localizedDescription) Check this session’s conversation and goal before sending again.")
                default:
                    message = error.localizedDescription
                }
                recordSessionIssue(.init(title: Self.initialCodexInputIssueTitle, message: message, turn: nil), thread: created)
            } else {
                self.error = error.localizedDescription
            }
        }
        return created != nil
    }

    func codexSlashSkills(cwd: String) async throws -> [CodexSlashCommand] {
        guard connected, cwd.hasPrefix("/") else { return [] }
        let path = URL(fileURLWithPath: cwd).standardized.path
        if let cached = codexSkillCatalogs[path] { return try await cached.value }
        let revision = codexSkillCatalogRevision
        let load = Task { [weak self] in
            guard let self else { throw RPCError.offline }
            do {
                let skills = try await self.loadCodexSlashSkills(path: path)
                guard revision == self.codexSkillCatalogRevision else { throw CancellationError() }
                return skills
            } catch {
                if revision == self.codexSkillCatalogRevision { self.codexSkillCatalogs[path] = nil }
                throw error
            }
        }
        codexSkillCatalogs[path] = load
        return try await load.value
    }

    private func invalidateCodexSkillCatalogs() {
        codexSkillCatalogs.removeAll()
        codexSkillCatalogRevision = UUID()
    }

    private func loadCodexSlashSkills(path: String) async throws -> [CodexSlashCommand] {
        let connection = connectionRevision
        let response = try await rpc.request("skills/list", ["cwds": [path]])
        guard connected, connection == connectionRevision else { throw RPCError.offline }
        var seen: Set<String> = []
        return response.objects("data").filter {
            $0.string("cwd").map { URL(fileURLWithPath: $0).standardized.path } == path
        }.flatMap { $0.objects("skills") }.compactMap { skill in
            guard skill["enabled"] as? Bool == true, let name = skill.string("name"),
                  !name.isEmpty, name != CodexSlashCommand.goal.name,
                  CodexSlashCommand.token(in: "/" + name)?.name == name,
                  let file = skill.string("path"), file.hasPrefix("/"), seen.insert(file).inserted else { return nil }
            let detail = skill.object("interface")?.string("shortDescription") ??
                skill.string("shortDescription") ?? skill.string("description") ?? ""
            return CodexSlashCommand(name: name, detail: detail, skillPath: file, purpose: skill.string("description"))
        }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    func prepareCodexInput(_ text: String, cwd: String, selections: [CodexSlashCommand],
                           goalOnly: Bool = false) async throws -> (text: String, skills: [CodexSlashCommand], goal: Bool) {
        if let token = CodexSlashCommand.token(in: text), token.name == CodexSlashCommand.goal.name {
            let objective = token.rest.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !objective.isEmpty else { throw RPCError.rejected("Enter a Codex goal after /goal.") }
            return (objective, [], true)
        }
        guard !goalOnly else { return (text, [], true) }
        let tokens = CodexSlashCommand.skillTokens(in: text)
        guard !tokens.isEmpty else { return (text, [], false) }
        let catalog: [CodexSlashCommand]
        do { catalog = try await codexSlashSkills(cwd: cwd) }
        catch {
            if !selections.isEmpty { throw error }
            return (text, [], false)
        }

        var result = ""
        var cursor = text.startIndex
        var skills: [CodexSlashCommand] = []
        var seen: Set<String> = []
        for token in tokens {
            var matches = catalog.filter { $0.name == token.name }
            if let selected = selections.first(where: { $0.name == token.name }) {
                matches = matches.filter { $0.id == selected.id }
                guard !matches.isEmpty else {
                    throw RPCError.rejected("That skill is no longer enabled for this project.")
                }
            } else if matches.isEmpty && token.slash {
                matches = catalog.filter { $0.shortName == token.name[...] }
            }
            guard matches.count < 2 else { throw RPCError.rejected("Choose the matching skill from the slash menu.") }
            guard let skill = matches.first else { continue }
            result += text[cursor..<token.range.lowerBound]
            result += "$" + skill.name
            cursor = token.range.upperBound
            if seen.insert(skill.id).inserted { skills.append(skill) }
        }
        result += text[cursor...]
        return (result, skills, false)
    }

    private func startCodexGoal(_ objective: String, thread: String, effort: String? = nil, opening: Bool = false) async throws {
        if !subscribed.contains(thread) {
            await subscribe(thread)
            guard subscribed.contains(thread) else { throw RPCError.rejected("Codex could not resume this session.") }
        }
        _ = try await rpc.request("thread/goal/set", ["threadId": thread, "objective": objective,
                                                     "status": "active", "origin": "user"])
        if opening, sessions[thread] != nil {
            let firstTurn = turns.values.filter { $0.thread == thread }.min {
                ($0.started ?? .distantFuture, $0.id) < ($1.started ?? .distantFuture, $1.id)
            }
            sessions[thread]?.evaluationOpeningGoal = .init(objective, turn: firstTurn?.id ?? liveTurns[thread])
            scheduleCacheWrite()
        }
        if liveTurns[thread] == nil, sessions[thread]?.status != "active" {
            let turn = try await send("Continue working toward the active goal.", thread: thread,
                                      clientMessageID: SessionEvaluation.syntheticPrefix + UUID().uuidString,
                                      effort: effort, requiresIdle: true)
            if opening, let turn, sessions[thread]?.evaluationOpeningGoal?.turn == nil {
                sessions[thread]?.evaluationOpeningGoal?.turn = turn
                scheduleCacheWrite()
            }
        }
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
        let overrides = template.profile.map { CodexSessionAdapter.settings(for: $0, route: route) } ?? [:]
        let launch = try await startSession(cwd: template.directory, settings: settings.merging(overrides) { _, profile in profile },
                                            executionTemplate: template.id, evidence: [])
        let profile = try template.profile.map {
            try AgentProfileLaunch(profile: $0, response: launch.response, route: route, fallbackReason: fallbackReason)
        }
        return (launch.id, profile)
    }

    func configuredProviders() async throws -> [AgentProviderChoice] {
        try await configuredProviders(allowOffline: false)
    }

    func newLLMAPIID(for vendor: LLMAPIVendor) -> String {
        if vendor == .openAI, !apiPreferences.bool(forKey: ConfiguredLLMAPI.openAIMigrationKey),
           !configuredLLMAPIs.contains(where: { $0.id == ConfiguredLLMAPI.legacyOpenAIID }) {
            return ConfiguredLLMAPI.legacyOpenAIID
        }
        return ConfiguredLLMAPI.idPrefix + UUID().uuidString
    }

    func saveLLMAPI(_ api: ConfiguredLLMAPI, key: String) throws {
        let previous = configuredLLMAPIs.first { $0.id == api.id }
        let keyTarget = api.target
        let changedEndpoint = previous.map { $0.endpoint != api.endpoint } ?? false
        let hasNewKey = !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !hasNewKey && !keyTarget.allowsUnauthenticatedAPI {
            guard !changedEndpoint,
                  try SessionTurnJudgeKeychain.contains(keyTarget)
                    || keyTarget.credentialEnvironment.flatMap(EvaluationJudgeTarget.environmentKey) != nil else {
                throw ConfiguredLLMAPIError.keyRequired
            }
        }
        var records = configuredLLMAPIs.filter { $0.id != api.id }
        records.append(api)
        records.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let encoded = try JSONEncoder().encode(records)
        if hasNewKey { try SessionTurnJudgeKeychain.save(key, for: keyTarget) }
        if changedEndpoint, let previous {
            do {
                try SessionTurnJudgeKeychain.remove(previous.target)
            } catch {
                if hasNewKey { try? SessionTurnJudgeKeychain.remove(keyTarget) }
                throw error
            }
        }
        apiPreferences.set(encoded, forKey: ConfiguredLLMAPI.preferenceKey)
        if api.id == ConfiguredLLMAPI.legacyOpenAIID {
            apiPreferences.set(true, forKey: ConfiguredLLMAPI.openAIMigrationKey)
        }
        configuredLLMAPIs = records
    }

    func removeLLMAPI(_ api: ConfiguredLLMAPI) throws {
        guard configuredLLMAPIs.contains(api) else { return }
        let records = configuredLLMAPIs.filter { $0.id != api.id }
        let encoded = try JSONEncoder().encode(records)
        try SessionTurnJudgeKeychain.remove(api.target)
        apiPreferences.set(encoded, forKey: ConfiguredLLMAPI.preferenceKey)
        configuredLLMAPIs = records
    }

    func configuredProviders(allowOffline: Bool) async throws -> [AgentProviderChoice] {
        try await withProviderCatalog(allowOffline: allowOffline) { catalog in
            try await self.readConfiguredProviders(catalog)
        }
    }

    private func withProviderCatalog<T>(allowOffline: Bool, _ read: (RPC) async throws -> T) async throws -> T {
        if !connected {
            guard allowOffline else { throw RPCError.offline }
            let catalog = RPC()
            defer { catalog.close() }
            _ = try await catalog.connect(mode: .managed, executable: executable, telemetry: nil)
            return try await read(catalog)
        }
        let connection = connectionRevision
        let value = try await read(rpc)
        guard connected, connection == connectionRevision else { throw RPCError.offline }
        return value
    }

    private func readConfiguredProviders(_ catalog: RPC) async throws -> [AgentProviderChoice] {
        let result: JSONObject
        do { result = try await catalog.request("modelProvider/list") }
        catch { throw AgentModelRouteError.providerListUnavailable }
        guard let rows = result["data"] as? [JSONObject] else { throw AgentModelRouteError.providerListUnavailable }
        let providers = rows.compactMap(AgentProviderChoice.init)
        guard Set(providers.map(\.id)).count == providers.count else { throw AgentModelRouteError.providerListUnavailable }
        return providers.sorted { $0.id < $1.id }
    }

    func configuredModels(provider: String, allowOffline: Bool = false) async throws -> [AgentModelChoice] {
        try await configuredModels(provider: provider, includeHidden: true, allowOffline: allowOffline)
    }

    private static let claudeSubscriptionPreference = "claude-runtime.subscription-enabled"

    @Published private(set) var claudeConnectionRevision = UUID()
    @Published private(set) var claudeSubscriptionEnabled =
        UserDefaults.standard.object(forKey: Workspace.claudeSubscriptionPreference) as? Bool ?? true

    func setClaudeSubscriptionEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.claudeSubscriptionPreference)
        claudeSubscriptionEnabled = enabled
        subscriptions.claude.reset()
        subscriptions.refresh()
    }

    func saveClaudeRuntime(_ runtime: ClaudeRuntime) async throws -> ClaudeRuntimeCatalog {
        let catalog = try await ClaudeRuntimeStore.save(runtime)
        claudeConnectionRevision = UUID()
        return catalog
    }

    func sessionLaunchModels(cwd: String, platform: AgentPlatform, claudeRuntimeID: String? = nil,
                             checkSDK: Bool = false) async throws -> [AgentModelChoice] {
        try await sessionManager.modelCatalog(platform: platform, cwd: cwd, claudeRuntimeID: claudeRuntimeID, checkSDK: checkSDK)
    }

    func codexLaunchModels(cwd: String) async throws -> [AgentModelChoice] {
        guard connected else { throw RPCError.offline }
        let connection = connectionRevision
        let defaults = try await rpc.request("config/read", ["cwd": cwd]).object("config")
        guard connected, connection == connectionRevision else { throw RPCError.offline }
        let models = try await configuredModels(provider: defaults?.string("model_provider"), includeHidden: false)
        guard let configured = defaults?.string("model"), models.contains(where: { $0.id == configured }) else {
            return models
        }
        return models.map { .init(id: $0.id, name: $0.name, efforts: $0.efforts, isDefault: $0.id == configured) }
    }

    private func configuredModels(provider: String?, includeHidden: Bool, allowOffline: Bool = false) async throws -> [AgentModelChoice] {
        try await withProviderCatalog(allowOffline: allowOffline) { catalog in
            try await self.readConfiguredModels(catalog, provider: provider, includeHidden: includeHidden)
        }
    }

    private func readConfiguredModels(_ catalog: RPC, provider: String?, includeHidden: Bool) async throws -> [AgentModelChoice] {
        let error = AgentModelRouteError.modelListUnavailable(provider ?? "default provider")
        var params: JSONObject = ["includeHidden": includeHidden]
        if let provider { params["modelProvider"] = provider }
        var seen: Set<String> = []
        var models: [AgentModelChoice] = []
        repeat {
            let result: JSONObject
            do { result = try await catalog.request("model/list", params) }
            catch { throw error }
            guard let rows = result["data"] as? [JSONObject] else { throw error }
            models += rows.compactMap(AgentModelChoice.init)
            guard let cursor = result.string("nextCursor") else { break }
            guard seen.insert(cursor).inserted else { throw error }
            params["cursor"] = cursor
        } while true
        guard Set(models.map(\.id)).count == models.count else { throw error }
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
        let result = try await sessionManager.codex.start(params)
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
        let receipt = sessionManager.codex.launchReceipt(result).fillingMissing(from: sessions[id]?.launchReceipt)
        sessions[id]?.launchReceipt = receipt
        return (id, result)
    }

    @discardableResult
    func send(_ input: String, thread: String, active: String? = nil,
              clientMessageID: String? = nil, effort: String? = nil, workflowContext: String? = nil,
              requiresCurrentTurn: Bool = false, requiresIdle: Bool = false,
              skills: [CodexSlashCommand] = []) async throws -> String? {
        let cleaned = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty || !skills.isEmpty else { return nil }
        return try await sessionManager.send(cleaned, id: thread, active: active, clientMessageID: clientMessageID,
                                             effort: effort, workflowContext: workflowContext,
                                             requiresCurrentTurn: requiresCurrentTurn, requiresIdle: requiresIdle,
                                             skills: skills)
    }

    func sendCodexTurn(_ cleaned: String, thread: String, active: String?, clientMessageID: String?,
                       effort: String?, workflowContext: String?, requiresCurrentTurn: Bool,
                       requiresIdle: Bool, skills: [CodexSlashCommand], maySend: () -> Bool = { true }) async throws -> String? {
        if requiresCurrentTurn {
            guard connected, let active, liveTurns[thread] == active, turns[active]?.finished == nil else {
                throw RPCError.rejected("The original turn is no longer active.")
            }
        } else if !subscribed.contains(thread) {
            await subscribe(thread)
            guard subscribed.contains(thread) else { throw RPCError.rejected("Codex could not resume this session.") }
        }
        guard maySend() else { throw SessionEvaluationError.busy }
        if requiresIdle, liveTurns[thread] != nil || sessions[thread]?.status == "active" {
            throw RPCError.rejected("A turn is already running. Review the draft before steering it.")
        }
        var texts = cleaned.isEmpty ? [] : [cleaned]
        if let workflowContext, active == nil { texts.append(workflowContext) }
        var items: [JSONObject] = texts.map { ["type": "text", "text": $0, "text_elements": []] }
        items += skills.compactMap(\.skillInput)
        let result = try await sessionManager.codex.send(sessionManager.origin(for: thread).nativeID, input: items,
                                                        active: active, clientMessageID: clientMessageID, effort: effort)
        if let turn = result.object("turn"), let id = turn.string("id"), turn.string("status") == "inProgress" {
            if turns[id]?.finished == nil { liveTurns[thread] = id }
        }
        let turnID = result.object("turn")?.string("id") ?? result.string("turnId")
        if let turnID, !skills.isEmpty {
            sessions[thread]?.rememberSkills(skills, turn: turnID, texts: texts)
            scheduleCacheWrite()
        }
        return turnID
    }

    enum SessionChatAction: Equatable {
        case send, steer(String), queue, sendNow(String?), unavailable(String)
    }

    struct QueuedClaudeMessage: Identifiable, Equatable {
        let id: UUID
        let text: String
        let queuedAt = Date.now
        var sending = false
        var error: String?

        init(id: UUID = UUID(), text: String) {
            self.id = id
            self.text = text
        }
    }

    func beginWorkflowMessage(_ text: String, thread: String) -> UUID {
        let id = UUID()
        let timestamp = Date.now
        let item = Activity(item: ["id": id.uuidString, "type": "userMessage", "status": "pending",
                                   "clientId": id.uuidString, "content": [["type": "text", "text": text]]],
                            thread: thread, turn: id.uuidString, started: timestamp, finished: timestamp)
        if let item {
            activityRevisionsByThread[thread, default: 0] &+= 1
            workflowPendingMessages[thread, default: [:]][id] = ActivityRecord(item)
        }
        return id
    }

    func clearWorkflowMessage(_ id: UUID, thread: String) {
        guard var pending = workflowPendingMessages[thread], pending.removeValue(forKey: id) != nil else { return }
        activityRevisionsByThread[thread, default: 0] &+= 1
        workflowPendingMessages[thread] = pending.isEmpty ? nil : pending
    }

    private var sendingClaudeQueues = Set<String>()

    func loadChatShellCommands(for thread: String) async throws {
        guard !loadedChatShells.contains(thread) else { return }
        let saved = try await cache?.chatShellCommands(for: thread) ?? []
        if loadedChatShells.insert(thread).inserted, !saved.isEmpty { chatShellCommands[thread] = saved }
    }

    private func runChatShellCommand(_ command: String, thread: String, directory: String) async throws {
        guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RPCError.rejected("Enter a shell command after !.")
        }
        guard directory.hasPrefix("/"), !directory.utf8.contains(0) else {
            throw RPCError.rejected("This session has no working folder.")
        }
        guard !command.utf8.contains(0) else {
            throw RPCError.rejected("Remove the null character from the shell command.")
        }
        guard runningChatShells.insert(thread).inserted else {
            throw RPCError.rejected("A shell command is already running in this session.")
        }
        defer { runningChatShells.remove(thread) }
        try await loadChatShellCommands(for: thread)
        var entry = SessionShellCommand(id: UUID(), command: command, started: .now)
        var entries = chatShellCommands[thread, default: []]
        chatShellCommands[thread] = entries + [entry]
        do { entry.result = try await SessionShellCommand.run(command, directory: directory) }
        catch { entry.launchError = error.localizedDescription }
        entries.append(entry)
        chatShellCommands[thread] = entries
        do { try await cache?.saveChatShellCommands(entries, for: thread) }
        catch { cacheError = "Couldn’t save local shell output. " + error.localizedDescription }
    }

    func sessionChatAction(for thread: String) -> SessionChatAction {
        guard let session = sessions[thread] else { return .unavailable("This session is unavailable.") }
        if sessionManager.origin(for: thread).platform == .claudeCode {
            guard session.claudeManaged == true else { return .unavailable("This Claude Code transcript is read-only.") }
            guard ClaudeCode.available else { return .unavailable("Claude Code is unavailable.") }
            return liveTurns[thread] == nil && claudeMessageQueues[thread]?.isEmpty != false ? .send : .queue
        }
        guard sessionControlsAvailable(for: thread) else { return .unavailable("Connect to Codex to send a message.") }
        if let turn = liveTurns[thread], turns[turn]?.finished == nil { return .steer(turn) }
        if submittingInitialCodexInput == thread { return .unavailable(String(localized: "Waiting for Codex to confirm the first submission.")) }
        if session.status == "active" { return .unavailable("Waiting for the active turn to become available.") }
        return .send
    }

    func sendSessionChat(_ text: String, thread: String, action: SessionChatAction,
                         slashSelections: [CodexSlashCommand] = [], workflowMessage: UUID? = nil) async throws {
        if text.hasPrefix("!") {
            try await runChatShellCommand(String(text.dropFirst()), thread: thread, directory: sessions[thread]?.cwd ?? "")
            return
        }
        if case .sendNow(let turn) = action {
            try await sendClaudeQueueNow(text, thread: thread, originalTurn: turn, workflowMessage: workflowMessage)
            return
        }
        if action == .queue, sessions[thread]?.claudeManaged == true, ClaudeCode.available {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            let wasEmpty = claudeMessageQueues[thread]?.isEmpty != false
            let message = QueuedClaudeMessage(id: workflowMessage ?? UUID(), text: text)
            claudeMessageQueues[thread, default: []].append(message)
            clearWorkflowMessage(message.id, thread: thread)
            if wasEmpty, liveTurns[thread] == nil { sendNextQueuedClaudeMessage(for: thread) }
            return
        }
        guard sessionChatAction(for: thread) == action else {
            throw RPCError.rejected("The session changed. Review the draft before sending again.")
        }
        let (argument, skills, startsGoal): (String, [CodexSlashCommand], Bool) =
            sessionManager.origin(for: thread).platform == .claudeCode ? (text, [], false) :
            try await prepareCodexInput(text, cwd: sessions[thread]?.cwd ?? "", selections: slashSelections)
        guard sessionChatAction(for: thread) == action else {
            throw RPCError.rejected("The session changed. Review the draft before sending again.")
        }
        if startsGoal {
            try await startCodexGoal(argument, thread: thread)
            if let workflowMessage { clearWorkflowMessage(workflowMessage, thread: thread) }
            return
        }
        switch action {
        case .send:
            try await send(argument, thread: thread, clientMessageID: workflowMessage?.uuidString,
                           requiresIdle: true, skills: skills)
        case .steer(let turn):
            try await send(argument, thread: thread, active: turn,
                           clientMessageID: Activity.steeredMessagePrefix + (workflowMessage ?? UUID()).uuidString,
                           requiresCurrentTurn: true, skills: skills)
        case .unavailable(let reason):
            throw RPCError.rejected(reason)
        case .queue, .sendNow:
            throw RPCError.rejected("This Claude Code session cannot accept the message.")
        }
    }

    func removeQueuedClaudeMessage(_ id: UUID, from thread: String) {
        guard claudeMessageQueues[thread]?.contains(where: { $0.id == id && !$0.sending }) == true else { return }
        claudeMessageQueues[thread]?.removeAll { $0.id == id }
        if claudeMessageQueues[thread]?.isEmpty == true { claudeMessageQueues.removeValue(forKey: thread) }
    }

    func workflowActivities(in thread: String) -> [Activity] {
        workflowActivityRecords(in: thread).map(\.activity)
    }

    func workflowActivityRecords(in thread: String) -> [ActivityRecord] {
        var sent = activityIDsByThread[thread]?.compactMap { activities.record(for: $0) } ?? []
        if let pending = workflowPendingMessages[thread] { sent.append(contentsOf: pending.values) }
        guard let queue = claudeMessageQueues[thread], !queue.isEmpty else { return sent }
        let pendingIDs = Set(queue.map(\.id))
        return sent.filter { $0.activity.queuedMessageID.map { !pendingIDs.contains($0) } != false } + queue.compactMap { message in
            Activity(item: ["id": message.id.uuidString, "type": "userMessage", "status": "queued",
                            "clientId": Activity.queuedMessagePrefix + message.id.uuidString,
                            "content": [["type": "text", "text": message.text]]],
                     thread: thread, turn: "queue", started: message.queuedAt, finished: message.queuedAt)
                .map(ActivityRecord.init)
        }
    }

    func sendNextQueuedClaudeMessage(for thread: String) {
        guard !sendingClaudeQueues.contains(thread), liveTurns[thread] == nil,
              let message = claudeMessageQueues[thread]?.first, !message.sending else { return }
        claudeMessageQueues[thread]?[0].sending = true
        claudeMessageQueues[thread]?[0].error = nil
        Task {
            do {
                let turn = try await startClaudeTurn(thread: thread, prompt: message.text, resume: true,
                                                     queuedMessageID: message.id)
                claudeMessageQueues[thread]?[0].sending = false
                removeQueuedClaudeMessage(message.id, from: thread)
                if turns[turn]?.status == "completed" { sendNextQueuedClaudeMessage(for: thread) }
            } catch {
                claudeMessageQueues[thread]?[0].sending = false
                claudeMessageQueues[thread]?[0].error = error.localizedDescription
            }
        }
    }

    private func sendClaudeQueueNow(_ text: String, thread: String, originalTurn: String?,
                                   workflowMessage: UUID? = nil) async throws {
        guard sessions[thread]?.claudeManaged == true, ClaudeCode.available,
              claudeMessageQueues[thread]?.first?.sending != true,
              sendingClaudeQueues.insert(thread).inserted else {
            throw RPCError.rejected("This Claude Code session cannot send queued messages now.")
        }
        var finished = false
        defer {
            sendingClaudeQueues.remove(thread)
            if finished { sendNextQueuedClaudeMessage(for: thread) }
        }
        let ids = claudeMessageQueues[thread]?.map(\.id) ?? []
        var turn = originalTurn ?? liveTurns[thread]
        for id in ids {
            guard let index = claudeMessageQueues[thread]?.firstIndex(where: { $0.id == id }),
                  let message = claudeMessageQueues[thread]?[index] else { continue }
            claudeMessageQueues[thread]?[index].sending = true
            claudeMessageQueues[thread]?[index].error = nil
            do {
                turn = try await deliverClaudeMessageNow(message.text, thread: thread, turn: turn, queuedID: id)
                claudeMessageQueues[thread]?.removeAll { $0.id == id }
                if claudeMessageQueues[thread]?.isEmpty == true { claudeMessageQueues.removeValue(forKey: thread) }
            } catch {
                if let current = claudeMessageQueues[thread]?.firstIndex(where: { $0.id == id }) {
                    claudeMessageQueues[thread]?[current].sending = false
                    claudeMessageQueues[thread]?[current].error = error.localizedDescription
                }
                throw error
            }
        }
        let draft = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !draft.isEmpty {
            _ = try await deliverClaudeMessageNow(draft, thread: thread, turn: turn, workflowMessage: workflowMessage)
        }
        finished = true
    }

    private func deliverClaudeMessageNow(_ text: String, thread: String, turn: String?,
                                        queuedID: UUID? = nil, workflowMessage: UUID? = nil) async throws -> String {
        guard let active = liveTurns[thread] else {
            return try await startClaudeTurn(thread: thread, prompt: text, resume: true, queuedMessageID: queuedID,
                                             confirmInputHandoff: true, clientMessageID: workflowMessage?.uuidString)
        }
        let turn = turn ?? active
        do {
            try await steerClaudeSession(text, thread: thread, turn: turn, messageID: queuedID ?? workflowMessage ?? UUID())
            return turn
        } catch ClaudeTurnUnavailable.ending {
            guard liveTurns[thread] == nil else { throw ClaudeTurnUnavailable.ending }
            return try await startClaudeTurn(thread: thread, prompt: text, resume: true, queuedMessageID: queuedID,
                                             confirmInputHandoff: true, clientMessageID: workflowMessage?.uuidString)
        }
    }

    private func steerClaudeSession(_ text: String, thread: String, turn: String, messageID: UUID) async throws {
        guard sessions[thread]?.claudeManaged == true, liveTurns[thread] == turn else {
            throw ClaudeTurnUnavailable.ending
        }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let messageID = messageID.uuidString.lowercased()
        let origin = sessionManager.origin(for: thread)
        try await sessionManager.claude.steer(origin.nativeID, turn: turn, messageID: messageID, text: text)
        add(["id": messageID, "type": "userMessage", "clientId": Activity.steeredMessagePrefix + messageID,
             "content": [["type": "text", "text": text]]], thread: thread, turn: turn, start: .now, end: .now)
    }

    func refreshOperationTurn(thread: String, turn: String?, clientMessageID: String) async throws -> TurnSpan? {
        var cursor: String?
        repeat {
            var params: JSONObject = ["threadId": thread, "itemsView": turn == nil ? "full" : "notLoaded"]
            if let cursor { params["cursor"] = cursor }
            let page = try await sessionManager.codex.turns(params)
            for record in page.objects("data") {
                guard let id = record.string("id") else { continue }
                let matchesMessage = turn == nil && record.objects("items").contains {
                    guard $0.string("type") == "userMessage" else { return false }
                    return $0.string("clientId") == clientMessageID ||
                        (clientMessageID.hasPrefix(SessionEvaluation.deliveryCheckPrefix) &&
                         $0.objects("content").first?.string("text")?.hasPrefix(clientMessageID + "\n") == true)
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
        activities(in: thread, turn: turn).filter {
            $0.messagePhase == "final_answer" && $0.finished != nil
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
        do { try await sessionManager.stop(thread, turn: turn) }
        catch { self.error = error.localizedDescription }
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
        guard supports(.fork, for: thread), sessionControlsAvailable(for: thread) else { return }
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
        guard startingReviews.insert(thread).inserted else { return }
        defer { startingReviews.remove(thread) }
        let started = Date.now
        await subscribe(thread)
        guard subscribed.contains(thread) else { return }
        do {
            let result = try await rpc.request("review/start", ["threadId": thread, "target": target, "delivery": "inline"])
            if let reviewThread = result.string("reviewThreadId"), reviewThread != thread { reviewThreads[reviewThread] = thread }
            if let turn = result.object("turn"), let id = turn.string("id") {
                reviewTurns.insert(id)
                if turns[id] == nil {
                    recordTurn(turn, thread: result.string("reviewThreadId") ?? thread, began: started)
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    @discardableResult
    func reply(_ request: HumanRequest, result: JSONObject) -> Bool {
        guard canReply(to: request), let current = requests[request.id] else { return false }
        do {
            if current.isAsyncQuestion {
                let text = try current.asyncAnswerMessage(result)
                let action = sessionChatAction(for: current.thread)
                let connection = connectionRevision
                awaitingAcknowledgement.insert(current.id)
                Task {
                    defer { awaitingAcknowledgement.remove(current.id) }
                    guard connection == connectionRevision,
                          let pending = requests[current.id], pending.finished == nil,
                          asyncQuestionDeadline(pending).map({ $0 > .now }) != false,
                          pending.answeredQuestionIDs == current.answeredQuestionIDs,
                          sessionChatAction(for: current.thread) == action else { return }
                    do {
                        let active: String?
                        if case .steer(let turn) = action { active = turn } else { active = nil }
                        guard try await send(text, thread: current.thread, active: active,
                                             clientMessageID: UUID().uuidString,
                                             requiresCurrentTurn: active != nil, requiresIdle: active == nil) != nil
                        else { throw RPCError.rejected("Codex didn’t confirm the answer.") }
                        if connection == connectionRevision {
                            acceptAsyncAnswers(HumanRequest.asyncAnswers(in: text), thread: current.thread, at: .now)
                        }
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                return true
            }
            guard let submission = try sessionManager.reply(request, result: result) else { return false }
            awaitingAcknowledgement.insert(request.id)
            switch submission {
            case .sent:
                approvalReminders?.clear(request.receipt)
                operationsObserver?.recordSecurityEvent(SecurityAuditEvent(request, phase: .submitted, time: .now, response: result))
            case .pending(let dispatch):
                Task {
                    do {
                        try await dispatch.value
                        operationsObserver?.recordSecurityEvent(SecurityAuditEvent(request, phase: .submitted, time: .now, response: result))
                    } catch {
                        guard requests[request.id]?.receipt == request.receipt else { return }
                        awaitingAcknowledgement.remove(request.id)
                        self.error = error.localizedDescription
                    }
                }
            }
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func decline(_ request: HumanRequest, guidance: String) async -> Bool {
        guard !request.isAsyncQuestion, request.method != "item/tool/requestUserInput", request.method != "mcpServer/elicitation/request",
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
        guard let live = requests[request.id], live.finished == nil else { return false }
        if let deadline = asyncQuestionDeadline(live), deadline <= .now { return false }
        if request.isAsyncQuestion, case .unavailable = sessionChatAction(for: request.thread) { return false }
        guard request.origin == sessionManager.origin(for: request.thread),
              request.platform == .claudeCode ? liveTurns[request.thread] == request.turn : connected else { return false }
        return live.receipt == request.receipt && !awaitingAcknowledgement.contains(request.id) &&
            !queuingDenialGuidance.contains(request.receipt)
    }

    private func refreshClaudeSessions() async {
        guard !refreshingClaude else { return }
        lastClaudeRefresh = .now
        guard ClaudeCode.available else { return }
        refreshingClaude = true
        defer { refreshingClaude = false }
        guard let records = try? await sessionManager.claude.listSessions() else { return }
        if !claudeConnected { claudeConnected = true }
        mergeClaudeSessionRecords(records)
    }

    func mergeClaudeSessionRecords(_ records: [JSONObject]) {
        for record in records {
            guard let rawID = record.string("sessionId"), UUID(uuidString: rawID) != nil else { continue }
            let id = ClaudeCode.prefix + rawID
            let existing = sessions[id]
            var session = existing ?? Session(id: id, title: "Untitled Claude Code session", cwd: "")
            session.title = record.string("customTitle") ?? record.string("summary") ?? session.title
            session.cwd = record.string("cwd") ?? session.cwd
            session.created = session.created ?? dateFromMilliseconds(record.number("createdAt"))
            if session.claudeManaged != true {
                switch record.string("terminalStatus") {
                case "busy": session.status = "active"
                case "idle": session.status = "terminalIdle"
                case nil: session.status = "notLoaded"
                default: session.status = "terminalOpen"
                }
            }
            if let updated = dateFromMilliseconds(record.number("lastModified")), updated != session.updated {
                if liveTurns[id] == nil { loadedClaudeHistory.remove(id) }
                session.updated = updated
            }
            if existing != session { sessions[id] = session }
        }
    }

    func readClaudeHistory(_ thread: String) async {
        guard !loadedClaudeHistory.contains(thread), liveTurns[thread] == nil,
              refreshingHistory.insert(thread).inserted else { return }
        defer { refreshingHistory.remove(thread) }
        let version = sessions[thread]?.updated
        do {
            let origin = sessionManager.origin(for: thread)
            guard let messages = try await sessionManager.claude.history(origin.nativeID, cwd: sessions[thread]?.cwd),
                  !Task.isCancelled, sessions[thread]?.updated == version, liveTurns[thread] == nil
            else { return }
            loadedClaudeHistory.insert(thread)
            if let latest = turns.values.filter({ $0.thread == thread }).max(by: {
                ($0.finished ?? $0.started ?? .distantPast) < ($1.finished ?? $1.started ?? .distantPast)
            }), latest.status == "failed", latest.errorMessage == "success",
               let diagnostic = ClaudeSessionAdapter.savedFailure(in: messages) {
                turns[latest.id]?.errorMessage = diagnostic
                scheduleCacheWrite(history: thread)
            }
            if sessions[thread]?.claudeManaged != true || !hasActivities(in: thread) {
                let history = sessionManager.claude.savedHistory(messages, thread: thread)
                for turn in history.turns where turns[turn.id] != turn { turns[turn.id] = turn }
                for activity in history.activities {
                    updateActivity(activity)
                }
                if !history.activities.isEmpty { scheduleCacheWrite(history: thread) }
            }
            var inputIDs: Set<String> = []
            var total: Double = 0
            for row in messages where row.string("type") == "assistant" {
                guard let message = row.object("message"), let id = message.string("id") else { return }
                guard inputIDs.insert(id).inserted else { continue }
                guard let count = claudeTokens(message.object("usage")) else { return }
                total += count
            }
            if !inputIDs.isEmpty { usage[thread] = ["total": ["totalTokens": total]] }
        } catch { self.error = error.localizedDescription }
    }

    func createClaudeSession(cwd: String, prompt: String, options: SessionLaunchOptions) async -> Bool {
        guard !startingSession else { return false }
        guard options.claudeRuntimeID != ClaudeRuntime.subscriptionID || claudeSubscriptionEnabled else {
            error = "Claude Code Subscription was removed. Select another runtime or add Subscription again."
            return false
        }
        startingSession = true
        defer { startingSession = false }
        let thread = ClaudeCode.prefix + UUID().uuidString.lowercased()
        let title = prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Claude Code"
        sessions[thread] = Session(id: thread, title: title, cwd: cwd)
        sessions[thread]?.created = .now
        sessions[thread]?.claudeManaged = true
        sessions[thread]?.claudeLaunchOptions = options
        do {
            _ = try await startClaudeTurn(thread: thread, prompt: prompt, resume: false)
            selectedSession = thread
            selectedRequest = nil
            selectedActivity = nil
            page = .work
            pane = .workflow
            return true
        } catch {
            closeSessionTab(thread)
            sessions.removeValue(forKey: thread)
            self.error = error.localizedDescription
            return false
        }
    }

    func startClaudeTurn(thread: String, prompt: String, resume: Bool, queuedMessageID: UUID? = nil,
                         evaluationID: UUID? = nil, confirmInputHandoff: Bool = false,
                         evaluationMaySend: (() -> Bool)? = nil, clientMessageID: String? = nil) async throws -> String {
        guard liveTurns[thread] == nil, let cwd = sessions[thread]?.cwd, !cwd.isEmpty else {
            throw RPCError.rejected("This Claude Code session cannot start another turn.")
        }
        let origin = sessionManager.origin(for: thread)
        var options = sessions[thread]?.claudeLaunchOptions ?? .init()
        let runtimeID = origin.connection == "local" ? options.claudeRuntimeID : origin.connection
        let runtime = try await ClaudeRuntimeStore.resolve(runtimeID, expectedEndpoint: sessions[thread]?.claudeRuntimeEndpoint)
        guard liveTurns[thread] == nil, sessions[thread]?.cwd == cwd, evaluationMaySend?() != false else {
            throw RPCError.rejected("This Claude Code session cannot start another turn.")
        }
        if let runtime, origin.connection == "local" {
            options.claudeRuntimeID = runtime.id
            options.model = options.model ?? runtime.defaultModel
            sessions[thread]?.claudeLaunchOptions = options
            sessions[thread]?.claudeRuntimeEndpoint = runtime.endpointFingerprint
            sessions[thread]?.claudeRuntimeName = runtime.name
            sessions[thread]?.origin = .init(platform: .claudeCode, connection: runtime.id, nativeID: origin.nativeID)
        }
        let turn = UUID().uuidString
        if evaluationID != nil, claudeMessageQueues[thread]?.isEmpty == false {
            throw RPCError.rejected("This session has a queued message.")
        }
        liveTurns[thread] = turn
        sessions[thread]?.status = "active"
        recordTurn(["id": turn, "status": "inProgress"], thread: thread, began: .now)
        var input: JSONObject = ["id": turn + "-prompt", "type": "userMessage", "content": [["type": "text", "text": prompt]]]
        input["clientId"] = queuedMessageID.map { Activity.queuedMessagePrefix + $0.uuidString }
            ?? evaluationID.map { SessionEvaluation.feedbackPrefix + $0.uuidString.lowercased() }
            ?? clientMessageID
        let submittedAt = Date.now
        if queuedMessageID == nil && !confirmInputHandoff {
            add(input, thread: thread, turn: turn, start: submittedAt, end: submittedAt)
        }
        do {
            try await sessionManager.claude.send(origin.nativeID, turn: turn, cwd: cwd, text: prompt,
                                                 resume: resume, options: options, runtime: runtime,
                                                 messageID: evaluationID ?? queuedMessageID,
                                                 confirmInputHandoff: confirmInputHandoff)
            if queuedMessageID != nil || confirmInputHandoff {
                add(input, thread: thread, turn: turn, start: submittedAt, end: submittedAt)
            }
            if !claudeConnected { claudeConnected = true }
            return turn
        } catch {
            finishClaudeTurn(thread: thread, turn: turn, status: "failed", message: error.localizedDescription)
            throw error
        }
    }

    private func consumeClaude(_ event: ClaudeSessionAdapter.Event) {
        let thread = event.sessionID
        let turn = event.turn
        if case .ended = event.update { closeClaudeTasks(thread: thread, turn: turn) }
        if case .task(let message, let id) = event.update {
            if liveTurns[thread] == turn || claudeTasks[thread + ":agent:" + id]?.turn == turn {
                consumeClaudeTask(message, thread: thread, turn: turn)
            }
            return
        }
        guard liveTurns[thread] == turn else { return }
        switch event.update {
        case .approval(let request):
            guard requests[request.id] == nil else { return }
            requests[request.id] = request
            operationsObserver?.recordSecurityEvent(SecurityAuditEvent(request, phase: .received, time: .now))
            approvalReminders?.remind(request)
        case .approvalCancelled(let id):
            settleClaudeRequest(thread: thread, turn: turn, toolID: id, resolved: false)
        case .task: break
        case .initialized(let receipt):
            sessions[thread]?.launchReceipt = receipt
            if let model = receipt.model, !model.isEmpty,
               var options = sessions[thread]?.claudeLaunchOptions,
               options.claudeRuntimeID != nil, options.model == nil {
                options.model = model
                sessions[thread]?.claudeLaunchOptions = options
                scheduleCacheWrite()
            }
        case .message(let message):
            consumeClaudeMessage(message, thread: thread, turn: turn)
        case .ended(let interrupted, let error):
            finishClaudeTurn(thread: thread, turn: turn, status: interrupted ? "interrupted" : "failed", message: error)
        }
    }

    private func consumeClaudeMessage(_ message: ClaudeSessionAdapter.Message, thread: String, turn: String) {
        let origin: String
        if message.isSubagent {
            guard let id = message.agentID, let task = claudeTasks[thread + ":agent:" + id],
                  task.turn == turn else { return }
            origin = task.child
        } else {
            origin = thread
        }
        switch message.content {
        case .activities(let updates):
            for update in updates {
                if let path = update.editPath, let id = update.item.string("id") {
                    claudeFileEdits[origin + "/" + turn + "/" + id] = path
                }
                add(update.item, thread: origin, turn: turn, start: .now, end: update.finished ? .now : nil)
            }
        case .toolResults(let results):
            for result in results {
                settleClaudeRequest(thread: thread, turn: turn, toolID: result.id, resolved: true)
                let key = origin + "/" + turn + "/" + result.id
                let path = claudeFileEdits.removeValue(forKey: key)
                if let previous = activities[key] {
                    var item: JSONObject = ["id": result.id, "type": "dynamicToolCall", "tool": previous.title,
                                            "status": result.failed ? "failed" : "completed"]
                    item["result"] = result.content
                    if let path, !result.failed {
                        item["type"] = "fileChange"
                        var change: JSONObject = ["path": path]
                        if let directory = sessions[thread]?.cwd {
                            change["evaluationDiff"] = result.evaluationPatch(for: path, in: directory)
                        }
                        if result.stagedFileEdit { change["evaluationEditStaged"] = true }
                        item["changes"] = [change]
                    }
                    add(item, thread: origin, turn: turn, start: previous.started, end: .now)
                }
            }
        case .hook(let run, let started):
            observeHook(run, thread: origin, turn: turn, isStart: started, received: .now)
        case .result(let status, let diagnostic, let reportedUsage, let messageIDs, let cost, let finalReply):
            let count = claudeTokens(reportedUsage)
            if let count { usage[thread] = ["total": ["totalTokens": count]] }
            let repair = evaluationStarted ? sessionEvaluation.active(thread)?.dispatches.last {
                messageIDs.contains($0.id)
            } : nil
            finishClaudeTurn(thread: thread, turn: turn, status: status, message: diagnostic,
                            evaluationTokens: count.flatMap(Int.init(exactly:)), evaluationCost: cost,
                            foregroundResult: true, evaluationDeliveryID: repair?.id, finalReply: finalReply)
        }
    }

    private func consumeClaudeTask(_ message: JSONObject, thread: String, turn: String) {
        guard message["ambient"] as? Bool != true, let id = message.string("task_id"), !id.isEmpty else { return }
        let child = thread + ":agent:" + id
        let run = message.string("run_id")
        let status: String
        let task: ClaudeTaskRun
        switch message.string("subtype") {
        case "task_started":
            guard message.string("task_type") == "local_agent" else { return }
            if let current = claudeTasks[child], current.turn == turn {
                guard let run, let older = current.id, older < run else { return }
            }
            let parent = message.string("parent_task_id").flatMap { claudeTasks[thread + ":agent:" + $0] }
            let sender = parent?.turn == turn ? parent?.child ?? thread : thread
            task = ClaudeTaskRun(id: run, root: thread, turn: turn, sender: sender, child: child,
                                 activity: "claude-task:" + id + ":" + (run ?? turn))
            claudeTasks[child] = task
            status = "running"
        case "task_progress", "task_notification":
            guard let current = claudeTasks[child], current.turn == turn,
                  run == nil || current.id == run else { return }
            task = current
            if message.string("subtype") == "task_notification" {
                guard let reported = message.string("status"), ["completed", "failed", "stopped"].contains(reported) else { return }
                status = reported == "stopped" ? "interrupted" : reported
            } else {
                guard message.string("summary") != nil else { return }
                status = "running"
            }
        default: return
        }
        var state: JSONObject = ["status": status]
        if let summary = message.string("summary") ?? message.string("description") { state["message"] = summary }
        if let name = message.string("subagent_type") { state["nickname"] = name }
        add(["id": task.activity, "type": "collabAgentToolCall", "tool": "spawnAgent",
             "status": status, "receiverThreadIds": [child], "agentsStates": [child: state]],
            thread: task.sender, turn: turn, start: .now, end: status == "running" ? nil : .now)
        if status != "running", message["summary_is_report"] as? Bool == true,
           let report = message.string("summary"), !report.isEmpty,
           !activities(in: child, turn: turn).contains(where: { $0.detail == report }) {
            add(["id": task.activity + ":report", "type": "agentMessage", "text": report],
                thread: child, turn: turn, start: .now, end: .now)
        }
    }

    private func closeClaudeTasks(thread: String, turn: String) {
        for (id, task) in claudeTasks where task.root == thread && task.turn == turn {
            claudeTasks.removeValue(forKey: id)
            if sessions[id]?.status == "active" { sessions[id]?.status = "notLoaded" }
            if let activity = activities[task.sender + "/" + turn + "/" + task.activity], activity.finished == nil {
                updateActivity(activity.ending(at: .now))
            }
            for value in activities(in: id) where value.turn == turn && value.finished == nil {
                claudeFileEdits.removeValue(forKey: value.id)
                updateActivity(value.ending(at: .now))
            }
        }
    }

    private func claudeTokens(_ usage: JSONObject?) -> Double? {
        let counts = ["input_tokens", "output_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"]
            .compactMap { usage?.number($0) }.filter { $0.isFinite && $0 >= 0 }
        return counts.count == 4 ? counts.reduce(0, +) : nil
    }

    private func finishClaudeTurn(thread: String, turn: String, status: String, message: String?,
                                  evaluationTokens: Int? = nil, evaluationCost: Decimal? = nil,
                                  foregroundResult: Bool = false, evaluationDeliveryID: UUID? = nil,
                                  finalReply: String? = nil) {
        guard liveTurns[thread] == turn else { return }
        liveTurns.removeValue(forKey: thread)
        sessions[thread]?.status = status == "failed" ? "systemError" : "idle"
        sessions[thread]?.updated = .now
        recordTurn(["id": turn, "status": status, "error": ["message": message ?? "Claude Code ended before returning a result."]],
                   thread: thread, ended: .now)
        if foregroundResult {
            turns[turn]?.claudeForegroundResult = true
            turns[turn]?.evaluationDeliveryID = evaluationDeliveryID
            turns[turn]?.evaluationExecutionTokens = evaluationTokens
            turns[turn]?.evaluationExecutionCost = evaluationCost
            turns[turn]?.evaluationFinalReply = finalReply.map(EvaluationPrivacy.redact)
        }
        markSessionUnread(thread)
        settleClaudeRequest(thread: thread, turn: turn, toolID: nil, resolved: false, endedWithTurn: true)
        for value in activities(in: thread) where value.turn == turn && value.finished == nil && value.delegation == nil {
            claudeFileEdits.removeValue(forKey: value.id)
            updateActivity(value.ending(at: .now))
        }
        loadedClaudeHistory.remove(thread)
        if foregroundResult {
            if status == "completed" && (!evaluationStarted || sessionEvaluation.automation(thread)?.enabled != true ||
                claudeMessageQueues[thread]?.isEmpty == false || finalReply?.isEmpty != false) {
                let id = sessionManager.origin(for: thread).nativeID
                Task { await sessionManager.claude.releaseSide(id, turn: turn) }
            }
            observeEvaluationTerminal(session: thread, turn: turn)
            if evaluationDeliveryID != nil { Task { await self.flushCache() } }
        } else {
            evaluationConversationChanged(thread)
        }
        if status == "completed" { sendNextQueuedClaudeMessage(for: thread) }
    }

    private func settleClaudeRequest(thread: String, turn: String, toolID: String?, resolved: Bool, endedWithTurn: Bool = false) {
        var settled = false
        for request in pending where request.thread == thread && request.turn == turn && (toolID == nil || request.item == toolID) {
            settled = true
            requests[request.id]?.finished = .now
            requests[request.id]?.resolvedByServer = resolved
            if endedWithTurn { requests[request.id]?.endedWithTurn = true }
            awaitingAcknowledgement.remove(request.id)
            approvalReminders?.clear(request.receipt)
            operationsObserver?.recordSecurityEvent(SecurityAuditEvent(request, phase: resolved ? .resolved : .turnEnded, time: .now))
        }
        if settled { evaluationConversationChanged(thread) }
    }

    private func disconnectClaude() {
        if claudeConnected { claudeConnected = false }
        for task in claudeTasks.values {
            closeClaudeTasks(thread: task.root, turn: task.turn)
        }
        for (thread, turn) in liveTurns where sessionManager.origin(for: thread).platform == .claudeCode {
            finishClaudeTurn(thread: thread, turn: turn, status: "failed", message: "Claude Code bridge disconnected.")
        }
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
                setup[label] = ProjectInventory(category: label, records: records)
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

    private func upsert(_ record: JSONObject, knownParent: String? = nil, historical: Bool = false) {
        guard !ignoreTitleJob(record), var session = Session(record) else { return }
        let origin = SessionOrigin(platform: .codex, connection: codexSessionConnection, nativeID: session.id)
        if let saved = sessions[session.id]?.origin, saved != origin { return }
        hiddenCachedSessions.removeValue(forKey: session.id)
        session.origin = origin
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
            session.created = session.created ?? previous.created
            session.launchReceipt = session.launchReceipt?.fillingMissing(from: previous.launchReceipt)
                ?? previous.launchReceipt
            session.evaluationOpeningGoal = previous.evaluationOpeningGoal
            session.submittedSkillPurposes = previous.submittedSkillPurposes
            session.alias = session.alias ?? previous.alias
            session.parent = session.parent ?? previous.parent
            session.guardianReview = previous.guardianReview == true ? true : session.guardianReview ?? previous.guardianReview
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
                             finished: end ?? ended ?? previous?.finished, status: status,
                             errorMessage: status == "failed" ?
                                 turn.object("error")?.string("message") ?? previous?.errorMessage : nil,
                             retryMessage: previous?.retryMessage, claudeForegroundResult: previous?.claudeForegroundResult,
                             evaluationDeliveryID: previous?.evaluationDeliveryID,
                             evaluationExecutionTokens: previous?.evaluationExecutionTokens,
                             evaluationExecutionCost: previous?.evaluationExecutionCost,
                             evaluationGitEvidence: previous?.evaluationGitEvidence,
                             evaluationGitLimitation: previous?.evaluationGitLimitation,
                             evaluationFinalReply: previous?.evaluationFinalReply)
        if turns[id]?.started != previous?.started { cachedChanges = nil }
        if turns[id]?.finished != previous?.finished { queueAsyncQuestionExpiryRefresh() }
        scheduleCacheWrite(history: thread, checkpoint: false)
    }

    private func ignoreTitleJob(_ record: JSONObject) -> Bool {
        guard let id = record.string("id") else { return false }
        if titleJobs.contains(id) { return true }
        guard record["ephemeral"] as? Bool == true, record.string("threadSource") == "thread_title" else { return false }
        titleJobs.insert(id)
        closeSessionTab(id)
        let saved = sessions.removeValue(forKey: id)
        if restoredSessionIDs.contains(id), let saved { hiddenCachedSessions[id] = saved }
        dirtyHistory.remove(id)
        liveTurns.removeValue(forKey: id)
        if unreadSessions.contains(id) { unreadSessions.remove(id) }
        if selectedSession == id { selectedSession = nil; selectedRequest = nil; selectedActivity = nil }
        return true
    }

    private func ensure(_ id: String) {
        guard sessions[id] == nil else { return }
        if let saved = hiddenCachedSessions.removeValue(forKey: id) {
            sessions[id] = saved
            return
        }
        var session = Session(id: id, title: "Untitled session", cwd: "")
        session.origin = sessionManager.origin(for: id)
        sessions[id] = session
    }

    func consume(_ message: JSONObject, received: Date = .now) {
        guard let event = sessionManager.codex.event(message, received: received, connection: codexSessionConnection) else { return }
        let method = event.method
        let params = event.parameters
        observedMethods.insert(method)
        if let thread = params.string("threadId"), titleJobs.contains(thread) { return }
        if let thread = params.string("threadId"), let origin = sessions[thread]?.origin,
           origin.platform != .codex || !sessionManager.owns(origin) { return }
        if method == "item/tool/call", params.string("tool") == EvidenceTool.name,
           params.string("namespace") == nil, let wireID = event.wireID {
            receiveEvidenceRequest(params, wireID: wireID)
            return
        }
        if let request = event.approval {
            ensure(request.thread)
            if let turn = request.turn, turns[turn]?.finished == nil { liveTurns[request.thread] = turn }
            if requests[request.id] == nil || requests[request.id]?.finished != nil {
                requests[request.id] = request
                operationsObserver?.recordSecurityEvent(SecurityAuditEvent(request, phase: .received, time: received))
                approvalReminders?.remind(request)
            }
            return
        }
        switch method {
        case "account/updated":
            subscriptions.codexChanged(account: true)
        case "account/rateLimits/updated":
            // These notifications are sparse. Refresh the complete set of buckets.
            subscriptions.codexChanged(account: false)
        case "skills/changed":
            invalidateCodexSkillCatalogs()
        case "thread/started":
            if let thread = params.object("thread") {
                upsert(thread)
                if let id = thread.string("id"), let review = sessions[id], review.isGuardianReview,
                   review.parent.map({ sessions[$0] == nil }) ?? true {
                    let connection = connectionRevision
                    Task { [weak self] in
                        await self?.restoreGuardianParents(connection: connection, candidates: [review])
                    }
                }
            }
        case "thread/status/changed":
            guard let thread = params.string("threadId"), let state = params.object("status") else { return }
            ensure(thread)
            let status = state.string("type") ?? "notLoaded"
            let changed = sessions[thread]?.status != status
            sessions[thread]?.status = status
            sessions[thread]?.flags = state["activeFlags"] as? [String] ?? []
            if status == "active", mode == .existing, !subscribed.contains(thread), !subscribing.contains(thread) {
                let connection = connectionRevision
                Task { [weak self] in
                    guard let self, connectionRevision == connection, sessions[thread]?.status == "active" else { return }
                    await subscribe(thread, quiet: true, inspectBeforeResume: true)
                }
            }
            if changed, status == "idle" { evaluationConversationChanged(thread) }
        case "thread/name/updated":
            if let thread = params.string("threadId"), let name = params.string("threadName") ?? params.string("name") {
                ensure(thread)
                sessions[thread]?.title = name
            }
        case "thread/goal/updated":
            guard let thread = params.string("threadId"),
                  let status = params.object("goal")?.string("status") else { return }
            if status != "complete" {
                evaluationCompletedGoalTurns.removeValue(forKey: thread)
                return
            }
            if let turn = params.string("turnId") { evaluationCompletedGoalTurns[thread] = turn }
            guard evaluationStarted, sessionEvaluation.automation(thread)?.enabled == true,
                  let turn = params.string("turnId") ?? latestEvaluationTurn(thread, ignoring: []),
                  turns[turn]?.finished != nil else { return }
            observeEvaluationTerminal(session: thread, turn: turn)
        case "thread/goal/cleared":
            if let thread = params.string("threadId") { evaluationCompletedGoalTurns.removeValue(forKey: thread) }
        case "turn/started", "turn/completed":
            guard let thread = params.string("threadId"), let turn = params.object("turn"), let id = turn.string("id") else { return }
            ensure(thread)
            let alreadyFinished = turns[id]?.finished != nil
            recordTurn(turn, thread: thread, began: method == "turn/started" ? received : nil,
                       ended: method == "turn/completed" ? received : nil)
            if method == "turn/started" {
                if let issue = sessionIssues[thread], issue.title == "Session error" || issue.title == Self.initialCodexInputIssueTitle {
                    recordSessionIssue(nil, thread: thread)
                }
                sessions[thread]?.status = "active"
                liveTurns[thread] = id
                operationsObserver?.observeExecutionStart(thread: thread, turn: id,
                                                         fresh: freshExecutionThreads.remove(thread) != nil)
                loadedHistory.remove(thread)
                if let started = turn.number("startedAt") {
                    serverVersions[thread] = Date(timeIntervalSince1970: started)
                }
            } else {
                if !alreadyFinished { markSessionUnread(thread) }
                operationsObserver?.observeExecutionEnd(thread: thread, turn: id)
                if liveTurns[thread] == id { liveTurns.removeValue(forKey: thread) }
                sessions[thread]?.status = turn.string("status") == "failed" ? "systemError" : "idle"
                for request in pending where request.thread == thread && request.turn == id && !request.isAsyncQuestion {
                    requests[request.id]?.finished = received
                    requests[request.id]?.endedWithTurn = true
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
                loadedHistory.remove(thread)
                if let tokens = evaluationCodexTokens.removeValue(forKey: id) { turns[id]?.evaluationExecutionTokens = tokens }
                observeEvaluationTerminal(session: thread, turn: id)
            }
            sessions[thread]?.updated = received
            if cacheReady { lastRefreshed = received }
        case "turn/plan/updated":
            guard let thread = params.string("threadId"), let turn = params.string("turnId"),
                  turns[turn]?.thread == thread else { return }
            let steps = params.objects("plan")
            let progress: String? = if !steps.isEmpty {
                "\(steps.count { $0.string("status") == "completed" }.formatted())/\(steps.count.formatted()) plan steps"
            } else { nil }
            if progress != turnPlanProgress[turn] { turnPlanProgress[turn] = progress }
        case "item/fileChange/patchUpdated":
            guard let thread = params.string("threadId"), let turn = params.string("turnId"),
                  let id = params.string("itemId"), let changes = params["changes"] as? [JSONObject],
                  let existing = activities[thread + "/" + turn + "/" + id], existing.kind == "fileChange" else { return }
            var item: JSONObject = ["id": id, "type": "fileChange", "changes": changes]
            item["status"] = existing.result
            add(item, thread: thread, turn: turn, start: existing.started, end: existing.finished)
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
                if turns[turn]?.finished != nil { observeEvaluationTerminal(session: thread, turn: turn) }
            }
        case "hook/started", "hook/completed":
            guard let thread = params.string("threadId"), let run = params.object("run") else { return }
            ensure(thread)
            observeHook(run, thread: thread, turn: params.string("turnId") ?? "",
                        isStart: method == "hook/started", received: received)
        case "serverRequest/resolved":
            if let id = params["requestId"] {
                let thread = params.string("threadId")
                let matches = pending.filter {
                    $0.platform == .codex && !$0.isAsyncQuestion &&
                    HumanRequest.key($0.wireID) == HumanRequest.key(id) && (thread == nil || $0.thread == thread)
                }
                if matches.count == 1, let request = matches.first {
                    requests[request.id]?.finished = received
                    requests[request.id]?.resolvedByServer = true
                    awaitingAcknowledgement.remove(request.id)
                    approvalReminders?.clear(request.receipt)
                    operationsObserver?.recordSecurityEvent(SecurityAuditEvent(request, phase: .resolved, time: received))
                    scheduleCacheWrite(history: request.thread)
                    evaluationConversationChanged(request.thread)
                }
            }
        case "turn/diff/updated":
            if let thread = params.string("threadId"), let turn = params.string("turnId"), let diff = params.string("diff") {
                if diffDates[turn] == nil { diffDates[turn] = received }
                diffs[thread, default: [:]][turn] = diff
                scheduleCacheWrite(history: thread, checkpoint: false)
            }
        case "thread/tokenUsage/updated":
            if let thread = params.string("threadId"), let tokens = params.object("tokenUsage") {
                observeTokenTotal(tokens, thread: thread, at: received)
                usage[thread] = tokens
                scheduleCacheWrite(history: thread, checkpoint: false)
                if let turn = params.string("turnId") {
                    if evaluationStarted, sessionEvaluation.active(thread) != nil,
                       let count = tokens.object("last")?.number("totalTokens").flatMap(Int.init(exactly:)), count >= 0 {
                        evaluationCodexTokens[turn] = count
                    }
                    operationsObserver?.observeExecutionTokens(thread: thread, turn: turn, usage: tokens, at: received)
                }
            }
        case "rawResponse/completed":
            if let thread = params.string("threadId"), let turn = params.string("turnId"),
               let response = params.string("responseId") {
                operationsObserver?.observeExecutionResponse(thread: thread, turn: turn, response: response, at: received)
            }
        case "error":
            guard let message = params.object("error")?.string("message") else { return }
            let retrying = params["willRetry"] as? Bool == true
            guard let thread = params.string("threadId"), sessions[thread] != nil else {
                if !retrying { self.error = message }
                return
            }
            let turn = params.string("turnId")
            if let turn, turns[turn]?.thread == thread {
                if retrying { turns[turn]?.retryMessage = message }
                else { turns[turn]?.errorMessage = message }
                scheduleCacheWrite(history: thread)
            }
            if !retrying {
                recordSessionIssue(.init(title: "Session error", message: message, turn: turn), thread: thread)
            } else if let turn {
                let item: JSONObject = ["id": UUID().uuidString, "name": "Turn retry",
                    "type": "runtimeIssue", "status": "retrying", "error": message]
                add(item, thread: thread, turn: turn, start: received, end: received)
            }
        case "configWarning":
            guard let summary = params.string("summary") else { return }
            let path = params.string("path")
            configurationWarnings[[path, summary].compactMap { $0 }.joined(separator: ": ")] =
                [summary, path, params.string("details")].compactMap { $0 }.joined(separator: "\n")
        case "mcpServer/startupStatus/updated":
            guard params.string("status") == "failed", let server = params.string("name"),
                  let thread = params.string("threadId") else { return }
            let message = params.string("error") ?? params.object("failureReason")?.formattedJSON ?? params.string("failureReason")
            ensure(thread)
            let item: JSONObject = ["id": UUID().uuidString, "name": "MCP startup · " + server,
                "type": "runtimeIssue", "status": "failed",
                "error": message ?? "No diagnostic was saved."]
            add(item, thread: thread, turn: liveTurns[thread] ?? "", start: received, end: received)
        case "thread/archived", "thread/deleted":
            if let thread = params.string("threadId") {
                evidenceGrants.removeValue(forKey: thread)
                closeSessionTab(thread)
                sessions.removeValue(forKey: thread)
                hiddenCachedSessions.removeValue(forKey: thread)
                observedQuestionAnswers.removeValue(forKey: thread)
                for request in pending where request.thread == thread && request.isAsyncQuestion {
                    requests.removeValue(forKey: request.id)
                    awaitingAcknowledgement.remove(request.id)
                }
                if unreadSessions.contains(thread) { unreadSessions.remove(thread) }
                sessionIssues.removeValue(forKey: thread)
                if cacheReady {
                    removedHistory.insert(thread)
                    scheduleCacheWrite()
                }
                if selectedSession == thread { selectedSession = nil; selectedRequest = nil; selectedActivity = nil }
                sessionDestinations.removeValue(forKey: thread)
                sessionViewStates.removeValue(forKey: thread)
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

    private func observeHook(_ run: JSONObject, thread: String, turn: String, isStart: Bool, received: Date) {
        guard let handler = run.string("id") else { return }
        let base = "hook:" + handler
        let prefix = thread + "/" + turn + "/"
        let key = prefix + base
        let itemID: String
        if !isStart, var pending = pendingHookItems[key], !pending.isEmpty {
            itemID = pending.removeFirst()
            pendingHookItems[key] = pending.isEmpty ? nil : pending
        } else {
            itemID = activities[key] == nil ? base : base + "/" + UUID().uuidString
            if isStart { pendingHookItems[key, default: []].append(itemID) }
        }

        // The server identifies the handler, and can report several invocations of it in a turn.
        // The runtime timestamps are epoch seconds. Its duration retains millisecond precision.
        func reportedDate(_ key: String) -> Date? {
            run.number(key).flatMap { $0.isFinite && $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
        }
        let measured = run.number("durationMs").flatMap { $0.isFinite && $0 >= 0 ? $0 / 1000 : nil }
        let end = reportedDate("completedAt")
        let fromEnd = measured.flatMap { duration in end?.addingTimeInterval(-duration) }
        let fromReceipt = measured.map { received.addingTimeInterval(-$0) }
        let start = reportedDate("startedAt") ?? fromEnd ?? activities[prefix + itemID]?.started
            ?? (isStart ? received : fromReceipt ?? end ?? received)
        let finish = isStart ? nil : max(start, measured.map { start.addingTimeInterval($0) } ?? end ?? start)
        var item = run
        item["type"] = "hookRun"
        item["id"] = itemID
        item["runtimeHookId"] = handler
        if let activity = Activity(item: item, thread: thread, turn: turn, started: start, finished: finish) {
            updateActivity(activity)
        }
    }

    private func add(_ item: JSONObject, thread: String, turn: String, start: Date?, end: Date?) {
        guard let id = item.string("id") else { return }
        var value = item
        let kind = item.string("type")
        if (kind == "agentMessage" || kind == "userMessage"), sessionManager.origin(for: thread).platform == .codex {
            let received = end ?? start ?? .now
            if let request = HumanRequest.asyncQuestion(item: item, thread: thread, turn: turn, received: received,
                                                        origin: sessionManager.origin(for: thread)),
               requests[request.id] == nil {
                requests[request.id] = request
                reconcileAsyncQuestion(request)
                queueAsyncQuestionExpiryRefresh()
            }
            if kind == "userMessage" {
                let replies = item.objects("content").flatMap { HumanRequest.asyncAnswers(in: $0.string("text") ?? "") }
                if !replies.isEmpty {
                    acceptAsyncAnswers(replies, thread: thread, at: received)
                    value["evaluationSynthetic"] = true
                    value["content"] = replies.compactMap { $0["answer"].map { ["type": "text", "text": $0] } }
                }
            }
        }
        let previous = activities[thread + "/" + turn + "/" + id]
        // History can arrive while a live subscription is delivering a newer snapshot.
        if end == nil, var previous, previous.finished != nil {
            guard previous.delegation == nil, let handoff = AgentHandoff(item, thread: thread) else { return }
            previous.delegation = handoff
            updateActivity(previous)
            applyHandoff(handoff, item: item)
            return
        }
        let inferredStart = end.flatMap { date in
            item.number("durationMs").flatMap { $0.isFinite && $0 >= 0 ? date.addingTimeInterval(-$0 / 1000) : nil }
        }
        if item.string("type") == "dynamicToolCall" || item.string("type") == "mcpToolCall",
           value["arguments"] == nil || value["arguments"] is NSNull {
            value["savedDiagnosticInput"] = previous?.diagnostics?.input
        }
        guard let activity = Activity(item: value, thread: thread, turn: turn,
                                      started: previous?.started ?? start ?? inferredStart, finished: end,
                                      previous: previous) else { return }
        updateActivity(activity)
        if activity.kind == "userMessage" {
            for (index, input) in item.objects("content").enumerated() where input.string("type") == "skill" {
                guard let name = input.string("name") else { continue }
                var skill: JSONObject = ["id": id + "/skill/" + String(index), "type": "skillRequest",
                                          "name": "Skill · " + name, "status": "requested"]
                skill["path"] = input["path"]
                add(skill, thread: thread, turn: turn, start: activity.started, end: activity.finished)
            }
        }
        if activity.kind == "enteredReviewMode" || activity.kind == "exitedReviewMode" { reviewTurns.insert(turn) }
        if let handoff = activity.delegation { applyHandoff(handoff, item: item) }
    }

    private func acceptAsyncAnswers(_ replies: [[String: String]], thread: String, at date: Date) {
        for reply in replies {
            guard let id = reply["questionItemId"], reply["answer"] != nil else { continue }
            if observedQuestionAnswers[thread]?[id] == nil { observedQuestionAnswers[thread, default: [:]][id] = date }
        }
        for request in requests.values where request.thread == thread && request.isAsyncQuestion &&
            (request.finished == nil || request.expired) {
            reconcileAsyncQuestion(request)
        }
    }

    private func reconcileAsyncQuestion(_ request: HumanRequest) {
        let timestamps = observedQuestionAnswers[request.thread] ?? [:]
        let questionIDs = request.questions.compactMap { $0.string("id") }
        let answered = Set(questionIDs.filter { timestamps[$0] != nil })
        if answered != request.answeredQuestionIDs { requests[request.id]?.answeredQuestionIDs = answered }
        if answered.count == questionIDs.count, let finished = answered.compactMap({ timestamps[$0] }).max() {
            requests[request.id]?.finished = max(request.started, finished)
            requests[request.id]?.resolvedByServer = true
            requests[request.id]?.expired = false
            awaitingAcknowledgement.remove(request.id)
            scheduleCacheWrite(history: request.thread)
            queueAsyncQuestionExpiryRefresh()
            evaluationConversationChanged(request.thread)
        }
    }

    private func applyHandoff(_ handoff: AgentHandoff, item: JSONObject) {
        let thread = handoff.sender
        for receiver in handoff.recipients {
            let peer = receiver.thread
            guard handoff.tool.createsChild || sessions[peer]?.parent == thread else { continue }
            guard sessions[peer]?.parent == nil || sessions[peer]?.parent == thread,
                  !isInSession(thread, peer) else { continue }
            let origin = sessionManager.origin(for: peer)
            guard sessionManager.owns(origin) else { continue }
            var child = sessions[peer] ?? Session(id: peer, title: "Subagent", cwd: sessions[thread]?.cwd ?? "", parent: thread)
            child.origin = origin
            child.parent = child.parent ?? thread
            if let status = receiver.status, liveTurns[peer] == nil { child.status = status == "running" ? "active" : status }
            let info = item.object("agentsStates")?.object(peer)
            if let nickname = info?.string("nickname") ?? item.string("agentNickname") { child.alias = nickname }
            if child.alias == nil { child.alias = receiver.path?.split(separator: "/").last.map(String.init) }
            if sessions[peer] != child { sessions[peer] = child }
        }
    }

    private func updateActivity(_ activity: Activity, save: Bool = true) {
        let previous = activities[activity.id]
        activityRevisionsByThread[activity.thread, default: 0] &+= 1
        let insightChanged = recordActivity(activity)
        if let id = activity.workflowMessageID { clearWorkflowMessage(id, thread: activity.thread) }
        if save { scheduleCacheWrite(history: activity.thread, checkpoint: false) }
        let summaryChanged = page == .work && (
            activity.changes.count != (previous?.changes.count ?? 0) ||
            activity.delegation != previous?.delegation ||
            (previous == nil && sessions[activity.thread]?.parent == nil && turnPlanProgress[activity.turn] == nil)
        ) && turns[activity.turn].map { $0.thread == root(for: activity.thread) } == true
        if page == .insights ? insightChanged : (summaryChanged || selectedSession.map({ selected in
            activity.id == selectedActivity || reviewThreads[activity.thread] == selected || isInSession(activity.thread, selected)
        }) == true) {
            scheduleActivityRefresh()
        }
    }

    @discardableResult
    private func recordActivity(_ activity: Activity) -> Bool {
        let previous = activities.updateValue(activity, forKey: activity.id)
        let observation = activity.finished ?? activity.started
        let lastObservation = insightActivityDates[activity.thread] ?? .distantPast
        let newerObservation = observation.map { $0 > lastObservation } ?? false
        if newerObservation { insightActivityDates[activity.thread] = observation }
        let insightChanged: Bool
        if SessionInsightSignal.ActivityFields.isFailure(activity.result, exitCode: activity.exitCode) ||
            activity.delegation?.tool == .wait {
            let signals = SessionInsightSignal.ActivityFields(activity).signals
            let current = signals.isEmpty ? nil : signals
            insightChanged = activityInsightSignals[activity.id] != current
            activityInsightSignals[activity.id] = current
        } else if previous != nil {
            insightChanged = activityInsightSignals.removeValue(forKey: activity.id) != nil
        } else {
            insightChanged = false
        }
        if previous?.delegation != activity.delegation { workflowHandoffRevision &+= 1 }
        if previous == nil {
            activityIDsByThread[activity.thread, default: []].insert(activity.id)
            activityIDsByTurn[activity.thread, default: [:]][activity.turn, default: []].insert(activity.id)
        }
        if activity.kind == "hookRun" || previous?.kind == "hookRun" {
            let earlierLink = previous.flatMap(ToolLink.init(hook:))
            let currentLink = ToolLink(hook: activity)
            if earlierLink != currentLink {
                if let earlierLink { hookIDsByTool[earlierLink]?.remove(activity.id) }
                if let currentLink { hookIDsByTool[currentLink, default: []].insert(activity.id) }
            }
        }
        updateTaskProgress(for: activity, replacing: previous)
        if !activity.changes.isEmpty {
            cachedChanges = nil
            if changeOrder[activity.id] == nil { changeOrder[activity.id] = changeOrder.count }
            changedActivityIDsByThread[activity.thread, default: []].insert(activity.id)
        } else if let previous, !previous.changes.isEmpty {
            cachedChanges = nil
            changedActivityIDsByThread[activity.thread]?.remove(activity.id)
        }
        let changedCoverage = observation.map { $0.timeIntervalSince(lastObservation) >= 60 } ?? false
        return insightChanged || (page == .insights && changedCoverage)
    }

    private func updateTaskProgress(for activity: Activity, replacing previous: Activity?) {
        let changeDelta = activity.changes.count - (previous?.changes.count ?? 0)
        let isHandoff = activity.delegation != nil
        let wasHandoff = previous?.delegation != nil
        guard previous == nil || changeDelta != 0 || isHandoff != wasHandoff else { return }
        var summary = activityProgressByThread[activity.thread]?[activity.turn] ?? TurnProgress()
        if previous == nil { summary.activityCount += 1 }
        summary.changeCount += changeDelta
        if isHandoff != wasHandoff {
            if isHandoff { summary.handoffIDs.insert(activity.id) }
            else { summary.handoffIDs.remove(activity.id) }
        }
        activityProgressByThread[activity.thread, default: [:]][activity.turn] = summary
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

    var isUserAuthoredMessage: Bool {
        guard kind == "userMessage", let detail, !detail.isEmpty else { return false }
        return evaluationSynthetic != true && result != "queued" && deliveryCheckID == nil &&
            !detail.hasPrefix(SessionEvaluation.feedbackPrefix) &&
            clientMessageID?.hasPrefix(SessionEvaluation.syntheticPrefix) != true &&
            clientMessageID?.hasPrefix(SessionEvaluation.feedbackPrefix) != true
    }

    fileprivate var recallableMessageText: String? {
        if let mixedMessageText { return mixedMessageText }
        // Older cache entries keep their text and attachment parts separately.
        if let parts = evaluationSourceParts, parts.contains(where: { $0.type != "text" }) {
            return parts.filter { $0.type == "text" }.compactMap(\.text).joined(separator: "\n\n")
        }
        return detail
    }

    var nonemptyRecallText: String? {
        guard let text = recallableMessageText, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return text
    }

    fileprivate init(cached: SessionCache.History.Item) throws {
        id = cached.id
        thread = cached.thread
        turn = cached.turn
        item = cached.item
        kind = cached.kind
        messagePhase = cached.messagePhase
        clientMessageID = cached.clientMessageID
        evaluationSynthetic = cached.evaluationSynthetic
        evaluationSourceParts = cached.evaluationSourceParts
        mixedMessageText = cached.mixedMessageText
        title = cached.title
        detail = cached.detail
        command = cached.command
        commandWorkingDirectory = cached.commandWorkingDirectory
        fileReadPaths = cached.fileReadPaths
        commandOutput = cached.commandOutput
        exitCode = cached.exitCode
        reportedDuration = cached.reportedDuration
        skillReadPaths = cached.skillReadPaths
        diagnostics = cached.diagnostics ?? (cached.kind == "hookRun"
            ? ActivityDiagnostics.cachedHook(source: cached.detail, item: cached.item) : nil)
        toolServer = cached.toolServer
        if cached.kind == "hookRun", let duration = cached.reportedDuration, duration.isFinite, duration >= 0,
           let previousEnd = cached.finished {
            let anchor = cached.started ?? previousEnd.addingTimeInterval(-duration)
            started = anchor
            finished = anchor.addingTimeInterval(duration)
        } else {
            started = cached.started
            finished = cached.finished
        }
        finishedWithTurn = cached.finishedWithTurn
        result = cached.result
        delegation = cached.delegation
        changes = cached.changes == SessionCache.History.Item.noChanges
            ? [] : (try JSONSerialization.jsonObject(with: cached.changes) as? [JSONObject] ?? [])
    }

    fileprivate func ending(at date: Date) -> Activity {
        var copy = self
        copy.finished = date
        copy.finishedWithTurn = true
        return copy
    }
}

struct WorkflowAgentTiming: Identifiable {
    let session: Session
    let title: String
    let turns: [TurnSpan]
    let elapsed: TimeInterval?
    let tools: [Activity]
    let toolTime: TimeInterval?
    let approvals: [HumanRequest]
    let approvalTime: TimeInterval?
    let hooks: [Activity]
    let skillReads: [Activity]
    let hasIncompleteTiming: Bool

    var id: String { session.id }

    static func agentTitles(_ sessions: [Session]) -> [String: String] {
        let grouped = Dictionary(grouping: sessions, by: \.titleForLane)
        var titles: [String: String] = [:]
        for (name, matches) in grouped {
            if matches.count == 1, let session = matches.first {
                titles[session.id] = name
            } else {
                for (index, session) in matches.sorted(by: { $0.id < $1.id }).enumerated() {
                    titles[session.id] = "\(name) \(index + 1)"
                }
            }
        }
        return titles
    }

    static func coveredTime(_ intervals: [DateInterval]) -> TimeInterval? {
        let ordered = intervals.sorted { $0.start < $1.start }
        guard var current = ordered.first else { return nil }
        var seconds: TimeInterval = 0
        for interval in ordered.dropFirst() {
            if interval.start <= current.end {
                current.end = max(current.end, interval.end)
            } else {
                seconds += current.duration
                current = interval
            }
        }
        return seconds + current.duration
    }

    static func durationLabel(_ seconds: TimeInterval?) -> String {
        guard let seconds else { return "—" }
        if seconds < 1 {
            return "\(Int((seconds * 1000).rounded())) ms"
        }
        if seconds < 60 {
            return seconds.formatted(.number.precision(.fractionLength(0...1))) + " s"
        }
        return Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated,
                                                          maximumUnitCount: 2))
    }
}

extension Workspace {
    func workflowTimings(in root: String, now: Date = .now) -> [WorkflowAgentTiming] {
        let turnsByThread = Dictionary(grouping: turns.values, by: \.thread)
        let requestsByThread = Dictionary(grouping: requests.values, by: \.thread)
        let sessions = lanes(root).map(\.session)
        let titles = WorkflowAgentTiming.agentTitles(sessions)
        return sessions.map { session in
            workflowTiming(for: session, title: titles[session.id] ?? session.titleForLane,
                           turns: turnsByThread[session.id] ?? [], requests: requestsByThread[session.id] ?? [], now: now)
        }
    }

    func workflowTiming(for session: Session, now: Date = .now) -> WorkflowAgentTiming {
        workflowTiming(for: session, title: workflowAgentTitle(session),
                       turns: turns.values.filter { $0.thread == session.id },
                       requests: requests.values.filter { $0.thread == session.id }, now: now)
    }

    func workflowAgentTitle(_ session: Session) -> String {
        let matches = lanes(root(for: session.id)).map(\.session).filter { $0.titleForLane == session.titleForLane }
        return WorkflowAgentTiming.agentTitles(matches)[session.id] ?? session.titleForLane
    }

    private func workflowTiming(for session: Session, title: String, turns: [TurnSpan], requests: [HumanRequest],
                                now: Date) -> WorkflowAgentTiming {
        let liveTurn = runtimeConnected(for: session.id) ? liveTurns[session.id] : nil
        let activities = activities(in: session.id)
        let tools = activities.filter(\.isToolCall)
        let approvals = requests.filter { $0.method.hasSuffix("/requestApproval") }.sorted { $0.started < $1.started }
        func interval(_ start: Date?, _ end: Date?) -> DateInterval? {
            guard let start, let end, start <= end else { return nil }
            return DateInterval(start: start, end: end)
        }
        let turnIntervals = turns.compactMap { turn in
            interval(turn.started, turn.finished ?? (turn.id == liveTurn ? now : nil))
        }
        let toolIntervals = tools.compactMap { item -> DateInterval? in
            item.workflowToolInterval(liveEnd: item.turn == liveTurn ? now : nil)
        }
        let approvalIntervals = approvals.compactMap { request in
            if let end = request.finished { return request.resolvedByServer ? interval(request.started, end) : nil }
            return interval(request.started, request.turn != nil && request.turn == liveTurn ? now : nil)
        }
        return WorkflowAgentTiming(session: session, title: title, turns: turns.sorted { ($0.started ?? $0.finished ?? .distantPast, $0.id) <
                ($1.started ?? $1.finished ?? .distantPast, $1.id) },
            elapsed: WorkflowAgentTiming.coveredTime(turnIntervals), tools: tools,
            toolTime: WorkflowAgentTiming.coveredTime(toolIntervals), approvals: approvals,
            approvalTime: WorkflowAgentTiming.coveredTime(approvalIntervals),
            hooks: activities.filter { $0.kind == "hookRun" }, skillReads: tools.filter(\.readSkillInstructions),
            hasIncompleteTiming: turnIntervals.count < turns.count ||
                toolIntervals.count < tools.count || approvalIntervals.count < approvals.count)
    }
}


extension Activity {
    func workflowToolInterval(liveEnd: Date? = nil) -> DateInterval? {
        guard isToolCall, finishedWithTurn != true,
              let end = finished ?? (isRunning ? liveEnd : nil),
              let start = reportedDuration.map({ end.addingTimeInterval(-$0) }) ?? started,
              end >= start else { return nil }
        return DateInterval(start: start, end: end)
    }
}

struct WorkflowLongestTurn {
    let turn: TurnSpan
    let interval: DateInterval
    let share: Double?

    static func longest(in turns: [TurnSpan]) -> Self? {
        let timed = turns.compactMap { turn -> (TurnSpan, DateInterval)? in
            guard turn.status == "completed", let start = turn.started, let end = turn.finished, end > start else { return nil }
            return (turn, DateInterval(start: start, end: end))
        }
        guard let (turn, interval) = timed.max(by: { ($0.1.duration, $0.0.id) < ($1.1.duration, $1.0.id) }) else { return nil }
        let total = timed.count > 1 ? WorkflowAgentTiming.coveredTime(timed.map(\.1)) : nil
        return Self(turn: turn, interval: interval, share: total.map { interval.duration / $0 })
    }
}

struct WorkflowCommandRecovery {
    let failure: Activity
    let success: Activity

    static func matching(_ item: Activity, in activities: [Activity]) -> Self? {
        guard item.kind == "commandExecution", let command = item.command, !command.isEmpty,
              item.finishedWithTurn != true, item.finished != nil else { return nil }
        let candidates = activities.filter {
            $0.thread == item.thread && $0.turn == item.turn && $0.kind == "commandExecution"
                && $0.command == command && $0.finishedWithTurn != true
        }
        let failures = candidates.filter { $0.failed || ($0.exitCode ?? 0) != 0 }
        let successes = candidates.filter {
            $0.result == "completed" && $0.exitCode == 0 && $0.started != nil && $0.finished != nil
        }
        func follows(_ success: Activity, _ failure: Activity) -> Bool {
            guard let end = failure.finished, let start = success.started, let finish = success.finished else { return false }
            return start >= end && finish >= start && finish > end
        }
        func nextSuccess(after failure: Activity) -> Activity? {
            successes.filter { follows($0, failure) }.min {
                ($0.finished ?? .distantFuture, $0.id) < ($1.finished ?? .distantFuture, $1.id)
            }
        }
        if item.failed || (item.exitCode ?? 0) != 0 {
            return nextSuccess(after: item).map { Self(failure: item, success: $0) }
        }
        guard item.result == "completed", item.exitCode == 0,
              let precedingFailure = failures.filter({ follows(item, $0) })
                .max(by: { ($0.finished ?? .distantPast, $0.id) < ($1.finished ?? .distantPast, $1.id) }),
              nextSuccess(after: precedingFailure)?.id == item.id else { return nil }
        return Self(failure: precedingFailure, success: item)
    }
}

struct WorkflowTurnDetail {
    struct Evidence: Identifiable {
        let id: String
        let title: String
        let activity: Activity
    }

    let turn: TurnSpan
    let tools: [Activity]
    let hooks: [Activity]
    let handoffs: [Activity]
    let requests: [HumanRequest]
    let prompt: Activity?
    let reply: Activity?
    let evidence: [Evidence]
    private let finishedTools: [(Activity, DateInterval)]
    private let runningTools: [Activity]
    private(set) var interval: DateInterval?
    private(set) var recordedToolTime: TimeInterval?
    private(set) var longestCalls: [(activity: Activity, duration: TimeInterval)] = []
    var timedTools: Int { longestCalls.count }

    init(turn: TurnSpan, activities: [Activity], requests: [HumanRequest], liveEnd: Date? = nil) {
        self.turn = turn
        let ordered = activities.sorted { ($0.timelineDate, $0.id) < ($1.timelineDate, $1.id) }
        tools = ordered.filter(\.isToolCall)
        hooks = ordered.filter { $0.kind == "hookRun" }
        handoffs = ordered.filter { $0.delegation != nil }
        self.requests = requests.sorted { $0.started < $1.started }
        prompt = ordered.first { $0.kind == "userMessage" }
        reply = ordered.last { $0.kind == "agentMessage" && $0.messagePhase == "final_answer" }
        finishedTools = tools.compactMap { activity in
            activity.workflowToolInterval().map { (activity, $0) }
        }
        runningTools = tools.filter { $0.isRunning && $0.finishedWithTurn != true }
        evidence = Self.verification(in: tools)
        updateTiming(liveEnd: liveEnd)
    }

    func updatingLiveEnd(_ end: Date) -> Self {
        var detail = self
        detail.updateTiming(liveEnd: end)
        return detail
    }

    private mutating func updateTiming(liveEnd: Date?) {
        let end = turn.finished ?? liveEnd
        interval = if let start = turn.started, let end, end >= start {
            DateInterval(start: start, end: end)
        } else { nil }
        let timed = finishedTools + runningTools.compactMap { activity in
            activity.workflowToolInterval(liveEnd: liveEnd).map { (activity, $0) }
        }
        recordedToolTime = interval.flatMap { bounds in
            WorkflowAgentTiming.coveredTime(timed.compactMap { _, interval in bounds.intersection(with: interval) })
        }
        longestCalls = timed.map { (activity: $0.0, duration: $0.1.duration) }
            .sorted { ($0.duration, $0.activity.id) > ($1.duration, $1.activity.id) }
    }

    private static func verification(in tools: [Activity]) -> [Evidence] {
        var tests: Evidence?
        var window: Evidence?
        let summary = /Executed ([0-9]+) tests?, with 0 failures/
        for item in tools where item.kind == "commandExecution" {
            guard let command = item.command, let output = item.commandOutput else { continue }
            if item.exitCode == 0, output.range(of: "** TEST SUCCEEDED **", options: .literal) != nil,
               output.contains(/(?m)^[ \t]*(?:[0-9]+:)?\*\* TEST SUCCEEDED \*\*[ \t]*$/),
               let result = output.matches(of: summary).last, let count = Int(result.1), count > 0 {
                tests = Evidence(id: "tests", title: "\(count.formatted()) tests passed", activity: item)
            }
            if command.contains("winlist.swift"), item.exitCode == 0,
               output.contains(/(?m)^[0-9]+ layer=0 [1-9][0-9]*x[1-9][0-9]* CodeShepherd[ \t]*$/) {
                window = Evidence(id: "window", title: "App window opened", activity: item)
            }
        }
        return [tests, window].compactMap { $0 }
    }
}
