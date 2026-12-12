import Foundation

extension WalletRecord {
    /// Identifiers can coincide across rails (notably a node's Bitcoin transaction
    /// and a Lightning payment). Avoid applying a deletion to another network.
    func hiddenIDs(on rail: PaymentRail) -> Set<String> {
        hiddenTransactions.union(removedHistory?[rail.rawValue] ?? [])
    }

    mutating func removeFromHistory(_ ids: Set<String>, rail: PaymentRail) {
        guard !ids.isEmpty else { return }
        var removed = removedHistory ?? [:]
        removed[rail.rawValue, default: []].formUnion(ids)
        removedHistory = removed
        var metadata = self[history: rail]
        for id in ids {
            metadata.remove(id)
            if rail == .spark, let payment = sparkSnapshot?.payments.first(where: { $0.id == id }),
               let hash = payment.counterparty { metadata.depositAddresses[hash] = nil }
            labels[rail].transactions[id] = nil
            if rail == .bitcoin { silentRecipients?[id] = nil }
        }
        self[history: rail] = metadata
        // Keep the chain graph, coin data, and recovery records needed to track funds.
        // Provider histories may return on sync and are always filtered by ID for display.
        otherHistory.removeAll { $0.rail == rail && ids.contains($0.id) }
        switch rail {
        case .ark: arkSnapshot?.history.removeAll { ids.contains($0.id) }
        case .spark: sparkSnapshot?.payments.removeAll { ids.contains($0.id) }
        case .bitcoin: nodeChain?.history.removeAll { ids.contains($0.id) }
        default: break
        }
    }
}
