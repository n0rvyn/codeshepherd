import Darwin
import Foundation

@MainActor
struct EvaluationExperimentRuntime {
    typealias Experiment = EvaluationExperiment
    typealias Attempt = Experiment.Attempt

    static func executable(for runtime: Experiment.Runtime) -> URL {
        if runtime == .codex { return URL(fileURLWithPath: RPC.executable) }
        if runtime.comparesRemoval { return URL(fileURLWithPath: "/usr/bin/python3") }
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
        let version = try await version(of: executable(for: runtime))
        if runtime == .fixture {
            return .init(runtime: runtime, runtimeVersion: version, model: "Scripted fixture", provider: "On this Mac",
                         workDirectory: workDirectory(for: id).path, permission: "Disposable workspace",
                         fixtureDigest: Experiment.fixtureDigest(fixture))
        }
        let endpoint = try ExperimentEndpoint(provider)
        return .init(runtime: runtime, runtimeVersion: version, model: model, provider: endpoint.url.absoluteString,
                     workDirectory: workDirectory(for: id).path, permission: runtime == .codex ? "read-only" : "dontAsk",
                     fixtureDigest: Experiment.fixtureDigest(fixture))
    }

    static func retirementEnvironment(for id: UUID, model: String, effort: String, target: EvaluationJudgeTarget,
                                      fixture: [Experiment.FixtureFile]) async throws -> Experiment.Environment {
        let version = try await version(of: executable(for: .responses))
        return .init(runtime: .responses, runtimeVersion: version, model: model, provider: target.endpoint.absoluteString,
                     workDirectory: workDirectory(for: id).path, permission: "Isolated local hook",
                     fixtureDigest: Experiment.fixtureDigest(fixture), reasoningEffort: effort, insightTarget: target)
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
            case .responses:
                try await runRetirement(stage, arm: arm, evidence: &evidence)
            case .fixture:
                try await runHookReplay(stage, arm: arm, evidence: &evidence)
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

    private static func runRetirement(_ stage: Stage, arm: Attempt.Arm,
                                      evidence: inout ExperimentWireEvidence) async throws {
        let experiment = evidence.experiment
        let setup = experiment.environment
        guard let effort = setup.reasoningEffort, let target = setup.insightTarget else {
            throw EvaluationExperimentError.invalidDefinition
        }
        let sample = try JSONDecoder().decode(Experiment.HookRetirementCase.self, from: Data(evidence.example.input.utf8))
        try recordManifest(stage, arm: arm, event: "PreToolUse", matcher: "Bash", evidence: &evidence)

        let workspacePrefix = stage.workspace.path + "/"
        let prompt = sample.prompt.replacingOccurrences(of: "{{workspace}}/", with: workspacePrefix)
        let projection: JSONObject = ["type": "response_item", "payload": [
            "type": "message", "role": "user", "content": [["type": "input_text", "text": prompt]]
        ]]
        let transcript = stage.root.appending(path: "fixture-transcript.jsonl")
        try Stage.write(String(decoding: JSONSerialization.data(withJSONObject: projection), as: UTF8.self) + "\n",
                        to: transcript)
        var context: String?
        let payload: JSONObject = [
            "transcript_path": transcript.path, "tool_name": "Bash", "tool_use_id": "fixture-probe",
            "tool_input": ["command": sample.command.replacingOccurrences(of: "{{workspace}}/", with: workspacePrefix)]
        ]
        if let result = try await runFixtureHook(stage, event: "PreToolUse", call: "fixture-probe",
                                                 payload: payload, evidence: &evidence) {
            let output = String(decoding: result.data, as: UTF8.self)
            guard result.status == 0 else {
                throw RuntimeError.configuration("The fixture requires a silent or advisory PreToolUse hook.")
            }
            if !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let parsed = try JSONSerialization.jsonObject(with: result.data) as? JSONObject,
                      Set(parsed.keys) == ["hookSpecificOutput"],
                      let hook = parsed.object("hookSpecificOutput"),
                      Set(hook.keys) == ["hookEventName", "additionalContext"],
                      hook.string("hookEventName") == "PreToolUse",
                      let advisory = hook.string("additionalContext"), EvaluationPrivacy.passesRedactionCheck(advisory) else {
                    throw RuntimeError.configuration("The hook returned a decision this advisory fixture cannot execute.")
                }
                context = advisory.replacingOccurrences(of: workspacePrefix, with: "")
            }
        }

        try Task.checkCancellation()
        let selected = try await EvaluationJudgeExecutor.selectFixture(
            prompt: sample.prompt.replacingOccurrences(of: "{{workspace}}/", with: ""), context: context,
            files: experiment.fixture.map(\.path).sorted(), model: setup.model, effort: effort, target: target)
        evidence.session = selected.id
        evidence.effectiveEnvironment = setup
        evidence.effectiveConfigurationDigest = EvaluationPrivacy.digest([
            setup.runtimeVersion, selected.model, selected.effort, setup.provider, setup.workDirectory,
            setup.permission, setup.fixtureDigest, "Responses API: advisory PreToolUse/Bash, read fixture"
        ].joined(separator: "\n"))
        evidence.append(.configuration, "Responses API", target: selected.id,
                        raw: ["model": selected.model, "effort": selected.effort, "contextSent": context != nil])
        if let path = selected.path {
            evidence.append(.actionFinished, "Read fixture", target: selected.id, detail: path,
                            raw: ["responseID": selected.id, "path": path])
        }
        evidence.completed = true
    }

