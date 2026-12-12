import BitcoinDevKit
import Foundation

/// BIP 341 key-path signing with SIGHASH_DEFAULT for one-time silent outputs.
/// Local descriptor inputs continue to be signed by BDK.
enum SilentSigner {
    private typealias Wire = BitcoinEncoding

    static func digest(transaction: Transaction, previous: [TxOut], index: Int) throws -> Data {
        let inputs = transaction.input()
        guard inputs.count == previous.count, inputs.indices.contains(index) else { throw WalletError.invalidTransaction }
        var references = Data()
        var amounts = Data()
        var scripts = Data()
        var sequences = Data()
        for (input, output) in zip(inputs, previous) {
            references += try SilentPayment.serializedOutpoint(input.previousOutput.identifier)
            amounts += Wire.little(output.value.toSat())
            scripts += Wire.sized(output.scriptPubkey.toBytes())
            sequences += Wire.little(input.sequence)
        }
        var outputs = Data()
        for output in transaction.output() {
            outputs += Wire.little(output.value.toSat()) + Wire.sized(output.scriptPubkey.toBytes())
        }
        let hash = Cryptography.sha256
        var message = Data([0, 0]) // epoch, hash type
        message += Wire.little(transaction.version()) + Wire.little(transaction.lockTime())
        message += hash(references) + hash(amounts) + hash(scripts)
        message += hash(sequences) + hash(outputs)
        message += Data([0]) + Wire.little(UInt32(index)) // no annex or script path
        return Wire.tagged("TapSighash", message)
    }

    /// Keep all unrelated PSBT maps byte-for-byte, including proprietary data.
    /// Key 0x08 is PSBT_IN_FINAL_SCRIPTWITNESS, containing a one-item stack.
    static func finalize(_ proposal: Psbt, with signatures: [Int: Data]) throws -> Psbt {
        guard let bytes = Data(base64Encoded: proposal.serialize()), bytes.count <= TransactionReview.maxBytes else {
            throw WalletError.invalidTransaction
        }
        let inputs = proposal.input().count
        let outputs = proposal.output().count
        guard signatures.keys.allSatisfy({ (0..<inputs).contains($0) }) else { throw WalletError.invalidTransaction }
        let result = try PSBTEncoding.editInputs(bytes, inputs: inputs, outputs: outputs) { index, fields in
            guard let signature = signatures[index] else { return }
            guard signature.count == 64 else { throw WalletError.signing }
            guard !fields.contains(where: { $0.matches(0x07) || $0.matches(0x08) || $0.matches(0x13) }) else {
                throw WalletError.invalidTransaction
            }
            let witness = Data([1]) + Wire.sized(signature)
            fields.append(PSBTEncoding.Field(key: Data([0x08]), value: witness))
        }
        return try Psbt(psbtBase64: result.base64EncodedString())
    }
}

extension BitcoinWallet {
    func signSilent(_ review: TransactionReview) throws -> TransactionReview {
        guard let phrase = source.recovery, let text = review.psbt, !review.finalized else {
            throw WalletError.unavailable
        }
        let proposal = try Psbt(psbtBase64: text)
        let inputs = proposal.input()
        let tx = try proposal.extractTx()
        let prevouts = tx.input().map(\.previousOutput)
        guard inputs.count == prevouts.count, prevouts.map(\.identifier) == review.inputs,
              inputs.allSatisfy({ TransactionReview.signsAllOutputs($0.sighashType) }),
              try wallet.calculateFee(tx: tx).toSat() == review.fee else { throw WalletError.invalidTransaction }
        let curve = try Curve()
        let receiver = try SilentReceiver(phrase: phrase)
        var keys = [Int: Data]()
        let previous = try prevouts.enumerated().map { index, point -> TxOut in
            let output: TxOut
            if let coin = silentLedger.coins[point.identifier] {
                guard coin.available, inputs[index].sighashType == nil ||
                        ["DEFAULT", "SIGHASH_DEFAULT", "0", "0X00", "0X00000000"].contains(inputs[index].sighashType?.uppercased() ?? "") else {
                    throw WalletError.stale
                }
                keys[index] = try receiver.spendingKey(for: coin)
                output = coin.txout
            } else {
                guard let local = wallet.getUtxo(op: point), !local.isSpent else { throw WalletError.stale }
                output = local.txout
            }
            if let witness = inputs[index].witnessUtxo {
                guard output.value.toSat() == witness.value.toSat(),
                      output.scriptPubkey.toBytes() == witness.scriptPubkey.toBytes() else {
                    throw WalletError.invalidTransaction
                }
            }
            return output
        }
        var signatures = [Int: Data]()
        for (index, secret) in keys {
            let hash = try SilentSigner.digest(transaction: tx, previous: previous, index: index)
            let signature = try curve.signSchnorr(hash, secret: secret)
            let key = Data(previous[index].scriptPubkey.toBytes().dropFirst(2))
            guard curve.verifySchnorr(signature, digest: hash, xOnly: key) else { throw WalletError.signing }
            signatures[index] = signature
        }
        let completed = try SilentSigner.finalize(proposal, with: signatures)
        if keys.count < inputs.count { _ = try wallet.sign(psbt: completed) }
        let signed = try review.checked(completed, wallet: wallet)
        guard signed.finalized else { throw WalletError.signing }
        return signed
    }
}
