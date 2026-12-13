import BitcoinDevKit
import Foundation

/// A CPFP review covers the parent and child together. Keep the parent facts
/// with an unsigned draft so signing can detect a confirmation or a reorg.
struct FeePackage: Codable, Equatable {
    let parent: String
    let weight: UInt64
    let fee: UInt64?

    func childFee(vsize: UInt64, rate: Double) throws -> UInt64 {
        _ = try BitcoinWallet.rate(rate)
        guard (1...4_000_000).contains(weight), (1...4_000_000).contains(vsize),
              (fee ?? 0) <= AmountUnit.maxMoney else { throw WalletError.invalidTransaction }
        let target = UInt64(ceil(rate * (Double(weight) / 4 + Double(vsize))))
        // Incoming payments may be missing their prevouts. Count no fee
        // credit in that case, and always leave the child at least 1 sat/vB.
        return max(vsize, target - min(target, fee ?? 0))
    }
}

extension BitcoinWallet {
    func feePackage(for id: String) throws -> FeePackage {
        let txid = try Txid.fromString(hex: id)
        if let details = wallet.txDetails(txid: txid) {
            guard details.chainPosition.height == nil else { throw WalletError.stale }
            return FeePackage(parent: id, weight: details.tx.weight(), fee: details.fee?.toSat())
        }
        // Silent receives can be known only to the scanner, outside BDK's graph.
        guard let entry = silentLedger.transactions[id], entry.pending, entry.height == nil,
              let raw = entry.bytes else { throw WalletError.stale }
        let tx = try Transaction(transactionBytes: raw)
        guard tx.computeTxid() == txid else { throw WalletError.stale }
        return FeePackage(parent: id, weight: tx.weight(), fee: entry.fee)
    }

    func childPayment(_ id: String, rate: Double, frozen: Set<String>, policy: CoinPolicy) throws -> TransactionReview {
        let package = try feePackage(for: id)
        let all = coins()
        let required = all.filter { $0.txid == id }
        guard !required.isEmpty, required.allSatisfy({ !$0.confirmed }),
              frozen.isDisjoint(with: required.map(\.id)) else { throw WalletError.coinSelection }
        let destination = selfPaymentScript()
        let ordinary = wallet.listUnspent().map(\.outpoint)

        func build(_ inputs: [Coin]) throws -> TransactionReview {
            let ids = Set(inputs.map(\.id))
            let builder = TxBuilder().addUtxos(outpoints: ordinary.filter { ids.contains($0.identifier) })
                .manuallySelectedOnly().drainTo(script: destination).setExactSequence(nsequence: 0xfffffffd)
            let pinned = try addingSilentInputs(to: builder, ids: ids, sequence: 0xfffffffd)
            // Pricing fixed inputs at 1 sat/vB gives BDK's signed-size estimate
            // without asking for signatures before the user has reviewed the fee.
            let estimate = try pinned.feeRate(feeRate: Self.rate(1)).finish(wallet: wallet)
            let fee = try package.childFee(vsize: estimate.fee(), rate: rate)
            let total = inputs.reduce(UInt64.zero) { $0 + $1.value }
            guard total > fee + 546 else { throw WalletError.insufficientFunds }
            let psbt = try pinned.feeAbsolute(feeAmount: .fromSat(satoshi: fee)).finish(wallet: wallet)
            var review = try TransactionReview(psbt: psbt, wallet: wallet)
            guard review.fee == fee, Set(review.inputs) == ids,
                  review.outputs.count == 1, review.outputs[0].mine else { throw WalletError.invalidTransaction }
            review.feePackage = package
            review.requestedRate = rate
            return review
        }

        do { return try build(required) }
        catch CreateTxError.InsufficientFunds, CreateTxError.OutputBelowDustLimit, CreateTxError.CoinSelection,
              WalletError.insufficientFunds {
            // Only top up a small parent with eligible descriptor coins. Never
            // pull an unrelated silent receive into a fee bump.
            var topUp = policy
            topUp.requireSelection = false
            let candidates = all.filter { $0.txid != id && silentLedger.coins[$0.id] == nil }
            let extras = try topUp.eligible(candidates, frozen: frozen, selected: [], feeRate: rate)
                .sorted {
                    if $0.confirmed != $1.confirmed { return $0.confirmed }
                    return $0.value > $1.value
                }
            guard !extras.isEmpty else { throw WalletError.insufficientFunds }
            var chosen = required
            for extra in extras {
                chosen.append(extra)
                do { return try build(chosen) }
                catch CreateTxError.InsufficientFunds, CreateTxError.OutputBelowDustLimit, CreateTxError.CoinSelection,
                      WalletError.insufficientFunds {
                    continue
                }
            }
            throw WalletError.insufficientFunds
        }
    }
}
