import os
import Foundation
import SwiftUI
import Testing
@testable import CodeShepherd

@Suite(.serialized)
struct SubscriptionTests {
    private let instant = Date(timeIntervalSince1970: 1_800_000_000)

    private func window(_ remaining: Double, _ minutes: Int, after seconds: Double = 3600) -> QuotaWindow {
        QuotaWindow(usedPercent: 100 - remaining, windowDurationMins: minutes,
                    resetsAt: instant.timeIntervalSince1970 + seconds)
    }

    @Test func splitReadsTheLowerWindowIndependentlyOfOrder() {
        let plan = QuotaReport(windows: [window(52, 10080), window(68, 300)],
                               extras: [.init(name: "reserve", window: window(1, 300))], updated: instant)
        #expect(plan.indicator(at: instant) == 52)
        #expect(plan.indicator(at: instant.addingTimeInterval(599)) == 52)
        #expect(plan.indicator(at: instant.addingTimeInterval(600)) == nil)
        #expect(plan.indicator(at: instant.addingTimeInterval(-1)) == nil)
        let partial = QuotaReport(windows: [window(90, 300)], updated: instant)
        #expect(partial.indicator(at: instant) == 90)
        #expect(partial.windows.filter { !$0.resetPassed(at: instant) }.map(\.remaining) == [90])
        let exhausted = QuotaReport(windows: [window(0, 300, after: 1)], updated: instant)
        #expect(exhausted.indicator(at: instant) == 0)
        #expect(exhausted.indicator(at: instant.addingTimeInterval(1)) == nil)
    }

