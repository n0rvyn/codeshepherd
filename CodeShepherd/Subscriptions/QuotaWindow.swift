import Foundation

/// Shared by Codex (epoch seconds) and Claude Code (ISO 8601).
struct QuotaWindow: Codable, Sendable {
    let usedPercent: Double
    let windowDurationMins: Int?
    let resetsAt: Double?
    var remaining: Double { 100 - usedPercent }
    func resetPassed(at date: Date) -> Bool { resetsAt.map { $0 <= date.timeIntervalSince1970 } ?? false }

    var duration: String {
        guard let minutes = windowDurationMins, minutes > 0 else { return String(localized: "Window") }
        if minutes % 1440 == 0 { return "\(minutes / 1440)d" }
        if minutes % 60 == 0 { return "\(minutes / 60)h" }
        return "\(minutes)m"
    }

    var valid: Bool {
        (0...100).contains(usedPercent) && (windowDurationMins.map { $0 > 0 } ?? true)
    }
}

enum UsageFailure: Error {
    case unavailable, invalid, noCLI, timedOut, disabled
}

struct QuotaReport: Sendable {
    struct Extra: Sendable {
        let name: String
        let window: QuotaWindow
    }
    let windows: [QuotaWindow]
    var extras: [Extra] = []
    var updated = Date.now

    func stale(_ now: Date) -> Bool {
        now.timeIntervalSince(updated) >= 600 || now < updated
    }

    func value(_ minutes: Int, at now: Date) -> QuotaWindow? {
        guard !stale(now) else { return nil }
        return windows.first { $0.windowDurationMins == minutes && !$0.resetPassed(at: now) }
    }

    // A weekly-only plan is complete. Secondary/model pools never constrain
    // the main indicator. An expired reading is unknown until refreshed.
    func indicator(at now: Date) -> Double? {
        guard !stale(now) else { return nil }
        let live = windows.filter { !$0.resetPassed(at: now) }
        if live.contains(where: { $0.remaining == 0 }) { return 0 }
        guard live.count == windows.count else { return nil }
        return live.map(\.remaining).min()
    }

    static func codex(_ data: Data) throws -> Self {
        struct Bucket: Decodable {
            let limitId: String?
            let limitName: String?
            let primary: QuotaWindow?
            let secondary: QuotaWindow?
            var windows: [QuotaWindow] { [primary, secondary].compactMap { $0 } }
        }
        struct Response: Decodable {
            let rateLimits: Bucket
            let rateLimitsByLimitId: [String: Bucket]?
        }
        let response = try JSONDecoder().decode(Response.self, from: data)
        var buckets = response.rateLimitsByLimitId ?? [:]
        let id = response.rateLimits.limitId ?? "codex"
        if buckets[id] == nil { buckets[id] = response.rateLimits }
        let main = (buckets.removeValue(forKey: "codex")?.windows ?? []).sorted {
            ($0.windowDurationMins ?? .max) < ($1.windowDurationMins ?? .max)
        }
        var report = Self(windows: main)
        for (key, bucket) in buckets.sorted(by: { $0.key < $1.key }) {
            report.extras += bucket.windows.map { Extra(name: bucket.limitName ?? key, window: $0) }
        }
        guard (main + report.extras.map(\.window)).allSatisfy(\.valid) else { throw UsageFailure.invalid }
        guard !main.isEmpty || !report.extras.isEmpty else { throw UsageFailure.unavailable }
        return report
    }
}
