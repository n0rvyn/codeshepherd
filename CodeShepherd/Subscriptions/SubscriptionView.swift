import CoreText
import SwiftUI

struct SubscriptionButton: View {
    let monitor: SubscriptionMonitor
    @State private var presented = false

    private var summary: String {
        func line(_ name: String, _ source: SubscriptionSource) -> String {
            guard let report = source.report, !report.stale(monitor.now), !report.windows.isEmpty else { return name + "   —" }
            let values = report.windows.map { window in
                window.duration + " " + (window.resetPassed(at: monitor.now) ? "—" : quotaPercent(window.remaining))
            }
            return "\(name)   \(values.joined(separator: "  /  "))"
        }
        let heading = monitor.iconProviders.count == 1 ? String(localized: "Remaining quota") : String(localized: "Remaining · left / right")
        let lines = monitor.providers.filter { monitor.iconProviders.contains($0.id) }.map { line($0.id.title, $0.source) }
        return ([heading] + lines).joined(separator: "\n")
    }

    var body: some View {
        Button {
            presented.toggle()
            if presented { monitor.refresh(force: true) }
        } label: {
            SplitQuotaIcon(readings: monitor.iconReadings)
                .frame(width: Theme.Sidebar.iconWidth, height: Theme.Sidebar.iconWidth)
                .foregroundStyle(presented ? Color.primary : Color.secondary)
                .frame(width: Theme.Quota.buttonWidth, height: Theme.Quota.buttonHeight)
                .background(.primary.opacity(presented ? 0.08 : 0), in: RoundedRectangle(cornerRadius: Theme.Sidebar.rowRadius))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).sessionControlHover()
        .help(summary)
        .accessibilityIdentifier("subscriptions.open")
        .accessibilityLabel("Subscription usage")
        .accessibilityValue(summary)
        .popover(isPresented: $presented, arrowEdge: .trailing) {
            SubscriptionPanel(monitor: monitor) { presented = false }
        }
    }
}

struct SplitQuotaIcon: View {
    let readings: [Double?]

    var body: some View {
        Canvas { context, size in
            let radius = size.width * 0.3875
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            for (side, amount) in readings.enumerated() {
                let start = readings.count == 1 ? -90.0 : (side == 0 ? 105.0 : 75.0)
                let sweep = readings.count == 1 ? 360.0 : (side == 0 ? 150.0 : -150.0)
                func arc(_ fraction: Double) -> Path {
                    var path = Path()
                    path.addArc(center: center, radius: radius, startAngle: .degrees(start),
                                endAngle: .degrees(start + sweep * fraction), clockwise: side == 1)
                    return path
                }
                context.stroke(arc(1), with: .color(.primary.opacity(0.2)),
                               style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: amount == nil ? [0.2, 4.9] : []))
                if let amount {
                    context.stroke(arc(max(0.01, amount / 100)),
                                   with: amount == 0 ? .color(.orange) : .foreground,
                                   style: StrokeStyle(lineWidth: 2, lineCap: .round))
                }
            }
        }
    }
}

private func quotaPercent(_ value: Double) -> String {
    if value > 0 && value < 1 { return "<1%" }
    if value < 100 && value > 99 { return ">99%" }
    return (value / 100).formatted(.percent.precision(.fractionLength(0)))
}

extension SubscriptionMonitor {
    var menuBarReadout: MenuBarReadout {
        MenuBarReadout(readings: showsMenuBarPercentages ? iconReadings : [])
    }
}

struct MenuBarReadout {
    private let parts: [String]

    init(readings: [Double?]) {
        let values = readings.map { reading -> [String] in
            let value = reading.map(quotaPercent) ?? "—"
            if let first = value.first, first == "<" || first == ">" {
                return [String(first), String(value.dropFirst())]
            }
            return [value]
        }
        parts = Array(values.joined(separator: [" · "]))
    }

    var text: String? { parts.isEmpty ? nil : parts.joined() }
    var label: String { text.map { "CodeShepherd, \($0)" } ?? "CodeShepherd" }

