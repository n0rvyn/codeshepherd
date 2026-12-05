import Darwin
import Foundation

typealias JSONObject = [String: Any]

extension Pipe {
    func subprocessWriter() throws -> FileHandle {
        let writer = fileHandleForWriting
        if fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == -1 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return writer
    }
}

enum RPCError: LocalizedError {
    case offline, timedOut(String), rejected(String), launch(String)

    var errorDescription: String? {
        switch self {
        case .offline: return "Codex is disconnected."
        case .timedOut(let method): return "Codex did not reply to \(method)."
        case .rejected(let message), .launch(let message): return message
        }
    }
}

@MainActor
final class RPC {
    enum Mode: String, CaseIterable, Identifiable {
        case existing = "Existing Codex server"
        case managed = "CodeShepherd server"
        var id: String { rawValue }
    }

    struct ManagedLaunch {
        let executable: URL
        let arguments: [String]
        let environment: [String: String]
        let directory: URL
    }

    var onMessage: ((JSONObject) -> Void)?
    var onDisconnect: ((String) -> Void)?
    var onRequest: ((String, JSONObject) -> Void)?

    private var process: Process?
    private(set) var managedProcessIdentity: ManagedProcessIdentity?
    private var socket: UnixWebSocket?
    private var input: FileHandle?
    private var output: FileHandle?
    private var diagnostics: FileHandle?
    private var buffer = Data()
    private var diagnostic = ""
    private var nextID = 0
    private var pending: [Int: CheckedContinuation<JSONObject, Error>] = [:]
    private var generation = UUID()

    static var executable: String {
        if let configured = ProcessInfo.processInfo.environment["AGENTTRACTER_CODEX"], !configured.isEmpty {
            return configured
        }
        let candidates = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map { String($0) + "/codex" } + [
                "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
                FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/bin/codex").path
            ]
        return candidates.first(where: FileManager.default.isExecutableFile(atPath:)) ?? "/usr/local/bin/codex"
    }

    static func existingSocketPath(override: String?) -> String {
        if let override { return override }
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex")
        return home.appending(path: "app-server-control/app-server-control.sock").path
    }

    func connect(mode: Mode, executable: String, telemetry: TelemetryReceiver.Endpoint?, socketPath: String? = nil,
                 isolatedLaunch: ManagedLaunch? = nil) async throws -> JSONObject {
        close()
        if mode == .existing {
            let path = Self.existingSocketPath(override: socketPath)
            let current = generation
            let transport = try UnixWebSocket(path: path, onText: { [weak self] in self?.decode($0) }, onError: { [weak self] detail in
                guard let self, self.generation == current else { return }
                self.close()
                self.onDisconnect?(detail)
            })
            socket = transport
            transport.start()
            do {
                return try await initialize()
            } catch {
                if generation == current { close() }
                throw error
            }
        }
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw RPCError.launch("Codex executable is unavailable at \(executable). Set its path in Settings → Runtime.")
        }

        let child = Process()
        let stdin = Pipe()
        let writer = try stdin.subprocessWriter()
        let stdout = Pipe()
        let stderr = Pipe()
        child.executableURL = URL(fileURLWithPath: executable)
        var arguments = ["app-server", "--listen", "stdio://"]
        if let telemetry {
            arguments += telemetry.codexArguments
            var environment = ProcessInfo.processInfo.environment
            let attributes = environment["OTEL_RESOURCE_ATTRIBUTES"] ?? ""
            let hasIdentity = attributes.split(separator: ",").contains { attribute in
                attribute.split(separator: "=", maxSplits: 1).first?
                    .trimmingCharacters(in: .whitespaces) == "service.instance.id"
            }
            if !hasIdentity {
                let identity = "service.instance.id=" + UUID().uuidString
                environment["OTEL_RESOURCE_ATTRIBUTES"] = attributes.isEmpty ? identity : attributes + "," + identity
                child.environment = environment
            }
        }
        if let isolatedLaunch {
            child.executableURL = isolatedLaunch.executable
            child.currentDirectoryURL = isolatedLaunch.directory
            child.environment = isolatedLaunch.environment
            arguments = isolatedLaunch.arguments
        }
        child.arguments = arguments
        child.standardInput = stdin
        child.standardOutput = stdout
        child.standardError = stderr
        process = child
        input = writer
        output = stdout.fileHandleForReading
        diagnostics = stderr.fileHandleForReading

