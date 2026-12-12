import BreezSdkSpark
import Foundation

/// A batch is an ordered list of individually reviewed Spark sends. The
/// wallet retains a checkpoint until every item has a receipt. A restart
/// can never silently prepare new payments for the same unfinished batch.
struct SparkBatchProgress: Codable, Equatable, Identifiable {
    let id: UUID
    let total: Int
    var receipts = [String]()

    mutating func record(_ payment: Activity, at index: Int) throws {
        guard index == receipts.count, index < total, payment.rail == .spark, payment.sent,
              !payment.failed, !payment.id.isEmpty, !receipts.contains(payment.id) else {
            throw WalletError.paymentUnknown
        }
        receipts.append(payment.id)
    }
}

extension SparkReview {
    static func batch(_ items: [Self], available: U128) throws -> Self {
        guard (2...250).contains(items.count), let first = items.first,
              Set(items.map(\.id)).count == items.count else { throw WalletError.invalidRequest }
        var amount: U128 = 0
        var fees: U128 = 0
        var destinations = [SparkRecipient]()
        for item in items {
            guard item.recipients.count == 1, let recipient = item.recipients.first, !recipient.drain,
                  let units = recipient.amount, item.token?.id == first.token?.id,
                  case .standard(let prepared, _) = item.operation else { throw WalletError.invalidRequest }
            switch prepared.paymentMethod {
            case .sparkAddress, .sparkInvoice: break
            default: throw WalletError.sparkBatchAddress
            }
            amount += try SparkToken.number(units)
            fees += try SparkToken.number(item.fee, allowZero: true)
            destinations.append(recipient)
        }
        guard amount + fees <= available else { throw WalletError.insufficientFunds }
        return Self(recipients: destinations, token: first.token, fee: String(describing: fees), method: "Spark",
                    expires: items.compactMap(\.expires).min(), operation: .batch(items),
                    totalDebit: String(describing: amount + fees))
    }
}

extension WalletRecord {
    mutating func startSparkBatch(id: UUID, total: Int) throws {
        guard sparkBatch == nil else { throw WalletError.sparkBatchInterrupted }
        guard (2...250).contains(total) else { throw WalletError.invalidRequest }
        sparkBatch = SparkBatchProgress(id: id, total: total)
    }

    mutating func recordSparkPayment(_ activity: Activity, recipient: String, label: String,
                                     batchID: UUID? = nil, index: Int = 0) throws {
        if let batchID {
            guard var batch = sparkBatch, batch.id == batchID else { throw WalletError.stale }
            try batch.record(activity, at: index)
            sparkBatch = batch.receipts.count == batch.total ? nil : batch
        }
        var snapshot = sparkSnapshot ?? SparkSnapshot()
        snapshot.payments.removeAll { $0.id == activity.id }
        snapshot.payments.insert(activity, at: 0)
        sparkSnapshot = snapshot
        self[history: .spark].paymentRecipients[activity.id] = recipient
        if let label = label.trimmed.nonempty {
            labels[.spark].transactions[activity.id] = label
            labels[.spark].addresses[recipient] = label
        }
    }
}