    // MenuBarExtra discards stack spacing and baseline offsets. Draw one template
    // so the system can tint it while we center the visible ink of each part.
    @MainActor
    func image(mark: NSImage) -> NSImage {
        let size = mark.size
        var x = size.width + (parts.isEmpty ? 0 : Theme.Quota.menuBarGap)
        let runs = parts.map { part in
            let line = CTLineCreateWithAttributedString(NSAttributedString(
                string: part, attributes: [.font: Theme.Quota.menuBarFont, .foregroundColor: NSColor.black]
            ))
            let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            let origin = CGPoint(x: x, y: size.height / 2 - bounds.midY)
            x += CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            return (line, origin)
        }
        let image = NSImage(size: NSSize(width: ceil(x), height: size.height), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            mark.draw(in: NSRect(origin: .init(x: 0, y: Theme.Quota.menuBarMarkOffset), size: size))
            context.textMatrix = .identity
            for (line, origin) in runs {
                context.textPosition = origin
                CTLineDraw(line, context)
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = label
        return image
    }
}

struct SubscriptionMenuLabel: View {
    let monitor: SubscriptionMonitor

    var body: some View {
        let readout = monitor.menuBarReadout
        if let mark = NSImage(named: "MenuBarIcon") {
            Image(nsImage: readout.image(mark: mark)).accessibilityLabel(Text(verbatim: readout.label))
        } else {
            Text(verbatim: readout.label)
        }
    }
}

private struct PaceBar: View {
    let remaining: Double
    let reference: Double?
    let tint: Color
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.14)).frame(height: Theme.Quota.barHeight)
                Capsule().fill(tint).frame(width: proxy.size.width * remaining / 100, height: Theme.Quota.barHeight)
                if let reference {
                    Capsule().fill(.primary).frame(width: 1.5, height: 10)
                        .offset(x: (proxy.size.width - 1.5) * reference / 100)
                }
            }.frame(height: Theme.Quota.barHeight)
        }.frame(height: Theme.Quota.barHeight).accessibilityHidden(true)
    }
}

struct SubscriptionPanel: View {
    let monitor: SubscriptionMonitor
    var close: (() -> Void)? = nil
    @State private var settings = false

    var body: some View {
        if let close {
            content
                .padding(.horizontal, Theme.Quota.inset).padding(.vertical, Theme.Quota.rowGap)
                .frame(width: Theme.Quota.width)
                .onExitCommand { if settings { settings = false } else { close() } }
        } else {
            // The menu bar already provides the outer frame and dismissal.
            content.onDisappear { settings = false }
        }
    }

    private var content: some View {
        VStack(spacing: 12) {
            HStack {
                Text(settings ? "Usage settings" : "Remaining quota")
                    .font(close == nil ? .headline : .title3.bold())
                Spacer()
                if settings {
                    Button("Done") { settings = false }.buttonStyle(SessionActionStyle()).sessionActionSurface()
                } else {
                    Button("Usage settings", systemImage: "slider.horizontal.3") { settings = true }
                        .accessibilityIdentifier("subscriptions.settings")
                    if let close { Button("Close", systemImage: "xmark", action: close) }
                }
            }.labelStyle(.iconOnly).buttonStyle(SessionActionStyle())
            Divider()
            if settings {
                UsageSettings(monitor: monitor).onExitCommand { settings = false }
            } else {
                ViewThatFits(in: .vertical) {
                    readings.fixedSize(horizontal: false, vertical: true)
                    // Keep the overlay scroller in the panel margin, clear of percentages.
                    ScrollView { readings.padding(.trailing, Theme.Quota.inset) }
                        .padding(.trailing, -Theme.Quota.inset)
                }.frame(maxHeight: close == nil ? Theme.StatusPanel.readingsHeight : 440)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
                HStack {
                    Capsule().fill(.primary).frame(width: 1.5, height: 10)
                    Text("Even pace during active hours").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Refresh") { monitor.refresh(force: true) }
                        .buttonStyle(SessionActionStyle()).sessionActionSurface()
                        .disabled(!monitor.codex.canRead(at: monitor.now) && !monitor.claude.canRead(at: monitor.now)
                                  && !monitor.api.shouldRefresh(at: monitor.now))
                }
            }
        }
    }

    private var readings: some View {
        VStack(alignment: .leading, spacing: Theme.Quota.rowGap) {
            ForEach(monitor.providers, id: \.id) { item in
                if item.id != monitor.providers.first?.id { Divider() }
                provider(item.id.title, icon: item.symbol, source: item.source)
            }
            if monitor.api.hasKey || monitor.api.settingsError != nil {
                Divider()
                apiSection
            }
        }
    }

