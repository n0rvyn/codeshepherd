import Charts
import SwiftUI
import UniformTypeIdentifiers

struct FinOpsView: View {
    @ObservedObject var telemetry: TelemetryStore
    let workspace: Workspace
    let operations: OperationsCoordinator
    @State private var source = FinOpsUsage.Source.codex
    @State private var loaded: (source: FinOpsUsage.Source, windows: [FinOpsUsage])?
    @State private var rates: [FinOpsRate] = []
    @State private var attribution: [FinOpsAttribution] = []
    @State private var showingPrices = false
    @State private var showingRules = false
    @State private var showingAttribution = false
    @State private var showingBilling = false
    @State private var filter = FinOpsReport.Filter()
    @State private var restrictDates = false
    @State private var since = Date.now
    @State private var through = Date.now
    @State private var exporting = false
    @State private var document: FinOpsCSV?
    @State private var error: String?

    private struct UsageRequest: Equatable {
        let source: FinOpsUsage.Source
        let revision: Int
    }

    private var usage: [FinOpsUsage] {
        guard let loaded, loaded.source == source else { return [] }
        return loaded.windows
    }

    private var sessions: FinOpsSessionIndex {
        FinOpsSessionIndex(threads: Set(workspace.sessions.keys).union(attribution.map(\.session)),
                           conversationIDs: workspace.sessions.compactMapValues(\.conversationID))
    }

