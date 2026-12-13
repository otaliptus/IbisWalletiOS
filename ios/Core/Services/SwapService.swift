#if os(iOS)
import BitcoinDevKit
import LiquidWalletKit
import SwiftUI

struct SwapRequest {
    let direction: SwapDirection
    let amount: UInt64?
    let rate: Double
    let selected: Set<String>
    let destination: String
    let label: String
}

extension WalletModel {
    var sideSwapRoute: SideSwapRoute { preferences.swapRoute ?? .disabled }
    var swapHistory: [SideSwapOrder] { current?.swaps ?? [] }

    func withSwapClient<Output>(_ operation: (SideSwapClient) async throws -> Output) async throws -> Output {
        let mode = sideSwapRoute
        guard mode != .disabled, !lockedWallet else { throw WalletError.offline }
        let epoch = networkID
        await disconnectTask?.value
        guard networkID == epoch else { throw WalletError.stale }
        let scoped = OnionRouter()
        do {
            let route = try await scoped.route(tor: mode == .tor)
            guard networkID == epoch, sideSwapRoute == mode else { throw WalletError.stale }
            let client = try SideSwapClient(route: route, mode: mode)
            let result = try await operation(client)
            await scoped.stop()
            return result
        } catch {
            await scoped.stop()
            throw error
        }
    }

    private func swapSession(_ epoch: UUID, _ id: UUID, _ mode: SideSwapRoute) throws {
        try Task.checkCancellation()
        guard epoch == networkID, id == current?.id, mode == sideSwapRoute,
              !lockedWallet, phase == .wallet else { throw WalletError.stale }
    }

    private func replaceSwap(_ order: SideSwapOrder, expected: SideSwapOrder?,
                             receiveIndex: UInt32? = nil) async throws {
        var next = profile
        guard let i = next.wallets.firstIndex(where: { $0.id == next.currentID }) else { throw WalletError.stale }
        var orders = next.wallets[i].swaps ?? []
        if let position = orders.firstIndex(where: { $0.id == order.id }) {
            guard orders[position] == expected else { throw WalletError.stale }
            orders[position] = order
        } else {
            guard expected == nil else { throw WalletError.stale }
            orders.insert(order, at: 0)
        }
        next.wallets[i].swaps = orders
        next.wallets[i].annotate(order)
        if let receiveIndex {
            if order.direction == .pegIn {
                next.wallets[i].rememberLiquidAddress(receiveIndex)
            } else { next.wallets[i].receiveIndex = receiveIndex }
        }
        if let label = order.label {
            if let hash = order.fundingID { next.wallets[i].labels[order.direction.funding].transactions[hash] = label }
            for hash in order.deposits.compactMap(\.payoutID) {
                next.wallets[i].labels[order.direction.payout].transactions[hash] = label
            }
        }
        try await commit(next)
    }

    private static func checkSwapAddress(_ value: String, on chain: PaymentRail) throws {
        guard !value.contains("?"), value == value.trimmed, !value.contains(":") else { throw WalletError.invalidAddress }
        switch chain {
        case .bitcoin:
            guard (try? BitcoinDevKit.Address(address: value, network: .bitcoin)) != nil else {
                throw WalletError.invalidAddress
            }
        case .liquid:
            guard let address = try? LiquidWalletKit.Address(s: value), address.network().isMainnet() else {
                throw WalletError.invalidAddress
            }
        default: throw WalletError.invalidRequest
        }
    }

    private func swapDestination(_ request: SwapRequest, record: WalletRecord) async throws -> (String, UInt32?) {
        if let destination = request.destination.trimmed.nonempty {
            try Self.checkSwapAddress(destination, on: request.direction.payout)
            return (destination, nil)
        }
        switch request.direction {
        case .pegIn:
            let target = try LiquidWallet(record: record)
            let next = try await target.receivingAddress(reserved: record.reservedLiquidAddresses)
            return (next.address, next.index)
        case .pegOut:
            guard record.source.isBitcoin else { throw WalletError.invalidAddress }
            let target = try BitcoinWallet(source: record.source, snapshot: record.snapshot, gap: record.gap)
            let entry = try target.freshReceive(from: record.receiveIndex, reserved: record.reservedBitcoinAddresses)
            return (entry.address, entry.index)
        }
    }

