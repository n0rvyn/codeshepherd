import Foundation
import Testing
@testable import CodeShepherd

private func utc(_ year: Int, _ month: Int, _ day: Int) -> Date {
    CreditGrant.calendar.date(from: DateComponents(year: year, month: month, day: day))!
}

@Test func apiCreditPacesAgainstTheFullGrantPeriod() throws {
    let grant = CreditGrant(amount: 100)
    let balance = try #require(grant.balance(spend: Decimal(string: "27.77")!, at: utc(2026, 11, 22)))
    #expect(balance.remaining == Decimal(string: "72.23"))
    #expect(balance.reference == 30)
    #expect(balance.difference == Decimal(string: "42.23"))
    #expect(abs(balance.remainingPercent - 72.23) < 0.0001)
    #expect(abs(balance.referencePercent - 30) < 0.0001)
    #expect(grant.balance(spend: 101, at: utc(2026, 11, 22))?.remaining == 0)
}

@Test func apiCreditRequiresAPositiveAllowanceAndAValidResetDay() {
    let date = utc(2026, 12, 5)
    #expect(CreditGrant(resetDay: 10).balance(spend: 17, at: date) == nil)
    #expect(CreditGrant(amount: 0).balance(spend: 17, at: date) == nil)
    #expect(CreditGrant(amount: 100, resetDay: 32).balance(spend: 17, at: date) == nil)
    #expect(CreditGrant(resetDay: 10).costPeriod(at: date) ==
            DateInterval(start: utc(2026, 12, 1), end: utc(2027, 1, 1)))
}

@Test func apiCreditRollsOverAtTheConfiguredUTCMidnight() {
    let grant = CreditGrant(amount: 100, resetDay: 10)
    let renewal = utc(2027, 1, 10)
    #expect(grant.costPeriod(at: renewal.addingTimeInterval(-1)) ==
            DateInterval(start: utc(2026, 12, 10), end: renewal))
    #expect(grant.costPeriod(at: renewal) ==
            DateInterval(start: renewal, end: utc(2027, 2, 10)))
    #expect(grant.balance(spend: 0, at: renewal)?.reference == 100)
}

@Test func apiCreditUsesTheLastDayInShortMonthsAndKeepsTheResetDay() {
    let grant = CreditGrant(amount: 100, resetDay: 31)
    #expect(grant.costPeriod(at: utc(2027, 2, 27)) ==
            DateInterval(start: utc(2027, 1, 31), end: utc(2027, 2, 28)))
    #expect(grant.costPeriod(at: utc(2027, 2, 28)) ==
            DateInterval(start: utc(2027, 2, 28), end: utc(2027, 3, 31)))
    #expect(grant.costPeriod(at: utc(2028, 2, 29)) ==
            DateInterval(start: utc(2028, 2, 29), end: utc(2028, 3, 31)))
}
