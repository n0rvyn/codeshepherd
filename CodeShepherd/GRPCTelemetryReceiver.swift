import Foundation
import GRPCCore
import GRPCNIOTransportHTTP2TransportServices

@MainActor
final class GRPCTelemetryReceiver {
    struct Endpoint: Equatable, Sendable {
        let port: Int
        let token: String
    }

    private let server: GRPCServer<HTTP2ServerTransport.TransportServices>
    private let transport: HTTP2ServerTransport.TransportServices
    private let token = UUID().uuidString
    private var serving: Task<Void, Error>?

    init(receive: @escaping @Sendable ([TelemetryRecord]) async throws -> Void) {
        var config = HTTP2ServerTransport.TransportServices.Config.defaults
        config.compression.enabledAlgorithms = [.gzip]
        config.rpc.maxRequestPayloadSize = TelemetryReceiver.maxRequestBytes
        transport = .init(address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext, config: config)
        var router = RPCRouter<HTTP2ServerTransport.TransportServices>()
        let authorization = "Bearer " + token
        let exports = [
            ("TraceService", "trace", "/v1/traces"),
            ("MetricsService", "metrics", "/v1/metrics"),
            ("LogsService", "logs", "/v1/logs")
        ]
        for (service, namespace, path) in exports {
            let descriptor = MethodDescriptor(fullyQualifiedService: "opentelemetry.proto.collector.\(namespace).v1.\(service)",
                                              method: "Export", type: .unary)
            router.registerHandler(forMethod: descriptor, deserializer: WireBytes(), serializer: WireBytes()) { request, _ in
                guard Array(request.metadata[stringValues: "authorization"]) == [authorization] else {
                    throw GRPCCore.RPCError(code: .unauthenticated, message: "Valid bearer authorization is required.")
                }
                let unary = try await ServerRequest(stream: request)
                let records: [TelemetryRecord]
                do {
                    records = try OTLPProtobuf.decode(unary.message, path: path)
                } catch {
                    throw GRPCCore.RPCError(code: .invalidArgument, message: "Invalid OTLP Protobuf payload.")
                }
                do {
                    try await receive(records)
                } catch {
                    throw GRPCCore.RPCError(code: .unavailable, message: "The telemetry archive could not accept the export.")
                }
                return StreamingServerResponse(single: ServerResponse(message: Data()))
            }
        }
        server = GRPCServer(transport: transport, router: router)
    }

    func start() async throws -> Endpoint {
        let server = self.server
        serving = Task.detached { try await server.serve() }
        do {
            let address = try await transport.listeningAddress
            guard let loopback = address.ipv4, loopback.host == "127.0.0.1", loopback.port > 0 else {
                throw GRPCCore.RPCError(code: .unavailable, message: "No loopback listener was assigned.")
            }
            return Endpoint(port: loopback.port, token: token)
        } catch {
            await stop()
            throw error
        }
    }

    func stop() async {
        server.beginGracefulShutdown()
        serving?.cancel()
        _ = await serving?.result
        serving = nil
    }

    private struct WireBytes: MessageSerializer, MessageDeserializer {
        func serialize<Bytes: GRPCContiguousBytes>(_ message: Data) throws -> Bytes { Bytes(message) }

        func deserialize<Bytes: GRPCContiguousBytes>(_ serializedMessageBytes: Bytes) throws -> Data {
            serializedMessageBytes.withUnsafeBytes { Data($0) }
        }
    }
}