    var body: some View {
        let report = makeReport()
        let costScale = report.groups.reduce(into: [String: Decimal]()) { scale, group in
            for (currency, estimate) in group.estimates {
                scale[currency] = max(scale[currency, default: 0], estimate)
            }
        }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("FinOps").font(.largeTitle.bold())
                    Spacer()
                    Button("Rules…") {
                        workspace.executionNoticeCount = 0
                        showingRules = true
                    }
                    Button("Prices…") { showingPrices = true }
                    Button("Attribution…") { showingAttribution = true }
                    Button("API Charges…") { showingBilling = true }
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                }
                Picker("Usage source", selection: $source) {
                    ForEach(FinOpsUsage.Source.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
                HStack(alignment: .top, spacing: 28) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Reported tokens").font(.headline)
                        Text("\(reported(.input, in: report.total)) input · \(reported(.output, in: report.total)) output")
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Estimated cost").font(.headline)
                        cost(report.total)
                    }
                }
                filters(report)
                if costScale.values.contains(where: { $0 > 0 }) {
                    costLegend
                }
                Divider()
                if report.groups.isEmpty {
                    ContentUnavailableView(usage.isEmpty ? "No model usage yet" : "No usage in this selection",
                                           systemImage: "chart.pie")
                        .frame(maxWidth: .infinity)
                }
                ForEach(report.groups) { group in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(group.id ?? missingLabel).font(.headline)
                            ForEach(group.costComponents.keys.sorted(), id: \.self) { currency in
                                if let maximum = costScale[currency], maximum > 0,
                                   let components = group.costComponents[currency] {
                                    costBar(currency: currency, components: components, maximum: maximum)
                                }
                            }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text("\(reported(.input, in: group)) input · \(reported(.output, in: group)) output")
                            Text("\(reported(.cached, in: group)) cached · \(reported(.cacheWrite, in: group)) cache writes")
                                .font(.caption)
                            if group.tokens[.reasoning] != nil {
                                Text("\(reported(.reasoning, in: group)) reasoning output").font(.caption)
                            }
                        }.foregroundStyle(.secondary)
                        VStack(alignment: .trailing, spacing: 4) { cost(group) }
                            .frame(minWidth: 120, alignment: .trailing)
                    }
                    Divider()
                }
                if !report.groups.isEmpty { cacheComparison(report.total) }
            }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
        }
        .task {
            await reloadPrices()
            await reloadAttribution()
        }
        .onChange(of: filter.dimension) { filter.ownership = .all }
        .onChange(of: source) {
            filter.ownership = .all
            if source == .codex && filter.dimension == .modality { filter.dimension = .model }
        }
        .task(id: UsageRequest(source: source, revision: telemetry.finOpsRevision)) {
            let selected = source
            do {
                let windows = try await telemetry.finOpsUsage(source: selected)
                guard !Task.isCancelled, selected == source else { return }
                loaded = (selected, windows)
            } catch {
                if !Task.isCancelled, selected == source { self.error = error.localizedDescription }
            }
        }
        .sheet(isPresented: $showingPrices, onDismiss: { Task { await reloadPrices() } }) {
            FinOpsPricesView(operations: operations, usage: usage, usageSource: source, rates: rates)
        }
        .sheet(isPresented: $showingRules) {
            ExecutionRulesView(operations: operations, workspace: workspace)
        }
        .sheet(isPresented: $showingAttribution, onDismiss: { Task { await reloadAttribution() } }) {
            FinOpsAttributionView(workspace: workspace, operations: operations, records: attribution,
                                  observedThreads: Set(usage.compactMap { sessions.exactThread($0.scope) }))
        }
        .sheet(isPresented: $showingBilling) { FinOpsBillingView(operations: operations) }
        .fileExporter(isPresented: $exporting, document: document, contentType: .commaSeparatedText,
                      defaultFilename: source == .codex ? "AgentTracter-FinOps.csv" : "AgentTracter-FinOps-OpenTelemetry.csv") { result in
            if case .failure(let error) = result { self.error = error.localizedDescription }
        }
    }

    private var missingLabel: String {
        switch filter.dimension {
        case .model: "Unknown model"
        case .modality: "Unspecified modality"
        default: "Unassigned"
        }
    }

    private func filters(_ report: FinOpsReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Group by", selection: $filter.dimension) {
                    ForEach(FinOpsReport.Dimension.allCases.filter { source == .openTelemetry || $0 != .modality }) {
                        Text($0.rawValue).tag($0)
                    }
                }.fixedSize()
                Picker("Show", selection: $filter.ownership) {
                    Text("All").tag(FinOpsReport.Ownership.all)
                    if report.hasUnassigned || filter.ownership == .unassigned {
                        Text(missingLabel).tag(FinOpsReport.Ownership.unassigned)
                    }
                    if case .label(let active) = filter.ownership, !report.availableLabels.contains(active) {
                        Text(active).tag(FinOpsReport.Ownership.label(active))
                    }
                    ForEach(report.availableLabels, id: \.self) { Text($0).tag(FinOpsReport.Ownership.label($0)) }
                }.fixedSize()
                Toggle("Filter export dates", isOn: $restrictDates).fixedSize()
                Spacer()
                Button("Export CSV…") {
                    document = FinOpsCSV(text: report.csv())
                    exporting = true
                }.disabled(report.rows.isEmpty)
            }
            if restrictDates {
                HStack {
                    DatePicker("From", selection: $since, displayedComponents: .date)
                    DatePicker("Through", selection: $through, displayedComponents: .date)
                }.fixedSize()
            }
        }
    }

    private func reported(_ token: FinOpsUsage.Token, in line: FinOpsReport.Line) -> String {
        line.tokens[token]?.formatted() ?? "—"
    }

    private static let costColors: [Color] = [.blue, .teal, .orange, .purple]

    private func cacheComparison(_ total: FinOpsReport.Line) -> some View {
        let reads = total.tokens[.cached]
        let writes = total.tokens[.cacheWrite]
        let maximum = NSDecimalNumber(decimal: max(reads ?? 0, writes ?? 0)).doubleValue
        return VStack(alignment: .leading, spacing: 8) {
            Text("Prompt Cache").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                cacheRow("Cache reads", tokens: reads, maximum: maximum, color: .teal)
                cacheRow("Cache writes", tokens: writes, maximum: maximum, color: .orange)
            }
        }
    }

    private func cacheRow(_ title: String, tokens: Decimal?, maximum: Double, color: Color) -> some View {
        let quantity = tokens.map { "\($0.formatted()) tokens" } ?? "Not reported"
        return GridRow {
            Text(title).accessibilityHidden(true)
            ZStack(alignment: .leading) {
                Rectangle().fill(.quaternary.opacity(0.45))
                if let tokens, tokens > 0, maximum > 0 {
                    Chart {
                        BarMark(x: .value("Tokens", NSDecimalNumber(decimal: tokens).doubleValue),
                                y: .value("Cache operation", title))
                            .foregroundStyle(color)
                    }
                    .chartXScale(domain: 0...maximum)
                    .chartXAxis(.hidden)
                    .chartYAxis(.hidden)
                }
            }
            .frame(minWidth: 90, maxWidth: .infinity)
            .frame(height: 10)
            .accessibilityHidden(true)
            Text(quantity).monospacedDigit().gridColumnAlignment(.trailing)
                .accessibilityLabel("\(title), \(quantity)")
        }.font(.callout)
    }

    private var costLegend: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { costLegendItems }
            VStack(alignment: .leading, spacing: 4) { costLegendItems }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Estimated cost breakdown")
    }

    private var costLegendItems: some View {
        ForEach(Array(zip(FinOpsEstimate.Component.allCases.indices, FinOpsEstimate.Component.allCases)),
                id: \.1) { index, component in
            Label {
                Text(component.rawValue)
            } icon: {
                Image(systemName: "circle.fill").foregroundStyle(Self.costColors[index])
            }
        }
    }

    private func costBar(currency: String, components: [FinOpsEstimate.Component: Decimal],
                         maximum: Decimal) -> some View {
        let categories = FinOpsEstimate.Component.allCases
        let amount = NSDecimalNumber(decimal: maximum).doubleValue
        let breakdown = categories.map { component in
            let exact = components[component, default: 0]
            return component.rawValue + " " + exact.formatted(.currency(code: currency).precision(.fractionLength(2...6)))
        }.joined(separator: ", ")
        return HStack(spacing: 8) {
            Text(currency).font(.caption.monospaced()).foregroundStyle(.secondary)
            Chart(categories) { component in
                let value = NSDecimalNumber(decimal: components[component, default: 0]).doubleValue
                BarMark(x: .value("Estimated cost", value), y: .value("Currency", currency), stacking: .standard)
                    .foregroundStyle(by: .value("Cost component", component.rawValue))
            }
            .chartForegroundStyleScale(domain: categories.map(\.rawValue), range: Self.costColors)
            .chartLegend(.hidden)
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartXScale(domain: 0...amount)
            .chartPlotStyle { $0.background(.quaternary.opacity(0.45)) }
            .frame(height: 10)
        }
        .frame(width: 230)
        .help(breakdown)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(currency) estimated cost breakdown. \(breakdown)")
    }

    @ViewBuilder
    private func cost(_ line: FinOpsReport.Line) -> some View {
        if line.estimates.isEmpty {
            Text("Unavailable").foregroundStyle(.secondary)
        }
        ForEach(line.estimates.keys.sorted(), id: \.self) { currency in
            if let amount = line.estimates[currency] {
                Text(amount.formatted(.currency(code: currency).precision(.fractionLength(2...6))))
                    .monospacedDigit()
            }
            if let savings = line.cacheSavings[currency], savings != 0 {
                let formatted = abs(savings).formatted(.currency(code: currency).precision(.fractionLength(2...6)))
                Text(savings > 0 ? "Cache savings \(formatted)" : "Cache premium \(formatted)")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if line.incomplete > 0 {
            Text("\(line.incomplete) usage windows without estimates")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func makeReport() -> FinOpsReport {
        var selection = filter
        let calendar = Calendar.current
        if restrictDates {
            selection.since = calendar.startOfDay(for: since)
            selection.before = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: through))
        }
        return FinOpsReport(usage: usage, rates: rates, attribution: attribution, sessions: sessions,
                            filter: selection, calendar: calendar)
    }

    private func reloadPrices() async {
        do { rates = try await operations.priceVersions() }
        catch { self.error = error.localizedDescription }
    }

    private func reloadAttribution() async {
        do { attribution = try await operations.finOpsAttribution() }
        catch { self.error = error.localizedDescription }
    }
}

private struct FinOpsCSV: FileDocument {
    static let readableContentTypes: [UTType] = [.commaSeparatedText]
    let text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents, let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        self.text = text
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

private struct FinOpsPricesView: View {
    @Environment(\.dismiss) private var dismiss
    let operations: OperationsCoordinator
    let usage: [FinOpsUsage]
    let usageSource: FinOpsUsage.Source
    @State var rates: [FinOpsRate]
    @State private var official: [OfficialPrice] = []
    @State private var selected: OfficialPrice?
    @State private var checkedAt: Date?
    @State private var checking = false
    @State private var saving = false
    @State private var error: String?
    @State private var model = ""
    @State private var account = ""
    @State private var provider = ""
    @State private var modality = ""
    @State private var effective = Date.now
    @State private var writeDuration = ""
    @State private var source = ""
    @State private var currency = "USD"
    @State private var input = ""
    @State private var cached = ""
    @State private var output = ""
    @State private var write = ""

    private var models: [String] { Set(usage.compactMap { $0.scope.model }).sorted() }
    private var accounts: [String] {
        Set(usage.filter { $0.scope.model == model }.compactMap { $0.scope.authentication }).sorted()
    }
    private var providers: [String] {
        Set(usage.compactMap { $0.scope.priceScope?.provider }).sorted()
    }
    private var modalities: [String] {
        let observed = usage.compactMap { $0.scope.modality }
        return Set(observed + ["text", "audio", "image", "video"]).sorted()
    }
    private var modalityScope: FinOpsRate.ModalityScope? {
        guard usageSource == .openTelemetry else { return nil }
        return .init(provider: provider.trimmingCharacters(in: .whitespacesAndNewlines),
                     modality: modality.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
    private var officialOptions: [OfficialPrice] {
        let modelID = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let scope = modalityScope
        return official.filter { $0.matches(modelID: modelID, scope: scope) }
    }
    private var effectiveMinute: Date {
        Calendar.current.dateInterval(of: .minute, for: effective)?.start ?? effective
    }
    private var activeVersion: FinOpsRate? {
        rates.first {
            $0.model == model.trimmingCharacters(in: .whitespacesAndNewlines) &&
            $0.authentication == account.trimmingCharacters(in: .whitespacesAndNewlines) &&
            $0.modalityScope == modalityScope &&
            $0.effectiveAt <= effectiveMinute
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Prices").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(18).background(.background)
            Divider()
            Form {
                Section("Usage to price") {
                    ComboBoxField(label: "Model", text: $model, suggestions: models)
                    ComboBoxField(label: "Account type", text: $account, suggestions: accounts)
                    if usageSource == .openTelemetry {
                        ComboBoxField(label: "Provider", text: $provider, suggestions: providers)
                        ComboBoxField(label: "Modality", text: $modality, suggestions: modalities)
                    }
                    DatePicker("Effective from", selection: $effective)
                }
                Section("Rates per million tokens") {
                    HStack {
                        Button("Check Official Prices") { Task { await check() } }.disabled(checking || saving)
                        if checking { ProgressView().controlSize(.small) }
                    }
                    if !officialOptions.isEmpty {
                        Picker("Official model and tier", selection: $selected) {
                            Text("Enter rates manually").tag(nil as OfficialPrice?)
                            ForEach(officialOptions) { option in
                                Text(option.label).tag(Optional(option))
                            }
                        }
                    } else if !official.isEmpty {
                        Text("No published rates for this model").foregroundStyle(.secondary)
                    }
                    if let selected {
                        Link("OpenAI API pricing", destination: URL(string: "https://developers.openai.com/api/docs/pricing")!)
                        if let checkedAt {
                            LabeledContent("Checked", value: checkedAt.formatted(date: .abbreviated, time: .shortened))
                        }
                        if !selected.writes.isEmpty {
                            Picker("Cache write duration", selection: $writeDuration) {
                                Text("Unspecified").tag("")
                                ForEach(selected.writes.keys.sorted(), id: \.self) { Text($0).tag($0) }
                            }
                        }
                    } else {
                        Group {
                            TextField("Price source", text: $source)
                            TextField("Currency", text: $currency)
                            TextField("Input", text: $input)
                            TextField("Cached input (optional)", text: $cached)
                            TextField("Output", text: $output)
                            TextField("Cache write input (optional)", text: $write)
                        }.textFieldStyle(.roundedBorder)
                    }
                }
                if let draft {
                    Section("Review price changes") {
                        Text(draft.currency + " per million tokens")
                        difference("Input", old: activeVersion?.input, new: draft.input)
                        difference("Cached input", old: activeVersion?.cachedInput, new: draft.cachedInput)
                        difference("Output", old: activeVersion?.output, new: draft.output)
                        difference("Cache write input", old: activeVersion?.cacheWrite, new: draft.cacheWrite)
                        if let activeVersion {
                            LabeledContent("Previous price", value: activeVersion.priceProfile ?? activeVersion.source)
                            if activeVersion.currency != draft.currency {
                                LabeledContent("Previous currency", value: activeVersion.currency)
                            }
                        }
                        Button("Confirm and Save Version") { Task { await save(draft) } }.disabled(saving || checking)
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
                if !rates.isEmpty {
                    Section("Price history") {
                        ForEach(rates) { rate in
                            VStack(alignment: .leading) {
                                Text([rate.model, rate.authentication, rate.modalityScope?.provider,
                                      rate.modalityScope?.modality.capitalized].compactMap { $0 }.joined(separator: " · "))
                                Text(rate.effectiveAt, format: .dateTime.year().month().day().hour().minute())
                                Text(rate.priceProfile ?? rate.source).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }.formStyle(.grouped)
        }.frame(width: 690, height: 650)
        .onChange(of: model) {
            if accounts.count == 1 { account = accounts[0] }
            validateSelection()
        }
        .onChange(of: modalityScope) { validateSelection() }
        .onChange(of: selected) { writeDuration = "" }
        .onAppear {
            if models.count == 1 { model = models[0] }
            if providers.count == 1 { provider = providers[0] }
        }
    }

    private func validateSelection() {
        if let selected, !officialOptions.contains(selected) { self.selected = nil }
    }

    private var draft: FinOpsRate? {
        let modelID = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let authentication = account.trimmingCharacters(in: .whitespacesAndNewlines)
        let rate: FinOpsRate
        if let selected {
            let profile = [selected.label, writeDuration.isEmpty ? nil : writeDuration + " cache writes"]
                .compactMap { $0 }.joined(separator: " · ")
            rate = FinOpsRate(model: modelID, authentication: authentication, currency: "USD",
                              effectiveAt: effectiveMinute, source: "OpenAI API pricing", officialSource: OfficialPrice.source,
                              priceProfile: profile, retrievedAt: checkedAt, modalityScope: modalityScope,
                              input: selected.input, cachedInput: selected.cachedInput, output: selected.output,
                              cacheWrite: selected.writes[writeDuration])
        } else {
            guard input.isEmpty || parse(input) != nil, output.isEmpty || parse(output) != nil,
                  cached.isEmpty || parse(cached) != nil,
                  write.isEmpty || parse(write) != nil else { return nil }
            rate = FinOpsRate(model: modelID, authentication: authentication, currency: currency.uppercased(),
                              effectiveAt: effectiveMinute, source: source, modalityScope: modalityScope,
                              input: parse(input), cachedInput: parse(cached), output: parse(output), cacheWrite: parse(write))
        }
        return rate.isValid ? rate : nil
    }

    private func parse(_ value: String) -> Decimal? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.allSatisfy({ $0.isNumber || $0 == "." }), value.filter({ $0 == "." }).count <= 1 else { return nil }
        return Decimal(string: value, locale: Locale(identifier: "en_US_POSIX"))
    }

    private func difference(_ title: String, old: Decimal?, new: Decimal?) -> some View {
        LabeledContent(title, value: "\(old?.formatted() ?? "—") → \(new?.formatted() ?? "—")")
    }

    private func check() async {
        checking = true
        defer { checking = false }
        error = nil
        official = []
        selected = nil
        checkedAt = nil
        do {
            let fetched = try await OfficialPrice.fetch()
            official = fetched
            checkedAt = .now
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save(_ price: FinOpsRate) async {
        saving = true
        defer { saving = false }
        error = nil
        do {
            try await operations.savePrice(price)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct ComboBoxField: View {
    let label: String
    @Binding var text: String
    let suggestions: [String]

    var body: some View {
        HStack {
            TextField(label, text: $text).textFieldStyle(.roundedBorder)
            if !suggestions.isEmpty {
                Menu {
                    ForEach(suggestions, id: \.self) { suggestion in
                        Button(suggestion) { text = suggestion }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                }.menuIndicator(.hidden).fixedSize().accessibilityLabel("Observed \(label.lowercased()) values")
            }
        }
    }
}
