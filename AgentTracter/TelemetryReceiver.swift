import Foundation
import Network
import zlib

final class TelemetryReceiver {
    struct Endpoint {
        let port: UInt16
        let token: String

        var codexArguments: [String] {
            let exporters = [("exporter", "logs"), ("metrics_exporter", "metrics"), ("trace_exporter", "traces")]
            return exporters.flatMap { key, path in
                ["-c", "otel.\(key)={otlp-http={endpoint=\"http://127.0.0.1:\(port)/v1/\(path)\",protocol=\"json\",headers={authorization=\"Bearer \(token)\"}}}"]
            } + ["-c", "otel.log_user_prompt=false", "-c", "otel.log_agent_responses=false",
                 "-c", "otel.log_guardian_assessments=false"]
        }
    }

    private enum Encoding: String {
        case json = "application/json"
        case protobuf = "application/x-protobuf"

        func decode(_ body: Data, path: String) throws -> [TelemetryRecord]? {
            switch self {
            case .json:
                guard let object = try JSONSerialization.jsonObject(with: body) as? JSONObject else { return nil }
                return OTLP.decode(object, path: path)
            case .protobuf:
                return try OTLPProtobuf.decode(body, path: path)
            }
        }

        func responseBody(error: String?) -> Data {
            switch self {
            case .json:
                return error.flatMap { try? JSONSerialization.data(withJSONObject: ["message": $0]) } ?? Data("{}".utf8)
            case .protobuf:
                guard let error else { return Data() }
                let utf8 = Data(error.utf8)
                // google.rpc.Status.message is field 2. HTTP status strings here fit a one-byte length.
                return Data([0x12, UInt8(utf8.count)]) + utf8
            }
        }
    }

    private struct Request {
        let path: String
        let encoding: Encoding
        let compression: String?
        let length: Int
    }

    private final class BodyBuffer {
        var data: Data

        init(_ data: Data) { self.data = data }
    }

    private enum RequestBodyError: Error { case invalid, tooLarge }
    static let maxRequestBytes = 64 * 1024 * 1024
    private static let maxHeaderBytes = 64 * 1024
    private static let headerTerminator = Data([13, 10, 13, 10])
    private let listener: NWListener
    private let queue = DispatchQueue(label: "AgentTracter.OTLP")
    private let token = UUID().uuidString
    private let receiveRecords: @Sendable ([TelemetryRecord]) async throws -> Void
    private var readyCallback: ((Result<Endpoint, Error>) -> Void)?

