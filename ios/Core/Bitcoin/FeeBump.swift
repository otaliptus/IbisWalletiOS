import BitcoinDevKit
import Foundation

enum FeeAction: String, CaseIterable {
    case replace = "RBF"
    case child = "CPFP"
    case cancel = "Cancel transaction"
}

extension BitcoinWallet {
    func bump(_ id: String, action: FeeAction, rate: Double, frozen: Set<String>, policy: CoinPolicy,
              redirect: String? = nil, silentRecipients: [String: String]? = nil) throws -> TransactionReview {
        let feeRate = try Self.rate(rate)
        guard action == .cancel || redirect == nil else { throw WalletError.invalidRequest }
        if action == .child {
            return try childPayment(id, rate: rate, frozen: frozen, policy: policy)
        }

        let txid = try Txid.fromString(hex: id)
        guard let details = wallet.txDetails(txid: txid), details.chainPosition.height == nil,
              details.balanceDelta < 0, let previousFee = details.fee?.toSat() else { throw WalletError.stale }
        let original = details.tx
        let inputs = Set(original.input().map { $0.previousOutput.identifier })
        guard frozen.isDisjoint(with: inputs) else { throw WalletError.coinSelection }
        guard rate * Double(original.weight()) / 4 > Double(previousFee) else { throw WalletError.feeTooLow }

        var next: TransactionReview
        if action == .cancel {
            guard original.isExplicitlyRbf() else { throw WalletError.notReplaceable }
            next = try cancellation(txid, inputs: inputs, rate: rate, previousFee: previousFee, redirect: redirect)
        } else {
            // BDK decides whether a fee bump can be built, including a prior
            // replacement whose sequence no longer explicitly signals RBF.
            let psbt: Psbt
            do { psbt = try BumpFeeTxBuilder(txid: txid, feeRate: feeRate).finish(wallet: wallet) }
            catch CreateTxError.FeeRateTooLow, CreateTxError.FeeTooLow { throw WalletError.feeTooLow }
            catch CreateTxError.InsufficientFunds, CreateTxError.CoinSelection { throw WalletError.insufficientFunds }
            catch { throw WalletError.notReplaceable }
            next = try TransactionReview(psbt: psbt, wallet: wallet)
            let added = Set(next.inputs).subtracting(inputs)
            var topUp = policy
            topUp.requireSelection = false
            let eligible = try topUp.eligible(coins(), frozen: frozen, selected: [], feeRate: rate)
            guard added.isSubset(of: Set(eligible.map(\.id))) else { throw WalletError.coinSelection }
            let recipients = original.output().map { TransferOutput($0, wallet: wallet) }.filter { !$0.mine }
            let external = next.outputs.filter { !$0.mine }
            guard Dictionary(grouping: recipients, by: { $0 }).mapValues(\.count)
                    == Dictionary(grouping: external, by: { $0 }).mapValues(\.count) else {
                throw WalletError.invalidTransaction
            }
            if !added.isEmpty && recipients.contains(where: { $0.destination.hasPrefix("bc1p") }) {
                // A missing record cannot distinguish a Taproot address from a
                // one-time key. Only an explicit empty record means ordinary.
                guard let silentRecipients else { throw WalletError.unavailable }
                if !silentRecipients.isEmpty {
                    next = try rebuildSilentReplacement(next, original: original, destinations: silentRecipients)
                }
            } else {
                next.silentRecipients = silentRecipients ?? [:]
            }
        }

        guard let fee = next.fee, fee > previousFee, inputs.isSubset(of: next.inputs) else {
            throw WalletError.feeTooLow
        }
        next.knowsRecipients = action == .cancel || silentRecipients != nil
        next.replacing = id
        next.previousFee = previousFee
        next.requestedRate = rate
        return next
    }

    /// Build only in a scratch copy. Leaving the original in the live graph
    /// keeps its inputs unavailable until a replacement is actually broadcast.
    func replacementWallet(for txid: Txid) throws -> BitcoinWallet {
        let scratch = try BitcoinWallet(source: source, snapshot: snapshot(), gap: gap, silent: silentLedger)
        let evicted = UInt64(Date().timeIntervalSince1970) + 1
        scratch.wallet.applyEvictedTxs(evictedTxs: [EvictedTx(txid: txid, evictedAt: evicted)])
        return scratch
    }

    private func cancellation(_ txid: Txid, inputs: Set<String>, rate: Double, previousFee: UInt64,
                              redirect: String?) throws -> TransactionReview {
        let request = try redirect.map { try PaymentRequest.parse($0) }
        if let request {
            guard request.rail == .bitcoin, !request.payjoinRequired else { throw WalletError.invalidRequest }
        }
        let target = request?.destination ?? wallet.nextUnusedAddress(
            keychain: descriptors.change == nil ? .external : .internal
        ).address.description
        let scratch = try replacementWallet(for: txid)
        let available = scratch.wallet.listUnspent().map(\.outpoint).filter { inputs.contains($0.identifier) }
        guard available.count == inputs.count else { throw WalletError.stale }

        var destination = target
        var mapping = [String: String]()
        if target.lowercased().hasPrefix("sp1") {
            let outputs = try scratch.silentOutputs(Array(inputs), recipients: [target], curve: Curve())
            guard let output = outputs.first else { throw WalletError.invalidAddress }
            destination = try output.address()
            mapping[destination] = output.recipient
        }
        let address = try Address(address: destination, network: .bitcoin)
        let builder = TxBuilder().addUtxos(outpoints: available).manuallySelectedOnly()
            .setExactSequence(nsequence: 0xfffffffd).drainTo(script: address.scriptPubkey())
        let size = try builder.feeRate(feeRate: Self.rate(1)).finish(wallet: scratch.wallet).fee()
        let fee = max(previousFee + size, UInt64(ceil(Double(size) * rate)))
        let psbt = try builder.feeAbsolute(feeAmount: .fromSat(satoshi: fee)).finish(wallet: scratch.wallet)
        var review = try TransactionReview(psbt: psbt, wallet: wallet)
        guard review.fee == fee, review.outputs.count == 1, review.outputs[0].destination == address.description,
              request != nil || review.outputs[0].mine else { throw WalletError.invalidTransaction }
        if let amount = request?.amount, amount != review.outputs[0].amount { throw WalletError.invalidAmount }
        review.silentRecipients = mapping
        return review
    }

    func selfPaymentScript() -> Script {
        wallet.revealNextAddress(keychain: descriptors.change == nil ? .external : .internal).address.scriptPubkey()
    }
}
