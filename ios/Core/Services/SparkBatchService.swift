#if os(iOS)
import SwiftUI

extension WalletModel {
    func sendSpark(_ plan: SparkReview, label: String, using wallet: SparkWallet,
                   progress: @escaping (Activity) -> Void) async throws {
        guard spark === wallet, spending, rail == .spark, !lockedWallet, let id = current?.id,
              sparkAsset == plan.token?.id else { throw WalletError.stale }
        if let expires = plan.expires, expires <= Date() { throw WalletError.expired }
        let items: [SparkReview]
        let batchID: UUID?
        if case .batch(let batch) = plan.operation {
            guard batch.count == plan.recipients.count else { throw WalletError.invalidRequest }
            try await wallet.checkFunding(plan)
            try await wallet.consume(plan.id)
            try await checkpointSpark(wallet, walletID: id) { try $0.startSparkBatch(id: plan.id, total: batch.count) }
            batchID = plan.id
            items = batch
        } else {
            items = [plan]
            batchID = nil
        }
        payment = nil
        layerDraft = LayerSendDraft(unit: preferences.layerUnit, tokenID: sparkAsset)
        for (index, item) in items.enumerated() {
            guard spark === wallet, current?.id == id, !lockedWallet, spending, sparkAsset == plan.token?.id,
                  let recipient = item.recipients.first else { throw WalletError.stale }
            if batchID != nil {
                guard current?.sparkBatch?.id == batchID, current?.sparkBatch?.receipts.count == index else {
                    throw WalletError.stale
                }
            }
            // submit uses the prepared item's UUID as its idempotency key.
            let payments = try await wallet.submit(item)
            guard payments.count == 1, let payment = payments.first else { throw WalletError.paymentUnknown }
            try await checkpointSpark(wallet, walletID: id) {
                try $0.recordSparkPayment(payment, recipient: recipient.destination, label: label,
                                          batchID: batchID, index: index)
            }
            if let state = current?.sparkSnapshot {
                sparkState = state
                balance = state.balance(token: sparkToken)
            }
            progress(payment)
        }
    }

    private func checkpointSpark(_ wallet: SparkWallet, walletID: UUID,
                                 _ change: (inout WalletRecord) throws -> Void) async throws {
        var next = profile
        guard wallet === spark, !lockedWallet, next.currentID == walletID,
              let index = next.wallets.firstIndex(where: { $0.id == walletID }) else { throw WalletError.stale }
        try change(&next.wallets[index])
        try await commit(next)
        guard wallet === spark, current?.id == walletID, !lockedWallet else { throw WalletError.paymentUnknown }
    }

    func resetSparkBatch(_ batch: SparkBatchProgress) async throws {
        var next = profile
        guard !spending, !lockedWallet, rail == .spark,
              let index = next.wallets.firstIndex(where: { $0.id == next.currentID }),
              next.wallets[index].sparkBatch == batch else { throw WalletError.stale }
        next.wallets[index].sparkBatch = nil
        try await commit(next)
    }
}
#endif
