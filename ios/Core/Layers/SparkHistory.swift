import Foundation

/// Spark exposes local SDK history in pages. Network sync and recovery fetch
/// the whole window. Background events can overlap the last fetch by five minutes.
enum SparkHistory {
    static let pageSize = 50
    static let maximum = 1_000

    static func since(_ snapshot: SparkSnapshot, full: Bool, now: Date) -> UInt64? {
        guard !full, !snapshot.partial, !snapshot.payments.isEmpty, snapshot.deposits.isEmpty,
              !snapshot.payments.contains(where: \.pending),
              let previous = snapshot.historyUpdated, previous.timeIntervalSince1970 > 0 else { return nil }
        return UInt64(max(0, min(now.timeIntervalSince1970, previous.timeIntervalSince1970 - 300)))
    }

    static func load(previous: SparkSnapshot, full: Bool, now: Date,
                     page: (_ offset: UInt32, _ limit: UInt32, _ from: UInt64?) async throws -> [Activity]) async throws -> [Activity] {
        let start = since(previous, full: full, now: now)
        var byID: [String: Activity] = [:]
        if start != nil {
            for item in previous.payments { byID[item.id] = item }
        }
        for offset in stride(from: 0, to: maximum, by: pageSize) {
            try Task.checkCancellation()
            let items = try await page(UInt32(offset), UInt32(pageSize), start)
            for item in items { byID[item.id] = item }
            if items.count < pageSize { break }
        }
        let ordered = byID.values.sorted { left, right in
            if left.timestamp == right.timestamp { return left.id < right.id }
            return (left.timestamp ?? .distantPast) > (right.timestamp ?? .distantPast)
        }
        return Array(ordered.prefix(maximum))
    }
}

extension SparkReceipt {
    func isPaid(in payments: [Activity]) -> Bool {
        let expected = request.trimmed
        guard !expected.isEmpty else { return false }
        return payments.contains { payment in
            guard payment.rail == .spark, payment.received, !payment.pending, !payment.failed,
                  let invoice = payment.invoice?.trimmed.nonempty else { return false }
            return expected.caseInsensitiveCompare(invoice) == .orderedSame
        }
    }
}

extension SparkDeposit {
    /// The credited amount can exclude claim fees. New history has the exact
    /// output index. Older iOS entries only identify the funding transaction.
    func wasCredited(in payments: [Activity]) -> Bool {
        payments.contains { item in
            guard item.rail == .spark, item.asset == "BTC", item.received, !item.pending, !item.failed,
                  let id = item.onchainID, id.caseInsensitiveCompare(txid) == .orderedSame else { return false }
            return item.onchainOutput == nil || item.onchainOutput == vout
        }
    }
}
