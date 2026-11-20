import SwiftUI

struct EvidenceLineage {
    struct Field: Hashable {
        let thread: String
        let turn: String
        let response: String
        let pointer: String

        init(_ link: EvidenceFieldLink) {
            thread = link.thread
            turn = link.turn
            response = link.response
            pointer = link.pointer
        }
    }

    let snapshots: [SourceEvidence]
    let reads: [EvidenceRead]
    let fields: [Field]
    let sourceIndices: [UUID: Int]
    let readIndices: [UUID: Int]
    let intactSources: Set<UUID>
    let fieldReads: [Field: Set<UUID>]

    init(_ library: EvidenceLibrary) {
        let snapshots = Dictionary(grouping: library.snapshots, by: \.id).values
            .compactMap { $0.count == 1 ? $0.first : nil }
            .sorted { ($0.title, $0.version, $0.saved) < ($1.title, $1.version, $1.saved) }
        let sourceIndices = Dictionary(uniqueKeysWithValues: snapshots.enumerated().map { ($0.element.id, $0.offset) })
        let reads = Dictionary(grouping: library.reads, by: \.id).values
            .compactMap { $0.count == 1 ? $0.first : nil }
            .sorted { (sourceIndices[$0.evidence] ?? .max, $0.time) < (sourceIndices[$1.evidence] ?? .max, $1.time) }
        let readIndices = Dictionary(uniqueKeysWithValues: reads.enumerated().map { ($0.element.id, $0.offset) })
        let intactSources = Set(snapshots.lazy.filter(\.excerptIsIntact).map(\.id))
        let fields = Set(library.links.map(Field.init))
        var fieldReads: [Field: Set<UUID>] = [:]
        for link in library.links {
            guard let readIndex = readIndices[link.read] else { continue }
            let read = reads[readIndex]
            guard read.status == .returned, read.thread == link.thread, read.turn == link.turn,
                  let sourceIndex = sourceIndices[read.evidence], intactSources.contains(read.evidence),
                  snapshots[sourceIndex].excerptDigest == read.resultDigest else { continue }
            fieldReads[Field(link), default: []].insert(read.id)
        }
        self.snapshots = snapshots
        self.reads = reads
        self.fields = fields.sorted {
            ($0.thread, $0.turn, $0.response, $0.pointer) < ($1.thread, $1.turn, $1.response, $1.pointer)
        }
        self.sourceIndices = sourceIndices
        self.readIndices = readIndices
        self.intactSources = intactSources
        self.fieldReads = fieldReads
    }

    func sources(for field: Field) -> [SourceEvidence] {
        let ids = Set((fieldReads[field] ?? []).compactMap { readIndices[$0].map { reads[$0].evidence } })
        return snapshots.filter { ids.contains($0.id) }
    }
}

struct SourceEvidenceGraph: View {
    let lineage: EvidenceLineage
    @Binding var selection: EvidenceLineage.Field?

    private let nodeWidth: CGFloat = 205
    private let rowHeight: CGFloat = 76
    private let topRow: CGFloat = 66

    private var selected: EvidenceLineage.Field? {
        selection.flatMap { lineage.fields.contains($0) ? $0 : nil }
    }

