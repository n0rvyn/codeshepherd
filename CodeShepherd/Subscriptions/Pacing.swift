import Foundation

struct ExcludedHours: Codable, Equatable, Sendable {
    var enabled: Bool
    var startMinute: Int
    var endMinute: Int
    init(enabled: Bool = true, startMinute: Int = 21 * 60, endMinute: Int = 6 * 60) {
        self.enabled = enabled
        self.startMinute = startMinute
        self.endMinute = endMinute
    }
    var valid: Bool { (0..<1440).contains(startMinute) && (0..<1440).contains(endMinute) }
    var hasInterval: Bool { enabled && startMinute != endMinute }
}

struct PacingReference: Equatable, Sendable {
    let remainingPercent: Double
    let differencePoints: Double
    let activeWindowSeconds: TimeInterval
    let activeRemainingSeconds: TimeInterval
}

enum ReferenceUnavailable: Error, Equatable, Sendable {
    case missingWindow, invalidWindow, invalidSchedule, beforeWindow, resetPassed, noActiveHours
}

/// A uniform allocation reference, never a consumption forecast.
/// Actual quota is unchanged by excluded hours, including actual night-time usage.
enum Pacing {
    static func reference(for window: QuotaWindow, at now: Date, excluding hours: ExcludedHours,
                                 calendar: Calendar = .autoupdatingCurrent) -> Result<PacingReference, ReferenceUnavailable> {
        guard let duration = window.windowDurationMins, let resetSeconds = window.resetsAt else { return .failure(.missingWindow) }
        guard duration > 0, resetSeconds.isFinite, (0...100).contains(window.usedPercent) else { return .failure(.invalidWindow) }
        guard hours.valid else { return .failure(.invalidSchedule) }
        let reset = Date(timeIntervalSince1970: resetSeconds)
        // Official duration is elapsed minutes; DST does not turn it into calendar-day arithmetic.
        let start = reset.addingTimeInterval(-Double(duration) * 60)
        guard now >= start else { return .failure(.beforeWindow) }
        guard now < reset else { return .failure(.resetPassed) }
        guard let total = activeSeconds(from: start, to: reset, excluding: hours, calendar: calendar),
              let remaining = activeSeconds(from: now, to: reset, excluding: hours, calendar: calendar) else { return .failure(.invalidWindow) }
        guard total > 0 else { return .failure(.noActiveHours) }
        let percentage = max(0, min(100, 100 * remaining / total))
        return .success(PacingReference(remainingPercent: percentage,
                                       differencePoints: window.remaining - percentage,
                                       activeWindowSeconds: total, activeRemainingSeconds: remaining))
    }

    static func activeSeconds(from start: Date, to end: Date, excluding hours: ExcludedHours,
                                     calendar: Calendar = .autoupdatingCurrent) -> TimeInterval? {
        guard hours.valid, start.timeIntervalSince1970.isFinite, end.timeIntervalSince1970.isFinite else { return nil }
        guard end > start else { return 0 }
        guard hours.hasInterval else { return end.timeIntervalSince(start) }
        guard var day = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: start)) else { return nil }
        var excluded: TimeInterval = 0
        var days = 0
        while day < end {
            // A malformed remote window must not cause unbounded work in the UI.
            days += 1
            guard days <= 10_000, let nextDay = calendar.date(byAdding: .day, value: 1, to: day), nextDay > day else { return nil }
            let endDay = hours.endMinute < hours.startMinute ? nextDay : day
            guard let sleepStart = boundary(on: day, minute: hours.startMinute, repeated: .first, calendar: calendar),
                  let sleepEnd = boundary(on: endDay, minute: hours.endMinute, repeated: .last, calendar: calendar) else { return nil }
            let lower = max(start, sleepStart)
            let upper = min(end, sleepEnd)
            if upper > lower { excluded += upper.timeIntervalSince(lower) }
            day = nextDay
        }
        return max(0, end.timeIntervalSince(start) - excluded)
    }

    private static func boundary(on day: Date, minute: Int, repeated: Calendar.RepeatedTimePolicy,
                                 calendar: Calendar) -> Date? {
        // Nonexistent spring-forward times advance to the next valid instant.
        // At fall-back, the exclusion is continuous from the first start to the last end.
        calendar.nextDate(after: day.addingTimeInterval(-1),
                          matching: DateComponents(hour: minute / 60, minute: minute % 60, second: 0),
                          matchingPolicy: .nextTime, repeatedTimePolicy: repeated, direction: .forward)
    }
}

/// Presentation thresholds only; these are not official rate limits or recommendations.
enum ReferenceTone: Equatable, Sendable { case ahead, near, behind, attention }
enum ReferencePresentation {
    static let neutralBandPoints: Double = 1
    static let attentionGapPoints: Double = 20
    static let lowRemainingPercent: Double = 10
    static func tone(actualRemaining: Double?, referenceRemaining: Double?) -> ReferenceTone? {
        guard let actualRemaining, let referenceRemaining,
              actualRemaining.isFinite, referenceRemaining.isFinite,
              (0...100).contains(actualRemaining), (0...100).contains(referenceRemaining) else { return nil }
        let difference = actualRemaining - referenceRemaining
        if actualRemaining <= lowRemainingPercent || difference <= -attentionGapPoints { return .attention }
        if abs(difference) < neutralBandPoints { return .near }
        return difference > 0 ? .ahead : .behind
    }
}