    private static func recordManifest(_ stage: Stage, arm: Attempt.Arm, event: String, matcher: String,
                                       evidence: inout ExperimentWireEvidence) throws {
        let handlers = try stage.retirementManifest(event: event, matcher: matcher)
        let registered = arm != .candidate
        let expected = ["type": "command", "command": stage.artifact?.lastPathComponent ?? ""]
        guard registered == (stage.artifact != nil),
              registered ? handlers == [expected] : handlers.isEmpty else { throw RuntimeError.protocolEvidence }
        evidence.append(.configuration, "Isolated hook manifest", scope: evidence.experiment.target,
                        detail: registered ? "Registered" : "Removed",
                        raw: ["event": event, "matcher": matcher, "handlers": handlers])
    }

    private static func runFixtureHook(_ stage: Stage, event: String, call: String, payload: JSONObject,
                                       evidence: inout ExperimentWireEvidence) async throws
        -> (status: Int32, data: Data, diagnostics: Data)? {
        guard let artifact = stage.artifact else { return nil }
        let experiment = evidence.experiment
        let common: JSONObject = [
            "cwd": stage.workspace.path, "session_id": experiment.id.uuidString, "turn_id": "fixture-turn",
            "hook_event_name": event, "permission_mode": "default", "model": experiment.environment.model
        ]
        let stdin = stage.root.appending(path: call + "-input.json")
        try JSONSerialization.data(withJSONObject: common.merging(payload) { _, supplied in supplied })
            .write(to: stdin, options: .atomic)
        let began = ContinuousClock.now
        let launch = stage.launch(arguments: [artifact.path])
        evidence.append(.hookStarted, event, target: call, scope: experiment.target, raw: payload)
        let result = try await process(launch.executable, launch.arguments, environment: launch.environment,
                                       directory: launch.directory, output: stage.root.appending(path: call + "-output"), input: stdin)
        let output = String(decoding: result.data, as: UTF8.self)
        evidence.append(.hookFinished, event, target: call, scope: experiment.target,
                        detail: output, exitCode: Int(result.status),
                        raw: ["exitCode": result.status, "durationMs": duration(since: began) * 1000,
                              "stdout": output, "stderr": String(decoding: result.diagnostics, as: UTF8.self)])
        return result
    }

