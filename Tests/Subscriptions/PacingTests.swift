import Testing
import Foundation
@testable import CodeShepherd

private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
private func calendar(_ zone: String = "UTC") -> Calendar {
    var result = Calendar(identifier: .gregorian); result.timeZone = TimeZone(identifier: zone)!; return result
}
private func window(reset: String, minutes: Int = 1440, used: Double = 20) -> QuotaWindow {
    QuotaWindow(usedPercent: used, windowDurationMins: minutes, resetsAt: date(reset).timeIntervalSince1970)
}
private func reference(_ window: QuotaWindow, now: String, hours: ExcludedHours = .init(), zone: String = "UTC") throws -> PacingReference {
    try Pacing.reference(for: window, at: date(now), excluding: hours, calendar: calendar(zone)).get()
}
private func near(_ lhs: Double, _ rhs: Double) -> Bool { abs(lhs - rhs) < 0.000001 }

@Test func midnightResetReachesZeroAtSleepStart() throws {
    let quota = window(reset: "2026-10-06T00:00:00Z")
    let midday = try reference(quota, now: "2026-10-05T12:00:00Z")
    #expect(near(midday.activeWindowSeconds, 15 * 3600))
    #expect(near(midday.remainingPercent, 60))
    #expect(near(midday.differencePoints, 20))
    let sleepStart = try reference(quota, now: "2026-10-05T21:00:00Z")
    #expect(sleepStart.remainingPercent == 0)
    #expect(sleepStart.differencePoints == 80) // Actual quota remains 80%, including night-agent usage.
    #expect(!quota.resetPassed(at: date("2026-10-05T21:00:00Z")))
    #expect(try reference(quota, now: "2026-10-05T23:59:00Z").remainingPercent == 0)
}
@Test func crossMidnightAndClippedWindow() throws {
    let quota = window(reset: "2026-10-06T07:00:00Z", minutes: 720)
    #expect(near(try reference(quota, now: "2026-10-05T20:00:00Z").remainingPercent, 200.0 / 3))
    #expect(near(try reference(quota, now: "2026-10-05T23:00:00Z").remainingPercent, 100.0 / 3))
    #expect(near(try reference(quota, now: "2026-10-06T05:00:00Z").remainingPercent, 100.0 / 3))
    #expect(near(try reference(quota, now: "2026-10-06T06:30:00Z").remainingPercent, 50.0 / 3))
}
@Test func disabledAndEqualTimesExcludeNothing() throws {
    let quota = window(reset: "2026-10-06T00:00:00Z")
    let disabled = try reference(quota, now: "2026-10-05T12:00:00Z", hours: .init(enabled: false))
    let equal = try reference(quota, now: "2026-10-05T12:00:00Z", hours: .init(startMinute: 600, endMinute: 600))
    #expect(disabled.remainingPercent == 50); #expect(equal.remainingPercent == 50)
    #expect(disabled.activeWindowSeconds == 86400)
}
@Test func daytimeExclusion() throws {
    let result = try reference(window(reset: "2026-10-06T00:00:00Z"), now: "2026-10-05T12:30:00Z", hours: .init(startMinute: 720, endMinute: 840))
    #expect(result.activeWindowSeconds == 22 * 3600)
    #expect(near(result.remainingPercent, 1000.0 / 22))
}
@Test func emptyEligibleWindowAndMissingFields() {
    let quota = window(reset: "2026-10-06T03:00:00Z", minutes: 300)
    #expect(Pacing.reference(for: quota, at: date("2026-10-06T01:00:00Z"), excluding: .init(), calendar: calendar()) == .failure(.noActiveHours))
    let missing = QuotaWindow(usedPercent: 20, windowDurationMins: nil, resetsAt: nil)
    #expect(Pacing.reference(for: missing, at: .now, excluding: .init()) == .failure(.missingWindow))
    let invalid = QuotaWindow(usedPercent: 20, windowDurationMins: 0, resetsAt: 1000)
    #expect(Pacing.reference(for: invalid, at: .now, excluding: .init()) == .failure(.invalidWindow))
}
@Test func beforeStartAndAfterResetAreUnavailable() {
    let quota = window(reset: "2026-10-06T00:00:00Z")
    #expect(Pacing.reference(for: quota, at: date("2026-10-04T23:59:00Z"), excluding: .init(), calendar: calendar()) == .failure(.beforeWindow))
    #expect(Pacing.reference(for: quota, at: date("2026-10-06T00:00:00Z"), excluding: .init(), calendar: calendar()) == .failure(.resetPassed))
}
@Test func springForwardUsesRealActiveSeconds() throws {
    // NY March 8 is a 23-hour local day; 01:00–04:00 excludes two elapsed hours.
    let quota = window(reset: "2026-03-09T04:00:00Z", minutes: 1380)
    let result = try reference(quota, now: "2026-03-08T08:00:00Z", hours: .init(startMinute: 60, endMinute: 240), zone: "America/New_York")
    #expect(result.activeWindowSeconds == 21 * 3600)
    #expect(result.activeRemainingSeconds == 20 * 3600)
    #expect(near(result.remainingPercent, 2000.0 / 21))
}
@Test func fallBackIncludesRepeatedHourInExclusion() throws {
    // NY Nov 1 is 25 hours; 01:00–02:00 spans both occurrences of the 01 hour.
    let quota = window(reset: "2026-11-02T05:00:00Z", minutes: 1500)
    let result = try reference(quota, now: "2026-11-01T07:00:00Z", hours: .init(startMinute: 60, endMinute: 120), zone: "America/New_York")
    #expect(result.activeWindowSeconds == 23 * 3600)
    #expect(result.activeRemainingSeconds == 22 * 3600)
    #expect(near(result.remainingPercent, 2200.0 / 23))
}
@Test func nonexistentSleepBoundaryMovesForward() throws {
    let seconds = try #require(Pacing.activeSeconds(from: date("2026-03-08T05:00:00Z"), to: date("2026-03-09T04:00:00Z"), excluding: .init(startMinute: 150, endMinute: 240), calendar: calendar("America/New_York")))
    #expect(seconds == 22 * 3600) // Missing 02:30 advances to 03:00, excludes 03:00–04:00.
}
@Test func localTimezoneAndIndependentPools() throws {
    let quota = window(reset: "2026-10-06T00:00:00Z")
    let utc = try reference(quota, now: "2026-10-05T12:00:00Z")
    let shanghai = try reference(quota, now: "2026-10-05T12:00:00Z", zone: "Asia/Shanghai")
    #expect(near(utc.remainingPercent, 60)); #expect(near(shanghai.remainingPercent, 3.0 / 15 * 100))
    let short = window(reset: "2026-10-05T20:00:00Z", minutes: 300, used: 70)
    let separate = try reference(short, now: "2026-10-05T17:00:00Z")
    #expect(near(separate.remainingPercent, 60)); #expect(near(separate.differencePoints, -30))
    #expect(utc.differencePoints == 20) // Neither pool alters the other's reference.
}
@Test func activeTimePartitionIsAdditiveAcrossDST() throws {
    let cal = calendar("America/New_York"), hours = ExcludedHours()
    let start = date("2026-10-30T04:00:00Z"), split = date("2026-11-01T06:30:00Z"), end = date("2026-11-04T05:00:00Z")
    let total = try #require(Pacing.activeSeconds(from: start, to: end, excluding: hours, calendar: cal))
    let elapsed = try #require(Pacing.activeSeconds(from: start, to: split, excluding: hours, calendar: cal))
    let future = try #require(Pacing.activeSeconds(from: split, to: end, excluding: hours, calendar: cal))
    #expect(near(total, elapsed + future))
}
@Test func invalidScheduleAndPreferencesRoundTrip() throws {
    let hours = ExcludedHours(startMinute: -1, endMinute: 1440)
    #expect(!hours.valid)
    #expect(Pacing.reference(for: window(reset: "2026-10-06T00:00:00Z"), at: date("2026-10-05T12:00:00Z"), excluding: hours, calendar: calendar()) == .failure(.invalidSchedule))
    let selected = ExcludedHours(enabled: false, startMinute: 22 * 60 + 15, endMinute: 7 * 60 + 30)
    #expect(try JSONDecoder().decode(ExcludedHours.self, from: JSONEncoder().encode(selected)) == selected)
}

