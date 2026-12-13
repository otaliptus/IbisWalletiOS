import BitcoinDevKit
import Foundation

extension BitcoinWallet {
    var supportsPayjoin: Bool {
        canSign && source.supportsMessages
    }

    /// The receiver only contributes locally signable descriptor coins.
    /// The protocol coordinator cannot derive silent payment one-time keys.
    func payjoinCandidates(record: WalletRecord, policy: CoinPolicy, feeRate: Double?) throws -> [JSONObject] {
        guard supportsPayjoin, source == record.source else { throw WalletError.unavailable }
        let unavailable = record.unavailableCoins
        let spendable = wallet.listUnspent().filter { output in
            !unavailable.contains(output.outpoint.identifier) &&
                (!policy.confirmedOnly || output.chainPosition.height != nil)
        }
        let suspicious = Set(coins().filter { policy.dustProtection && policy.suspectedDust($0, feeRate: feeRate) }.map(\.id))
        return spendable.compactMap { output -> JSONObject? in
            let id = output.outpoint.identifier
            guard !suspicious.contains(id) else { return nil }
            let script = output.txout.scriptPubkey
            let kind = ScriptKind(script.toBytes())
            var item: JSONObject = ["outpoint": id, "value": output.txout.value.toSat(),
                                    "script": script.toBytes().base64EncodedString()]
            switch kind {
            case .p2wpkh, .p2tr: break
            case .p2pkh, .p2sh:
                guard let tx = try? wallet.getTx(txid: output.outpoint.txid)?.transaction else { return nil }
                item["previous"] = tx.serialize().base64EncodedString()
                if kind == .p2sh {
                    // Ask BDK for the exact redeem script without revealing a change address.
                    let probe = try? TxBuilder().addUtxo(outpoint: output.outpoint)
                        .manuallySelectedOnly().drainTo(script: script)
                        .feeAbsolute(feeAmount: .fromSat(satoshi: 0)).finish(wallet: wallet)
                    guard let script = probe?.input().first?.redeemScript?.toBytes(),
                          ScriptKind(script) == .p2wpkh else { return nil }
                    item["redeem"] = script.base64EncodedString()
                }
            default: return nil
            }
            return item
        }
    }

    var payjoinOwnedOutputs: Set<String> {
        Set(wallet.listOutput().map(\.outpoint.identifier)).union(silentLedger.coins.keys)
    }

    func payjoinSelection(session: PayjoinSession, record: WalletRecord, policy: CoinPolicy,
                          feeRate: Double?) throws -> JSONObject {
        guard !session.sender, session.phase == .checkingOriginal, let raw = session.fallback,
              let request = session.request else { throw WalletError.stale }
        let tx = try Transaction(transactionBytes: raw)
        let received = tx.output().filter { wallet.isMine(script: $0.scriptPubkey) }
        let script = try Address(address: request.destination, network: .bitcoin).scriptPubkey().toBytes()
        guard received.count == 1, let payment = received.first, payment.scriptPubkey.toBytes() == script,
              payment.value.toSat() > 0, request.amount == nil || request.amount == payment.value.toSat() else {
            throw WalletError.invalidTransaction
        }
        let inputs = Set(tx.input().map(\.previousOutput.identifier))
        let seen = record.payjoinSeenInputs ?? []
        let candidates = try payjoinCandidates(record: record, policy: policy, feeRate: feeRate)
        guard !candidates.isEmpty else { throw WalletError.insufficientFunds }
        var result: JSONObject = [
            "owned": inputs.intersection(payjoinOwnedOutputs).sorted(),
            "seen": inputs.intersection(seen).sorted(),
            "scripts": [script.base64EncodedString()],
            "candidates": candidates,
        ]
        if let substitute = session.substitute {
            guard wallet.isMine(script: Script(rawOutputScript: substitute)) else { throw WalletError.stale }
            result["substitute"] = substitute.base64EncodedString()
        }
        return result
    }

    func payjoinOriginal(_ request: PaymentRequest, rate: Double, selected: Set<String>,
                         record: WalletRecord, policy: CoinPolicy) throws -> TransactionReview {
        guard supportsPayjoin, record.source == source, request.payjoin != nil,
              request.rail == .bitcoin, !request.destination.lowercased().hasPrefix("sp1") else { throw WalletError.unavailable }
        let target = try Address(address: request.destination, network: .bitcoin).description
        _ = try PayjoinProtocol.inspect(request)
        let excluded = record.unavailableCoins.union(silentLedger.coins.keys)
        let send = Recipient(address: target, amount: request.amount)
        let review = try prepare([send], rate: rate, selected: selected, frozen: excluded, policy: policy)
        let payment = review.outputs.filter { !$0.mine }
        guard payment.count == 1, payment.first?.destination == target else { throw WalletError.invalidAddress }
        return review
    }
}
