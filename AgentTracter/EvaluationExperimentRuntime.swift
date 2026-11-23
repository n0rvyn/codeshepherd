import Darwin
import Foundation

@MainActor
struct EvaluationExperimentRuntime {
    typealias Experiment = EvaluationExperiment
    typealias Attempt = Experiment.Attempt

    static func executable(for runtime: Experiment.Runtime) -> URL {
        if runtime == .codex { return URL(fileURLWithPath: RPC.executable) }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            home.appending(path: ".local/bin/claude"),
            URL(fileURLWithPath: "/usr/local/bin/claude"),
            URL(fileURLWithPath: "/opt/homebrew/bin/claude")
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) } ?? candidates[0]
    }

    nonisolated static func workDirectory(for id: UUID) -> URL {
        let temporary = FileManager.default.temporaryDirectory
        let canonical = experimentCanonicalPath(temporary.path) ?? temporary.path
        return URL(fileURLWithPath: canonical, isDirectory: true)
            .appending(path: "AgentTracter-Experiments", directoryHint: .isDirectory)
            .appending(path: id.uuidString, directoryHint: .isDirectory)
            .appending(path: "workspace", directoryHint: .isDirectory)
    }

    static func environment(for id: UUID, runtime: Experiment.Runtime, model: String, provider: String,
                            fixture: [Experiment.FixtureFile]) async throws -> Experiment.Environment {
        let endpoint = try ExperimentEndpoint(provider)
        let version = try await version(of: executable(for: runtime))
        return .init(runtime: runtime, runtimeVersion: version, model: model, provider: endpoint.url.absoluteString,
                     workDirectory: workDirectory(for: id).path, permission: runtime == .codex ? "read-only" : "dontAsk",
                     fixtureDigest: Experiment.fixtureDigest(fixture))
    }

    static func run(_ experiment: Experiment, example: EvaluationDataset.Example, arm: Attempt.Arm, id: UUID) async -> Attempt {
        let began = ContinuousClock.now
        let revision = arm == .candidate ? experiment.candidate : experiment.baseline
        var evidence = ExperimentWireEvidence(experiment: experiment, example: example)
        var failure: String?
        do {
            try Task.checkCancellation()
            try experiment.validate()
            let executable = executable(for: experiment.environment.runtime)
            guard try await version(of: executable) == experiment.environment.runtimeVersion else {
                throw RuntimeError.configuration("The installed runtime changed after confirmation.")
            }
            let stage = try Stage(experiment: experiment, revision: revision, executable: executable)
            defer { stage.cleanUp() }
            switch experiment.environment.runtime {
            case .codex:
                try await runCodex(stage, revision: revision, evidence: &evidence)
            case .claude:
                try await runClaude(stage, revision: revision, evidence: &evidence)
            }
            try stage.verifySnapshot(experiment: experiment, revision: revision)
        } catch {
            evidence.completed = false
            failure = EvaluationPrivacy.redact(error.localizedDescription)
        }
        return .init(id: id, example: example.id, arm: arm, effectiveEnvironment: evidence.effectiveEnvironment,
                     revisionDigest: revision.digest, inputDigest: EvaluationPrivacy.digest(example.input),
                     session: evidence.session, completed: evidence.completed, observations: evidence.observations,
                     failure: failure, duration: duration(since: began), estimatedUSD: evidence.estimatedUSD,
                     effectiveConfigurationDigest: evidence.effectiveConfigurationDigest)
    }

    private static func duration(since start: ContinuousClock.Instant) -> Double {
        let interval = (ContinuousClock.now - start).components
        return Double(interval.seconds) + Double(interval.attoseconds) / 1e18
    }

    private static func runCodex(_ stage: Stage, revision: Experiment.Revision, evidence: inout ExperimentWireEvidence) async throws {
        let experiment = evidence.experiment
        let wire = RPC()
        let buffer = CodexExperimentEvents()
        wire.onDisconnect = { buffer.disconnect($0) }
        wire.onMessage = { [weak wire] message in
            buffer.receive(message)
            if let method = message.string("method"), let request = message["id"], method != "serverRequest/resolved" {
                wire?.reject(id: request, message: "Interactive approval is disabled in this experiment.")
            }
        }
        defer { wire.close() }
        let handshake: JSONObject
        do {
            handshake = try await wire.connect(mode: .managed, executable: stage.executable.path, telemetry: nil,
                isolatedLaunch: stage.launch(arguments: ["app-server", "--listen", "stdio://"]))
        } catch {
            if let reason = buffer.disconnection { throw RuntimeError.configuration(reason) }
            throw error
        }
        let configured = try await wire.request("config/read", ["cwd": stage.workspace.path, "includeLayers": true])
        var settings: JSONObject = [
            "cwd": stage.workspace.path, "approvalPolicy": "never", "sandbox": "read-only",
            "model": experiment.environment.model, "modelProvider": "experiment", "ephemeral": true
        ]
        if experiment.subject == .prompt, experiment.promptPlacement == .system {
            settings["baseInstructions"] = revision.text
        }
        let opened = try await wire.request("thread/start", settings)
        guard let session = opened.object("thread")?.string("id") else { throw RuntimeError.protocolEvidence }
        evidence.startCodex(handshake: handshake, config: configured, thread: opened)
        guard evidence.effectiveEnvironment != nil else {
            throw RuntimeError.configuration("Codex reported different experiment settings or instruction scope.")
        }
        if experiment.subject == .skill {
            let catalog = try await wire.request("skills/list", ["cwds": [stage.workspace.path], "forceReload": true])
            evidence.codexSkills(catalog, file: stage.artifact?.path)
        }
        if experiment.subject == .hook {
            let hooks = try await wire.request("hooks/list", ["threadId": session])
            evidence.codexHooks(hooks, file: stage.hookConfiguration.path)
        }
        let started = try await wire.request("turn/start", [
            "threadId": session, "input": [["type": "text", "text": experiment.runtimeInput(for: evidence.example, revision: revision)]]
        ])
        guard let turn = started.object("turn")?.string("id") else { throw RuntimeError.protocolEvidence }
        let messages = try await buffer.waitForTurn(session: session, turn: turn)
        evidence.codexTurn(messages, turn: turn, hookConfiguration: stage.hookConfiguration.path, skillFile: stage.artifact?.path)
    }

    private static func runClaude(_ stage: Stage, revision: Experiment.Revision, evidence: inout ExperimentWireEvidence) async throws {
        let subject = evidence.experiment.subject
        var arguments = [
            "-p", "--setting-sources", "project", "--strict-mcp-config", "--no-chrome",
            "--no-session-persistence", "--permission-mode", "dontAsk", "--output-format", "stream-json",
            "--verbose", "--include-hook-events", "--model", evidence.experiment.environment.model
        ]
        if FileManager.default.fileExists(atPath: stage.hookConfiguration.path) {
            arguments += ["--settings", stage.hookConfiguration.path]
        }
        switch subject {
        case .prompt:
            arguments += ["--tools", ""]
            if evidence.experiment.promptPlacement == .system {
                guard let artifact = stage.artifact else { throw RuntimeError.protocolEvidence }
                arguments += ["--system-prompt-file", artifact.path]
            }
        case .skill:
            arguments += ["--tools", "Skill,Read", "--allowedTools", "Skill,Read"]
        case .agents, .claude, .hook:
            arguments += ["--tools", stage.claudeTools]
            if !stage.claudeTools.isEmpty { arguments += ["--allowedTools", stage.claudeTools] }
        }
        arguments += ["--", evidence.experiment.runtimeInput(for: evidence.example, revision: revision)]
        let launch = stage.launch(arguments: arguments)
        let result = try await process(launch.executable, launch.arguments, environment: launch.environment,
                                       directory: launch.directory, output: stage.root.appending(path: "stream.jsonl"))
        let messages = jsonLines(result.data)
        evidence.claudeTurn(messages, processStatus: result.status)
        if (subject == .claude || subject == .agents), let artifact = stage.artifact,
           let data = try? Data(contentsOf: stage.instructionEvidence) {
            let parent = subject == .agents ? stage.workspace.appending(path: "CLAUDE.md").path : nil
            evidence.claudeInstructionLoads(jsonLines(data), file: artifact.path, importingFile: parent)
        }
        guard result.status == 0 || !messages.isEmpty else {
            let diagnostic = String(decoding: result.diagnostics, as: UTF8.self)
                .split(whereSeparator: \.isNewline).first.map(String.init)
            throw RuntimeError.configuration(diagnostic ?? "Claude Code exited before reporting session evidence (\(result.status)).")
        }
    }

    private static func jsonLines(_ data: Data) -> [JSONObject] {
        String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? JSONObject
        }
    }

    private static func version(of executable: URL) async throws -> String {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw RuntimeError.configuration("The runtime executable is unavailable at \(executable.path).")
        }
        let output = FileManager.default.temporaryDirectory.appending(path: "AgentTracter-Version-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: output) }
        let result = try await process(executable, ["--version"], environment: ["PATH": "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin"],
                                       directory: FileManager.default.temporaryDirectory, output: output)
        let version = String(decoding: result.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.status == 0, !version.isEmpty else { throw RuntimeError.protocolEvidence }
        return version
    }

    private static func process(_ executable: URL, _ arguments: [String], environment: [String: String],
                                directory: URL, output: URL) async throws -> (status: Int32, data: Data, diagnostics: Data) {
        let destination = FileManager.default
        guard destination.createFile(atPath: output.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw RuntimeError.protocolEvidence
        }
        let file = try FileHandle(forWritingTo: output)
        defer { try? file.close() }
        let diagnosticURL = output.appendingPathExtension("stderr")
        guard destination.createFile(atPath: diagnosticURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw RuntimeError.protocolEvidence
        }
        defer { try? destination.removeItem(at: diagnosticURL) }
        let diagnostics = try FileHandle(forWritingTo: diagnosticURL)
        defer { try? diagnostics.close() }
        let child = Process()
        child.executableURL = executable
        child.arguments = arguments
        child.environment = environment
        child.currentDirectoryURL = directory
        child.standardOutput = file
        child.standardError = diagnostics
        let timeout = Task {
            try await Task.sleep(for: .seconds(120))
            if child.isRunning { child.terminate() }
        }
        defer { timeout.cancel() }
        try Task.checkCancellation()
        try child.run()
        return try await withTaskCancellationHandler {
            await Task.detached { child.waitUntilExit() }.value
            try Task.checkCancellation()
            return (child.terminationStatus, try Data(contentsOf: output), try Data(contentsOf: diagnosticURL))
        } onCancel: {
            if child.isRunning { child.terminate() }
        }
    }

    struct Stage {
        let executable: URL
        let root: URL
        let workspace: URL
        let profile: URL
        let artifact: URL?
        let revisionFiles: [URL]
        let hookConfiguration: URL
        let instructionEvidence: URL
        let environment: [String: String]
        let claudeTools: String

        init(experiment: Experiment, revision: Experiment.Revision, executable: URL) throws {
            let workspace = EvaluationExperimentRuntime.workDirectory(for: experiment.id)
            guard workspace.path == experiment.environment.workDirectory else {
                throw RuntimeError.configuration("The selected isolated working directory is no longer available.")
            }
            let root = workspace.deletingLastPathComponent()
            let home = root.appending(path: "home", directoryHint: .isDirectory)
            let profile = root.appending(path: "isolation.sb")
            let binaryURL = executable.resolvingSymlinksInPath()
            let files = FileManager.default
            try files.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            guard mkdir(root.path, 0o700) == 0 else {
                throw RuntimeError.configuration("The experiment workspace is already reserved or cannot be created.")
            }
            var staged = false
            defer { if !staged { try? files.removeItem(at: root) } }
            try files.createDirectory(at: workspace, withIntermediateDirectories: false)
            try files.createDirectory(at: home, withIntermediateDirectories: false)
            let tmp = root.appending(path: "temp", directoryHint: .isDirectory)
            try files.createDirectory(at: tmp, withIntermediateDirectories: false)
            let endpoint = try ExperimentEndpoint(experiment.environment.provider)
            var env = [
                "HOME": home.path, "CFFIXED_USER_HOME": home.path, "TMPDIR": tmp.path,
                "PATH": "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin",
                "CODEX_HOME": home.appending(path: ".codex").path,
                "CLAUDE_CONFIG_DIR": home.appending(path: ".claude").path,
                "DISABLE_AUTOUPDATER": "1", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
                "OTEL_SDK_DISABLED": "true"
            ]
            if experiment.environment.runtime == .claude {
                env["CLAUDE_CODE_TMPDIR"] = tmp.path
                env["ANTHROPIC_BASE_URL"] = endpoint.url.absoluteString
                env["ANTHROPIC_API_KEY"] = "agenttracter-local-experiment"
            }
            let configFolder = experiment.environment.runtime == .codex ? home.appending(path: ".codex") : workspace.appending(path: ".claude")
            let hookConfiguration = experiment.environment.runtime == .codex
                ? configFolder.appending(path: "hooks.json") : root.appending(path: "experiment-settings.json")
            let instructionEvidence = root.appending(path: "instruction-events.jsonl")
            let artifactPath: String?
            switch experiment.subject {
            case .prompt:
                artifactPath = experiment.environment.runtime == .claude ? root.appending(path: "system-prompt.txt").path : nil
            case .agents, .claude:
                guard experiment.target == experiment.subject.rawValue else { throw EvaluationExperimentError.invalidDefinition }
                artifactPath = workspace.appending(path: experiment.target).path
            case .skill:
                guard Self.simpleName(experiment.target) else { throw EvaluationExperimentError.invalidDefinition }
                let prefix = experiment.environment.runtime == .codex ? ".agents" : ".claude"
                artifactPath = workspace.appending(path: "\(prefix)/skills/\(experiment.target)/SKILL.md").path
            case .hook:
                guard Self.simpleName(experiment.target), experiment.target.hasSuffix(".py") || experiment.target.hasSuffix(".sh")
                else { throw EvaluationExperimentError.invalidDefinition }
                artifactPath = workspace.appending(path: experiment.target).path
            }
            let artifact = artifactPath.map { URL(fileURLWithPath: $0) }
            for file in experiment.fixture { try Self.write(file.text, to: workspace.appending(path: file.path)) }
            if let artifact {
                guard !files.fileExists(atPath: artifact.path) else { throw EvaluationExperimentError.invalidDefinition }
                try Self.write(revision.text, to: artifact)
            }
            let assetBase = experiment.subject == .skill ? artifact?.deletingLastPathComponent() : workspace
            let revisionFiles = try revision.files.map { file -> URL in
                guard let assetBase else { throw EvaluationExperimentError.invalidDefinition }
                let destination = assetBase.appending(path: file.path)
                guard !files.fileExists(atPath: destination.path) else { throw EvaluationExperimentError.invalidDefinition }
                try Self.write(file.text, to: destination)
                return destination
            }
            var hooks: JSONObject = [:]
            let hookEvents = Set(experiment.expectations.values.compactMap { expectation -> String? in
                if case .hook(let event, _, _, _, _) = expectation { return event }
                return nil
            })
            if experiment.subject == .hook {
                guard hookEvents.count == 1, let event = hookEvents.first, let artifact, Self.simpleName(event) else {
                    throw EvaluationExperimentError.invalidDefinition
                }
                let shell = experiment.target.hasSuffix(".py") ? "/usr/bin/python3" : "/bin/sh"
                hooks[event] = [[ "hooks": [["type": "command", "command": shell + " " + Self.shellQuote(artifact.path)]] ]]
            } else if [.claude, .agents].contains(experiment.subject), experiment.environment.runtime == .claude {
                if experiment.subject == .agents {
                    try Self.write("@AGENTS.md", to: workspace.appending(path: "CLAUDE.md"))
                }
                let recorder = "/usr/bin/tee -a " + Self.shellQuote(instructionEvidence.path)
                hooks["InstructionsLoaded"] = [["hooks": [["type": "command", "command": recorder]]]]
            }
            let claudeTools = Self.tools(for: experiment)
            if experiment.environment.runtime == .codex {
                try Self.write("""
                    model = \(try Self.jsonString(experiment.environment.model))
                    model_provider = "experiment"
                    approval_policy = "never"
                    sandbox_mode = "read-only"
                    web_search = "disabled"
                    respect_system_proxy = false
                    [analytics]
                    enabled = false
                    [features]
                    apps = false
                    plugins = false
                    system_proxy_fallback = false
                    [agents]
                    enabled = false
                    [model_providers.experiment]
                    name = "AgentTracter Experiment"
                    base_url = \(try Self.jsonString(endpoint.url.absoluteString))
                    wire_api = "responses"
                    requires_openai_auth = false
                    request_max_retries = 0
                    stream_max_retries = 0
                    """, to: configFolder.appending(path: "config.toml"))
            }
            if !hooks.isEmpty {
                let data = try JSONSerialization.data(withJSONObject: ["hooks": hooks], options: [.sortedKeys])
                try Self.write(String(decoding: data, as: UTF8.self), to: hookConfiguration)
            }
            var current = root.deletingLastPathComponent()
            var ancestors: [String] = []
            while current.path != "/" {
                ancestors.append("(literal " + (try Self.jsonString(current.path)) + ")")
                current = current.deletingLastPathComponent()
            }
            let binary = binaryURL.path
            let fileHome = files.homeDirectoryForCurrentUser.path
            let fixedInputs = [artifact, hookConfiguration].compactMap { $0 } + revisionFiles +
                experiment.fixture.map { workspace.appending(path: $0.path) }
            let protectedPaths = try fixedInputs.map { "(literal " + (try Self.jsonString($0.path)) + ")" }
                .joined(separator: " ")
            let protectInputs = protectedPaths.isEmpty ? "" : "(deny file-write* " + protectedPaths + ")"
            try Self.write("""
                (version 1)
                (allow default)
                (deny network*)
                (allow network-outbound (remote ip "localhost:\(endpoint.port)"))
                (deny file-write*)
                (allow file-write* (subpath \(try Self.jsonString(root.path))) (literal "/dev/null"))
                \(protectInputs)
                (deny file-read* (subpath "/Users") (subpath "/Volumes")
                    (subpath "/private/tmp") (subpath "/private/var/folders") (subpath \(try Self.jsonString(fileHome))))
                (allow file-read* (subpath \(try Self.jsonString(root.path))) (literal \(try Self.jsonString(binary))))
                (allow file-read-metadata \(ancestors.joined(separator: " ")))
                """, to: profile)
            self.executable = binaryURL
            self.root = root
            self.workspace = workspace
            self.profile = profile
            self.artifact = artifact
            self.revisionFiles = revisionFiles
            self.hookConfiguration = hookConfiguration
            self.instructionEvidence = instructionEvidence
            self.environment = env
            self.claudeTools = claudeTools
            staged = true
        }

        func launch(arguments: [String]) -> RPC.ManagedLaunch {
            .init(executable: URL(fileURLWithPath: "/usr/bin/sandbox-exec"),
                  arguments: ["-f", profile.path, executable.path] + arguments, environment: environment, directory: workspace)
        }

        func cleanUp() { try? FileManager.default.removeItem(at: root) }

        func verifySnapshot(experiment: Experiment, revision: Experiment.Revision) throws {
            if let artifact {
                guard try Data(contentsOf: artifact) == Data(revision.text.utf8) else { throw RuntimeError.protocolEvidence }
            }
            let inputs = experiment.fixture.map { (workspace.appending(path: $0.path), $0) } + Array(zip(revisionFiles, revision.files))
            for (url, file) in inputs {
                guard try Data(contentsOf: url) == Data(file.text.utf8) else { throw RuntimeError.protocolEvidence }
            }
        }

        private static func tools(for experiment: Experiment) -> String {
            let allowed = Set(["Read", "Glob", "Grep", "Bash", "Edit", "Write"])
            let actions = experiment.expectations.values.compactMap { expectation -> String? in
                switch expectation {
                case .action(let action, _), .hook(_, let action, _, _, _): action.name
                default: nil
                }
            }
            return Set(actions).intersection(allowed).sorted().joined(separator: ",")
        }

        private static func simpleName(_ name: String) -> Bool {
            !name.isEmpty && !name.hasPrefix(".") && name.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0)
            }
        }

        static func write(_ text: String, to url: URL) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url, options: .atomic)
        }

        private static func jsonString(_ string: String) throws -> String {
            let data = try JSONSerialization.data(withJSONObject: string, options: [.fragmentsAllowed, .withoutEscapingSlashes])
            return String(decoding: data, as: UTF8.self)
        }

        private static func shellQuote(_ path: String) -> String {
            "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
    }

    private enum RuntimeError: LocalizedError {
        case configuration(String), protocolEvidence

        var errorDescription: String? {
            switch self {
            case .configuration(let problem): problem
            case .protocolEvidence: "The installed runtime did not provide the expected experiment evidence."
            }
        }
    }
}