        let current = generation
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == current else { return }
                self.receive(data)
            }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == current, !data.isEmpty else { return }
                self.diagnostic += String(decoding: data, as: UTF8.self)
            }
        }
        child.terminationHandler = { [weak self] child in
            let status = child.terminationStatus
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == current else { return }
                let detail = self.diagnostic.trimmingCharacters(in: .whitespacesAndNewlines)
                self.close()
                self.onDisconnect?(detail.isEmpty ? "Codex connection exited (\(status))." : detail)
            }
        }
        do {
            try child.run()
            managedProcessIdentity = ManagedProcessUsage.ownedRoot(pid: child.processIdentifier)
            return try await initialize()
        } catch {
            if generation == current { close() }
            throw error
        }
    }

    private func initialize() async throws -> JSONObject {
        let result = try await request("initialize", [
            "clientInfo": ["name": "agenttracter", "title": "CodeShepherd", "version": "0.1.0"],
            "capabilities": ["experimentalApi": true, "requiredHumanApproval": true]
        ], timeout: .seconds(10))
        try send(["method": "initialized"])
        return result
    }

    func close() {
        generation = UUID()
        managedProcessIdentity = nil
        socket?.close()
        socket = nil
        output?.readabilityHandler = nil
        diagnostics?.readabilityHandler = nil
        try? input?.close()
        input = nil
        output = nil
        diagnostics = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        buffer.removeAll()
        diagnostic = ""
        let abandoned = pending.values
        pending.removeAll()
        for call in abandoned { call.resume(throwing: RPCError.offline) }
    }

    func request(_ method: String, _ params: JSONObject = [:], timeout: Duration = .seconds(30)) async throws -> JSONObject {
        onRequest?(method, params)
        nextID += 1
        let id = nextID
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            do {
                try send(["id": id, "method": method, "params": params])
            } catch {
                pending.removeValue(forKey: id)?.resume(throwing: error)
                return
            }
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                self?.pending.removeValue(forKey: id)?.resume(throwing: RPCError.timedOut(method))
            }
        }
    }

    func reply(id: Any, result: JSONObject) throws {
        try send(["id": id, "result": result])
    }

    func reject(id: Any, message: String) {
        try? send(["id": id, "error": ["code": -32601, "message": message]])
    }

    private func send(_ value: JSONObject) throws {
        var data = try JSONSerialization.data(withJSONObject: value)
        if let socket { try socket.send(data); return }
        guard let input else { throw RPCError.offline }
        data.append(10)
        do {
            try input.write(contentsOf: data)
        } catch {
            let detail = "Codex connection closed while sending a request. " + error.localizedDescription
            close()
            onDisconnect?(detail)
            throw RPCError.launch(detail)
        }
    }

    private func receive(_ data: Data) {
        buffer.append(data)
        while let lineEnd = buffer.firstIndex(of: 10) {
            let line = Data(buffer[..<lineEnd])
            buffer.removeSubrange(...lineEnd)
            decode(line)
        }
    }

    private func decode(_ line: Data) {
        guard let message = (try? JSONSerialization.jsonObject(with: line)) as? JSONObject else { return }
        if message["method"] == nil,
           let id = message["id"] as? Int,
           let continuation = pending.removeValue(forKey: id) {
            if let error = message.object("error") {
                continuation.resume(throwing: RPCError.rejected(error.string("message") ?? "Codex rejected the request."))
            } else {
                continuation.resume(returning: message.object("result") ?? [:])
            }
        } else {
            onMessage?(message)
        }
    }
}

extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String? { self[key] as? String }
    func object(_ key: String) -> JSONObject? { self[key] as? JSONObject }
    func objects(_ key: String) -> [JSONObject] { self[key] as? [JSONObject] ?? [] }
    func number(_ key: String) -> Double? {
        (self[key] as? NSNumber)?.doubleValue ?? (self[key] as? String).flatMap(Double.init)
    }

    var formattedJSON: String {
        guard let data = try? JSONSerialization.data(withJSONObject: self, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

func dateFromMilliseconds(_ value: Double?) -> Date? {
    value.map { Date(timeIntervalSince1970: $0 / 1000) }
}
