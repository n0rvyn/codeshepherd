import Foundation

@MainActor
final class ClaudeCode {
    static let prefix = "claude:"
    static func contains(_ id: String) -> Bool { id.hasPrefix(prefix) }
    static func providerID(_ id: String) -> String { String(id.dropFirst(prefix.count)) }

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
