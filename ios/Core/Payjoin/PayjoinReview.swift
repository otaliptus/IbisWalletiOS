import BitcoinDevKit
import Foundation

/// The protocol library checks the proposal against the original. Recheck
/// wallet ownership, actual input values and our share of the fee locally.
struct PayjoinReview {
    let transaction: TransactionReview
    let amount: UInt64
    let walletFee: UInt64
    let totalFee: UInt64
    let originalFee: UInt64?
    let returned: UInt64
    let contributed: UInt64
    let sender: Bool

    init(session: PayjoinSession, engine: BitcoinWallet, record: WalletRecord) throws {
        guard engine.source == record.source, engine.supportsPayjoin,
              session.phase == (session.sender ? .reviewSender : .reviewReceiver),
              let base64 = session.proposal, let fallback = session.fallback,
              let request = session.request, let requested = session.amount, requested > 0,
              requested <= AmountUnit.maxMoney, !session.reserved.isEmpty,
              session.reserved.isDisjoint(with: record.unavailableCoins(except: .payjoin(session.id))) else { throw WalletError.stale }
        guard session.expires > Date() else { throw WalletError.expired }
        let psbt = try Psbt(psbtBase64: base64)
        let tx = try psbt.extractTx()
        let previous = try Transaction(transactionBytes: fallback)
        let original = try TransactionReview(transaction: previous, wallet: engine.wallet)
        let review = try TransactionReview(psbt: psbt, wallet: engine.wallet)
        guard tx.version() == previous.version(), tx.lockTime() == previous.lockTime(),
              original.finalized, let fee = review.fee, fee <= AmountUnit.maxMoney else {
            throw WalletError.invalidTransaction
        }
        let sequences = Dictionary(uniqueKeysWithValues: previous.input().map { ($0.previousOutput.identifier, $0.sequence) })
        let originalInputs = Set(original.inputs)
        let proposalInputs = Set(review.inputs)
        let ours = session.reserved
        guard originalInputs.isSubset(of: proposalInputs), originalInputs.count < proposalInputs.count,
              session.sender ? ours == originalInputs : proposalInputs.subtracting(originalInputs) == ours else {
            throw WalletError.invalidTransaction
        }
        let owned = engine.payjoinOwnedOutputs
        let unspent = Dictionary(uniqueKeysWithValues: engine.wallet.listUnspent().map { ($0.outpoint.identifier, $0) })
        var ourInputs: UInt64 = 0
        for (input, metadata) in zip(tx.input(), psbt.input()) {
            let ref = input.previousOutput
            let id = ref.identifier
            let isSigned = metadata.finalScriptSig != nil || metadata.finalScriptWitness != nil
            if let sequence = sequences[id], sequence != input.sequence { throw WalletError.invalidTransaction }
            let parentOutput = metadata.nonWitnessUtxo?.output()
            let index = Int(ref.vout)
            let nonWitness = parentOutput.flatMap { $0.indices.contains(index) ? $0[index] : nil }
            guard let output = metadata.witnessUtxo ?? nonWitness else { throw WalletError.invalidTransaction }
            if ours.contains(id) {
                guard !isSigned, TransactionReview.signsAllOutputs(metadata.sighashType),
                      let local = unspent[id], local.txout.value.toSat() == output.value.toSat(),
                      local.txout.scriptPubkey.toBytes() == output.scriptPubkey.toBytes(),
                      output.value.toSat() <= AmountUnit.maxMoney - ourInputs else { throw WalletError.stale }
                ourInputs += output.value.toSat()
            } else {
                guard !owned.contains(id), !engine.wallet.isMine(script: output.scriptPubkey),
                      isSigned == session.sender else { throw WalletError.invalidTransaction }
            }
        }
        let paidBack = review.outputs.filter(\.mine).reduce(UInt64.zero) { $0 + $1.amount }
        let mine: UInt64
        if session.sender {
            guard let rate = session.rate, rate.isFinite, (0.1...100_000).contains(rate),
                  let originalFee = original.fee, originalFee <= AmountUnit.maxMoney,
                  original.outputs.filter({ !$0.mine }) == [TransferOutput(destination: request.destination,
                                                                           amount: requested, mine: false)] else {
                throw WalletError.invalidTransaction
            }
            let received = review.outputs.filter { !$0.mine }.reduce(UInt64.zero) { $0 + $1.amount }
            guard received >= requested, ourInputs >= paidBack + requested else { throw WalletError.invalidAmount }
            if request.disableOutputSubstitution {
                let exact = review.outputs.filter { $0.destination == request.destination }.reduce(UInt64.zero) { $0 + $1.amount }
                guard exact >= requested else { throw WalletError.invalidTransaction }
            }
            mine = ourInputs - paidBack - requested
            let ceiling = max(500, UInt64(ceil(rate * 160)))
            guard mine <= originalFee + ceiling, mine <= fee else { throw WalletError.invalidAmount }
        } else {
            guard paidBack > ourInputs, paidBack <= ourInputs + requested,
                  original.outputs.contains(where: {
                      $0.mine && $0.destination == request.destination && $0.amount == requested
                  }) else { throw WalletError.invalidAmount }
            mine = ourInputs + requested - paidBack
            guard mine <= fee, mine <= 25 * 160 else { throw WalletError.invalidAmount }
        }
        transaction = review
        amount = requested
        walletFee = mine
        totalFee = fee
        originalFee = original.fee
        returned = paidBack
        contributed = ourInputs
        sender = session.sender
    }

    func sign(engine: BitcoinWallet, session: PayjoinSession) throws -> TransactionReview {
        guard let encoded = transaction.psbt, session.proposal == encoded else { throw WalletError.stale }
        let psbt = try Psbt(psbtBase64: encoded)
        // Counterparty inputs generally only include witness_utxo. Our inputs
        // were matched against BDK's own unspent output set in the review above.
        let options = SignOptions(trustWitnessUtxo: true, assumeHeight: nil, allowAllSighashes: false,
                                  tryFinalize: true, signWithTapInternalKey: true, allowGrinding: true)
        let complete = try engine.wallet.sign(psbt: psbt, signOptions: options)
        let result = try transaction.checked(psbt, wallet: engine.wallet)
        guard sender == complete, result.finalized == sender else { throw WalletError.signing }
        for (id, metadata) in zip(result.inputs, psbt.input()) {
            let signed = metadata.finalScriptWitness != nil || metadata.finalScriptSig != nil
            let expected = sender || session.reserved.contains(id)
            guard signed == expected else { throw WalletError.signing }
            if !expected {
                guard metadata.partialSigs.isEmpty, metadata.tapKeySig == nil, metadata.tapScriptSigs.isEmpty else {
                    throw WalletError.signing
                }
            }
        }
        if sender, let rate = session.rate {
            let intended = UInt64(ceil(Double(result.vsize) * rate))
            guard walletFee <= max(intended, result.vsize) * 10 else { throw WalletError.invalidAmount }
        }
        return result
    }
}