    private func provider(_ name: String, icon: String, source: SubscriptionSource) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: icon).foregroundStyle(.secondary).font(.caption)
                Text(name).font(.headline)
                Spacer()
                if let report = source.report {
                    Text("Updated \(report.updated.formatted(date: .omitted, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let report = source.report, !report.stale(monitor.now) {
                ForEach(Array(report.windows.enumerated()), id: \.offset) { _, window in
                    quotaRow(window)
                }
                ForEach(Array(report.extras.enumerated()), id: \.offset) { _, item in
                    extra(item.name, window: item.window)
                }
            } else {
                Text(status(source)).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func status(_ source: SubscriptionSource) -> LocalizedStringKey {
        switch source.failure {
        case .disabled: "Subscription hidden in Settings → Runtime."
        case .noCLI: "Claude Code CLI unavailable."
        case .unavailable: "No subscription data. Check your CLI sign-in and plan."
        case .timedOut: "Usage request timed out."
        case .invalid: "Could not read usage. Check CLI access and version."
        case nil: source.report == nil ? "Checking usage…" : "Reading expired."
        }
    }

    private func quotaRow(_ reading: QuotaWindow) -> some View {
        let label: String = switch reading.windowDurationMins {
        case 300: String(localized: "5 hours")
        case 10080: String(localized: "7 days")
        default: reading.duration
        }
        let window = reading.resetPassed(at: monitor.now) ? nil : reading
        let reference = window.flatMap { try? Pacing.reference(for: $0, at: monitor.now, excluding: monitor.hours).get() }
        let tone = ReferencePresentation.tone(actualRemaining: window?.remaining, referenceRemaining: reference?.remainingPercent)
        let attention = tone == .attention || (window?.remaining ?? 100) <= ReferencePresentation.lowRemainingPercent
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: Theme.Sidebar.labelSpacing) {
                Text(label).frame(width: Theme.Quota.windowWidth, alignment: .leading)
                PaceBar(remaining: window?.remaining ?? 0, reference: reference?.remainingPercent,
                        tint: attention ? .orange : tone == .behind ? .secondary : Theme.Quota.tint)
                Text(window.map { quotaPercent($0.remaining) } ?? "—")
                    .font(.headline.monospacedDigit()).foregroundStyle(attention ? Color.orange : .primary)
                    .frame(width: Theme.Quota.valueWidth, alignment: .trailing)
            }.font(.subheadline)
            HStack {
                if let window { resetText(window) }
                else { Text("Reset passed") }
                Spacer(minLength: 4)
                if let reference {
                    let gap = Int(abs(reference.differencePoints).rounded())
                    if tone == .near { Text("On pace") }
                    else if reference.differencePoints < 0 { Text("\(gap) pts below pace") }
                    else { Text("\(gap) pts above pace") }
                }
            }.font(.caption).foregroundStyle(.secondary).padding(.leading, Theme.Quota.windowWidth + Theme.Sidebar.labelSpacing)
        }.accessibilityElement(children: .combine)
    }

    private func resetText(_ window: QuotaWindow) -> Text {
        guard let seconds = window.resetsAt else { return Text("Reset unknown") }
        let date = Date(timeIntervalSince1970: seconds)
        guard let minutes = Int(exactly: ceil(date.timeIntervalSince(monitor.now) / 60)) else { return Text("Reset unknown") }
        if minutes <= 0 { return Text("Reset passed") }
        if minutes < 60 { return Text("Resets in \(minutes)m") }
        if minutes < 1440 {
            return minutes.isMultiple(of: 60) ? Text("Resets in \(minutes / 60)h") : Text("Resets in \(minutes / 60)h \(minutes % 60)m")
        }
        return Text("Resets \(date.formatted(.dateTime.weekday().hour().minute()))")
    }

    private func extra(_ name: String, window: QuotaWindow) -> some View {
        HStack {
            Text("\(name) · \(window.duration)").textSelection(.enabled)
            Spacer()
            if !window.resetPassed(at: monitor.now) { Text(quotaPercent(window.remaining)) }
            resetText(window)
        }.font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private var apiSection: some View {
        let api = monitor.api
        HStack {
            Text("OpenAI API").font(.headline)
            Spacer()
            if let sample = api.currentSnapshot(at: monitor.now) {
                Text("Spent \(sample.spend, format: .currency(code: "USD"))").monospacedDigit()
            }
        }
        if let problem = api.refreshError ?? api.settingsError {
            Text(problem).foregroundStyle(.secondary).font(.caption)
        } else if let sample = api.currentSnapshot(at: monitor.now),
                  let balance = api.grant.balance(spend: sample.spend, at: monitor.now) {
            PaceBar(remaining: balance.remainingPercent, reference: balance.referencePercent,
                    tint: balance.difference < 0 ? .orange : Theme.Quota.tint)
            HStack {
                Text("Est. \(balance.remaining, format: .currency(code: "USD")) left")
                Spacer()
                Text("Pace \(balance.reference, format: .currency(code: "USD"))")
            }.font(.caption).monospacedDigit()
        }
    }
}

