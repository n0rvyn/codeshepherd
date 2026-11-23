import SwiftUI

struct ManagedProcessUsageView: View {
    let root: ManagedProcessIdentity?
    let mode: RPC.Mode?
    @State private var expanded = false
    @State private var measurement: Measurement?
    @State private var reading = false

    private struct Measurement {
        let sample: ManagedProcessUsage
        let cpuShares: [ManagedProcessIdentity: Double]
    }

    private var target: ManagedProcessIdentity? { expanded ? root : nil }

    var body: some View {
        GroupBox {
            DisclosureGroup("Process Usage", isExpanded: $expanded) {
                if let measurement, measurement.sample.processes.first?.id == root {
                    values(measurement)
                } else {
                    Text(message).foregroundStyle(.secondary).padding(.vertical, 6)
                }
            }
            .padding(4)
        }
        .task(id: target) { await monitor(target) }
    }

    private var message: String {
        if mode == .existing { return "The existing Codex server is outside this process monitor." }
        if mode == nil { return "No managed Codex server connected." }
        return reading ? "Reading processes…" : "The managed process is unavailable."
    }

    private func values(_ measurement: Measurement) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow {
                    Text("Process").frame(maxWidth: .infinity, alignment: .leading)
                    Text("CPU").help("100% represents one logical CPU over the sampling interval.")
                    Text("Resident Memory").help("Pages resident for each process. Shared pages can appear in more than one process.")
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                ForEach(measurement.sample.processes) { process in
                    GridRow {
                        HStack(spacing: 5) {
                            Text(process.name).lineLimit(1)
                            Text(process.id.pid.formatted(.number.grouping(.never))).foregroundStyle(.secondary)
                        }
                        .padding(.leading, CGFloat(min(process.depth, 8)) * 12)
                        Text(measurement.cpuShares[process.id]?.formatted(.percent.precision(.fractionLength(1))) ?? "—")
                            .gridColumnAlignment(.trailing)
                        Text(process.residentBytes.formatted(.byteCount(style: .memory)))
                            .gridColumnAlignment(.trailing)
                    }
                }
            }
            .monospacedDigit()
            if measurement.sample.incomplete {
                Text("Some processes changed or could not be read during this sample.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 8)
    }

    private func monitor(_ root: ManagedProcessIdentity?) async {
        measurement = nil
        reading = root != nil
        guard let root else { return }
        let sampler = ManagedProcessSampler()
        var previous: ManagedProcessUsage?
        while !Task.isCancelled {
            let sample = await sampler.sample(root: root)
            guard !Task.isCancelled, target == root else { return }
            reading = false
            if let sample {
                let before = Dictionary(uniqueKeysWithValues: (previous?.processes ?? []).map { ($0.id, $0) })
                let elapsed = sample.time - (previous?.time ?? sample.time)
                let rates = sample.processes.compactMap { process in
                    process.cpuShare(since: before[process.id], elapsed: elapsed).map { (process.id, $0) }
                }
                measurement = Measurement(sample: sample, cpuShares: Dictionary(uniqueKeysWithValues: rates))
            } else {
                measurement = nil
            }
            previous = sample
            try? await Task.sleep(for: .seconds(2))
        }
    }
}
