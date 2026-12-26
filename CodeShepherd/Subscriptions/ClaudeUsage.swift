import Foundation
import Darwin

/// The SDK's experimental get_usage control channel, independent of a turn
/// or the optional Node bridge. Never send a user message or scan transcripts.
enum ClaudeUsage {
    static let requests = """
    {"type":"control_request","request_id":"init","request":{"subtype":"initialize"}}
    {"type":"control_request","request_id":"quota","request":{"subtype":"get_usage","skip_behaviors":true}}

    """

    static func read(executable: String) throws -> QuotaReport {
        let child = Process(), input = Pipe(), output = Pipe()
        let writer = try input.subprocessWriter()
        child.executableURL = URL(fileURLWithPath: executable)
        child.currentDirectoryURL = FileManager.default.temporaryDirectory
        // Match the subscription runtime's route even if the shell or user
        // settings normally target an API gateway.
        var route = ["ANTHROPIC_BASE_URL": "https://api.anthropic.com"]
        for key in ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_CUSTOM_HEADERS",
                    "CLAUDE_CODE_GATEWAY_HINT_HEADERS", "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX",
                    "CLAUDE_CODE_USE_FOUNDRY", "CLAUDE_CODE_USE_ANTHROPIC_AWS", "CLAUDE_CODE_USE_ANTHROPIC_GCP"] {
            route[key] = ""
        }
        child.environment = ProcessInfo.processInfo.environment.merging(route) { _, new in new }
        let settings = try JSONSerialization.data(withJSONObject: ["disableAllHooks": true, "env": route])
        child.arguments = ["-p", "--verbose", "--input-format", "stream-json", "--output-format", "stream-json",
                           "--no-session-persistence", "--strict-mcp-config", "--tools", "", "--setting-sources", "user",
                           "--settings", String(decoding: settings, as: UTF8.self)]
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        try child.run()
        defer {
            try? writer.close()
            if child.isRunning { child.terminate() }
        }
        try writer.write(contentsOf: Data(requests.utf8))
        try writer.close()
        var buffer = Data()
        let reader = output.fileHandleForReading
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            var fd = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let status = poll(&fd, 1, 200)
            if status == 0 || (status < 0 && errno == EINTR) { continue }
            guard status > 0, let bytes = try reader.read(upToCount: 65536), !bytes.isEmpty else {
                throw UsageFailure.invalid
            }
            buffer.append(bytes)
            guard buffer.count <= 1_048_576 else { throw UsageFailure.invalid }
            while let end = buffer.firstIndex(of: 10) {
                let line = buffer[..<end]
                buffer.removeSubrange(...end)
                if let report = try decode(line) { return report }
            }
        }
        throw UsageFailure.timedOut
    }

    static func decode(_ line: Data) throws -> QuotaReport? {
        struct Limit: Decodable {
            let utilization: Double?
            let resets_at: String?
            let display_name: String?

            func window(_ minutes: Int) throws -> QuotaWindow? {
                guard let utilization else { return nil }
                var reset: Double?
                if let resets_at {
                    let parser = ISO8601DateFormatter()
                    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                    guard let date = parser.date(from: resets_at) ?? ISO8601DateFormatter().date(from: resets_at) else {
                        throw UsageFailure.invalid
                    }
                    reset = date.timeIntervalSince1970
                }
                let window = QuotaWindow(usedPercent: utilization, windowDurationMins: minutes, resetsAt: reset)
                guard window.valid else { throw UsageFailure.invalid }
                return window
            }
        }
        struct Limits: Decodable {
            let five_hour, seven_day, seven_day_opus, seven_day_sonnet, seven_day_oauth_apps: Limit?
            let model_scoped: [Limit]?
        }
        struct Usage: Decodable {
            let rate_limits_available: Bool
            let rate_limits: Limits?
        }
        guard let message = try JSONSerialization.jsonObject(with: line) as? JSONObject,
              message.string("type") == "control_response", let response = message.object("response"),
              response.string("request_id") == "quota" else { return nil }
        guard response.string("subtype") == "success", let payload = response.object("response") else {
            throw UsageFailure.invalid
        }
        let usage = try JSONDecoder().decode(Usage.self, from: JSONSerialization.data(withJSONObject: payload))
        guard usage.rate_limits_available, let limits = usage.rate_limits else { throw UsageFailure.unavailable }
        var report = QuotaReport(windows: try [limits.five_hour?.window(300), limits.seven_day?.window(10080)].compactMap { $0 })
        let extra: [(String, Limit?)] = [("Opus", limits.seven_day_opus), ("Sonnet", limits.seven_day_sonnet),
                                         ("OAuth apps", limits.seven_day_oauth_apps)]
        for (name, limit) in extra + (limits.model_scoped ?? []).map({ ($0.display_name ?? "Model", $0) }) {
            if let window = try limit?.window(10080) {
                report.extras.append(.init(name: name, window: window))
            }
        }
        guard !report.windows.isEmpty || !report.extras.isEmpty else { throw UsageFailure.unavailable }
        return report
    }
}
