import CryptoKit
import Foundation

struct EvidenceFile: Sendable {
    let lines: [String]
    let digest: String

    init(data: Data) throws {
        guard let text = String(data: data, encoding: .utf8), !text.isEmpty,
              !text.unicodeScalars.contains(where: { $0.value == 0 }) else {
            throw SourceEvidenceError.invalidText
        }
        lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        digest = SourceEvidence.hash(data)
    }

    static func read(_ url: URL) throws -> Self {
        let opened = url.startAccessingSecurityScopedResource()
        defer { if opened { url.stopAccessingSecurityScopedResource() } }
        return try Self(data: Data(contentsOf: url))
    }

    func excerpt(first: Int, last: Int) throws -> String {
        guard first > 0, last >= first, last <= lines.count else { throw SourceEvidenceError.invalidRange }
        return lines[(first - 1)..<last].joined(separator: "\n")
    }
}

struct SourceEvidence: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let source: UUID
    let version: Int
    let title: String
    let saved: Date
    let firstLine: Int
    let lastLine: Int
    let fileDigest: String
    let excerptDigest: String
    let excerpt: String

    var label: String { "\(title) · v\(version)" }

    init(file: EvidenceFile, source: UUID, version: Int, title: String, first: Int, last: Int) throws {
        let excerpt = try file.excerpt(first: first, last: last)
        let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !label.isEmpty else {
            throw SourceEvidenceError.invalidText
        }
        try Self.checkShareable(label)
        try Self.checkShareable(excerpt)
        id = UUID()
        self.source = source
        self.version = version
        self.title = label
        saved = .now
        firstLine = first
        lastLine = last
        fileDigest = file.digest
        excerptDigest = Self.hash(Data(excerpt.utf8))
        self.excerpt = excerpt
    }

    var excerptIsIntact: Bool { Self.hash(Data(excerpt.utf8)) == excerptDigest }

    func matchesFile(_ file: EvidenceFile) -> Bool {
        guard file.digest == fileDigest,
              let candidate = try? file.excerpt(first: firstLine, last: lastLine) else { return false }
        return Self.hash(Data(candidate.utf8)) == excerptDigest && excerptIsIntact
    }

    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    static func checkShareable(_ text: String) throws {
        let credential = #"(?im)-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----|\b(?:sk-(?:proj-)?[A-Za-z0-9_-]{12,}|gh[pousr]_[A-Za-z0-9]{16,}|github_pat_[A-Za-z0-9_]{18,}|AKIA[A-Z0-9]{16}|xox[baprs]-[A-Za-z0-9-]{12,})\b|\bAuthorization\s*:\s*(?:Bearer|Basic)\s+\S+|\b(?:password|secret|access[_-]?token|api[_-]?key)\s*[:=]\s*["']?[^\s"']+"#
        guard text.range(of: credential, options: .regularExpression) == nil else {
            throw SourceEvidenceError.credential
        }
    }
}

struct EvidenceRead: Codable, Identifiable, Sendable {
    enum Status: String, Codable, Sendable {
        case prepared, returned
    }

    let id: UUID
    let evidence: UUID
    let thread: String
    let turn: String
    let callDigest: String
    let resultDigest: String
    let time: Date
    var status: Status

    init(evidence: SourceEvidence, thread: String, turn: String, callID: String) {
        id = UUID()
        self.evidence = evidence.id
        self.thread = thread
        self.turn = turn
        callDigest = SourceEvidence.hash(Data(callID.utf8))
        resultDigest = evidence.excerptDigest
        time = .now
        status = .prepared
    }
}

struct EvidenceLibrary: Sendable {
    var snapshots: [SourceEvidence] = []
    var reads: [EvidenceRead] = []
    var links: [EvidenceFieldLink] = []
}

enum SourceEvidenceError: LocalizedError {
    case invalidText, invalidRange, credential, unavailable, integrity, duplicate, invalidField

    var errorDescription: String? {
        switch self {
        case .invalidText: "Choose UTF-8 text with a nonempty excerpt and title."
        case .invalidRange: "Choose a valid range of source lines."
        case .credential: "The excerpt or title appears to contain a credential. Choose a smaller range or a redacted source."
        case .unavailable: "That evidence version is unavailable for this session."
        case .integrity: "The saved excerpt does not match its recorded digest."
        case .duplicate: "This evidence read was already recorded."
        case .invalidField: "Choose a final response containing JSON and enter a valid field pointer."
        }
    }
}

struct EvidenceFieldLink: Codable, Identifiable, Sendable {
    let id: UUID
    let read: UUID
    let thread: String
    let turn: String
    let response: String
    let responseDigest: String
    let pointer: String
    let valueDigest: String
    let linked: Date