    @Test func codexDoesNotMixPools() throws {
        let data = Data(#"""
        {"rateLimits":{"primary":{"usedPercent":99}},"rateLimitsByLimitId":{
        "codex":{"primary":{"usedPercent":40,"windowDurationMins":300},"secondary":{"usedPercent":90,"windowDurationMins":10080}},
        "reserve":{"primary":{"usedPercent":0,"windowDurationMins":10080}}}}
        """#.utf8)
        let report = try QuotaReport.codex(data)
        #expect(report.indicator(at: .now) == 10)
        #expect(report.extras.first?.window.remaining == 100)
        #expect(throws: UsageFailure.invalid) {
            try QuotaReport.codex(Data(#"{"rateLimits":{"primary":{"usedPercent":101}}}"#.utf8))
        }
        let one = try QuotaReport.codex(Data(#"{"rateLimits":{"primary":{"usedPercent":20,"windowDurationMins":10080}}}"#.utf8))
        #expect(one.indicator(at: .now) == 80)
        #expect(one.windows.map(\.windowDurationMins) == [10080])
        #expect(one.windows.map(\.remaining) == [80])
    }

    @Test func claudeControlRequestsOnly() throws {
        let commands = try ClaudeUsage.requests.split(separator: "\n").map {
            try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? JSONObject)
        }
        #expect(commands.count == 2)
        #expect(commands.allSatisfy { $0.string("type") == "control_request" })
        #expect(commands.compactMap { $0.object("request")?.string("subtype") } == ["initialize", "get_usage"])
        #expect(commands.last?.object("request")?["skip_behaviors"] as? Bool == true)
        #expect(try ClaudeUsage.decode(Data(#"{"type":"control_response","response":{"request_id":"init"}}"#.utf8)) == nil)
        let response = Data(#"""
        {"type":"control_response","response":{"request_id":"quota","subtype":"success","response":{
        "rate_limits_available":true,"rate_limits":{
          "five_hour":{"utilization":82,"resets_at":"2030-01-01T00:00:00.123Z"},
          "seven_day":{"utilization":29,"resets_at":"2030-01-05T00:00:00+00:00"},
          "seven_day_opus":{"utilization":55},"seven_day_sonnet":null,
          "model_scoped":[{"display_name":"Model","utilization":26}],"extra_usage":{"utilization":99}
        }}}}
        """#.utf8)
        let report = try #require(try ClaudeUsage.decode(response))
        #expect(report.windows.map(\.remaining) == [18, 71])
        #expect(report.windows.compactMap(\.resetsAt).count == 2)
        #expect(report.extras.map(\.name) == ["Opus", "Model"])
        #expect(throws: UsageFailure.unavailable) {
            try ClaudeUsage.decode(Data(#"{"type":"control_response","response":{"request_id":"quota","subtype":"success","response":{"rate_limits_available":false,"rate_limits":null}}}"#.utf8))
        }
    }

    @Test @MainActor func refreshCoalescesAndDropsOldAccount() async {
        let source = SubscriptionSource()
        var calls = 0
        let read: SubscriptionSource.Reader = {
            calls += 1
            return QuotaReport(windows: [window(20, 300)], updated: instant)
        }
        source.refresh(at: instant, force: false, read: read)
        source.refresh(at: instant, force: true, read: read)
        await source.waitForReading()
        #expect(calls == 1)
        source.changed()
        source.refresh(at: instant.addingTimeInterval(29), force: true, read: read)
        #expect(calls == 1)
        source.refresh(at: instant.addingTimeInterval(30), force: false, read: read)
        await source.waitForReading()
        #expect(calls == 2)
        source.refresh(at: instant.addingTimeInterval(330), force: false, read: read)
        source.reset()
        source.refresh(at: instant, force: true) { throw UsageFailure.unavailable }
        await source.waitForReading()
        #expect(source.report == nil)
        #expect(source.failure == .unavailable)
    }

    @Test @MainActor func migratesNonSecretSettingsOnce() throws {
        let key = "usage.tests." + UUID().uuidString
        let old = try #require(UserDefaults(suiteName: key))
        let local = try #require(UserDefaults(suiteName: key + ".new"))
        defer {
            old.removePersistentDomain(forName: key)
            local.removePersistentDomain(forName: key + ".new")
        }
        let hours = ExcludedHours(startMinute: 1320, endMinute: 420)
        old.set(try JSONEncoder().encode(hours), forKey: "pacing.excludedHours.v1")
        old.set(try JSONEncoder().encode(CreditGrant(amount: 123, resetDay: 31)), forKey: "api.creditGrant.v2")
        let monitor = SubscriptionMonitor(defaults: local, legacy: old)
        #expect(monitor.hours == hours)
        #expect(monitor.api.grant.amount == 123)
        #expect(monitor.api.grant.resetDay == 31)
        #expect(!monitor.api.hasKey)
        #expect(monitor.iconProviders == [.codex, .claudeCode])
        #expect(monitor.iconOptions == [[.codex], [.claudeCode], [.codex, .claudeCode]])
        monitor.setIconProviders([.claudeCode])
        monitor.setIconProviders([])
        monitor.setIconProviders([.codex, .codex])
        #expect(monitor.iconProviders == [.claudeCode])
        monitor.hours.enabled = false
        monitor.api.grant.resetDay = 2
        let restored = SubscriptionMonitor(defaults: local, legacy: old)
        #expect(restored.iconProviders == [.claudeCode])
        #expect(!restored.hours.enabled)
        #expect(restored.api.grant.resetDay == 2)
        #expect(try JSONDecoder().decode(ExcludedHours.self, from: #require(old.data(forKey: "pacing.excludedHours.v1"))) == hours)
    }
}

extension SubscriptionTests {
    @MainActor @Test func menuBarArtwork() throws {
        let icon = try #require(NSImage(named: "MenuBarIcon"))
        #expect(icon.isTemplate)
        #expect(icon.size == NSSize(width: 16, height: 16))
        #expect(icon.isValid)
        #expect(Bundle.main.object(forInfoDictionaryKey: "CFBundleIconName") as? String == "AppIcon")
        #expect(Theme.Sidebar.appIcon.isValid)
        #expect(!Theme.Sidebar.appIcon.isTemplate)

        let hidden = MenuBarReadout(readings: [])
        let symbol = hidden.image(mark: icon)
        #expect(symbol.size == icon.size)
        #expect(symbol.isTemplate)
        #expect(symbol.accessibilityDescription == "CodeShepherd")
        #expect(hidden.label == "CodeShepherd")
        let cases: [([Double?], String)] = [
            ([37], "37%"), ([37, 18], "37% · 18%"), ([nil, nil], "— · —"), ([0.2, 99.75], "<1% · >99%")
        ]
        for (readings, expected) in cases {
            let readout = MenuBarReadout(readings: readings)
            let image = readout.image(mark: icon)
            #expect(image.isTemplate)
            #expect(image.size.height == icon.size.height)
            #expect(image.size.width > icon.size.width + Theme.Quota.menuBarGap)
            #expect(image.accessibilityDescription == "CodeShepherd, \(expected)")
        }
    }

    @MainActor @Test func menuBarQuotaFollowsSelectionAndVisibility() async throws {
        let domain = "menu.quota." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let monitor = SubscriptionMonitor(defaults: defaults, legacy: nil)
        #expect(monitor.menuBarReadout.text == "— · —")
        let week = QuotaWindow(usedPercent: 63, windowDurationMins: 10080, resetsAt: nil)
        let short = QuotaWindow(usedPercent: 82, windowDurationMins: 300, resetsAt: nil)
        func load(_ source: SubscriptionSource, _ windows: [QuotaWindow], updated: Date = .now) async {
            source.reset()
            source.refresh(at: .now, force: true) { QuotaReport(windows: windows, updated: updated) }
            await source.waitForReading()
        }
        await load(monitor.codex, [week])
        #expect(monitor.menuBarReadout.text == "37% · —")
        await load(monitor.claude, [short, week])
        #expect(monitor.menuBarReadout.text == "37% · 18%")
        monitor.setIconProviders([.claudeCode])
        #expect(monitor.menuBarReadout.text == "18%")
        monitor.setIconProviders([.codex])
        #expect(monitor.menuBarReadout.text == "37%")
        monitor.showsMenuBarPercentages = false
        #expect(monitor.menuBarReadout.text == nil)
        #expect(monitor.iconReadings == [37])
        let restored = SubscriptionMonitor(defaults: defaults, legacy: nil)
        #expect(!restored.showsMenuBarPercentages)
        #expect(restored.iconProviders == [.codex])
        monitor.setIconProviders([.codex, .claudeCode])
        #expect(monitor.menuBarReadout.text == nil)
        monitor.showsMenuBarPercentages = true
        #expect(SubscriptionMonitor(defaults: defaults, legacy: nil).showsMenuBarPercentages)
        await load(monitor.codex, [week], updated: .now.addingTimeInterval(-601))
        #expect(monitor.menuBarReadout.text == "— · 18%")
        await load(monitor.codex, [.init(usedPercent: 100, windowDurationMins: 300, resetsAt: nil)])
        #expect(monitor.menuBarReadout.text == "0% · 18%")
        await load(monitor.claude, [.init(usedPercent: 0, windowDurationMins: 300, resetsAt: 1)])
        #expect(monitor.menuBarReadout.text == "0% · —")
        await load(monitor.codex, [.init(usedPercent: 99.75, windowDurationMins: 300, resetsAt: nil)])
        await load(monitor.claude, [.init(usedPercent: 0.2, windowDurationMins: 300, resetsAt: nil)])
        #expect(monitor.menuBarReadout.text == "<1% · >99%")
    }

    @MainActor @Test func weeklyOnlyPlanAndNativeControls() async throws {
        let domain = "split.render." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let workspace = Workspace(telemetry: TelemetryStore(persistence: false), apiPreferences: defaults)
        let monitor = SubscriptionMonitor(defaults: defaults, legacy: nil)
        workspace.subscriptions = monitor
        let now = Date.now
        monitor.codex.refresh(at: now, force: true) {
            QuotaReport(windows: [.init(usedPercent: 48, windowDurationMins: 10080,
                                       resetsAt: now.timeIntervalSince1970 + 259200)])
        }
        monitor.claude.refresh(at: now, force: true) {
            QuotaReport(windows: [
                .init(usedPercent: 82, windowDurationMins: 300, resetsAt: now.timeIntervalSince1970 + 7200),
                .init(usedPercent: 29, windowDurationMins: 10080, resetsAt: now.timeIntervalSince1970 + 345600)
            ])
        }
        await monitor.codex.waitForReading()
        await monitor.claude.waitForReading()
        #expect(monitor.codex.report?.indicator(at: monitor.now) == 52)
        #expect(monitor.claude.report?.indicator(at: monitor.now) == 18)

        func capture<V: View>(_ content: V, name: String, appearance: NSAppearance.Name = .darkAqua) throws {
            let host = NSHostingView(rootView: content)
            let size = host.fittingSize
            #expect(size.height > 100 && size.height <= 800)
            let window = NSWindow(contentRect: .init(origin: .zero, size: size),
                                  styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            window.contentView = host
            defer { window.close() }
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            Attachment.record(Array(png), named: name + ".png")
        }
        #expect(monitor.iconReadings == [52, 18])
        monitor.setIconProviders([.codex])
        #expect(monitor.iconReadings == [52])
        try capture(WorkView(workspace: workspace).frame(width: 1200, height: 720), name: "single-workspace")
        monitor.setIconProviders([.claudeCode])
        #expect(monitor.iconReadings == [18])
        monitor.setIconProviders([.codex, .claudeCode])
        try capture(WorkView(workspace: workspace).frame(width: 1200, height: 720), name: "split-workspace")
        try capture(WorkView(workspace: workspace).frame(width: 1200, height: 720),
                    name: "split-workspace-light", appearance: .aqua)
        try capture(UsageSettings(monitor: monitor).padding(18).frame(width: 373)
            .background(Color(nsColor: .windowBackgroundColor)), name: "usage-settings")
        for scheme in [ColorScheme.dark, .light] {
            try capture(SubscriptionPanel(monitor: monitor) {}
                .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, scheme),
                name: scheme == .dark ? "split-dark" : "split-light", appearance: scheme == .dark ? .darkAqua : .aqua)
            try capture(StatusPanel(workspace: workspace, showWorkspace: {})
                .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, scheme),
                name: scheme == .dark ? "menu-status-dark" : "menu-status-light",
                appearance: scheme == .dark ? .darkAqua : .aqua)
        }
        workspace.consume(["id": 2, "method": "item/fileChange/requestApproval",
                           "params": ["threadId": "thread", "turnId": "turn", "itemId": "file"]])
        #expect(workspace.pending.count == 1)
        let quota = try #require(monitor.codex.report?.windows.first)
        monitor.codex.reset()
        monitor.codex.refresh(at: now, force: true) {
            QuotaReport(windows: [quota], extras: (1...25).map { .init(name: "Model \($0)", window: quota) })
        }
        await monitor.codex.waitForReading()
        try capture(StatusPanel(workspace: workspace, showWorkspace: {})
            .background(Color(nsColor: .windowBackgroundColor)), name: "menu-status-many")
    }
}

private final class UsageStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let valid = request.value(forHTTPHeaderField: "Authorization") == "Bearer test-only" &&
            request.url?.host == "api.openai.com" && request.url?.path == "/v1/organization/costs"
        let response = HTTPURLResponse(url: request.url!, statusCode: valid ? 200 : 403,
                                       httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"data":[{"results":[{"amount":{"value":2.65,"currency":"usd"}}]}],"has_more":false}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class MemoryKeys: UsageKeyStore {
    private let storage = OSAllocatedUnfairLock<String?>(initialState: nil)
    func read() -> String? { storage.withLock { $0 } }
    func save(_ key: String) { storage.withLock { $0 = key } }
}

extension SubscriptionTests {
    @Test @MainActor func verifyBeforeSavingAndRetainWorkingKey() async throws {
        let domain = "usage.keys." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UsageStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let store = MemoryKeys()
        let api = APIUsageModel(defaults: defaults, legacy: nil, costs: APICosts(session: session), keychain: store)
        #expect(await api.validate("not-accepted") == false)
        #expect(store.read() == nil)
        #expect(await api.validate(" test-only "))
        #expect(store.read() == "test-only")
        #expect(await api.validate("invalid-replacement") == false)
        #expect(store.read() == "test-only")
        #expect(await api.validate(""))
        let snapshot = try #require(api.snapshot)
        #expect(snapshot.spend == Decimal(string: "2.65"))
        #expect(api.currentSnapshot(at: snapshot.updated.addingTimeInterval(600)) == nil)
        let restored = APIUsageModel(defaults: defaults, legacy: nil, costs: APICosts(session: session), keychain: store)
        await restored.loadKey()
        #expect(restored.hasKey)
        #expect(!String(describing: defaults.persistentDomain(forName: domain)).contains("test-only"))
    }
}
