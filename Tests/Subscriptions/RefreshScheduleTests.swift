import Foundation
import Testing
@testable import CodeShepherd

@Test func backgroundRefreshBeforeCacheExpires() {
    let attempt = Date(timeIntervalSince1970: 1000)
    #expect(RefreshSchedule.isDue(lastAttempt: nil, now: attempt))
    #expect(!RefreshSchedule.isDue(lastAttempt: attempt, now: attempt.addingTimeInterval(299)))
    #expect(RefreshSchedule.isDue(lastAttempt: attempt, now: attempt.addingTimeInterval(300)))
    #expect(RefreshSchedule.interval < 600)
}

@Test func wakeAndFailuresKeepBoundedRefreshCadence() {
    let attempt = Date(timeIntervalSince1970: 1000)
    let wake = attempt.addingTimeInterval(3600)
    #expect(RefreshSchedule.isDue(lastAttempt: attempt, now: wake))
    // Record every attempt, including failures: no rapid retry loop after waking.
    #expect(!RefreshSchedule.isDue(lastAttempt: wake, now: wake.addingTimeInterval(15)))
    #expect(!RefreshSchedule.isDue(lastAttempt: wake, now: attempt))
    #expect(RefreshSchedule.isDue(lastAttempt: wake, now: wake.addingTimeInterval(300)))
}
