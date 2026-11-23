import Foundation

struct MCPIntegrityScope: Codable, Hashable, Sendable {
    let endpoint: String
    let connection: String
    let thread: String?

    var key: String { endpoint + "/" + (thread ?? "configuration") }
}

struct MCPIntegritySnapshot: Codable, Identifiable, Sendable {
    struct Tool: Codable, Equatable, Sendable {
        let digest: String
        let fields: [String: String]
    }

    struct Server: Codable, Sendable {
        let available: Bool
        let origin: String?
        let authentication: String?
        let tools: [String: Tool]
    }

    let id: UUID
    let scope: MCPIntegrityScope
    let time: Date
    let servers: [String: Server]

    var canApprove: Bool { servers.values.allSatisfy(\.available) }

    init(scope: MCPIntegrityScope, records: [JSONObject]) throws {
        var servers: [String: Server] = [:]
        for record in records {
            guard let name = record.string("name"), !name.isEmpty, servers[name] == nil else {
                throw MCPIntegrityError.invalidResponse
            }
            try SourceEvidence.checkShareable(name)
            let origin = record.string("httpOrigin").map { SourceEvidence.hash(Data($0.utf8)) }
            let authentication = record.string("authStatus").flatMap {
                ["unknown", "unsupported", "notLoggedIn", "bearerToken", "oAuth"].contains($0) ? $0 : nil
            }
            var tools: [String: Tool] = [:]
            var available = record.string("toolsError") == nil
            if let entries = record.object("tools") {
                for (key, value) in entries {
                    guard let definition = value as? JSONObject, definition.string("name") != nil,
                          definition["inputSchema"] != nil else {
                        available = false
                        continue
                    }
                    try SourceEvidence.checkShareable(key)
                    let fields = try definition.mapValues { value in
                        try Self.digest(value)
                    }
                    tools[key] = Tool(digest: try Self.digest(definition), fields: fields)
                }
            } else {
                available = false
            }
            servers[name] = Server(available: available, origin: origin, authentication: authentication, tools: tools)
        }
        id = UUID()
        self.scope = scope
        time = .now
        self.servers = servers
    }

    private static func digest(_ value: Any) throws -> String {
        SourceEvidence.hash(try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed]))
    }
}

struct MCPIntegrityDifference: Identifiable {
    enum Status: String {
        case new, removed, modified, unavailable, unchanged

        var title: String {
            switch self {
            case .new: "New"
            case .removed: "Removed"
            case .modified: "Changed"
            case .unavailable: "Unavailable"
            case .unchanged: "Matches baseline"
            }
        }
    }

    struct ID: Hashable {
        let server: String
        let tool: String?
    }
    let id: ID
    let status: Status
    var fields: [String] = []
    var digest: String?

    static func compare(_ current: MCPIntegritySnapshot, baseline: MCPIntegritySnapshot?) -> [Self] {
        let trusted = baseline.flatMap { $0.scope == current.scope ? $0 : nil }
        let oldServers = trusted?.servers ?? [:]
        var result: [Self] = []
        for name in Set(oldServers.keys).union(current.servers.keys).sorted() {
            let serverID = ID(server: name, tool: nil)
            let old = oldServers[name]
            guard let entry = current.servers[name] else {
                result.append(Self(id: serverID, status: .removed))
                continue
            }
            guard entry.available else {
                result.append(Self(id: serverID, status: .unavailable))
                continue
            }
            if let old {
                var changes: [String] = []
                if old.origin != entry.origin { changes.append("HTTP origin") }
                if old.authentication != entry.authentication { changes.append("Authentication") }
                if !changes.isEmpty { result.append(Self(id: serverID, status: .modified, fields: changes)) }
            } else {
                result.append(Self(id: serverID, status: .new))
            }
            let earlier = old?.tools ?? [:]
            for tool in Set(earlier.keys).union(entry.tools.keys).sorted() {
                let id = ID(server: name, tool: tool)
                guard let definition = entry.tools[tool] else {
                    result.append(Self(id: id, status: .removed))
                    continue
                }
                guard let previous = earlier[tool] else {
                    result.append(Self(id: id, status: .new, digest: definition.digest))
                    continue
                }
                let changed = Set(previous.fields.keys).union(definition.fields.keys)
                    .filter { previous.fields[$0] != definition.fields[$0] }.sorted()
                let status: Status = previous.digest == definition.digest ? .unchanged : .modified
                result.append(Self(id: id, status: status, fields: changed, digest: definition.digest))
            }
            if entry.tools.isEmpty && earlier.isEmpty, old != nil, !result.contains(where: { $0.id == serverID }) {
                result.append(Self(id: serverID, status: .unchanged))
            }
        }
        return result
    }
}

enum MCPIntegrityError: LocalizedError {
    case invalidResponse, incomplete, connectionChanged

    var errorDescription: String? {
        switch self {
        case .invalidResponse: "Codex returned an invalid MCP inventory."
        case .incomplete: "Check a complete tool inventory before approving a baseline."
        case .connectionChanged: "The Codex connection changed during discovery. Check again."
        }
    }
}
