import Foundation

/// Offsets are zero-based boundaries. A zero-length unified range names the line
/// *before* an insertion, unlike a nonempty range which names its first line.
private struct PatchHunk {
    var offset: Int
    var before: [String]
    var after: [String]

    static func parse(_ text: String) -> [Self]? {
        let lines = text.components(separatedBy: "\n")
        var result: [Self] = []
        var i = 0, delta = 0, end = 0
        while i < lines.count {
            let header = lines[i]
            i += 1
            if header.isEmpty { continue }
            if result.isEmpty && (header.hasPrefix("--- ") || header.hasPrefix("+++ ")) { continue }
            let fields = header.split(separator: " ")
            guard fields.count >= 4, fields[0] == "@@", fields[3] == "@@" else { return nil }
            func range(_ field: Substring, _ sign: Character) -> (Int, Int)? {
                let parts = field.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
                guard field.first == sign, (1...2).contains(parts.count),
                      let n = Int32(parts[0]), n >= 0,
                      let count = parts.count == 1 ? 1 : Int32(parts[1]), count >= 0 else { return nil }
                return (Int(n) - (count == 0 ? 0 : 1), Int(count))
            }
            guard let (old, removed) = range(fields[1], "-"), let (new, inserted) = range(fields[2], "+"),
                  old >= end, old + delta == new else { return nil }
            var hunk = Self(offset: new, before: [], after: [])
            while i < lines.count && !lines[i].hasPrefix("@@ ") {
                let line = lines[i]
                i += 1
                if line.isEmpty && i == lines.count { break }
                if line == "\\ No newline at end of file" {
                    guard i >= 2, let previous = lines[i - 2].first else { return nil }
                    if previous != "+", let last = hunk.before.popLast() { hunk.before.append(String(last.dropLast())) }
                    if previous != "-", let last = hunk.after.popLast() { hunk.after.append(String(last.dropLast())) }
                    continue
                }
                let value = String(line.dropFirst()) + "\n"
                switch line.first {
                case " ": hunk.before.append(value); hunk.after.append(value)
                case "-": hunk.before.append(value)
                case "+": hunk.after.append(value)
                default: return nil
                }
            }
            guard removed == hunk.before.count, inserted == hunk.after.count else { return nil }
            result.append(hunk)
            end = old + removed
            delta += inserted - removed
        }
        return result.isEmpty ? nil : result
    }
}

private extension String {
    var fileLines: [String] {
        var lines = components(separatedBy: "\n")
        let last = lines.removeLast()
        return lines.map { $0 + "\n" } + (last.isEmpty ? [] : [last])
    }
}

/// Keep untouched spans as ranges. Even a hunk at line one million costs only
/// the lines actually reported. Never read a shared working tree to fill gaps.
private struct FilePatch {
    private enum Piece {
        case original(Range<Int>)
        case written(ArraySlice<String>)

        var count: Int {
            switch self {
            case .original(let range): range.count
            case .written(let lines): lines.count
            }
        }

        func split(at n: Int) -> [Piece] {
            switch self {
            case .original(let r):
                return [.original(r.prefix(n)), .original(r.dropFirst(n))]
            case .written(let lines):
                return [.written(lines.prefix(n)), .written(lines.dropFirst(n))]
            }
        }
    }

    private var pieces: [Piece] = []
    private var known: [Int: String] = [:]
    private var length = 0
    private var originalLength = 0
    private var complete = false
    private var deleted = false
    private var created = false
    var incomplete = false

    private mutating func boundary(_ offset: Int) -> Int {
        var remaining = offset
        for i in pieces.indices {
            if remaining == 0 { return i }
            if remaining < pieces[i].count {
                let parts = pieces[i].split(at: remaining)
                pieces.replaceSubrange(i...i, with: parts)
                return i + 1
            }
            remaining -= pieces[i].count
        }
        return pieces.count
    }