@Test func referenceSignAndPresentationBoundaries() {
    #expect(ReferencePresentation.tone(actualRemaining: 80, referenceRemaining: 71) == .ahead)
    #expect(ReferencePresentation.tone(actualRemaining: 60, referenceRemaining: 71) == .behind)
    #expect(ReferencePresentation.tone(actualRemaining: 70.9, referenceRemaining: 71) == .near)
    #expect(ReferencePresentation.tone(actualRemaining: 72, referenceRemaining: 71) == .ahead)
    #expect(ReferencePresentation.tone(actualRemaining: 70, referenceRemaining: 71) == .behind)
    #expect(ReferencePresentation.tone(actualRemaining: 51, referenceRemaining: 71) == .attention)
    #expect(ReferencePresentation.tone(actualRemaining: 51.1, referenceRemaining: 71) == .behind)
    #expect(ReferencePresentation.tone(actualRemaining: 10, referenceRemaining: 0) == .attention)
    #expect(ReferencePresentation.tone(actualRemaining: 10.1, referenceRemaining: 0) == .ahead)
    #expect(ReferencePresentation.tone(actualRemaining: 80, referenceRemaining: nil) == nil)
    #expect(ReferencePresentation.tone(actualRemaining: nil, referenceRemaining: 71) == nil)
    #expect(ReferencePresentation.tone(actualRemaining: 101, referenceRemaining: 71) == nil)
}
@Test func nightAgentConsumptionAlwaysCounts() throws {
    let first = try reference(window(reset: "2026-10-06T00:00:00Z", used: 20), now: "2026-10-05T22:00:00Z")
    let later = try reference(window(reset: "2026-10-06T00:00:00Z", used: 30), now: "2026-10-05T23:00:00Z")
    #expect(first.remainingPercent == 0 && later.remainingPercent == 0)
    #expect(first.differencePoints == 80 && later.differencePoints == 70)
}
