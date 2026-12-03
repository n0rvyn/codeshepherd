import Foundation

struct SecurityAuditEvent: Codable, Identifiable, Equatable, Sendable {
    enum SensitiveCategory: String, CaseIterable, Codable, Identifiable, Sendable {
        case credential, emailAddress, filePath, networkDestination

        var id: Self { self }

        var title: String {
            switch self {
            case .credential: "Credentials"
            case .emailAddress: "Email addresses"
            case .filePath: "File paths"
            case .networkDestination: "Network destinations"
            }
        }
    }

    enum Kind: String, Codable, Sendable {
        case command, network, fileChange, access, input, mcp

        var title: String {
            switch self {
            case .command: "Run command"
            case .network: "Network access"
            case .fileChange: "Change files"
            case .access: "Grant access"
            case .input: "Answer a question"
            case .mcp: "MCP request"
            }
        }

        init(_ request: HumanRequest) {
            switch request.method {
            case "item/commandExecution/requestApproval": self = request.host == nil ? .command : .network
            case "item/fileChange/requestApproval": self = .fileChange
            case "item/permissions/requestApproval": self = .access
            case "item/tool/requestUserInput": self = .input
            default: self = .mcp
            }
        }
    }

    enum Phase: String, Codable, Sendable {
        case received, submitted, resolved, turnEnded, disconnected

        var title: String {
            switch self {
            case .received: "Requested"
            case .submitted: "Reply sent"
            case .resolved: "Resolved by Codex"
            case .turnEnded: "Turn ended"
            case .disconnected: "Connection closed"
            }
        }
    }

    enum Decision: String, Codable, Sendable {
        case approved, declined, answered, dismissed, other

        var title: String {
            switch self {
            case .approved: "Approved"
            case .declined: "Declined"
            case .answered: "Answered"
            case .dismissed: "Dismissed"
            case .other: "Reply submitted"
            }
        }

        static func from(kind: Kind, response: JSONObject) -> Self {
            if kind == .input { return .answered }
            if kind == .access {
                return response.object("permissions")?.isEmpty == false ? .approved : .declined
            }
            switch response.string("decision") ?? response.string("action") {
            case "accept", "acceptForSession": return .approved
            case "decline": return .declined
            case "cancel": return .dismissed
            default: return .other
            }
        }
    }

    struct Grant: Codable, Equatable, Sendable {
        enum Capability: String, Codable, CaseIterable, Sendable {
            case readFiles, writeFiles, network

            var title: String {
                switch self {
                case .readFiles: "Read files"
                case .writeFiles: "Write files"
                case .network: "Network access"
                }
            }
        }

        enum Duration: String, Codable, Sendable {
            case turn, session
            var title: String { self == .turn ? "This turn" : "This session" }
        }

        let capabilities: [Capability]
        let duration: Duration?

        init?(permissions: JSONObject?, duration: Duration?) {
            guard let permissions else { return nil }
            var caps: Set<Capability> = []
            if let files = permissions.object("fileSystem") {
                if (files["read"] as? [String])?.isEmpty == false { caps.insert(.readFiles) }
                if (files["write"] as? [String])?.isEmpty == false { caps.insert(.writeFiles) }
                for entry in files.objects("entries") {
                    switch entry.string("access") {
                    case "read": caps.insert(.readFiles)
                    case "write": caps.insert(.writeFiles)
                    default: break
                    }
                }
            }
            if permissions.object("network")?["enabled"] as? Bool == true { caps.insert(.network) }
            guard !caps.isEmpty else { return nil }
            capabilities = Capability.allCases.filter(caps.contains)
            self.duration = duration
        }
    }

    struct ID: Hashable {
        let receipt: UUID
        let phase: Phase
    }

    let receipt: UUID
    let kind: Kind
    let phase: Phase
    let thread: String?
    let turn: String?
    let time: Date
    let decision: Decision?
    let grant: Grant?
    let sensitiveCategories: [SensitiveCategory]?
    let computerUseApp: String?

    var requestTitle: String { computerUseApp ?? kind.title }

    var id: ID { ID(receipt: receipt, phase: phase) }

    init(_ request: HumanRequest, phase: Phase, time: Date, response: JSONObject? = nil) {
        let kind = Kind(request)
        self.receipt = request.receipt
        self.kind = kind
        self.phase = phase
        self.thread = UUID(uuidString: request.thread) == nil ? nil : request.thread
        self.turn = request.turn.flatMap { UUID(uuidString: $0) == nil ? nil : $0 }
        self.time = time
        self.computerUseApp = request.computerUseApp
        self.decision = response.map { Decision.from(kind: kind, response: $0) }
        let grant: Grant?
        if kind == .access, phase == .received {
            grant = Grant(permissions: request.data.object("permissions"), duration: nil)
        } else if kind == .access, let response {
            let duration = response.string("scope").flatMap(Grant.Duration.init(rawValue:)) ??
                (response["scope"] == nil ? .turn : nil)
            grant = Grant(permissions: response.object("permissions"), duration: duration)
        } else {
            grant = nil
        }
        self.grant = grant

        switch phase {
        case .received:
            sensitiveCategories = Self.requestCategories(request, grant: grant)
        case .submitted:
            sensitiveCategories = response.map { Self.responseCategories($0, kind: kind, grant: grant) }
        case .resolved, .turnEnded, .disconnected:
            sensitiveCategories = nil
        }
    }

    private static let emailPattern = try? NSRegularExpression(
        pattern: #"(?<![A-Z0-9.!#$%&'*+/=?^_`{|}~-])[A-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Z0-9](?:[A-Z0-9-]*[A-Z0-9])?(?:\.[A-Z0-9](?:[A-Z0-9-]*[A-Z0-9])?)+"#,
        options: .caseInsensitive)

    private static func textCategories(_ values: [String]) -> Set<SensitiveCategory> {
        var categories: Set<SensitiveCategory> = []
        if values.contains(where: EvaluationPrivacy.containsRecognizedCredential) { categories.insert(.credential) }
        if values.contains(where: { emailPattern?.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }) {
            categories.insert(.emailAddress)
        }
        return categories
    }

    private static func requestCategories(_ request: HumanRequest, grant: Grant?) -> [SensitiveCategory] {
        let data = request.data
        var text = ["command", "reason", "message", "url"].compactMap { data.string($0) }
        for question in request.questions {
            text += ["header", "question"].compactMap { question.string($0) }
            for option in question.objects("options") {
                text += ["label", "description"].compactMap { option.string($0) }
            }
        }
        var categories = textCategories(text)
        if ["cwd", "grantRoot"].contains(where: { data.string($0)?.hasPrefix("/") == true }) ||
            grant?.capabilities.contains(where: { $0 != .network }) == true {
            categories.insert(.filePath)
        }
        let url = data.string("url").flatMap(URLComponents.init(string:))
        if request.host?.isEmpty == false || url?.host?.isEmpty == false {
            categories.insert(.networkDestination)
        }
        return SensitiveCategory.allCases.filter(categories.contains)
    }

    private static func responseCategories(_ response: JSONObject, kind: Kind, grant: Grant?) -> [SensitiveCategory] {
        var categories: Set<SensitiveCategory> = []
        if kind == .input, let answers = response.object("answers") {
            let values = answers.values.compactMap { $0 as? JSONObject }.flatMap { $0["answers"] as? [String] ?? [] }
            categories = textCategories(values)
        }
        if grant?.capabilities.contains(where: { $0 != .network }) == true { categories.insert(.filePath) }
        return SensitiveCategory.allCases.filter(categories.contains)
    }
}
