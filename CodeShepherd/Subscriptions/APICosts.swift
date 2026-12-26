import Foundation

struct APICosts: Sendable {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func fetch(key: String, start: Date, end: Date) async throws -> Decimal {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.openai.com"
        components.path = "/v1/organization/costs"
        let startTime = Int(start.timeIntervalSince1970)
        let endTime = Int(end.timeIntervalSince1970)
        guard startTime < endTime else { return 0 }

        var cursor: String?
        var seenCursors = Set<String>()
        var total: Decimal = 0
        repeat {
            components.queryItems = [
                URLQueryItem(name: "start_time", value: String(startTime)),
                URLQueryItem(name: "end_time", value: String(endTime)),
                URLQueryItem(name: "bucket_width", value: "1d"),
                URLQueryItem(name: "limit", value: "31")
            ]
            if let cursor { components.queryItems?.append(URLQueryItem(name: "page", value: cursor)) }
            guard let url = components.url else { throw Failure.invalidResponse }
            var request = URLRequest(url: url, timeoutInterval: 15)
            request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw Failure.invalidResponse }
            guard (200..<300).contains(response.statusCode) else { throw Failure.http(response.statusCode) }
            let page = try JSONDecoder().decode(Page.self, from: data)
            for bucket in page.data {
                for result in bucket.results {
                    guard result.amount.currency.lowercased() == "usd" else { throw Failure.unsupportedCurrency }
                    total += result.amount.value
                }
            }
            if page.has_more {
                guard let next = page.next_page, seenCursors.insert(next).inserted else { throw Failure.invalidResponse }
                cursor = next
            } else {
                cursor = nil
            }
        } while cursor != nil
        return total
    }

    private struct Page: Decodable {
        struct Bucket: Decodable {
            struct Result: Decodable {
                struct Amount: Decodable {
                    let currency: String
                    let value: Decimal
                }
                let amount: Amount
            }
            let results: [Result]
        }
        let data: [Bucket]
        let has_more: Bool
        let next_page: String?
    }

    enum Failure: Error {
        case http(Int), invalidResponse, unsupportedCurrency
    }
}

struct CreditGrant: Codable, Equatable, Sendable {
    static let resetDays = 1...31

    var amount: Decimal?
    var resetDay: Int

    init(amount: Decimal? = nil, resetDay: Int = 1) {
        self.amount = amount
        self.resetDay = resetDay
    }

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    func costPeriod(at date: Date) -> DateInterval {
        let calendar = Self.calendar
        let month = calendar.dateInterval(of: .month, for: date)!
        guard let amount, amount > 0, Self.resetDays.contains(resetDay) else { return month }

        let reset = resetDate(inMonthStarting: month.start, calendar: calendar)
        if date < reset {
            let previousMonth = calendar.date(byAdding: .month, value: -1, to: month.start)!
            return DateInterval(start: resetDate(inMonthStarting: previousMonth, calendar: calendar), end: reset)
        }
        return DateInterval(start: reset, end: resetDate(inMonthStarting: month.end, calendar: calendar))
    }

    func balance(spend: Decimal, at date: Date) -> CreditBalance? {
        guard let amount, amount > 0, Self.resetDays.contains(resetDay) else { return nil }
        let period = costPeriod(at: date)
        let remaining = min(amount, max(0, amount - spend))
        let fraction = min(1, max(0, period.end.timeIntervalSince(date) / period.duration))
        return CreditBalance(remaining: remaining, reference: amount * Decimal(fraction),
                             remainingPercent: NSDecimalNumber(decimal: remaining / amount).doubleValue * 100,
                             referencePercent: fraction * 100)
    }

    private func resetDate(inMonthStarting monthStart: Date, calendar: Calendar) -> Date {
        let days = calendar.range(of: .day, in: .month, for: monthStart)!.count
        return calendar.date(byAdding: .day, value: min(resetDay, days) - 1, to: monthStart)!
    }
}

struct CreditBalance: Sendable {
    let remaining: Decimal
    let reference: Decimal
    let remainingPercent: Double
    let referencePercent: Double
    var difference: Decimal { remaining - reference }
}
