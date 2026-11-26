import Foundation
import Security

@MainActor
final class ClaudeCode {
    nonisolated static let prefix = "claude:"
    nonisolated static func contains(_ id: String) -> Bool { id.hasPrefix(prefix) }
    nonisolated static func providerID(_ id: String) -> String { String(id.dropFirst(prefix.count)) }

    var onEvent: ((JSONObject) -> Void)?
    var onDisconnect: (() -> Void)?
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var generation = UUID()
    private var bytes = Data()
    private var pending: [String: CheckedContinuation<Any, Error>] = [:]

    private static func executable(_ name: String, override: String) -> String? {
        let env = ProcessInfo.processInfo.environment
        let directories = (env["PATH"] ?? "").split(separator: ":").map(String.init) + [
            "/opt/homebrew/bin", "/usr/local/bin", FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/bin").path
        ]
        let candidates = env[override].map { [$0] } ?? directories.map { $0 + "/" + name }
        return candidates.first(where: FileManager.default.isExecutableFile(atPath:))
    }

    private static var bridgeURL: URL? {
        let url = ProcessInfo.processInfo.environment["AGENTTRACTER_CLAUDE_BRIDGE"].map { URL(filePath: $0) }
            ?? Bundle.main.resourceURL?.appending(path: "ClaudeCode/bridge.mjs")
        return url.flatMap { FileManager.default.isReadableFile(atPath: $0.path) ? $0 : nil }
    }

    static var available: Bool { bridgeURL != nil && executable("claude", override: "AGENTTRACTER_CLAUDE") != nil }

    private func launch() throws {
        guard process == nil else { return }
        guard let bridge = Self.bridgeURL,
              let node = Self.executable("node", override: "AGENTTRACTER_CLAUDE_NODE"),
              let claude = Self.executable("claude", override: "AGENTTRACTER_CLAUDE") else {
            throw RPCError.launch("Claude Code needs its installed CLI, Node.js and the CodeShepherd Claude Code bridge.")
        }
        let process = Process()
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        process.executableURL = URL(filePath: node)
        process.arguments = [bridge.path, claude]
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        let generation = generation
        outputPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == generation else { return }
                if data.isEmpty { self.close(); self.onDisconnect?() }
                else { self.receive(data) }
            }
        }
        do { try process.run() }
        catch {
            outputPipe.fileHandleForReading.readabilityHandler = nil
            throw error
        }
        self.process = process
        input = inputPipe.fileHandleForWriting
        output = outputPipe.fileHandleForReading
    }

    func call(_ method: String, _ params: JSONObject = [:]) async throws -> Any {
        try launch()
        let id = UUID().uuidString
        let message = try JSONSerialization.data(withJSONObject: ["id": id, "method": method, "params": params])
        return try await withCheckedThrowingContinuation { continuation in
            guard let input else { continuation.resume(throwing: RPCError.launch("Claude Code bridge disconnected.")); return }
            pending[id] = continuation
            do { try input.write(contentsOf: message + Data([10])) }
            catch { pending.removeValue(forKey: id)?.resume(throwing: error) }
        }
    }

    func close() {
        generation = UUID()
        output?.readabilityHandler = nil
        try? input?.close()
        input = nil
        output = nil
        process = nil
        bytes.removeAll()
        let abandoned = pending
        pending.removeAll()
        for continuation in abandoned.values { continuation.resume(throwing: RPCError.launch("Claude Code bridge disconnected.")) }
    }

    private func receive(_ data: Data) {
        bytes.append(data)
        while let end = bytes.firstIndex(of: 10) {
            let line = bytes[..<end]
            bytes.removeSubrange(...end)
            guard let message = (try? JSONSerialization.jsonObject(with: line)) as? JSONObject else { continue }
            if message["event"] != nil { onEvent?(message); continue }
            guard let id = message.string("id"), let continuation = pending.removeValue(forKey: id) else { continue }
            if let detail = message.string("error") { continuation.resume(throwing: RPCError.rejected(detail)) }
            else { continuation.resume(returning: message["result"] ?? NSNull()) }
        }
    }
}

struct ClaudeConnection: Codable, Equatable {
    enum Authentication: String, Codable, CaseIterable {
        case bearer = "Bearer token"
        case apiKey = "API key"

        var environmentKey: String {
            switch self {
            case .bearer: "ANTHROPIC_AUTH_TOKEN"
            case .apiKey: "ANTHROPIC_API_KEY"
            }
        }
    }

    var usesGateway = true
    var baseURL = ""
    var authentication: Authentication = .bearer
    var credential = ""
    var customHeaders = ""
    var gatewayHints = ""

    func validated() throws -> Self {
        guard usesGateway else { return self }
        var value = self
        value.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        value.credential = credential.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let endpoint = URLComponents(string: value.baseURL),
              ["http", "https"].contains(endpoint.scheme?.lowercased() ?? ""),
              let host = endpoint.host, !host.isEmpty, endpoint.user == nil, endpoint.password == nil,
              endpoint.query == nil, endpoint.fragment == nil, endpoint.url != nil else {
            throw RPCError.rejected("Enter an HTTP or HTTPS Base URL without embedded credentials.")
        }
        guard !value.credential.isEmpty, !value.credential.contains(where: \.isWhitespace) else {
            throw RPCError.rejected("Enter a credential without spaces or line breaks.")
        }
        return value
    }

    var environment: [String: String]? {
        guard usesGateway else { return nil }
        var result = ["ANTHROPIC_BASE_URL": baseURL]
        result[authentication.environmentKey] = credential
        if !customHeaders.isEmpty { result["ANTHROPIC_CUSTOM_HEADERS"] = customHeaders }
        if !gatewayHints.isEmpty { result["CLAUDE_CODE_GATEWAY_HINT_HEADERS"] = gatewayHints }
        return result
    }
}

enum ClaudeConnectionStore {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.norvyn.CodeShepherd.claude-connection",
        kSecAttrAccount as String: "gateway"
    ]

    static func read() throws -> ClaudeConnection? {
        var match = query
        match[kSecReturnData as String] = true
        var stored: CFTypeRef?
        let status = SecItemCopyMatching(match as CFDictionary, &stored)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = stored as? Data else { throw RPCError.rejected("Couldn’t read the Claude Code connection.") }
        return try JSONDecoder().decode(ClaudeConnection.self, from: data).validated()
    }

    static func save(_ connection: ClaudeConnection?) throws {
        guard let connection else {
            let status = SecItemDelete(query as CFDictionary)
            if status != errSecItemNotFound { try check(status) }
            return
        }
        let attributes = [kSecValueData as String: try JSONEncoder().encode(connection.validated())]
        let updated = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updated == errSecItemNotFound {
            let inserted = SecItemAdd(query.merging(attributes) { _, value in value } as CFDictionary, nil)
            if inserted == errSecDuplicateItem {
                try check(SecItemUpdate(query as CFDictionary, attributes as CFDictionary))
            } else {
                try check(inserted)
            }
        } else {
            try check(updated)
        }
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw RPCError.rejected((SecCopyErrorMessageString(status, nil) as String?) ?? "Couldn’t use Keychain.")
        }
    }
}
