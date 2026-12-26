import CryptoKit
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

    static var subscriptionExecutable: String? { executable("claude", override: "AGENTTRACTER_CLAUDE") }
    static var available: Bool { bridgeURL != nil && subscriptionExecutable != nil }

    private func launch() throws {
        guard process == nil else { return }
        guard let bridge = Self.bridgeURL,
              let node = Self.executable("node", override: "AGENTTRACTER_CLAUDE_NODE"),
              let claude = Self.subscriptionExecutable else {
            throw RPCError.launch("Claude Code needs its installed CLI, Node.js and the CodeShepherd Claude Code bridge.")
        }
        let process = Process()
        let inputPipe = Pipe()
        let writer = try inputPipe.subprocessWriter()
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
                if data.isEmpty { self.disconnectBridge() }
                else { self.receive(data) }
            }
        }
        do { try process.run() }
        catch {
            outputPipe.fileHandleForReading.readabilityHandler = nil
            throw error
        }
        self.process = process
        input = writer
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
            catch { disconnectBridge() }
        }
    }

    private func disconnectBridge() {
        let disconnected = process
        close()
        if let disconnected, disconnected.isRunning {
            disconnected.terminate()
        }
        onDisconnect?()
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
        for continuation in abandoned.values {
            continuation.resume(throwing: RPCError.launch(
                "Claude Code bridge disconnected. Check Node.js and Claude Code in Settings → Runtime."))
        }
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

struct ClaudeConnection: Codable, Equatable, Sendable {
    enum Authentication: String, Codable, CaseIterable, Sendable {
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

struct ClaudeRuntime: Codable, Equatable, Identifiable, Sendable {
    static let subscriptionID = "subscription"
    static let legacyGatewayID = "gateway"

    let id: String
    var name: String
    var connection: ClaudeConnection?
    var models: [String] = []
    var defaultModel: String?

    static let subscription = Self(id: subscriptionID, name: "Subscription", connection: nil)

    var title: String { "CC · " + name }
    var environment: [String: String] { connection?.environment ?? [:] }

    var endpointFingerprint: String? {
        connection.map { SHA256.hash(data: Data($0.baseURL.utf8)).map { String(format: "%02x", $0) }.joined() }
    }

    func validated() throws -> Self {
        var runtime = self
        runtime.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !runtime.name.isEmpty, let connection, connection.usesGateway else {
            throw RPCError.rejected("Enter a name for the gateway.")
        }
        runtime.connection = try connection.validated()
        guard models.allSatisfy({ !$0.isEmpty && !$0.contains(where: \.isWhitespace) }),
              Set(models).count == models.count, defaultModel.map(models.contains) ?? true else {
            throw RPCError.rejected("Enter distinct model IDs and choose a default from that list.")
        }
        return runtime
    }
}

struct ClaudeRuntimeCatalog: Codable, Equatable, Sendable {
    var gateways: [ClaudeRuntime]
    let legacyGatewayFingerprint: String?

    init(legacy: ClaudeConnection?) {
        if let legacy {
            var connection = legacy
            connection.usesGateway = true
            if let connection = try? connection.validated() {
                let gateway = ClaudeRuntime(id: ClaudeRuntime.legacyGatewayID, name: "Custom gateway", connection: connection)
                gateways = [gateway]
                legacyGatewayFingerprint = legacy.usesGateway ? gateway.endpointFingerprint : nil
                return
            }
        }
        gateways = []
        legacyGatewayFingerprint = nil
    }

    var runtimes: [ClaudeRuntime] { [.subscription] + gateways }

    func runtime(_ id: String, expectedEndpoint: String? = nil) throws -> ClaudeRuntime {
        guard let runtime = runtimes.first(where: { $0.id == id }) else {
            throw RPCError.rejected("This Claude Code runtime is unavailable. Open Settings → Runtime to check its setup.")
        }
        if let expectedEndpoint, runtime.endpointFingerprint != expectedEndpoint {
            throw RPCError.rejected("This session’s gateway Base URL changed. Restore the original URL or start a new session.")
        }
        return runtime
    }

    func legacyRuntime() throws -> ClaudeRuntime? {
        guard let legacyGatewayFingerprint else { return nil }
        return try runtime(ClaudeRuntime.legacyGatewayID, expectedEndpoint: legacyGatewayFingerprint)
    }

    mutating func save(_ runtime: ClaudeRuntime) throws {
        let updated = try runtime.validated()
        guard updated.id != ClaudeRuntime.subscriptionID,
              !runtimes.contains(where: { $0.id != updated.id && $0.name.caseInsensitiveCompare(updated.name) == .orderedSame })
        else { throw RPCError.rejected("Choose a unique name for the gateway.") }
        if let index = gateways.firstIndex(where: { $0.id == updated.id }) {
            gateways[index] = updated
        } else {
            gateways.append(updated)
        }
    }
}

enum ClaudeRuntimeStore {
    private static let queue = DispatchQueue(label: "com.norvyn.CodeShepherd.claude-keychain", qos: .userInitiated)

    private static func perform<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: work)) }
        }
    }

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.norvyn.CodeShepherd.claude-connection",
         kSecAttrAccount as String: account]
    }

    static func read() async throws -> ClaudeRuntimeCatalog {
        try await perform { try readCatalog() }
    }

    private static func readCatalog() throws -> ClaudeRuntimeCatalog {
        if let data = try readData("runtimes") {
            return try JSONDecoder().decode(ClaudeRuntimeCatalog.self, from: data)
        }
        let legacy = try readData("gateway").map { try JSONDecoder().decode(ClaudeConnection.self, from: $0).validated() }
        return ClaudeRuntimeCatalog(legacy: legacy)
    }

    static func resolve(_ id: String?, expectedEndpoint: String? = nil) async throws -> ClaudeRuntime? {
        if id == ClaudeRuntime.subscriptionID { return .subscription }
        let catalog = try await read()
        if let id { return try catalog.runtime(id, expectedEndpoint: expectedEndpoint) }
        return try catalog.legacyRuntime()
    }

    static func save(_ runtime: ClaudeRuntime) async throws -> ClaudeRuntimeCatalog {
        try await perform {
            var catalog = try readCatalog()
            try catalog.save(runtime)
            let query = query("runtimes")
            let attributes = [kSecValueData as String: try JSONEncoder().encode(catalog)]
            let updated = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if updated == errSecItemNotFound {
                let inserted = SecItemAdd(query.merging(attributes) { _, value in value } as CFDictionary, nil)
                try check(inserted)
            } else {
                try check(updated)
            }
            return catalog
        }
    }

    private static func readData(_ account: String) throws -> Data? {
        var match = query(account)
        match[kSecReturnData as String] = true
        var stored: CFTypeRef?
        let status = SecItemCopyMatching(match as CFDictionary, &stored)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = stored as? Data else { throw RPCError.rejected("Couldn’t read Claude Code runtimes.") }
        return data
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw RPCError.rejected((SecCopyErrorMessageString(status, nil) as String?) ?? "Couldn’t use Keychain.")
        }
    }
}