    func prepareSwap(_ request: SwapRequest, terms: SideSwapTerms) async throws -> SwapReview {
        guard !spending, let current, terms.direction == request.direction, rail == request.direction.funding,
              status == .online, !lockedWallet else { throw WalletError.offline }
        guard !preferences.coinPolicy.requireSelection || !request.selected.isEmpty else { throw WalletError.coinSelection }
        let epoch = networkID
        let mode = sideSwapRoute
        let (destination, index) = try await swapDestination(request, record: current)
        try swapSession(epoch, current.id, mode)
        var order = try await withSwapClient { client in
            let live = try await client.terms(request.direction)
            try swapSession(epoch, current.id, mode)
            let available = rail == .bitcoin ? balance.total : liquidSnapshot.assets[LiquidAsset.bitcoin] ?? 0
            guard request.amount ?? available <= available else { throw WalletError.insufficientFunds }
            let quote = try live.quote(amount: request.amount ?? available)
            return try await client.create(quote, destination: destination)
        }
        try swapSession(epoch, current.id, mode)
        try Self.checkSwapAddress(order.depositAddress, on: rail)
        guard !swapHistory.contains(where: { $0.id == order.id || $0.depositAddress == order.depositAddress }) else {
            throw WalletError.duplicate
        }
        let funding = try await buildFunding(order, amount: request.amount, rate: request.rate, selected: request.selected)
        try swapSession(epoch, current.id, mode)
        order.label = request.label.trimmed.nonempty
        try order.recordProposal(funding, rate: request.rate, maximum: request.amount == nil, selected: request.selected)
        try await replaceSwap(order, expected: nil, receiveIndex: index)
        try swapSession(epoch, current.id, mode)
        return SwapReview(order: order, funding: funding, epoch: epoch, walletID: current.id, route: mode)
    }

    private func buildFunding(_ order: SideSwapOrder, amount: UInt64?, rate: Double,
                              selected: Set<String>) async throws -> SwapFunding {
        guard let current, order.direction.funding == rail, !lockedWallet else { throw WalletError.stale }
        let policy = preferences.coinPolicy
        if policy.requireSelection && selected.isEmpty { throw WalletError.coinSelection }
        switch order.direction {
        case .pegIn:
            guard let bitcoin else { throw WalletError.offline }
            let recipient = Recipient(address: order.depositAddress, amount: amount)
            let tx = try bitcoin.prepare([recipient], rate: rate, selected: selected, frozen: current.unavailableCoins, policy: policy)
            return .bitcoin(tx)
        case .pegOut:
            guard let liquid else { throw WalletError.offline }
            let recipient = LiquidRecipient(address: order.depositAddress, asset: LiquidAsset.bitcoin, amount: amount)
            let tx = try await liquid.prepare([recipient], rate: rate, selected: selected, frozen: current.unavailableCoins,
                                              confirmedOnly: policy.confirmedOnly)
            return .liquid(tx)
        }
    }

    func resumeSwap(_ saved: SideSwapOrder) async throws -> SwapReview {
        guard !spending, status == .online, let current, !lockedWallet, let rate = saved.fundingRate,
              rail == saved.direction.funding, !saved.discarded, saved.deposits.isEmpty else { throw WalletError.stale }
        let epoch = networkID
        let mode = sideSwapRoute
        var order = try await withSwapClient { client in
            var order = try await client.status(saved)
            try swapSession(epoch, current.id, mode)
            guard order.deposits.isEmpty else { throw WalletError.stale }
            let terms = try await client.terms(order.direction)
            try swapSession(epoch, current.id, mode)
            order.quote = try terms.quote(amount: saved.quote.amount)
            return order
        }
        let funding: SwapFunding
        if let data = saved.signedProposal, saved.fundingID != nil {
            if let bitcoin, rail == .bitcoin {
                var tx = try TransactionReview.decode(data, wallet: bitcoin.wallet)
                tx.requestedRate = rate
                funding = .bitcoin(tx)
            } else if let liquid, rail == .liquid { funding = try await .liquid(liquid.decode(data)) }
            else { throw WalletError.stale }
            try funding.verify(order)
        } else {
            let drain = order.direction == .pegOut && saved.usedMaximum == true
            funding = try await buildFunding(order, amount: drain ? nil : order.quote.amount,
                                             rate: rate, selected: saved.selectedCoins ?? [])
            guard try funding.deposited(to: order.depositAddress, direction: order.direction) == order.quote.amount else {
                throw WalletError.stale
            }
            order.fundingFee = funding.fee
        }
        try swapSession(epoch, current.id, mode)
        try await replaceSwap(order, expected: saved)
        try swapSession(epoch, current.id, mode)
        return SwapReview(order: order, funding: funding, epoch: epoch, walletID: current.id, route: mode)
    }

