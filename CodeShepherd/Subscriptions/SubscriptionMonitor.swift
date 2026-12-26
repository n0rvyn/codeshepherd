import Foundation
import Observation

@MainActor @Observable
final class SubscriptionSource {
    typealias Reader = @MainActor () async throws -> QuotaReport
    private(set) var report: QuotaReport?
    private(set) var failure: UsageFailure?
    private(set) var lastAttempt: Date?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var pendingUpdate = false

    func reset() {
        revision &+= 1
        reading?.cancel()
        reading = nil
        pendingUpdate = false
        report = nil
        failure = nil
        lastAttempt = nil
    }

    func canRead(at now: Date) -> Bool {
        lastAttempt.map { now < $0 || now.timeIntervalSince($0) >= 30 } ?? true
    }

    func changed() { pendingUpdate = true }

    func refresh(at now: Date, force: Bool, read: @escaping Reader) {
        guard reading == nil, canRead(at: now) else { return }
        let expired = report.map { ($0.windows + $0.extras.map(\.window)).contains { $0.resetPassed(at: now) } } ?? false
        guard force || pendingUpdate || expired || RefreshSchedule.isDue(lastAttempt: lastAttempt, now: now)
                || (lastAttempt ?? now) > now else { return }
        lastAttempt = now
        pendingUpdate = false
        let current = revision
        reading = Task { [weak self] in
            let result: Result<QuotaReport, UsageFailure>
            do { result = .success(try await read()) }
            catch { result = .failure(error as? UsageFailure ?? .invalid) }
            guard let self, revision == current else { return }
            reading = nil
            switch result {
            case .success(let value):
                report = value
                failure = nil
            case .failure(let reason):
                report = nil
                failure = reason
            }
        }
    }

    func waitForReading() async { await reading?.value }
}

@MainActor @Observable
final class SubscriptionMonitor {
    private static let hoursKey = "pacing.excludedHours.v1"
    private static let iconKey = "subscription.iconProviders"
    private static let menuBarKey = "subscription.showsMenuBarPercentages"
    // Only register runtimes with a subscription reader. Gateways and
    // per-token billing never become choices in the quota icon.
    struct Provider {
        let id: AgentPlatform
        let symbol: String
        let source: SubscriptionSource
    }
    let providers: [Provider]
    let codex = SubscriptionSource()
    let claude = SubscriptionSource()
    private(set) var iconProviders: [AgentPlatform]
    var showsMenuBarPercentages: Bool {
        didSet { defaults.set(showsMenuBarPercentages, forKey: Self.menuBarKey) }
    }

    var iconReadings: [Double?] {
        providers.filter { iconProviders.contains($0.id) }.map { $0.source.report?.indicator(at: now) }
    }

    func setIconProviders(_ selection: [AgentPlatform]) {
        guard (1...2).contains(selection.count), Set(selection).count == selection.count,
              selection.allSatisfy({ platform in providers.contains { $0.id == platform } }) else { return }
        iconProviders = providers.map(\.id).filter(selection.contains)
        defaults.set(iconProviders.map(\.rawValue), forKey: Self.iconKey)
    }

    var iconOptions: [[AgentPlatform]] {
        let ids = providers.map(\.id)
        let pairs = ids.indices.flatMap { i in ids.dropFirst(i + 1).map { [ids[i], $0] } }
        return ids.map { [$0] } + pairs
    }
    let api: APIUsageModel
    private let defaults: UserDefaults
    private var tick = Date.now
    var now: Date {
        // A request can finish between ticks. Use the current instant on each
        // render so the new reading is never older than the view clock.
        _ = tick
        return .now
    }
    var hours: ExcludedHours {
        didSet {
            if hours.valid, let data = try? JSONEncoder().encode(hours) {
                defaults.set(data, forKey: Self.hoursKey)
            }
        }
    }

    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var codexReader: SubscriptionSource.Reader?
    @ObservationIgnored private var claudeReader: SubscriptionSource.Reader?

    init(defaults: UserDefaults = .standard, legacy: UserDefaults? = UserDefaults(suiteName: "local.norvyn.CodexUsageBar")) {
        self.defaults = defaults
        showsMenuBarPercentages = defaults.object(forKey: Self.menuBarKey) as? Bool ?? true
        let registered = [Provider(id: .codex, symbol: "chevron.right.2", source: codex),
                          Provider(id: .claudeCode, symbol: "asterisk", source: claude)]
        providers = registered
        let saved = defaults.stringArray(forKey: Self.iconKey) ?? []
        let selected = registered.map(\.id).filter { saved.contains($0.rawValue) }
        iconProviders = Array((selected.isEmpty ? registered.map(\.id) : selected).prefix(2))
        api = APIUsageModel(defaults: defaults, legacy: legacy)
        if let data = defaults.data(forKey: Self.hoursKey) ?? legacy?.data(forKey: Self.hoursKey),
           let saved = try? JSONDecoder().decode(ExcludedHours.self, from: data), saved.valid {
            hours = saved
            if defaults.data(forKey: Self.hoursKey) == nil { defaults.set(data, forKey: Self.hoursKey) }
        } else { hours = ExcludedHours() }
    }

    func start(codex: @escaping SubscriptionSource.Reader, claude: @escaping SubscriptionSource.Reader) {
        guard clock == nil else { return }
        codexReader = codex
        claudeReader = claude
        clock = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                self?.refresh()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        Task { [weak self] in
            await self?.api.loadKey()
            self?.refresh()
        }
    }

    func stop() {
        clock?.cancel()
        clock = nil
        codexReader = nil
        claudeReader = nil
        codex.reset()
        claude.reset()
    }

    func refresh(force: Bool = false) {
        tick = .now
        if let codexReader { codex.refresh(at: now, force: force, read: codexReader) }
        if let claudeReader { claude.refresh(at: now, force: force, read: claudeReader) }
        if force || api.shouldRefresh(at: now) { Task { await api.refresh() } }
    }

    func codexChanged(account: Bool) {
        guard let codexReader else { return }
        if account { codex.reset() }
        codex.changed()
        codex.refresh(at: .now, force: true, read: codexReader)
    }
}
