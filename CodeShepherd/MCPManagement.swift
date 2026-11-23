import Foundation

struct ConfiguredMCPServer: Identifiable, Equatable {
    let id: String
    let transport: String
    let enabled: Bool

    init(name: String, settings: JSONObject) {
        id = name
        transport = settings.string("url") != nil ? "Streamable HTTP" :
            settings.string("command") != nil ? "Local executable" : "Unreported transport"
        enabled = settings["enabled"] as? Bool ?? true
    }
}

struct MCPConnectionCheck {
    let status: String
    let authentication: String
    let toolCount: Int?

    init(_ result: JSONObject) {
        let auth = result.string("authStatus")
        switch auth {
        case "unsupported": authentication = "Authentication unavailable"
        case "notLoggedIn": authentication = "Sign-in required"
        case "bearerToken": authentication = "Bearer token"
        case "oAuth": authentication = "OAuth"
        default: authentication = "Authentication unreported"
        }
        if auth == "notLoggedIn" || result.string("runtimeStatus") == "authenticationRequired" {
            status = "Authentication required"
            toolCount = nil
        } else if result.string("toolsError") != nil {
            status = "Tool discovery failed"
            toolCount = nil
        } else if result.object("serverCapabilities") == nil || result.string("runtimeStatus") == "failed" {
            status = "Initialization unconfirmed"
            toolCount = nil
        } else {
            status = "Connected"
            toolCount = result.object("tools")?.count
        }
    }
}

struct MCPRegistration: Equatable {
    enum Transport: String, CaseIterable {
        case http = "Streamable HTTP"
        case stdio = "Local executable"
    }
    let name: String
    let transport: Transport
    let destination: String
    let arguments: [String]
    let bearerVariable: String?
    let enabled: Bool

    init(name: String, transport: Transport, destination: String, arguments: String,
         bearerVariable: String, enabled: Bool) throws {
        guard name.range(of: #"\A[a-zA-Z0-9_-]+\z"#, options: .regularExpression) != nil else {
            throw MCPManagementError.invalidName
        }
        try SourceEvidence.checkShareable(name)
        try SourceEvidence.checkShareable(destination)
        try SourceEvidence.checkShareable(arguments)
        let variable = bearerVariable.trimmingCharacters(in: .whitespacesAndNewlines)
        if transport == .http {
            guard let url = TracePropagationProbe.endpoint(destination), let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  components.query == nil, components.fragment == nil else { throw MCPManagementError.invalidDestination }
            if !variable.isEmpty, variable.range(of: #"\A[a-zA-Z_][a-zA-Z0-9_]*\z"#, options: .regularExpression) == nil {
                throw MCPManagementError.invalidVariable
            }
            self.destination = url.absoluteString
            self.arguments = []
            self.bearerVariable = variable.isEmpty ? nil : variable
        } else {
            guard destination.hasPrefix("/"), !destination.contains(where: \.isNewline),
                  !destination.utf8.contains(0), !arguments.utf8.contains(0) else { throw MCPManagementError.invalidDestination }
            self.destination = destination
            self.arguments = arguments.isEmpty ? [] : arguments.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .map(String.init)
            self.bearerVariable = nil
        }
        self.name = name
        self.transport = transport
        self.enabled = enabled
    }

    var settings: JSONObject {
        var result: JSONObject = ["enabled": enabled]
        switch transport {
        case .http:
            result["url"] = destination
            if let bearerVariable { result["bearer_token_env_var"] = bearerVariable }
        case .stdio:
            result["command"] = destination
            result["args"] = arguments
        }
        return result
    }

    func matches(_ settings: JSONObject?) -> Bool {
        guard let settings, (settings["enabled"] as? Bool ?? true) == enabled else { return false }
        switch transport {
        case .http: return settings.string("url") == destination && settings.string("bearer_token_env_var") == bearerVariable
        case .stdio: return settings.string("command") == destination && (settings["args"] as? [String] ?? []) == arguments
        }
    }
}

struct MCPRegistrationReview: Identifiable {
    let id = UUID()
    let registration: MCPRegistration
    let connection: UUID
    let version: String
    let file: String
}

enum MCPManagementError: LocalizedError {
    case invalidName, invalidDestination, invalidVariable, invalidResponse, alreadyConfigured, noWritableVersion
    case changed, readFailed, testFailed, saveUnconfirmed, savedButNotEffective, reloadUnconfirmed

    var errorDescription: String? {
        switch self {
        case .invalidName: "Use letters, numbers, hyphens, or underscores for the server name."
        case .invalidDestination: "Enter an HTTPS endpoint, a loopback HTTP endpoint, or an absolute executable path for the selected transport."
        case .invalidVariable: "Enter the name of an environment variable."
        case .invalidResponse: "Codex returned an incomplete MCP inventory."
        case .alreadyConfigured: "A server with this name is already configured."
        case .noWritableVersion: "Codex did not report a version for its user configuration."
        case .changed: "The Codex connection or configuration changed. Review the registration again."
        case .readFailed: "Codex could not read the MCP configuration."
        case .testFailed: "Codex could not complete the connection test."
        case .saveUnconfirmed: "Codex did not confirm the save. Refresh the inventory before trying again."
        case .savedButNotEffective: "Codex reported a write. The effective configuration differs from the reviewed change."
        case .reloadUnconfirmed: "Codex saved the registration. It did not confirm reloading MCP."
        }
    }
}