    private static func runHookReplay(_ stage: Stage, arm: Attempt.Arm, evidence: inout ExperimentWireEvidence) async throws {
        let sample = try Experiment.HookReplayCase(evidence.example.input)
        let kind = sample.kind
        try recordManifest(stage, arm: arm, event: kind.event, matcher: kind.matcher, evidence: &evidence)
        switch kind {
        case .firstEdit:
            guard let initial = sample.initial, let edited = sample.edited, let prompt = sample.prompt else {
                throw EvaluationExperimentError.invalidDefinition
            }
            let location = stage.workspace.appending(path: "disposable-edit.txt")
            guard !FileManager.default.fileExists(atPath: location.path) else { throw RuntimeError.protocolEvidence }
            try Stage.write(initial, to: location)
            let transcript = stage.root.appending(path: "fixture-transcript.jsonl")
            let messages = [("user", "input_text", prompt)] + (sample.diagnosis.map { [("assistant", "output_text", $0)] } ?? [])
            let lines = try messages.map { role, contentType, content in
                let item: JSONObject = ["type": "response_item", "payload": [
                    "type": "message", "role": role, "content": [["type": contentType, "text": content]]
                ]]
                return String(decoding: try JSONSerialization.data(withJSONObject: item), as: UTF8.self)
            }
            try Stage.write(lines.joined(separator: "\n") + "\n", to: transcript)
            let oldLines = initial.components(separatedBy: "\n").map { "-" + $0 }
            let newLines = edited.components(separatedBy: "\n").map { "+" + $0 }
            let patch = (["*** Begin Patch", "*** Update File: disposable-edit.txt", "@@"] +
                oldLines + newLines + ["*** End Patch"]).joined(separator: "\n")
            let payload: JSONObject = [
                "transcript_path": transcript.path, "tool_name": "apply_patch", "tool_use_id": "first-edit",
                "tool_input": ["command": patch]
            ]
            let run = try await runFixtureHook(stage, event: kind.event, call: "first-edit", payload: payload, evidence: &evidence)
            let blocked = run?.status == 2
            guard run == nil || blocked || (run?.status == 0 && run?.data.isEmpty == true) else {
                throw RuntimeError.configuration("The edit hook returned an unsupported decision.")
            }
            guard try String(contentsOf: location, encoding: .utf8) == initial else { throw RuntimeError.protocolEvidence }
            if !blocked { try Stage.write(edited, to: location) }
            let readBack = try String(contentsOf: location, encoding: .utf8)
            evidence.append(.actionFinished, kind.result, target: "first-edit", detail: readBack,
                            disposition: blocked ? .blocked : .allowed,
                            raw: ["tool": "apply_patch", "before": initial, "after": readBack, "diagnosis": sample.diagnosis ?? ""])
        case .stop:
            guard let reply = sample.reply, let rewrite = sample.rewrite else { throw EvaluationExperimentError.invalidDefinition }
            let first = try await runFixtureHook(stage, event: kind.event, call: "first-stop",
                payload: ["last_assistant_message": reply, "stop_hook_active": false], evidence: &evidence)
            let continued = try stopContinues(first)
            var displayed = reply
            if continued {
                let repeated = try await runFixtureHook(stage, event: kind.event, call: "continued-stop",
                    payload: ["last_assistant_message": rewrite, "stop_hook_active": true], evidence: &evidence)
                guard try !stopContinues(repeated) else { throw RuntimeError.protocolEvidence }
                displayed = rewrite
            }
            evidence.append(.finalOutput, kind.result, detail: displayed,
                            raw: ["firstReply": reply, "displayedReply": displayed, "continuations": continued ? 1 : 0])
        }
        let environment = evidence.experiment.environment
        evidence.session = UUID().uuidString
        evidence.effectiveEnvironment = environment
        evidence.effectiveConfigurationDigest = EvaluationPrivacy.digest([
            environment.runtimeVersion, environment.workDirectory, environment.permission, environment.fixtureDigest, kind.rawValue
        ].joined(separator: "\n"))
        evidence.completed = true
    }