    private mutating func apply(_ h: PatchHunk) -> Bool {
        let end = h.offset + h.before.count
        if end > length {
            guard !complete else { return false }
            let next = originalLength + end - length
            pieces.append(.original(originalLength..<next))
            originalLength = next
            length = end
        }
        let start = boundary(h.offset)
        let stop = boundary(end)
        var lines = h.before.makeIterator()
        for piece in pieces[start..<stop] {
            switch piece {
            case .original(let range):
                for i in range {
                    guard let line = lines.next(), known[i] == nil || known[i] == line else { return false }
                    known[i] = line
                }
            case .written(let values):
                for value in values where lines.next() != value { return false }
            }
        }
        pieces.replaceSubrange(start..<stop, with: h.after.isEmpty ? [] : [.written(h.after[...])])
        length += h.after.count - h.before.count
        return true
    }

    mutating func append(_ kind: String, _ diff: String?, first: Bool) {
        guard !incomplete, let diff else { incomplete = true; return }
        switch kind {
        case "add":
            guard first || deleted else { incomplete = true; return }
            created = first
            deleted = false
            complete = true
            let lines = diff.fileLines
            pieces = lines.isEmpty ? [] : [.written(lines[...])]
            length = lines.count
        case "delete":
            let lines = diff.fileLines
            guard !deleted, (complete ? length == lines.count : length <= lines.count),
                  apply(.init(offset: 0, before: lines, after: [])) else { incomplete = true; return }
            deleted = true
            complete = true
        default:
            guard !deleted, let hunks = PatchHunk.parse(diff) else { incomplete = true; return }
            for hunk in hunks where !apply(hunk) { incomplete = true; return }
        }
    }

    func result(path: String, originalPath: String) -> SessionChanges.File? {
        var file = SessionChanges.File(path: path, originalPath: originalPath, incomplete: incomplete)
        if incomplete { return file }
        if created && deleted { return nil }
        file.kind = created ? "Added" : deleted ? "Deleted" : originalPath != path ? "Renamed" : nil
        var previous = 0, offset = 0
        var written: [String] = []
        func flush(_ until: Int) {
            let before = (previous..<until).compactMap { known[$0] }
            let after = written
            defer { previous = until; offset += after.count; written.removeAll(keepingCapacity: true) }
            guard before != after else { return }
            file.append(before: before, after: after, old: previous, new: offset)
        }
        for piece in pieces {
            switch piece {
            case .original(let range):
                flush(range.lowerBound)
                previous = range.upperBound
                offset += range.count
            case .written(let lines):
                written.append(contentsOf: lines)
            }
        }
        flush(originalLength)
        return file.kind == nil && file.diff.isEmpty ? nil : file
    }
}

struct SessionChanges {
    struct File: Identifiable {
        var id: String { path }
        let path: String
        let originalPath: String
        let incomplete: Bool
        var kind: String?
        var diff = ""
        var additions = 0
        var deletions = 0

        mutating func append(before: [String], after: [String], old: Int, new: Int) {
            var removed = Set<Int>(), inserted = Set<Int>()
            for change in after.difference(from: before) {
                switch change {
                case .remove(let i, _, _): removed.insert(i)
                case .insert(let i, _, _): inserted.insert(i)
                }
            }
            deletions += removed.count
            additions += inserted.count
            func range(_ start: Int, _ count: Int) -> String {
                "\(start + (count == 0 ? 0 : 1)),\(count)"
            }
            var i = 0, j = 0
            while i < before.count || j < after.count {
                if !removed.contains(i) && !inserted.contains(j) { i += 1; j += 1; continue }
                let a = i, b = j
                while removed.contains(i) { i += 1 }
                while inserted.contains(j) { j += 1 }
                diff += "@@ -\(range(old + a, i - a)) +\(range(new + b, j - b)) @@\n"
                for line in before[a..<i] { diff += "-" + line + (line.hasSuffix("\n") ? "" : "\n\\ No newline at end of file\n") }
                for line in after[b..<j] { diff += "+" + line + (line.hasSuffix("\n") ? "" : "\n\\ No newline at end of file\n") }
            }
        }
    }

