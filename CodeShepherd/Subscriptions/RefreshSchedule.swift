import Foundation

/// Check at UI ticks; fetch at most once every five minutes in the background.
enum RefreshSchedule {
    static let interval: TimeInterval = 300

    static func isDue(lastAttempt: Date?, now: Date) -> Bool {
        guard let lastAttempt else { return true }
        return now.timeIntervalSince(lastAttempt) >= interval
    }
}
