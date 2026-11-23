import Foundation

struct TracePropagationProbe {
    struct Observation {
        let focus: TraceFocus
        let outcome: String
    }

    enum ProbeError: LocalizedError {
        case invalidEndpoint, transport, clientSpanUnavailable

        var errorDescription: String? {
            switch self {
            case .invalidEndpoint: "Enter an HTTPS endpoint or a localhost HTTP endpoint."
            case .transport: "The endpoint did not complete the request."
            case .clientSpanUnavailable: "The client span could not be recorded."
            }
        }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func endpoint(_ value: String) -> URL? {
        guard let parts = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              let url = parts.url else { return nil }
        switch parts.scheme?.lowercased() {
        case "https": return url
        case "http" where ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host): return url
        default: return nil
        }
    }

    @MainActor
    static func run(endpoint raw: String, transport: TraceExchange.Transport, telemetry: TelemetryStore) async throws -> Observation {
        guard let endpoint = endpoint(raw) else { throw ProbeError.invalidEndpoint }
        let trace = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let span = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16))
        let exchange = UUID()
        let context = "00-\(trace)-\(span)-01"
        let id = UUID().uuidString
        var request = URLRequest(url: endpoint, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(context, forHTTPHeaderField: "traceparent")
        request.setValue(exchange.uuidString, forHTTPHeaderField: "X-AgentTracter-Exchange")
        let method: String
        let parameters: JSONObject
        switch transport {
        case .mcp:
            method = "server/discover"
            parameters = ["_meta": [
                "io.modelcontextprotocol/protocolVersion": "2026-07-28",
                "io.modelcontextprotocol/clientInfo": ["name": "AgentTracter", "version": "1"],
                "traceparent": context
            ]]
            request.setValue("2026-07-28", forHTTPHeaderField: "Mcp-Protocol-Version")
            request.setValue(method, forHTTPHeaderField: "Mcp-Method")
            request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        case .a2a:
            method = "GetTask"
            parameters = ["id": UUID().uuidString]
            request.setValue("1.0", forHTTPHeaderField: "A2A-Version")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": id, "method": method, "params": parameters
        ])
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 12
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let started = Date.now
        let outcome: String
        let successful: Bool
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw ProbeError.transport }
            (outcome, successful) = rpcOutcome(data, status: http.statusCode,
                contentType: http.value(forHTTPHeaderField: "Content-Type"), id: id)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            (outcome, successful) = ("Endpoint request failed", false)
        }
        let end = Date.now
        let attributes: [JSONObject] = [
            ("exchange_id", exchange.uuidString), ("protocol", transport.rawValue), ("side", "client")
        ].map { ["key": "agenttracter.propagation." + $0.0, "value": ["stringValue": $0.1]] }
        let wire: JSONObject = [
            "traceId": trace, "spanId": span, "name": transport.rawValue + " " + method,
            "startTimeUnixNano": String(Int64(started.timeIntervalSince1970 * 1_000_000_000)),
            "endTimeUnixNano": String(Int64(end.timeIntervalSince1970 * 1_000_000_000)),
            "status": ["code": successful ? 1 : 2],
            "attributes": attributes + [
                ["key": "service.name", "value": ["stringValue": "AgentTracter"]],
                ["key": "result", "value": ["stringValue": outcome]]
            ]
        ]
        let payload: JSONObject = ["resourceSpans": [["scopeSpans": [["spans": [wire]]]]]]
        let focus = TraceFocus(traceID: trace, spanID: span)
        guard let records = OTLP.decode(payload, path: "/v1/traces"),
              records.contains(where: { $0.spanFocus == focus }) else {
            throw ProbeError.clientSpanUnavailable
        }
        try await telemetry.acceptExport(records)
        return Observation(focus: focus, outcome: outcome)
    }

    private static func rpcOutcome(_ data: Data, status: Int, contentType: String?, id: String) -> (String, Bool) {
        guard (200..<300).contains(status) else { return ("HTTP \(status)", false) }
        let bodies: [Data]
        if contentType?.lowercased().hasPrefix("text/event-stream") == true {
            let stream = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
            bodies = stream.components(separatedBy: "\n\n").map { event in
                let lines = event.split(separator: "\n").compactMap { line -> String? in
                    guard line.hasPrefix("data:") else { return nil }
                    let text = line.dropFirst(5)
                    return String(text.hasPrefix(" ") ? text.dropFirst() : text)
                }
                return Data(lines.joined(separator: "\n").utf8)
            }
        } else {
            bodies = [data]
        }
        for body in bodies {
            guard let response = (try? JSONSerialization.jsonObject(with: body)) as? JSONObject,
                  response.string("jsonrpc") == "2.0", response.string("id") == id else { continue }
            if let code = response.object("error")?.number("code"), let integral = Int(exactly: code) {
                return ("JSON-RPC error \(integral)", false)
            }
            if response["result"] != nil { return ("JSON-RPC reply received", true) }
        }
        return ("No matching JSON-RPC reply", false)
    }
}
