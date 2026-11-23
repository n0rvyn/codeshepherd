import CryptoKit
import Foundation

struct FinOpsBillingSnapshot: Codable, Identifiable, Sendable {
    struct Charge: Codable, Identifiable, Sendable {
        var id = UUID()
        let since: Date
        let before: Date
        let project: String?
        let lineItem: String?
        let amount: Decimal?
        let currency: String?
    }

    enum ImportError: LocalizedError {
        case invalidPage, overlappingBuckets, empty

        var errorDescription: String? {
            switch self {
            case .invalidPage: "Choose JSON files from the OpenAI organization Costs API."
            case .overlappingBuckets: "These files have overlapping cost windows. Import each export separately."
            case .empty: "There are no cost windows in these files."
            }
        }
    }

    private struct Page: Decodable {
        struct Bucket: Decodable {
            struct Result: Decodable {
                struct Amount: Decodable {
                    let value: Decimal?
                    let currency: String?
                }
                let object: String
                let amount: Amount?
                let projectId: String?
                let lineItem: String?
            }
            let object: String
            let startTime: Int64
            let endTime: Int64
            let results: [Result]
        }
        let object: String
        let data: [Bucket]
        let hasMore: Bool
    }

    let id: String
    let importedAt: Date
    let fileNames: [String]
    let since: Date
    let before: Date
    let windowCount: Int
    let includesLastPage: Bool
    let charges: [Charge]

    var totals: [String: Decimal] {
        charges.reduce(into: [:]) { totals, row in
            if let amount = row.amount, let currency = row.currency { totals[currency, default: 0] += amount }
        }
    }

    static func read(urls: [URL]) throws -> Self {
        let files = try urls.map { url in
            let opened = url.startAccessingSecurityScopedResource()
            defer { if opened { url.stopAccessingSecurityScopedResource() } }
            return (name: url.lastPathComponent, data: try Data(contentsOf: url))
        }
        return try read(files)
    }

    static func read(_ files: [(name: String, data: Data)], at date: Date = .now) throws -> Self {
        guard !files.isEmpty else { throw ImportError.empty }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let pages: [Page]
        do { pages = try files.map { try decoder.decode(Page.self, from: $0.data) } }
        catch { throw ImportError.invalidPage }
        guard pages.allSatisfy({ $0.object == "page" }) else { throw ImportError.invalidPage }
        let buckets = pages.flatMap(\.data).sorted { $0.startTime < $1.startTime }
        guard let earliest = buckets.first, let latest = buckets.last else { throw ImportError.empty }
        var previousEnd: Int64?
        var charges: [Charge] = []
        for bucket in buckets {
            guard bucket.object == "bucket", bucket.endTime > bucket.startTime else { throw ImportError.invalidPage }
            guard previousEnd.map({ $0 <= bucket.startTime }) ?? true else { throw ImportError.overlappingBuckets }
            previousEnd = bucket.endTime
            let first = Date(timeIntervalSince1970: Double(bucket.startTime))
            let end = Date(timeIntervalSince1970: Double(bucket.endTime))
            for result in bucket.results {
                guard result.object == "organization.costs.result" else { throw ImportError.invalidPage }
                let currency = result.amount?.currency?.uppercased()
                let validCurrency = currency.flatMap {
                    $0.utf8.count == 3 && $0.utf8.allSatisfy { (65...90).contains($0) } ? $0 : nil
                }
                let amount = result.amount?.value.flatMap { value in
                    value.isNaN || validCurrency == nil ? nil : value
                }
                charges.append(Charge(since: first, before: end, project: result.projectId,
                                      lineItem: result.lineItem, amount: amount, currency: validCurrency))
            }
        }
        let digests = files.map { SHA256.hash(data: $0.data).description }.sorted()
        return Self(id: digests.joined(separator: " / "), importedAt: date, fileNames: files.map(\.name).sorted(),
                    since: Date(timeIntervalSince1970: Double(earliest.startTime)),
                    before: Date(timeIntervalSince1970: Double(latest.endTime)), windowCount: buckets.count,
                    includesLastPage: pages.contains(where: { !$0.hasMore }), charges: charges)
    }
}