func experimentCanonicalPath(_ path: String) -> String? {
    guard path.hasPrefix("/"), let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
}

struct ExperimentEndpoint {
    let url: URL
    let port: Int

    init(_ text: String) throws {
        guard let components = URLComponents(string: text), let url = components.url,
              components.scheme == "http", ["127.0.0.1", "localhost"].contains(components.host ?? ""),
              let port = components.port, (1...65535).contains(port),
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil
        else { throw EndpointError.invalid }
        self.url = url
        self.port = port
    }

    private enum EndpointError: LocalizedError {
        case invalid
        var errorDescription: String? { "Enter the HTTP URL and explicit port of a local model provider." }
    }
}

@MainActor
private final class CodexExperimentEvents {
    private var messages: [JSONObject] = []
    private(set) var disconnection: String?

    func disconnect(_ reason: String) { disconnection = reason }

    func receive(_ message: JSONObject) {
        guard let method = message.string("method"),
              ["turn/completed", "item/started", "item/completed", "hook/started", "hook/completed", "model/rerouted", "error"].contains(method)
        else { return }
        messages.append(message)
    }

    func waitForTurn(session: String, turn: String) async throws -> [JSONObject] {
        let end = ContinuousClock.now.advanced(by: .seconds(120))
        while ContinuousClock.now < end {
            let scoped = messages.filter {
                guard let params = $0.object("params"), params.string("threadId") == session else { return false }
                return (params.string("turnId") ?? params.object("turn")?.string("id")) == turn
            }
            if scoped.contains(where: { $0.string("method") == "turn/completed" }) { return scoped }
            if let retry = scoped.last(where: { $0.string("method") == "error" && $0.object("params")?["willRetry"] as? Bool == true }) {
                throw RPCError.rejected(retry.object("params")?.object("error")?.string("message") ??
                                        "Codex reported a retry. The isolated attempt ended before another request.")
            }
            if let disconnection { throw RPCError.rejected(disconnection) }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw RPCError.timedOut("turn/completed")
    }
}