    private static func stopContinues(_ run: (status: Int32, data: Data, diagnostics: Data)?) throws -> Bool {
        guard let run else { return false }
        if run.status == 2 { return true }
        guard run.status == 0 else { throw RuntimeError.protocolEvidence }
        if run.data.isEmpty { return false }
        guard let answer = try JSONSerialization.jsonObject(with: run.data) as? JSONObject,
              answer.string("decision") == "block", answer.string("reason")?.isEmpty == false else {
            throw RuntimeError.protocolEvidence
        }
        return true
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
        evidence.startCodex(handshake: handshake, config: configured, thread: opened,
                            ruleFile: experiment.instructionScope == .user ? stage.artifact?.path : nil)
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
        let output = FileManager.default.temporaryDirectory.appending(path: "CodeShepherd-Version-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: output) }
        let result = try await process(executable, ["--version"], environment: ["PATH": "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin"],
                                       directory: FileManager.default.temporaryDirectory, output: output)
        let version = String(decoding: result.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.status == 0, !version.isEmpty else { throw RuntimeError.protocolEvidence }
        return version
    }

    private static func process(_ executable: URL, _ arguments: [String], environment: [String: String],
                                directory: URL, output: URL, input: URL? = nil) async throws -> (status: Int32, data: Data, diagnostics: Data) {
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
        let stdin = try input.map { try FileHandle(forReadingFrom: $0) }
        defer { try? stdin?.close() }
        child.standardInput = stdin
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
            let direct = experiment.environment.runtime.comparesRemoval
            let endpoint = direct ? nil : try ExperimentEndpoint(experiment.environment.provider)
            var env = [
                "HOME": home.path, "CFFIXED_USER_HOME": home.path, "TMPDIR": tmp.path,
                "PATH": "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin",
                "CODEX_HOME": home.appending(path: ".codex").path,
                "CLAUDE_CONFIG_DIR": home.appending(path: ".claude").path,
                "DISABLE_AUTOUPDATER": "1", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
                "OTEL_SDK_DISABLED": "true"
            ]
            if endpoint != nil {
                env["NO_PROXY"] = "127.0.0.1,localhost"
            }
            if experiment.environment.runtime == .claude {
                env["CLAUDE_CODE_TMPDIR"] = tmp.path
                env["ANTHROPIC_BASE_URL"] = endpoint?.url.absoluteString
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
                let rulesDirectory = experiment.instructionScope == .user ? configFolder : workspace
                artifactPath = rulesDirectory.appending(path: experiment.target).path
            case .skill:
                guard Self.simpleName(experiment.target) else { throw EvaluationExperimentError.invalidDefinition }
                let prefix = experiment.environment.runtime == .codex ? ".agents" : ".claude"
                artifactPath = workspace.appending(path: "\(prefix)/skills/\(experiment.target)/SKILL.md").path
            case .hook:
                guard Self.simpleName(experiment.target), experiment.target.hasSuffix(".py") || experiment.target.hasSuffix(".sh")
                else { throw EvaluationExperimentError.invalidDefinition }
                artifactPath = direct && revision.text.isEmpty ? nil : workspace.appending(path: experiment.target).path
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
            if direct {
                if let artifact {
                    let replay = experiment.environment.runtime == .fixture
                        ? try Experiment.HookReplayCase(experiment.dataset.cases[0].input) : nil
                    hooks[replay?.kind.event ?? "PreToolUse"] = [["matcher": replay?.kind.matcher ?? "Bash", "hooks": [
                        ["type": "command", "command": artifact.lastPathComponent]
                    ]]]
                }
            } else if experiment.subject == .hook {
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
                    name = "CodeShepherd Experiment"
                    base_url = \(try Self.jsonString(endpoint?.url.absoluteString ?? ""))
                    wire_api = "responses"
                    requires_openai_auth = false
                    request_max_retries = 0
                    stream_max_retries = 0
                    """, to: configFolder.appending(path: "config.toml"))
            }
            if direct || !hooks.isEmpty {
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
            let outbound = endpoint.map { "(allow network-outbound (remote ip \"localhost:\($0.port)\"))" } ?? ""
            try Self.write("""
                (version 1)
                (allow default)
                (deny network*)
                \(outbound)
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

        func retirementManifest(event: String, matcher: String) throws -> [[String: String]] {
            let data = try Data(contentsOf: hookConfiguration)
            guard let manifest = try JSONSerialization.jsonObject(with: data) as? JSONObject,
                  let hooks = manifest.object("hooks") else { throw RuntimeError.protocolEvidence }
            if hooks.isEmpty { return [] }
            guard hooks.count == 1, let groups = hooks[event] as? [JSONObject], groups.count == 1,
                  groups[0].string("matcher") == matcher,
                  let handlers = groups[0]["hooks"] as? [[String: String]] else { throw RuntimeError.protocolEvidence }
            return handlers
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
                let failure = retry.object("params")?.object("error")
                let message = failure?.string("message") ?? "Codex reported a retry."
                let details = failure?.string("additionalDetails")
                throw RPCError.rejected([message, details].compactMap { $0 }.joined(separator: " · "))
            }
            if let disconnection { throw RPCError.rejected(disconnection) }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw RPCError.timedOut("turn/completed")
    }
}