    init(read: EvidenceRead, response: RunResponse, pointer: String) throws {
        guard read.status == .returned, read.thread == response.thread, read.turn == response.turn else {
            throw SourceEvidenceError.unavailable
        }
        try SourceEvidence.checkShareable(pointer)
        let value = try Self.resolve(pointer, in: response.text)
        id = UUID()
        self.read = read.id
        thread = read.thread
        turn = read.turn
        self.response = SourceEvidence.hash(Data(response.id.utf8))
        responseDigest = SourceEvidence.hash(Data(response.text.utf8))
        self.pointer = pointer
        valueDigest = SourceEvidence.hash(value)
        linked = .now
    }

    static func resolve(_ pointer: String, in text: String) throws -> Data {
        let data = Data(text.utf8)
        guard pointer.hasPrefix("/"), hasDistinctKeys(data),
              var value = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else {
            throw SourceEvidenceError.invalidField
        }
        for component in pointer.dropFirst().split(separator: "/", omittingEmptySubsequences: false) {
            guard component.range(of: #"~(?:[^01]|$)"#, options: .regularExpression) == nil else {
                throw SourceEvidenceError.invalidField
            }
            let key = component.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
            if let object = value as? JSONObject,
               let next = object.first(where: { $0.key.utf8.elementsEqual(key.utf8) })?.value {
                value = next
            } else if let array = value as? [Any], let position = Int(key), String(position) == key,
                      array.indices.contains(position) {
                value = array[position]
            } else {
                throw SourceEvidenceError.invalidField
            }
        }
        return try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys])
    }

    func matchesResponse(_ item: RunResponse) -> Bool {
        guard thread == item.thread, turn == item.turn,
              response == SourceEvidence.hash(Data(item.id.utf8)),
              responseDigest == SourceEvidence.hash(Data(item.text.utf8)),
              let value = try? Self.resolve(pointer, in: item.text) else { return false }
        return SourceEvidence.hash(value) == valueDigest
    }

    // Foundation's JSON dictionary cannot report duplicate or canonically equivalent keys after decoding.
    private static func hasDistinctKeys(_ data: Data) -> Bool {
        let bytes = Array(data)
        let decoder = JSONDecoder()
        var scopes: [Set<String>?] = []
        var cursor = 0
        while cursor < bytes.count {
            switch bytes[cursor] {
            case 0x7B: scopes.append([])
            case 0x5B: scopes.append(nil)
            case 0x7D, 0x5D:
                guard !scopes.isEmpty else { return false }
                scopes.removeLast()
            case 0x22:
                let start = cursor
                cursor += 1
                while cursor < bytes.count && bytes[cursor] != 0x22 {
                    cursor += bytes[cursor] == 0x5C ? 2 : 1
                }
                guard cursor < bytes.count else { return false }
                var separator = cursor + 1
                while separator < bytes.count, [0x09, 0x0A, 0x0D, 0x20].contains(bytes[separator]) { separator += 1 }
                if separator < bytes.count, bytes[separator] == 0x3A {
                    guard let scope = scopes.popLast(), var keys = scope,
                          let name = try? decoder.decode(String.self, from: Data(bytes[start...cursor])),
                          keys.insert(name).inserted else { return false }
                    scopes.append(keys)
                }
            default: break
            }
            cursor += 1
        }
        return scopes.isEmpty
    }
}

enum EvidenceTool {
    static let name = "agenttracter_read_evidence"

    static func specification(for snapshots: [SourceEvidence]) -> JSONObject {
        let catalog = snapshots.map { "\($0.label) = \($0.id.uuidString)" }.joined(separator: "\n")
        return [
            "type": "function",
            "name": name,
            "description": "Read one source excerpt explicitly shared with this session. Cite its evidence ID and line range.\n" + catalog,
            "inputSchema": [
                "type": "object", "additionalProperties": false, "required": ["evidence_id"],
                "properties": ["evidence_id": ["type": "string", "enum": snapshots.map { $0.id.uuidString }]]
            ]
        ]
    }

    static func failure(_ message: String) -> JSONObject {
        ["success": false, "contentItems": [["type": "inputText", "text": message]]]
    }

    static func result(_ snapshot: SourceEvidence, read: EvidenceRead) -> JSONObject {
        let metadata: JSONObject = [
            "evidence_id": snapshot.id.uuidString, "read_id": read.id.uuidString,
            "source_title": snapshot.title, "source_version": snapshot.version,
            "first_line": snapshot.firstLine, "last_line": snapshot.lastLine,
            "source_digest": snapshot.fileDigest, "result_digest": read.resultDigest, "excerpt": snapshot.excerpt
        ]
        return ["success": true, "contentItems": [["type": "inputText", "text": metadata.formattedJSON]]]
    }
}
