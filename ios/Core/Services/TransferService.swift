#if os(iOS)
import BitcoinDevKit
import SwiftUI

/// The layer stays connected while Bitcoin is refreshed for a transfer.
/// Keep the temporary Electrum connection scoped to this review.
struct TransferBitcoinSession {
    let epoch: UUID
    let walletID: UUID
    let backend: BitcoinServer
    let selected: ElectrumServer
    let usesTor: Bool
    let coins: [Coin]
    let fees: FeeEstimates?
}

extension WalletModel {
    func refreshTransferBitcoin() async throws -> TransferBitcoinSession {
        let epoch = networkID
        let connection = try await transferServer(epoch: epoch)
        let settings = connection.settings
        let usesTor = connection.route.proxy != nil
        guard let record = current else { throw WalletError.stale }
        let engine = try record.transferWallet()
        _ = try await connection.connect()
        try Task.checkCancellation()
        guard networkID == epoch, !lockedWallet, preferences.bitcoinServer == settings,
              preferences.plan(settings, liquid: false).usesTor(settings) == usesTor else { throw WalletError.stale }
        let full = try engine.wallet.startFullScan().build()
        let update = try await connection.scan(full, gap: record.gap)
        try engine.wallet.applyUpdate(update: update)
        let estimates = preferences.feeProvider == .electrum ? try? await connection.fees() : nil
        try Task.checkCancellation()
        guard networkID == epoch, !lockedWallet, current?.id == record.id,
              preferences.bitcoinServer == settings, preferences.plan(settings, liquid: false).usesTor(settings) == usesTor,
              current?.receiveIndex == record.receiveIndex,
              !spending else { throw WalletError.stale }
        let snapshot = try engine.snapshot()
        let history = engine.balance().history
        updateWallet { wallet in
            wallet.snapshot = snapshot
            wallet.reconcilePayjoins(history)
            wallet.reconcileFunding(history, on: .bitcoin)
        }
        let unavailable = current?.unavailableCoins ?? []
        let coins = engine.coins().filter { !unavailable.contains($0.id) }
        return TransferBitcoinSession(epoch: epoch, walletID: record.id, backend: connection, selected: settings,
                                      usesTor: usesTor, coins: coins, fees: estimates)
    }

    private func checkTransfer(_ connection: TransferBitcoinSession) throws {
        guard let selected = preferences.bitcoinServer, selected == connection.selected,
              preferences.plan(selected, liquid: false).usesTor(selected) == connection.usesTor,
              networkID == connection.epoch, current?.id == connection.walletID,
              !lockedWallet, rail == .spark, spark != nil, spending, status == .online else {
            throw WalletError.stale
        }
    }

    private func checkpointTransfer(_ update: (inout WalletRecord) throws -> Void) async throws {
        let epoch = networkID
        var next = profile
        guard [.spark, .ark].contains(rail), spending, !lockedWallet, status == .online,
              let index = next.wallets.firstIndex(where: { $0.id == next.currentID }) else { throw WalletError.stale }
        try update(&next.wallets[index])
        try await commit(next)
        guard networkID == epoch, current?.id == next.currentID, !lockedWallet else { throw WalletError.stale }
    }

    func submitSparkDeposit(_ funding: SparkFunding, label: String?, connection: TransferBitcoinSession) async throws -> String {
        try checkTransfer(connection)
        guard funding.server == connection.selected else { throw WalletError.stale }
        try await checkpointTransfer { _ = try funding.sign(in: &$0, label: label) }
        guard let deposit = current?.pendingSparkDeposit else { throw WalletError.stale }
        return try await retrySparkDeposit(deposit, connection: connection)
    }

    func retrySparkDeposit(_ deposit: PendingSparkDeposit, connection: TransferBitcoinSession) async throws -> String {
        try checkTransfer(connection)
        guard let current else { throw WalletError.stale }
        let tx = try deposit.transaction(for: current)
        do {
            let txid = try await connection.backend.broadcast(tx)
            try checkTransfer(connection)
            guard txid == deposit.txid else { throw WalletError.paymentUnknown }
            try await checkpointTransfer { try $0.finishSparkDeposit(deposit) }
            return txid
        } catch { throw WalletError.paymentUnknown }
    }

    func withdrawSpark(_ plan: SparkReview, to target: BitcoinTransferTarget, wallet: SparkWallet,
                       label: String?) async throws -> String {
        guard wallet === spark, plan.method == "Bitcoin", plan.token == nil, plan.recipients.count == 1,
              plan.recipients.first?.destination == target.address else { throw WalletError.stale }
        try await checkpointTransfer { try target.reserve(in: &$0) }
        guard wallet === spark else { throw WalletError.stale }
        let payments = try await wallet.submit(plan)
        guard wallet === spark, payments.count == 1, let payment = payments.first, !payment.failed else {
            throw WalletError.paymentUnknown
        }
        updateWallet { record in
            record.recordTransfer(payment.id, on: .spark, label: label)
            record[history: .spark].paymentRecipients[payment.id] = target.address
            if let hash = payment.onchainID { record.recordTransfer(hash, on: .bitcoin, label: label) }
        }
        return payment.id
    }

    func withdrawArk(_ plan: ArkTransfer, to target: BitcoinTransferTarget, wallet: ArkWallet,
                     label: String?) async throws -> String {
        guard wallet === ark, [.offboard, .bitcoin].contains(plan.method),
              plan.destination == target.address else { throw WalletError.stale }
        try await checkpointTransfer { try target.reserve(in: &$0) }
        guard wallet === ark else { throw WalletError.stale }
        let result = try await wallet.submit(plan)
        guard wallet === ark, Data(hex: result.id)?.count == 32 else { throw WalletError.paymentUnknown }
        updateWallet { $0.recordTransfer(result.id, on: .bitcoin, label: label) }
        return result.id
    }
}
#endif
