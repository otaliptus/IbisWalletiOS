import Bark
import Foundation

struct ArkRenewal: Identifiable {
    let id = UUID()
    let coins: [ArkCoin]
    let scheduled: UInt32?
    let fee: UInt64
    let delegated: Bool

    /// Sum all fractional fees first. Rounding each VTXO up would overstate the total.
    static func fee(_ coins: [ArkCoin], at height: UInt32, terms: RefreshFees) throws -> UInt64 {
        guard height > 0, !coins.isEmpty, terms.baseFeeSats <= AmountUnit.maxMoney else { throw WalletError.invalidAmount }
        let tiers = terms.ppmExpiryTable.sorted { $0.expiryBlocksThreshold < $1.expiryBlocksThreshold }
        var numerator: UInt128 = 0
        for coin in coins {
            guard coin.expiry > height, coin.amount <= AmountUnit.maxMoney else { throw WalletError.invalidAmount }
            let remaining = coin.expiry - height
            let rate = tiers.last { $0.expiryBlocksThreshold <= remaining }?.ppm ?? 0
            let product = UInt128(coin.amount) * UInt128(rate)
            let (total, overflow) = numerator.addingReportingOverflow(product)
            guard !overflow, total <= UInt128(AmountUnit.maxMoney) * 1_000_000 else { throw WalletError.invalidAmount }
            numerator = total
        }
        let fee = UInt64((numerator + 999_999) / 1_000_000)
        guard fee <= AmountUnit.maxMoney - terms.baseFeeSats else { throw WalletError.invalidAmount }
        return terms.baseFeeSats + fee
    }
}

extension ArkWallet {
    func quoteRefresh(_ coins: [ArkCoin], height: UInt32?, delegated: Bool) async throws -> ArkRenewal {
        let wallet = try active().wallet
        let ids = coins.map(\.id)
        guard !coins.isEmpty, Set(ids).count == ids.count, coins.allSatisfy(\.spendable) else { throw WalletError.coinSelection }
        let fee: UInt64
        if let height {
            guard let info = await wallet.arkInfo() else { throw WalletError.offline }
            fee = try ArkRenewal.fee(coins, at: height, terms: info.feeSchedule.refresh)
        } else { fee = try await wallet.estimateRefreshFee(vtxoIds: ids).feeSats }
        let review = ArkRenewal(coins: coins, scheduled: height, fee: fee, delegated: delegated)
        try register(review.id)
        return review
    }

    func renew(_ review: ArkRenewal) async throws -> String {
        try consume(review.id)
        let wallet = try active().wallet
        let live = try await wallet.spendableVtxos().map(ArkCoin.init)
        guard review.coins.allSatisfy(live.contains) else { throw WalletError.stale }
        let ids = review.coins.map(\.id)
        if let height = review.scheduled {
            guard let info = await wallet.arkInfo(),
                  try ArkRenewal.fee(review.coins, at: height, terms: info.feeSchedule.refresh) <= review.fee else {
                throw WalletError.stale
            }
            guard let round = try await wallet.refreshVtxosScheduled(vtxoIds: ids, scheduledHeight: height) else {
                throw WalletError.unavailable
            }
            return String(round.id)
        }
        guard try await wallet.estimateRefreshFee(vtxoIds: ids).feeSats <= review.fee else { throw WalletError.stale }
        if review.delegated {
            guard let round = try await wallet.refreshVtxosDelegated(vtxoIds: ids) else { throw WalletError.unavailable }
            return String(round.id)
        }
        return try await wallet.refreshVtxos(vtxoIds: ids) ?? ""
    }

    func cancelRound(_ id: UInt32) async throws { try await active().wallet.cancelPendingRound(roundId: id) }

    func exportCoins(_ ids: [String]) async throws -> Data {
        guard !ids.isEmpty else { throw WalletError.coinSelection }
        let wallet = try active().wallet
        var result = [String]()
        for id in ids { result.append(try await wallet.vtxoEncoded(vtxoId: id)) }
        return try JSONEncoder().encode(result)
    }

    func importCoins(_ data: Data) async throws -> [String] {
        let values = try JSONDecoder().decode([String].self, from: data)
        guard (1...5000).contains(values.count), values.allSatisfy({ !$0.isEmpty && Data(hex: $0) != nil }) else {
            throw WalletError.invalidFile
        }
        return try await active().wallet.importVtxos(encodedVtxos: values, args: ImportVtxoArgs())
    }
}