    struct Report {
        let turn: String
        let time: Date
        let directory: String
        let changes: [JSONObject]
        let combined: String?
    }

    let files: [File]
    let history: [Report]
    private(set) var hasUnknownFiles = false

    init(reports: [Report]) {
        history = reports
        var patches: [String: FilePatch] = [:]
        var origins: [String: String] = [:]
        for report in reports {
            func path(_ value: String) -> String {
                guard report.directory.hasPrefix("/"), !value.hasPrefix("/") else { return value }
                return (report.directory as NSString).appendingPathComponent(value)
            }
            var seen: Set<String> = []
            let combined = Self.combinedChanges(report.combined, hasUnknownFiles: &hasUnknownFiles)
            if let raw = report.combined, !raw.isEmpty, report.changes.isEmpty && combined.isEmpty {
                hasUnknownFiles = true
            }
            for change in report.changes + combined {
                guard let name = change.string("path"), !name.isEmpty else { hasUnknownFiles = true; continue }
                let source = path(name)
                if change["combined"] != nil && seen.contains(source) { continue }
                let metadata = change.object("kind")
                let target = metadata?.string("move_path").map(path) ?? source
                seen.formUnion([source, target])
                let first = patches[source] == nil
                var patch = patches.removeValue(forKey: source) ?? FilePatch()
                let original = origins.removeValue(forKey: source) ?? source
                var diff = change.string("diff") ?? change.string("evaluationDiff")
                var kind = metadata?.string("type") ?? "update"
                if change["diff"] == nil, let text = diff {
                    let prefix = "Created file:\n"
                    if text.hasPrefix(prefix) { kind = "add"; diff = String(text.dropFirst(prefix.count)) }
                    if text == "Created an empty file." { kind = "add"; diff = "" }
                }
                if patches[target] != nil { patch.incomplete = true }
                if target == source || diff != "" { patch.append(kind, diff, first: first) }
                patches[target] = patch
                origins[target] = original
            }
        }
        files = patches.compactMap { path, patch in
            patch.result(path: path, originalPath: origins[path] ?? path)
        }.sorted { $0.path < $1.path }
    }

    // Git quotes paths as bytes. One octal escape may encode just part of a UTF-8 scalar.
    private static func headerPath(_ line: String, prefix: String) -> String? {
        let field = line.utf8.dropFirst(4).prefix { $0 != UInt8(ascii: "\t") }
        let quoted = field.first == UInt8(ascii: "\"")
        if quoted && field.last != UInt8(ascii: "\"") { return nil }
        let value = quoted ? field.dropFirst().dropLast() : field
        guard value.starts(with: prefix.utf8) else { return nil }
        let path = value.dropFirst(prefix.utf8.count)
        guard !path.isEmpty, !path.contains(0) else { return nil }
        if !quoted { return String(decoding: path, as: UTF8.self) }

        var bytes: [UInt8] = []
        var input = path.makeIterator()
        while let byte = input.next() {
            guard byte != UInt8(ascii: "\"") else { return nil }
            guard byte == UInt8(ascii: "\\") else { bytes.append(byte); continue }
            guard let escaped = input.next() else { return nil }
            switch Unicode.Scalar(escaped) {
            case "\"", "\\": bytes.append(escaped)
            case "a": bytes.append(7)
            case "b": bytes.append(8)
            case "t": bytes.append(9)
            case "n": bytes.append(10)
            case "v": bytes.append(11)
            case "f": bytes.append(12)
            case "r": bytes.append(13)
            case "0"..."3":
                guard let b = input.next(), let c = input.next(),
                      let octet = UInt8(String(decoding: [escaped, b, c], as: UTF8.self), radix: 8),
                      octet != 0 else { return nil }
                bytes.append(octet)
            default: return nil
            }
        }
        return String(validating: bytes, as: UTF8.self)
    }

