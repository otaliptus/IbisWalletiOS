import BitcoinDevKit
import Foundation

extension PayjoinSession {
    /// Receiver proposals may acquire a different txid when legacy inputs are
    /// signed. Let the protocol library compare the actual transaction template.
    func settlement(in history: [Activity]) -> (PayjoinPhase, String)? {
        guard active, let fallback, let original = try? Transaction(transactionBytes: fallback) else { return nil }
        let fallbackID = original.computeTxid().description
        let attempted = finalTransaction.flatMap { try? Transaction(transactionBytes: $0).computeTxid().description }
        let protected = Set(original.input().map(\.previousOutput.identifier))
        for item in history where item.rail == .bitcoin && !item.failed {
            if item.id == fallbackID { return (.fallback, item.id) }
            if item.id == attempted { return (.completed, item.id) }
            guard let raw = item.bytes, let tx = try? Transaction(transactionBytes: raw),
                  tx.input().contains(where: { protected.contains($0.previousOutput.identifier) }) else { continue }
            if !sender, !events.isEmpty, let resolution = try? PayjoinProtocol.classify(events: events, transaction: raw) {
                if resolution == .payjoin { return (.completed, item.id) }
                if resolution == .fallback { return (.fallback, item.id) }
            }
            if !item.pending { return (.conflicted, item.id) }
        }
        return nil
    }

    /// Check the exact fallback again at the moment the user chooses to send
    /// it. A receive session must never broadcast a transaction spending local funds.
    func fallbackTransaction(engine: BitcoinWallet, record: WalletRecord) throws -> TransactionReview {
        guard canFallback, let fallback, let request else { throw WalletError.stale }
        let tx = try Transaction(transactionBytes: fallback)
        let result = try TransactionReview(transaction: tx, wallet: engine.wallet)
        guard result.finalized, result.outputs.contains(where: {
            $0.destination == request.destination && $0.mine != sender && $0.amount == amount
        }) else { throw WalletError.invalidTransaction }
        if sender {
            guard Set(result.inputs) == reserved, let rate else { throw WalletError.invalidTransaction }
            try engine.validateSpend(result, frozen: record.unavailableCoins(except: .payjoin(id)))
            try result.validateFee(rate: rate)
        } else {
            guard engine.payjoinOwnedOutputs.isDisjoint(with: result.inputs) else { throw WalletError.invalidTransaction }
        }
        return result
    }
}

extension WalletRecord {
    mutating func reconcilePayjoins(_ history: [Activity]) {
        guard var sessions = payjoins, sessions.contains(where: \.active) else { return }
        for i in sessions.indices where sessions[i].active {
            guard let (phase, id) = sessions[i].settlement(in: history) else { continue }
            sessions[i].end(phase, txid: id)
            if phase == .completed { self[history: .bitcoin].transactionSources[id] = .payjoin }
            if let label = sessions[i].label, phase != .conflicted { labels[.bitcoin].transactions[id] = label }
        }
        payjoins = sessions
    }
}
