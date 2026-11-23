import SwiftUI
import UniformTypeIdentifiers

struct FinOpsBillingView: View {
    @Environment(\.dismiss) private var dismiss
    let operations: OperationsCoordinator
    @State private var snapshots: [FinOpsBillingSnapshot] = []
    @State private var selected: String?
    @State private var importing = false
    @State private var reading = false
    @State private var error: String?

    private let dateStyle = Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Reported API Charges").font(.title2.bold())
                Spacer()
                Button("Import OpenAI Costs JSON…") { importing = true }.disabled(reading)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(16)
            Divider()
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary).padding(12)
            }
            if reading { ProgressView("Reading cost files…").padding(12) }
            if let snapshot = snapshots.first(where: { $0.id == selected }) {
                Picker("Import", selection: $selected) {
                    ForEach(snapshots) { data in
                        Text("\(data.fileNames.joined(separator: ", ")) · \(data.importedAt.formatted(date: .abbreviated, time: .shortened))")
                            .tag(Optional(data.id))
                    }
                }.padding(12)
                summary(snapshot)
                Table(snapshot.charges) {
                    TableColumn("From (UTC)") { Text(dateStyle.format($0.since)) }.width(108)
                    TableColumn("Project") { Text($0.project ?? "Unassigned").lineLimit(1) }
                    TableColumn("Line item") { Text($0.lineItem ?? "—").lineLimit(1) }
                    TableColumn("Reported amount") { row in
                        if let amount = row.amount, let currency = row.currency {
                            Text(amount.formatted(.currency(code: currency).precision(.fractionLength(2...6))))
                                .monospacedDigit()
                        } else {
                            Text("Unavailable").foregroundStyle(.secondary)
                        }
                    }.width(145)
                }
            } else {
                ContentUnavailableView("No API charges imported", systemImage: "doc.text")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 850, height: 570)
        .background(.background)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                guard !urls.isEmpty else { return }
                Task { await read(urls) }
            case .failure(let error): self.error = error.localizedDescription
            }
        }
        .task { await load() }
    }

    private func summary(_ snapshot: FinOpsBillingSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 15) {
                Text("Reported total").font(.headline)
                let totals = snapshot.totals
                if totals.isEmpty { Text("Unavailable").foregroundStyle(.secondary) }
                ForEach(totals.keys.sorted(), id: \.self) { currency in
                    if let amount = totals[currency] {
                        Text(amount.formatted(.currency(code: currency).precision(.fractionLength(2...6))))
                            .monospacedDigit()
                    }
                }
            }
            Text("\(snapshot.windowCount) imported windows · \(dateStyle.format(snapshot.since)) to \(dateStyle.format(snapshot.before)) UTC")
                .foregroundStyle(.secondary)
                .help("The last date is the exclusive end of the imported windows.")
            if !snapshot.includesLastPage {
                Label("The selected files do not include the final page.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            }
        }.padding(.horizontal, 14).padding(.bottom, 10)
    }

    private func load(preferred: String? = nil) async {
        do {
            snapshots = try await operations.finOpsBills()
            selected = preferred ?? selected ?? snapshots.first?.id
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func read(_ urls: [URL]) async {
        reading = true
        defer { reading = false }
        error = nil
        do {
            let snapshot = try await Task.detached(priority: .userInitiated) {
                try FinOpsBillingSnapshot.read(urls: urls)
            }.value
            try await operations.saveFinOpsBill(snapshot)
            await load(preferred: snapshot.id)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