    var body: some View {
        if lineage.snapshots.isEmpty && lineage.reads.isEmpty && lineage.fields.isEmpty {
            ContentUnavailableView("No source evidence", systemImage: "point.3.connected.trianglepath")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                ScrollView { diagram }
                    .frame(maxHeight: .infinity)
                Divider()
                details
            }
        }
    }

    private var diagram: some View {
        let height = topRow + CGFloat(max(lineage.snapshots.count, lineage.reads.count, lineage.fields.count) - 1) * rowHeight + 44
        let selectedReads = selected.flatMap { lineage.fieldReads[$0] } ?? []
        let selectedSources = Set(selected.map { lineage.sources(for: $0).map(\.id) } ?? [])
        return GeometryReader { geometry in
            let width = geometry.size.width
            let columns = [width * 0.17, width * 0.5, width * 0.83]
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    for (index, read) in lineage.reads.enumerated() {
                        guard let source = lineage.sourceIndices[read.evidence] else { continue }
                        edge(context, from: columns[0], row: source, to: columns[1], row: index,
                             highlighted: selectedReads.contains(read.id), pending: read.status == .prepared)
                    }
                    for (index, field) in lineage.fields.enumerated() {
                        for read in lineage.fieldReads[field] ?? [] {
                            guard let source = lineage.readIndices[read] else { continue }
                            edge(context, from: columns[1], row: source, to: columns[2], row: index,
                                 highlighted: selected == field)
                        }
                    }
                }.accessibilityHidden(true)
                heading("Source versions", at: columns[0])
                heading("Session reads", at: columns[1])
                heading("Output fields", at: columns[2])
                ForEach(Array(lineage.snapshots.enumerated()), id: \.element.id) { index, source in
                    let intact = lineage.intactSources.contains(source.id)
                    node(source.label, intact ? lines(source) : "Excerpt digest mismatch",
                         selected: selectedSources.contains(source.id))
                        .position(x: columns[0], y: row(index))
                }
                ForEach(Array(lineage.reads.enumerated()), id: \.element.id) { index, read in
                    let name = lineage.sourceIndices[read.evidence].map { lineage.snapshots[$0].title } ?? "Source unavailable"
                    node(name, read.status == .returned ? "Returned to Codex" : "Delivery unconfirmed",
                         selected: selectedReads.contains(read.id))
                        .position(x: columns[1], y: row(index))
                }
                ForEach(Array(lineage.fields.enumerated()), id: \.element) { index, field in
                    Button { selection = field } label: {
                        node(field.pointer, "Response " + field.response.prefix(12), selected: selected == field,
                             monospaced: true)
                            .contentShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(field.pointer + ", response " + field.response)
                    .accessibilityAddTraits(selected == field ? .isSelected : [])
                    .position(x: columns[2], y: row(index))
                }
            }
        }
        .frame(height: height)
        .padding(.horizontal, 12)
    }

    private var details: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let selected {
                    Text(selected.pointer).font(.system(.headline, design: .monospaced))
                    LabeledContent("Response digest", value: selected.response)
                        .font(.caption).textSelection(.enabled)
                    let sources = lineage.sources(for: selected)
                    if sources.isEmpty {
                        Text("No verified source excerpts").foregroundStyle(.secondary)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 285), alignment: .topLeading)], alignment: .leading) {
                        ForEach(sources) { source in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(source.label).font(.subheadline.weight(.semibold))
                                Text(lines(source)).font(.caption).foregroundStyle(.secondary)
                                Text(source.excerpt).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                } else {
                    Text(lineage.fields.isEmpty ? "No linked output fields" : "Select an output field")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }.frame(height: selected == nil ? 58 : 215)
    }

    private func row(_ index: Int) -> CGFloat { topRow + CGFloat(index) * rowHeight }

    private func heading(_ title: String, at position: CGFloat) -> some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            .frame(width: nodeWidth, alignment: .leading).position(x: position, y: 21)
    }

    private func lines(_ source: SourceEvidence) -> String {
        source.firstLine == source.lastLine ? "Line \(source.firstLine)" : "Lines \(source.firstLine)–\(source.lastLine)"
    }

    private func node(_ title: String, _ subtitle: String, selected: Bool, monospaced: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(.body, design: monospaced ? .monospaced : .default).weight(.semibold))
                .lineLimit(1).truncationMode(.middle)
            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(width: nodeWidth, height: 51, alignment: .leading)
        .background(selected ? Color.teal.opacity(0.1) : Color(nsColor: .controlBackgroundColor),
                    in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.teal : Color.secondary.opacity(0.25)))
    }

    private func edge(_ context: GraphicsContext, from startX: CGFloat, row startRow: Int,
                      to endX: CGFloat, row endRow: Int, highlighted: Bool, pending: Bool = false) {
        let start = CGPoint(x: startX + nodeWidth / 2, y: row(startRow))
        let end = CGPoint(x: endX - nodeWidth / 2 - 3, y: row(endRow))
        let middle = (start.x + end.x) / 2
        var line = Path()
        line.move(to: start)
        line.addCurve(to: end, control1: CGPoint(x: middle, y: start.y), control2: CGPoint(x: middle, y: end.y))
        let tint: Color = highlighted ? .teal : .secondary.opacity(0.5)
        let width: CGFloat = highlighted ? 2 : 1
        context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: width, dash: pending ? [3, 3] : []))
        var arrow = Path()
        arrow.move(to: CGPoint(x: end.x - 4, y: end.y - 4))
        arrow.addLine(to: end)
        arrow.addLine(to: CGPoint(x: end.x - 4, y: end.y + 4))
        context.stroke(arrow, with: .color(tint), lineWidth: width)
    }
}
