import CryptoKit
import Darwin
import Foundation
import Network

@MainActor
final class UnixWebSocket {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "CodeShepherd.CodexSocket")
    private let nonce: String = {
        var value = UUID().uuid
        return withUnsafeBytes(of: &value) { Data($0).base64EncodedString() }
    }()
    private var bytes = Data()
    private var fragments = Data()
    private var upgraded = false
    private var closed = false
    private let onText: (Data) -> Void
    private let onError: (String) -> Void

    private static let pathCapacity = MemoryLayout.size(ofValue: sockaddr_un().sun_path)

    private static func validPath(_ path: String) -> Bool {
        !path.isEmpty && !path.utf8.contains(0) && path.utf8.count < pathCapacity
    }

    static func isMissing(at path: String) -> Bool {
        guard validPath(path) else { return false }
        var metadata = stat()
        return lstat(path, &metadata) != 0 && errno == ENOENT
    }

    init(path: String, onText: @escaping (Data) -> Void, onError: @escaping (String) -> Void) throws {
        guard Self.validPath(path) else {
            throw RPCError.launch("The Codex control socket path must contain 1 to \(Self.pathCapacity - 1) UTF-8 bytes and no null characters.")
        }
        connection = NWConnection(to: .unix(path: path), using: .tcp)
        self.onText = onText
        self.onError = onError
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.closed else { return }
                switch state {
                case .ready:
                    let request = [
                        "GET / HTTP/1.1", "Host: localhost", "Connection: Upgrade", "Upgrade: websocket",
                        "Sec-WebSocket-Version: 13", "Sec-WebSocket-Key: \(self.nonce)", "", ""
                    ].joined(separator: "\r\n")
                    self.write(Data(request.utf8))
                    self.receive()
                case .waiting(let error), .failed(let error): self.fail(error.localizedDescription)
                default: break
                }
            }
        }
        connection.start(queue: queue)
    }

    func send(_ message: Data) throws {
        guard !closed else { throw RPCError.offline }
        // NWConnection queues writes after the upgrade request. Defer application frames until the response.
        if upgraded { frame(0x1, message) }
        else { waiting.append(message) }
    }

    private var waiting: [Data] = []

    func close() {
        closed = true
        waiting.removeAll()
        connection.stateUpdateHandler = nil
        connection.cancel()
    }

    private func fail(_ message: String) {
        guard !closed else { return }
        close()
        onError(message)
    }

    private func write(_ value: Data) {
        connection.send(content: value, completion: .contentProcessed { [weak self] error in
            guard let error else { return }
            DispatchQueue.main.async { self?.fail(error.localizedDescription) }
        })
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] content, _, complete, error in
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.closed else { return }
                if let content {
                    self.bytes.append(content)
                    self.parse()
                }
                if let error { self.fail(error.localizedDescription) }
                else if complete { self.fail("The Codex control socket disconnected.") }
                else if !self.closed { self.receive() }
            }
        }
    }

    private func parse() {
        if !upgraded {
            guard let boundary = bytes.range(of: Data([13, 10, 13, 10])) else { return }
            let response = String(decoding: bytes[..<boundary.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let expected = Data(Insecure.SHA1.hash(data: Data((nonce + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
            guard response.first?.hasPrefix("HTTP/1.1 101 ") == true,
                  response.contains(where: { line in
                      let fields = line.split(separator: ":", maxSplits: 1)
                      return fields.count == 2 && fields[0].lowercased() == "sec-websocket-accept" &&
                          fields[1].trimmingCharacters(in: .whitespaces) == expected
                  }) else {
                fail("The Codex socket did not upgrade: \(response.first ?? "empty response")."); return
            }
            bytes.removeSubrange(..<boundary.upperBound)
            upgraded = true
            for packet in waiting { frame(0x1, packet) }
            waiting.removeAll()
        }

        while bytes.count >= 2 {
            let start = bytes.startIndex
            let flag = bytes[start]
            let header = bytes[start + 1]
            let code = flag & 0x0f
            guard header & 0x80 == 0, flag & 0x70 == 0 else { fail("Invalid WebSocket frame from Codex."); return }
            var length = UInt64(header & 0x7f)
            var offset = 2
            if length == 126 || length == 127 {
                let size = length == 126 ? 2 : 8
                guard bytes.count >= offset + size else { return }
                length = bytes[(start + offset)..<(start + offset + size)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                offset += size
            }
            guard length <= UInt64(bytes.count - offset) else { return }
            let end = start + offset + Int(length)
            let payload = Data(bytes[(start + offset)..<end])
            bytes.removeSubrange(..<end)
            switch code {
            case 0, 1:
                fragments.append(payload)
                if flag & 0x80 != 0 {
                    let message = fragments
                    fragments.removeAll(keepingCapacity: true)
                    onText(message)
                }
            case 8:
                fail("Codex closed the control socket."); return
            case 9: frame(0xA, payload)
            case 0xA: break
            default: fail("Unexpected WebSocket frame from Codex."); return
            }
        }
    }

    private func frame(_ opcode: UInt8, _ payload: Data) {
        var result = Data([0x80 | opcode])
        switch payload.count {
        case 0..<126:
            result.append(0x80 | UInt8(payload.count))
        case 126...65535:
            result.append(0xfe)
            var size = UInt16(payload.count).bigEndian
            withUnsafeBytes(of: &size) { result.append(contentsOf: $0) }
        default:
            result.append(0xff)
            var size = UInt64(payload.count).bigEndian
            withUnsafeBytes(of: &size) { result.append(contentsOf: $0) }
        }
        let mask = (0..<4).map { _ in UInt8.random(in: .min ... .max) }
        result.append(contentsOf: mask)
        result.append(contentsOf: payload.enumerated().map { $0.element ^ mask[$0.offset % 4] })
        write(result)
    }
}