struct UsageSettings: View {
    @Bindable var monitor: SubscriptionMonitor
    @State private var candidate = ""

    private func option(_ label: LocalizedStringKey, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(label)
            Spacer()
            Toggle(label, isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }

    private func time(_ path: WritableKeyPath<ExcludedHours, Int>) -> Binding<Date> {
        Binding {
            let minute = monitor.hours[keyPath: path]
            return Calendar.current.date(from: DateComponents(year: 2001, month: 1, day: 15,
                                                               hour: minute / 60, minute: minute % 60)) ?? .now
        } set: { date in
            monitor.hours[keyPath: path] = Calendar.current.component(.hour, from: date) * 60 + Calendar.current.component(.minute, from: date)
        }
    }

    var body: some View {
        @Bindable var api = monitor.api
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: Theme.Sidebar.labelSpacing) {
                SplitQuotaIcon(readings: monitor.iconReadings)
                    .frame(width: Theme.Sidebar.iconWidth, height: Theme.Sidebar.iconWidth)
                    .foregroundStyle(.secondary).accessibilityHidden(true)
                Text("Providers").font(.headline)
                Spacer()
                Picker("Providers", selection: Binding(get: { monitor.iconProviders }, set: monitor.setIconProviders)) {
                    ForEach(monitor.iconOptions, id: \.self) { option in
                        Text(option.map(\.title).joined(separator: " + ")).tag(option)
                    }
                }.labelsHidden().fixedSize().accessibilityIdentifier("subscriptions.providers")
            }
            if monitor.iconProviders.count == 2 {
                Text("Left · \(monitor.iconProviders[0].title)     Right · \(monitor.iconProviders[1].title)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            option("Show menu bar percentages", isOn: $monitor.showsMenuBarPercentages)
                .accessibilityIdentifier("subscriptions.menuBarPercentages")
            Divider()
            Text("Active hours").font(.headline)
            option("Exclude inactive hours", isOn: $monitor.hours.enabled)
            HStack {
                DatePicker("From", selection: time(\.startMinute), displayedComponents: .hourAndMinute)
                Spacer()
                DatePicker("to", selection: time(\.endMinute), displayedComponents: .hourAndMinute)
            }.disabled(!monitor.hours.enabled)
            if monitor.hours.enabled && !monitor.hours.hasInterval {
                Text("Equal times exclude no hours.").font(.caption)
            }
            Text("Local time. Exclusions affect pacing only. All usage counts.").font(.caption).foregroundStyle(.secondary)
            Divider()
            Text("OpenAI API").font(.headline)
            HStack {
                Text("Admin API key")
                Spacer()
                SecureField(api.hasKey ? "••••••••" : "Enter key", text: $candidate)
                    .frame(width: 114).disabled(api.validating)
                Button("Verify") {
                    Task { if await api.validate(candidate) { candidate = "" } }
                }.buttonStyle(SessionActionStyle()).sessionActionSurface()
                    .disabled(api.validating || (!api.hasKey && candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
            if api.validating { ProgressView().controlSize(.small) }
            else if let error = api.settingsError { Text(error).foregroundStyle(.orange).font(.caption) }
            else if api.connected && candidate.isEmpty { Text("Connected").font(.caption).foregroundStyle(.secondary) }
            HStack {
                Text("Credit allowance (USD)")
                Spacer()
                TextField("Optional", value: $api.grant.amount, format: .currency(code: "USD").locale(Locale(identifier: "en_US")))
                    .multilineTextAlignment(.trailing).frame(width: 100)
                Stepper("Adjust credit") {
                    api.grant.amount = max(0, api.grant.amount ?? 0) + 1
                } onDecrement: {
                    api.grant.amount = max(0, (api.grant.amount ?? 0) - 1)
                }.labelsHidden()
            }
            HStack {
                Text("Monthly reset day")
                Spacer()
                Text(api.grant.resetDay, format: .number).monospacedDigit()
                Stepper("Monthly reset day", value: $api.grant.resetDay, in: CreditGrant.resetDays).labelsHidden()
            }
            if let amount = api.grant.amount, amount <= 0 {
                Text("Enter a positive allowance.").font(.caption).foregroundStyle(.orange)
            }
            Text("Resets at 00:00 UTC. Shorter months use the last day.").font(.caption).foregroundStyle(.secondary)
        }.font(.subheadline).textFieldStyle(.roundedBorder)
    }
}
