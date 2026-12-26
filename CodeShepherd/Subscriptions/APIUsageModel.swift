import Foundation
import Observation
import Security

@MainActor @Observable final class APIUsageModel {
    struct Snapshot {
        let spend: Decimal
        let period: DateInterval
        let updated: Date
    }

    private static let grantKey = "api.creditGrant.v2"
    private static let legacyGrantKey = "api.creditGrant.v1"

    private struct LegacyGrant: Decodable {
        let amount: Decimal?
        let end: Date
    }
    private let costs: APICosts
    private let defaults: UserDefaults
    private let keychain: any UsageKeyStore
    private var key: String?
    private var lastAttempt: Date?
    private var lastPeriod: DateInterval?
    private var requestID = UUID()
    private(set) var snapshot: Snapshot?
    private(set) var refreshing = false
    private(set) var validating = false
    private(set) var refreshError: String?
    private(set) var settingsError: String?
    private(set) var connected = false
    var hasKey: Bool { key != nil }

    var grant: CreditGrant {
        didSet {
            guard grant != oldValue else { return }
            if let data = try? JSONEncoder().encode(grant) {
                defaults.set(data, forKey: Self.grantKey)
            }
            let now = Date()
            if grant.costPeriod(at: now) != oldValue.costPeriod(at: now) {
                lastAttempt = nil
                Task { await refresh() }
            }
        }
    }

    init(defaults: UserDefaults, legacy: UserDefaults?, costs: APICosts = APICosts(),
         keychain: any UsageKeyStore = APIKeychain()) {
        self.keychain = keychain
        self.defaults = defaults
        self.costs = costs
        let source = defaults.data(forKey: Self.grantKey) != nil || defaults.data(forKey: Self.legacyGrantKey) != nil
            ? defaults : legacy ?? defaults
        let decoder = JSONDecoder()
        if let data = source.data(forKey: Self.grantKey),
           let saved = try? decoder.decode(CreditGrant.self, from: data),
           CreditGrant.resetDays.contains(saved.resetDay) {
            grant = saved
        } else if let data = source.data(forKey: Self.legacyGrantKey),
                  let legacy = try? decoder.decode(LegacyGrant.self, from: data) {
            let resetDay = CreditGrant.calendar.component(.day, from: legacy.end)
            grant = CreditGrant(amount: legacy.amount, resetDay: resetDay)
        } else {
            grant = CreditGrant()
        }
        if defaults.data(forKey: Self.grantKey) == nil,
           source.data(forKey: Self.grantKey) != nil || source.data(forKey: Self.legacyGrantKey) != nil,
           let data = try? JSONEncoder().encode(grant) {
            defaults.set(data, forKey: Self.grantKey)
        }
    }

    func loadKey() async {
        guard defaults.bool(forKey: "subscription.adminKeyConfigured"), key == nil else { return }
        do {
            let saved = try await Task.detached(priority: .utility) { [keychain] in try keychain.read() }.value
            if key == nil { key = saved }
        }
        catch { settingsError = "Could not read the Admin API key from Keychain." }
    }

    func period(at date: Date) -> DateInterval {
        grant.costPeriod(at: date)
    }

    func currentSnapshot(at date: Date) -> Snapshot? {
        guard let snapshot, snapshot.period == period(at: date), refreshError == nil,
              (0..<600).contains(date.timeIntervalSince(snapshot.updated)) else { return nil }
        return snapshot
    }

    func shouldRefresh(at date: Date) -> Bool {
        hasKey && !refreshing && !validating
            && (lastPeriod != period(at: date) || RefreshSchedule.isDue(lastAttempt: lastAttempt, now: date))
    }

    func refresh() async {
        let now = Date()
        let period = period(at: now)
        guard let key, !validating,
              lastPeriod != period || (!refreshing && (lastAttempt.map { now.timeIntervalSince($0) >= 30 } ?? true))
        else { return }

        let id = UUID()
        requestID = id
        refreshing = true
        lastAttempt = now
        lastPeriod = period
        defer { if requestID == id { refreshing = false } }
        do {
            let spend = try await costs.fetch(key: key, start: period.start, end: min(period.end, now))
            guard requestID == id else { return }
            snapshot = Snapshot(spend: spend, period: period, updated: .now)
            refreshError = nil
            connected = true
        } catch {
            guard requestID == id else { return }
            refreshError = Self.message(for: error)
            connected = false
        }
    }

    func validate(_ candidate: String) async -> Bool {
        guard !validating else { return false }
        let entered = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let proposed = entered.isEmpty ? key : entered, !proposed.isEmpty else {
            settingsError = "Enter an Admin API key."
            return false
        }
        validating = true
        settingsError = nil
        defer { validating = false }
        do {
            let now = Date()
            let verificationStart = CreditGrant.calendar.startOfDay(for: now.addingTimeInterval(-86_400))
            let period = period(at: now)
            let end = min(period.end, now)
            let canReadPeriod = end.timeIntervalSince(period.start) >= 1
            let spend = try await costs.fetch(key: proposed, start: canReadPeriod ? period.start : verificationStart,
                                              end: canReadPeriod ? end : now)
            if proposed != key {
                try await Task.detached(priority: .utility) { [keychain] in try keychain.save(proposed) }.value
                defaults.set(true, forKey: "subscription.adminKeyConfigured")
            }
            requestID = UUID()
            refreshing = false
            key = proposed
            connected = true
            refreshError = nil
            if canReadPeriod, period == self.period(at: .now) {
                snapshot = Snapshot(spend: spend, period: period, updated: .now)
                lastAttempt = now
                lastPeriod = period
            } else {
                snapshot = nil
                lastAttempt = nil
                lastPeriod = nil
                Task { await refresh() }
            }
            return true
        } catch {
            settingsError = Self.message(for: error)
            return false
        }
    }

    private static func message(for error: any Error) -> String {
        switch error {
        case APICosts.Failure.http(401), APICosts.Failure.http(403):
            return "Check the Admin API key and organization cost access."
        case APICosts.Failure.http(let status):
            return "Could not read API costs (HTTP \(status))."
        case APICosts.Failure.unsupportedCurrency:
            return "Expected costs in USD."
        case is APIKeychain.Failure:
            return "Could not save the key in Keychain."
        default:
            return "Could not read API costs. Try again."
        }
    }
}

protocol UsageKeyStore: Sendable {
    func read() throws -> String?
    func save(_ key: String) throws
}

struct APIKeychain: UsageKeyStore {
    struct Failure: Error {}

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "com.norvyn.CodeShepherd") + ".OpenAI",
         kSecAttrAccount as String: "organization-admin"]
    }

    func read() throws -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let key = String(data: data, encoding: .utf8) else { throw Failure() }
        return key
    }

    func save(_ key: String) throws {
        let value = Data(key.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: value] as CFDictionary)
        if status == errSecItemNotFound {
            var request = query
            request[kSecValueData as String] = value
            guard SecItemAdd(request as CFDictionary, nil) == errSecSuccess else { throw Failure() }
        } else if status != errSecSuccess { throw Failure() }
    }
}
