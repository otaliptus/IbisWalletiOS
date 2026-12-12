import BitcoinDevKit
import Foundation

/// A PSBT imported from another device can spend coins the offline wallet
/// has never synced. Check its own input records before asking BDK to sign.
struct OfflineSigner {
    let walletID: UUID

    static func review(_ bytes: Data, wallet: Wallet?) throws -> TransactionReview {
        let file = try TransactionFile(bytes)
        switch file.kind {
        case .pset: throw WalletError.signerLiquid
        case .transaction: throw WalletError.signerRawTransaction
        case .psbt: return try TransactionReview.decode(file.bytes, wallet: wallet)
        }
    }

    func sign(_ review: TransactionReview, using engine: BitcoinWallet, current: WalletRecord) throws -> TransactionReview {
        guard current.id == walletID, current.source == engine.source else { throw WalletError.signerWalletChanged }
        guard engine.canSign, !review.finalized, let encoded = review.psbt else { throw WalletError.signing }
        guard current.unavailableCoins.isDisjoint(with: review.inputs) else { throw WalletError.coinSelection }
        let proposal = try Psbt(psbtBase64: encoded)
        let transaction = try proposal.extractTx()
        let inputs = transaction.input()
        let details = proposal.input()
        guard inputs.count == details.count else { throw WalletError.invalidTransaction }

        var total: UInt64 = 0
        for (detail, input) in zip(details, inputs) {
            guard TransactionReview.signsAllOutputs(detail.sighashType) else { throw WalletError.signerSighash }
            let previous: TxOut
            if let parent = detail.nonWitnessUtxo {
                let index = Int(input.previousOutput.vout)
                let outputs = parent.output()
                guard parent.computeTxid() == input.previousOutput.txid, outputs.indices.contains(index) else {
                    throw WalletError.signerPreviousOutput
                }
                previous = outputs[index]
            } else if let output = detail.witnessUtxo,
                      Self.commitsAmount(output.scriptPubkey.toBytes(), redeem: detail.redeemScript?.toBytes()) {
                previous = output
            } else {
                throw WalletError.signerPreviousOutput
            }
            guard previous.value.toSat() <= AmountUnit.maxMoney - total else { throw WalletError.invalidAmount }
            total += previous.value.toSat()
        }
        let paid = review.outputs.reduce(UInt64(0)) { $0 + $1.amount }
        guard total >= paid, total - paid == review.fee else { throw WalletError.signerPreviousOutput }
        try Self.checkFee(total - paid, inputs: total, weight: transaction.weight())
        do {
            return try engine.sign(review)
        } catch SignerError.MissingNonWitnessUtxo {
            throw WalletError.signerNeedsParents
        }
    }

    /// The Android signer uses the greater of 50,000 sats and one tenth of
    /// the inputs, plus an independent ceiling of 1,000 sats per virtual byte.
    static func checkFee(_ fee: UInt64, inputs: UInt64, weight: UInt64) throws {
        guard inputs > 0, inputs <= AmountUnit.maxMoney, (1...4_000_000).contains(weight),
              fee <= max(50_000, inputs / 10), fee <= weight * 250 else { throw WalletError.signerHighFee }
    }

    /// A legacy input needs its full previous transaction. Native and nested
    /// witness signatures commit to the amount supplied by the coordinator.
    static func commitsAmount(_ script: Data, redeem: Data?) -> Bool {
        switch ScriptKind(script) {
        case .p2wpkh, .p2wsh, .p2tr: true
        case .p2sh: redeem.map { [.p2wpkh, .p2wsh].contains(ScriptKind($0)) } ?? false
        case .p2pkh, .unknown: false
        }
    }
}