    func refreshSwap(_ saved: SideSwapOrder) async throws {
        guard let current, !spending else { throw WalletError.stale }
        let epoch = networkID
        let mode = sideSwapRoute
        var live = try await withSwapClient { try await $0.status(saved) }
        try swapSession(epoch, current.id, mode)
        if let id = live.fundingID, live.deposits.contains(where: { $0.txid == id }) {
            live.signedProposal = nil
        }
        try await replaceSwap(live, expected: saved)
    }

    func dismissSwap(_ saved: SideSwapOrder) async throws {
        guard saved.canFund, !spending else { throw WalletError.stale }
        var copy = saved
        copy.discarded = true
        try await replaceSwap(copy, expected: saved)
    }

    func fundSwap(_ review: SwapReview) async throws -> String {
        try swapSession(review.epoch, review.walletID, review.route)
        let order = review.order
        guard let current, !spending, status == .online, rail == order.direction.funding,
              swapHistory.contains(order), !order.discarded, order.deposits.isEmpty,
              order.canFund || order.signedProposal != nil else { throw WalletError.stale }
        spending = true
        var clearSpending = true
        defer { if clearSpending { spending = false } }
        try await withSwapClient { client in
            let live = try await client.status(order)
            guard live.deposits.isEmpty else { throw WalletError.stale }
            let terms = try await client.terms(order.direction)
            let now = try terms.quote(amount: order.quote.amount)
            guard now.credit >= order.quote.credit, now.service <= order.quote.service else { throw WalletError.stale }
        }
        try swapSession(review.epoch, review.walletID, review.route)
        try review.funding.verify(order)
        let unavailable = current.unavailableCoins(except: .swap(order.id))
        let signed: SwapFunding
        switch review.funding {
        case .bitcoin(let tx):
            guard let bitcoin else { throw WalletError.stale }
            try bitcoin.validateSpend(tx, frozen: unavailable)
            let transaction = try tx.finalized ? tx : bitcoin.sign(tx)
            try bitcoin.validateSpend(transaction, frozen: unavailable)
            signed = .bitcoin(transaction)
        case .liquid(let tx):
            guard let liquid else { throw WalletError.stale }
            if tx.raw != nil { signed = .liquid(tx) }
            else { signed = try await .liquid(liquid.sign(tx, frozen: unavailable)) }
        }
        try swapSession(review.epoch, review.walletID, review.route)
        try signed.verify(order)
        guard let hash = signed.signedID else { throw WalletError.signing }
        var pending = order
        if pending.fundingID == nil {
            // Reserve the exact transaction before sending. If the connection drops
            // after acceptance, a retry can only resubmit these same bytes.
            try pending.reserveFunding(signed)
            try await replaceSwap(pending, expected: order)
        }
        try swapSession(review.epoch, review.walletID, review.route)
        guard let latest = self.current, swapHistory.contains(pending), status == .online else { throw WalletError.stale }
        do {
            let txid: String
            switch signed {
            case .bitcoin(let tx):
                txid = try await submitBitcoin(tx, swap: pending)
            case .liquid(let tx):
                guard let liquid else { throw WalletError.stale }
                let blocked = latest.unavailableCoins(except: .swap(pending.id))
                txid = try await liquid.broadcast(tx, frozen: blocked)
            }
            try swapSession(review.epoch, review.walletID, review.route)
            guard txid == hash else { throw WalletError.paymentUnknown }
        } catch WalletError.spentInputs {
            throw WalletError.spentInputs
        } catch { throw WalletError.paymentUnknown }
        var sent = pending
        sent.broadcastAt = Date()
        sent.signedProposal = nil
        if rail == .bitcoin { sent.fundingInputs = [] }
        try await replaceSwap(sent, expected: pending)
        clearSpending = false
        spending = false
        if rail == .liquid { selectedCoins = []; syncLiquid() }
        return hash
    }

    func combineSwap(_ file: Data, with review: SwapReview) async throws -> SwapReview {
        try swapSession(review.epoch, review.walletID, review.route)
        var result = review
        switch review.funding {
        case .bitcoin(let tx):
            guard let bitcoin else { throw WalletError.stale }
            let incoming = try TransactionReview.decode(file, wallet: bitcoin.wallet)
            result.funding = .bitcoin(try tx.combine(with: incoming, wallet: bitcoin.wallet))
        case .liquid(let tx):
            guard let liquid else { throw WalletError.stale }
            result.funding = try await .liquid(liquid.combine(file, with: tx))
        }
        try result.funding.verify(review.order)
        return result
    }
}
#endif
