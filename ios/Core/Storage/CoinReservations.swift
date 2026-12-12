import BitcoinDevKit
import Foundation

/// A retry is allowed to reuse its own inputs. It still has to respect
/// manual freezes and every other pending payment, even on the same rail.
enum CoinReservation: Equatable {
    case payjoin(UUID)
    case ark(String)
    case spark(String)
    case sparkExit(UUID)
    case swap(String)
}

extension WalletRecord {
    var unavailableCoins: Set<String> { unavailableCoins(except: nil) }

    func unavailableCoins(except retry: CoinReservation?) -> Set<String> {
        frozen.union(reservedCoins(except: retry))
    }

    func reservedCoins(except retry: CoinReservation? = nil) -> Set<String> {
        var result = Set<String>()
        for item in payjoins ?? [] where item.active && retry != .payjoin(item.id) {
            result.formUnion(item.reserved)
        }
        if let item = pendingSparkDeposit, retry != .spark(item.txid) {
            result.formUnion(item.inputs)
        }
        if let plan = sparkExit, plan.status != .complete, retry != .sparkExit(plan.id) {
            result.formUnion(plan.funding.map(\.id))
        }
        if let item = arkBoardTransaction, retry != .ark(item.txid),
           let transaction = try? item.transaction() {
            result.formUnion(transaction.input().map(\.previousOutput.identifier))
        }
        for order in swaps ?? [] where !order.discarded && order.fundingID != nil && retry != .swap(order.id) {
            result.formUnion(order.fundingInputs ?? order.selectedCoins ?? [])
        }
        return result
    }

    /// The server may have received a submission even if the device lost
    /// connectivity before its reply. Resolve it by the locally signed txid.
    mutating func reconcileFunding(_ history: [Activity], on rail: PaymentRail) {
        let seen = Set(history.filter { $0.rail == rail && !$0.failed }.map(\.id))
        guard !seen.isEmpty else { return }
        if rail == .bitcoin {
            if let pending = pendingSparkDeposit, seen.contains(pending.txid) { settleSparkDeposit(pending) }
            if let pending = arkBoardTransaction, seen.contains(pending.txid) { arkBoardTransaction = nil }
        }
        guard var orders = swaps else { return }
        var changed = false
        for index in orders.indices where orders[index].direction.funding == rail {
            guard let id = orders[index].fundingID, seen.contains(id),
                  orders[index].signedProposal != nil || orders[index].fundingInputs?.isEmpty != true else { continue }
            orders[index].signedProposal = nil
            orders[index].fundingInputs = []
            if orders[index].broadcastAt == nil { orders[index].broadcastAt = Date() }
            changed = true
        }
        if changed { swaps = orders }
    }
}