    // Turn notifications replace earlier snapshots. Only use them for files with
    // no structured edit in that turn, so one edit cannot be counted twice.
    private static func combinedChanges(_ diff: String?, hasUnknownFiles: inout Bool) -> [JSONObject] {
        guard let diff else { return [] }
        let sections = ("\n" + diff).components(separatedBy: "\ndiff --git ").dropFirst()
        let changes: [JSONObject] = sections.compactMap { section in
            let lines = section.components(separatedBy: "\n")
            let header = lines.prefix { !$0.hasPrefix("@@ ") }
            let old = header.first { $0.hasPrefix("--- ") }.flatMap { headerPath($0, prefix: "a/") }
            let new = header.first { $0.hasPrefix("+++ ") }.flatMap { headerPath($0, prefix: "b/") }
            guard old != nil || header.contains("--- /dev/null"),
                  new != nil || header.contains("+++ /dev/null"),
                  let path = old ?? new else { return nil }
            var metadata: JSONObject = ["type": "update"]
            var body = lines.dropFirst(header.count).joined(separator: "\n")
            if old == nil || new == nil {
                guard let hunks = PatchHunk.parse(body), hunks.count == 1 else { return nil }
                metadata["type"] = old == nil ? "add" : "delete"
                body = (old == nil ? hunks[0].after : hunks[0].before).joined()
            } else if old != new { metadata["move_path"] = new }
            return ["combined": true, "path": path, "kind": metadata, "diff": body]
        }
        if changes.count != sections.count { hasUnknownFiles = true }
        return changes
    }
}

struct SessionReview: Identifiable {
    enum State: String {
        case running = "Review in progress"
        case clean = "No review findings"
        case complete = "Review complete"
        case failed = "Review failed"
        case interrupted = "Review interrupted"
        case missing = "Review result unavailable"
    }

    struct Finding {
        let title: String
        let detail: String
        let location: String?

        init(_ text: String) {
            let rows = text.split(separator: "\n", maxSplits: 1)
            let heading = String(rows.first ?? "")
            let parts = heading.components(separatedBy: " — ")
            if parts.count == 2, parts[1].range(of: #":[0-9]+(?:-[0-9]+)?$"#, options: .regularExpression) != nil {
                title = parts[0]
                location = parts[1]
            } else {
                title = heading
                location = nil
            }
            detail = rows.count == 2 ? String(rows[1]) : ""
        }
    }

    let id: String
    let date: Date
    let state: State
    let findings: [Finding]
    let summary: String?

    init(id: String, date: Date, status: String?, exited: String?, messages: [String]) {
        self.id = id
        self.date = date
        let exitText = exited?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let result = exitText.isEmpty ? messages.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines) : exitText
        let clean = ["no findings", "no findings.", "no review findings", "no review findings."].contains(result.lowercased())
        if status == "failed" { state = .failed }
        else if status == "interrupted" { state = .interrupted }
        else if exited == nil && (status == nil || status == "inProgress") { state = .running }
        else if clean { state = .clean }
        else if result.isEmpty { state = .missing }
        else { state = .complete }

        // Only promote explicit review headings. Keep free-form verdicts verbatim.
        var groups: [String] = []
        var intro: [String] = []
        for line in result.components(separatedBy: "\n") {
            if line.range(of: #"^\s*(?:[-*] )?\[P[0-9]+\]\s+"#, options: .regularExpression) != nil {
                groups.append(line.hasPrefix("- ") || line.hasPrefix("* ") ? String(line.dropFirst(2)) : line)
            } else if groups.isEmpty {
                intro.append(line)
            } else {
                groups[groups.count - 1] += "\n" + line
            }
        }
        findings = groups.map { Finding($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let text = intro.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        summary = text.isEmpty || clean ? nil : text
    }
}