    init(receive: @escaping @Sendable ([TelemetryRecord]) async throws -> Void) throws {
        receiveRecords = receive
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            connection.start(queue: self.queue)
            self.readHeader(on: connection, previous: Data())
        }
    }

    func start(_ ready: @escaping (Result<Endpoint, Error>) -> Void) {
        readyCallback = ready
        listener.stateUpdateHandler = { [weak self] state in
            guard let self, let callback = self.readyCallback else { return }
            switch state {
            case .ready:
                guard let port = self.listener.port else { return }
                self.readyCallback = nil
                callback(.success(Endpoint(port: port.rawValue, token: self.token)))
            case .failed(let error):
                self.readyCallback = nil
                callback(.failure(error))
            case .cancelled:
                self.readyCallback = nil
                callback(.failure(CancellationError()))
            default: break
            }
        }
        listener.start(queue: queue)
    }

    func stop() { listener.cancel() }

    private func readHeader(on connection: NWConnection, previous: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.maxHeaderBytes) { [weak self] chunk, _, complete, error in
            guard let self, error == nil else { connection.cancel(); return }
            var data = previous
            if let chunk { data.append(chunk) }
            if let end = data.range(of: Self.headerTerminator), end.upperBound <= Self.maxHeaderBytes {
                self.readRequest(String(decoding: data[..<end.lowerBound], as: UTF8.self),
                                 body: Data(data[end.upperBound...]), completed: complete, on: connection)
            } else if data.count >= Self.maxHeaderBytes {
                self.respond(connection, status: "431 Request Header Fields Too Large")
            } else if complete {
                connection.cancel()
            } else {
                self.readHeader(on: connection, previous: data)
            }
        }
    }

    private func readRequest(_ header: String, body: Data, completed: Bool, on connection: NWConnection) {
        let lines = header.components(separatedBy: "\r\n")
        let target = lines.first?.split(separator: " ") ?? []
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            let pair = line.split(separator: ":", maxSplits: 1)
            guard pair.count == 2 else { respond(connection, status: "400 Bad Request"); return }
            let name = pair[0].lowercased()
            let value = pair[1].trimmingCharacters(in: .whitespaces)
            if let previous = headers[name], previous != value {
                respond(connection, status: "400 Bad Request"); return
            }
            headers[name] = value
        }
        let mediaType = headers["content-type"]?.split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespaces).lowercased()
        guard let encoding = Encoding(rawValue: mediaType ?? Encoding.json.rawValue) else {
            respond(connection, status: "415 Unsupported Media Type"); return
        }
        guard headers["authorization"] == "Bearer \(token)" else {
            respond(connection, status: "401 Unauthorized", encoding: encoding); return
        }
        guard target.count == 3, target[0] == "POST", headers["transfer-encoding"] == nil,
              let length = headers["content-length"].flatMap(Int.init), length >= 0 else {
            respond(connection, status: "400 Bad Request", encoding: encoding); return
        }
        guard length <= Self.maxRequestBytes else {
            respond(connection, status: "413 Content Too Large", encoding: encoding); return
        }
        let path = String(target[1])
        guard ["/v1/logs", "/v1/metrics", "/v1/traces"].contains(path) else {
            respond(connection, status: "404 Not Found", encoding: encoding); return
        }
        let request = Request(path: path, encoding: encoding, compression: headers["content-encoding"], length: length)
        readBody(request, buffer: BodyBuffer(body), completed: completed, on: connection)
    }

    private func readBody(_ request: Request, buffer: BodyBuffer, completed: Bool, on connection: NWConnection) {
        if buffer.data.count >= request.length {
            ingest(Data(buffer.data.prefix(request.length)), request: request, on: connection)
        } else if completed {
            respond(connection, status: "400 Bad Request", encoding: request.encoding)
        } else {
            connection.receive(minimumIncompleteLength: 1, maximumLength: min(64 * 1024, request.length - buffer.data.count)) {
                [weak self] chunk, _, complete, error in
                guard let self, error == nil else { connection.cancel(); return }
                if let chunk { buffer.data.append(chunk) }
                self.readBody(request, buffer: buffer, completed: complete, on: connection)
            }
        }
    }

    private func ingest(_ body: Data, request: Request, on connection: NWConnection) {
        do {
            let data: Data
            switch request.compression?.lowercased() {
            case nil, "identity": data = body
            case "gzip": data = try Self.inflateGzip(body)
            default:
                respond(connection, status: "415 Unsupported Media Type", encoding: request.encoding)
                return
            }
            guard let records = try request.encoding.decode(data, path: request.path) else { throw RequestBodyError.invalid }
            Task {
                do {
                    try await receiveRecords(records)
                    respond(connection, status: "200 OK", encoding: request.encoding)
                } catch {
                    respond(connection, status: "503 Service Unavailable", encoding: request.encoding)
                }
            }
        } catch RequestBodyError.tooLarge {
            respond(connection, status: "413 Content Too Large", encoding: request.encoding)
        } catch {
            respond(connection, status: "400 Bad Request", encoding: request.encoding)
        }
    }

    private static func inflateGzip(_ input: Data) throws -> Data {
        var stream = z_stream()
        guard inflateInit2_(&stream, 15 + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw RequestBodyError.invalid }
        defer { inflateEnd(&stream) }
        return try input.withUnsafeBytes { source in
            guard let bytes = source.bindMemory(to: Bytef.self).baseAddress else { throw RequestBodyError.invalid }
            stream.next_in = UnsafeMutablePointer(mutating: bytes)
            stream.avail_in = uInt(source.count)
            var output = Data()
            var chunk = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let status = chunk.withUnsafeMutableBufferPointer { buffer in
                    stream.next_out = buffer.baseAddress
                    stream.avail_out = uInt(buffer.count)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let size = chunk.count - Int(stream.avail_out)
                guard size <= maxRequestBytes - output.count else { throw RequestBodyError.tooLarge }
                output.append(contentsOf: chunk.prefix(size))
                if status == Z_STREAM_END {
                    if stream.avail_in == 0 { return output }
                    guard inflateReset(&stream) == Z_OK else { throw RequestBodyError.invalid }
                } else if status != Z_OK {
                    throw RequestBodyError.invalid
                }
            }
        }
    }

    private func respond(_ connection: NWConnection, status: String, encoding: Encoding = .json) {
        let body = encoding.responseBody(error: status == "200 OK" ? nil : status)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(encoding.rawValue)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(header.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }
}
