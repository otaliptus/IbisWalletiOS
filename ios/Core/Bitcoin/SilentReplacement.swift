import BitcoinDevKit
import Foundation

extension BitcoinWallet {
    /// BIP 352 binds each one-time output to the full input set. When a bump
    /// adds a coin, keep every reviewed amount but derive new destination keys.
    func rebuildSilentReplacement(_ bump: TransactionReview, original: Transaction,
                                  destinations: [String: String]) throws -> TransactionReview {
        let scratch = try replacementWallet(for: original.computeTxid())
        let oldInputs = original.input().map { $0.previousOutput.identifier }
        let outputs = bump.outputs.filter { destinations[$0.destination] != nil }
        guard !outputs.isEmpty, outputs.count <= 250, outputs.count == destinations.count,
              outputs.allSatisfy({ !$0.mine }), let fee = bump.fee else { throw WalletError.invalidTransaction }
        let curve = try Curve()
        let addresses = outputs.compactMap { destinations[$0.destination] }
        let before = try scratch.silentOutputs(oldInputs, recipients: addresses, curve: curve)
        let after = try scratch.silentOutputs(bump.inputs, recipients: addresses, curve: curve)
        var replacements = [String: String]()
        var updated = [String: String]()
        for (old, new) in zip(before, after) {
            let from = try old.address()
            let to = try new.address()
            guard destinations[from] == old.recipient, replacements[from] == nil, updated[to] == nil else {
                throw WalletError.invalidTransaction
            }
            replacements[from] = to
            updated[to] = new.recipient
        }

        let ids = Set(bump.inputs)
        let coins = scratch.wallet.listUnspent().map(\.outpoint).filter { ids.contains($0.identifier) }
        guard coins.count == ids.count, let base64 = bump.psbt else { throw WalletError.stale }
        var builder = TxBuilder().addUtxos(outpoints: coins).manuallySelectedOnly()
            .setExactSequence(nsequence: 0xfffffffd).feeAbsolute(feeAmount: .fromSat(satoshi: fee))
        let template = try Psbt(psbtBase64: base64).extractTx()
        for (output, transfer) in zip(template.output(), bump.outputs) {
            let script = try replacements[transfer.destination].map {
                try Address(address: $0, network: .bitcoin).scriptPubkey()
            } ?? output.scriptPubkey
            builder = builder.addRecipient(script: script, amount: output.value)
        }
        let psbt = try builder.finish(wallet: scratch.wallet)
        var result = try TransactionReview(psbt: psbt, wallet: wallet)
        guard Set(result.inputs) == ids, result.fee == fee,
              result.outputs.count == bump.outputs.count else { throw WalletError.invalidTransaction }
        result.silentRecipients = updated
        return result
    }
}
