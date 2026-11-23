import Foundation

struct TraceExchange: Codable, Equatable, Hashable {
    enum Transport: String, Codable { case mcp = "MCP", a2a = "A2A" }
    enum Side: String, Codable { case client, server }

    let id: UUID
    let transport: Transport
    let side: Side

    init?(_ fields: [JSONObject]) {
        func value(_ suffix: String) -> String? {
            let key = "agenttracter.propagation." + suffix
            let matches = fields.filter { $0.string("key") == key }
            guard matches.count == 1 else { return nil }
            return matches.first?.object("value")?.string("stringValue")
        }
        guard let rawID = value("exchange_id"), let id = UUID(uuidString: rawID),
              let rawTransport = value("protocol"), let transport = Transport(rawValue: rawTransport),
              let rawSide = value("side"), let side = Side(rawValue: rawSide) else { return nil }
        self.id = id
        self.transport = transport
        self.side = side
    }
}

struct TraceContinuity {
    enum Status: String, Equatable {
        case parent = "Connected by parent span"
        case linked = "Connected by span link"
        case waiting = "Peer span not received"
        case missing = "Missing propagation edge"
        case ambiguous = "Ambiguous exchange"
    }

    let status: Status
    let peer: TraceFocus?

    static func resolve(_ record: TelemetryRecord, among participants: [TelemetryRecord]) -> Self? {
        guard let exchange = record.exchange, let current = record.trace, let span = current.spanID else { return nil }
        var seen: Set<TraceFocus> = []
        var sameSide: Set<TraceFocus> = []
        var peers: [TelemetryRecord] = []
        for item in participants {
            guard let marker = item.exchange, marker.id == exchange.id, marker.transport == exchange.transport,
                  let trace = item.trace, let id = trace.spanID else { continue }
            let focus = TraceFocus(traceID: trace.traceID, spanID: id)
            if marker.side == exchange.side {
                sameSide.insert(focus)
            } else if seen.insert(focus).inserted {
                peers.append(item)
            }
        }
        guard sameSide.count <= 1, peers.count <= 1 else { return Self(status: .ambiguous, peer: nil) }
        guard let other = peers.first?.trace, let otherSpan = other.spanID else {
            return Self(status: .waiting, peer: nil)
        }
        let focus = TraceFocus(traceID: other.traceID, spanID: otherSpan)
        guard current.traceID != other.traceID || span != otherSpan else { return Self(status: .ambiguous, peer: nil) }
        let client = exchange.side == .client ? current : other
        let server = exchange.side == .server ? current : other
        guard let clientID = client.spanID else { return nil }
        if client.traceID == server.traceID && server.parentID == clientID { return Self(status: .parent, peer: focus) }
        if server.links.contains(.init(traceID: client.traceID, spanID: clientID)) {
            return Self(status: .linked, peer: focus)
        }
        return Self(status: .missing, peer: focus)
    }
}
