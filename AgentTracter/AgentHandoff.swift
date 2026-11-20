import Foundation

struct AgentHandoff: Codable, Equatable {
    enum Tool: String, Codable {
        case spawnAgent, sendInput, resumeAgent, wait, closeAgent, sendMessage, followupTask, interruptAgent, listAgents
        case agentStarted, agentInteracted, agentInterrupted, agentCompleted

        var createsChild: Bool { self == .spawnAgent || self == .agentStarted }

        var title: String {
            switch self {
            case .spawnAgent: "Start subagent"
            case .sendInput, .sendMessage: "Send message"
            case .resumeAgent: "Resume subagent"
            case .wait: "Wait for subagent"
            case .closeAgent: "Close subagent"
            case .followupTask: "Send follow-up task"
            case .interruptAgent: "Interrupt subagent"
            case .listAgents: "List agents"
            case .agentStarted: "Subagent started"
            case .agentInteracted: "Subagent interaction"
            case .agentInterrupted: "Subagent interrupted"
            case .agentCompleted: "Subagent completed"
            }
        }
    }

    struct Recipient: Codable, Equatable, Identifiable {
        let thread: String
        let status: String?
        let message: String?
        var path: String? = nil
        var model: String? = nil
        var effort: String? = nil
        var id: String { thread }
    }

    let sender: String
    let tool: Tool
    let recipients: [Recipient]

    init?(_ item: JSONObject, thread: String) {
        let kind = item.string("type")
        if kind == "subAgentActivity" {
            guard let target = item.string("agentThreadId"), target != thread, !target.isEmpty else { return nil }
            let status: String?
            switch item.string("kind") {
            case "started": tool = .agentStarted; status = "running"
            case "interacted": tool = .agentInteracted; status = nil
            case "interrupted": tool = .agentInterrupted; status = "interrupted"
            case "completed": tool = .agentCompleted; status = "completed"
            default: return nil
            }
            sender = thread
            recipients = [Recipient(thread: target, status: status, message: nil, path: item.string("agentPath"),
                                    model: item.string("model"), effort: item.string("reasoningEffort"))]
            return
        }
        guard kind == "collabAgentToolCall" || kind == "collabToolCall",
              let name = item.string("tool"), let tool = Tool(rawValue: name) else { return nil }
        if let explicit = item.string("senderThreadId"), explicit != thread { return nil }
        self.sender = thread
        self.tool = tool
        let states = item.object("agentsStates")
        var seen: Set<String> = [thread, ""]
        let targets = item["receiverThreadIds"] as? [String]
            ?? [item.string("newThreadId"), item.string("receiverThreadId")].compactMap { $0 }
        recipients = targets.compactMap { peer in
            guard seen.insert(peer).inserted else { return nil }
            let state = states?.object(peer)
            return Recipient(thread: peer, status: state?.string("status"),
                             message: state?.string("message").map(EvaluationPrivacy.redact))
        }
    }
}
