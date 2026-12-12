#if os(iOS)
import SwiftUI

extension WalletModel {
    var isRemoteNode: Bool { current?.source == .lightning }

    func showNodeBalance() {
        guard let current, isRemoteNode, !lockedWallet else { return }
        if rail == .bitcoin {
            balance = current.nodeChain?.balance ?? WalletBalance()
            receiveAddress = current.nodeReceiveAddress ?? ""
        } else {
            let sats = current.otherBalances[PaymentRail.lightning.rawValue] ?? 0
            balance = WalletBalance(total: sats, confirmed: sats,
                                    history: current.otherHistory.filter { $0.rail == .lightning })
            receiveAddress = ""
        }
    }

    func approveRestoredNode(_ reviewed: WalletRecord) async throws {
        guard let record = current, record.id == reviewed.id, record.node == reviewed.node,
              record.nodeNeedsReview == true, !lockedWallet, !spending, preferences.allows(.lightning),
              let i = profile.wallets.firstIndex(where: { $0.id == record.id }) else { throw WalletError.stale }
        var updated = profile
        updated.wallets[i].nodeNeedsReview = nil
        try await commit(updated)
    }

    func connectNode() {
        guard let config = current?.node, isRemoteNode, preferences.allows(.lightning),
              !lockedWallet, !status.working, !spending else { return }
        if current?.nodeNeedsReview == true {
            if path.last != .servers { navigate(.servers) }
            return
        }
        disconnect()
        let epoch = networkID
        let tor = preferences.tor || config.needsTor
        status = tor ? .tor : .connecting
        networkTask = Task {
            do {
                await disconnectTask?.value
                guard networkID == epoch else { return }
                let route = try await router.route(tor: tor)
                guard networkID == epoch else { return }
                status = .connecting
                let client = try NodeClient(configuration: config, route: route)
                let info = try await client.info()
                guard networkID == epoch else { return }
                nodeInfo = info
                nodeClient = client
                try await refreshNode(client, epoch: epoch)
            } catch {
                guard epoch == networkID else { return }
                nodeClient = nil
                status = .failed
                report(error as? WalletError ?? WalletError.network)
            }
        }
    }

    func syncNode() {
        guard let client = nodeClient, status == .online else { return }
        let epoch = networkID
        status = .syncing
        networkTask = Task {
            do { try await refreshNode(client, epoch: epoch) }
            catch {
                guard networkID == epoch else { return }
                status = .failed
                nodeClient = nil
                report(error as? WalletError ?? WalletError.network)
            }
        }
    }

    private func refreshNode(_ client: NodeClient, epoch: UUID) async throws {
        guard let current, isRemoteNode, !lockedWallet, networkID == epoch else { throw WalletError.stale }
        status = .syncing
        async let payments = try? client.history()
        async let onchain = try? client.chain(previous: current.nodeChain)
        let liquidity = try await client.liquidity()
        let (history, chain) = await (payments, onchain)
        guard networkID == epoch else { return }
        nodeReserve = liquidity.remote
        updateWallet { record in
            record.otherBalances[PaymentRail.lightning.rawValue] = liquidity.local
            if let history {
                record.otherHistory.removeAll { $0.rail == .lightning }
                record.otherHistory += history
            }
            if var chain {
                if let address = record.nodeReceiveAddress, !chain.addresses.contains(address) {
                    chain.addresses.insert(address, at: 0)
                }
                record.nodeChain = chain
            }
            record.lastSync = Date()
        }
        showNodeBalance()
        status = .online
    }

    func newNodeAddress() async throws {
        guard let client = nodeClient, status.active, !lockedWallet else { throw WalletError.offline }
        let epoch = networkID
        let address = try await client.newChainAddress()
        guard epoch == networkID, rail == .bitcoin else { throw WalletError.stale }
        receiveAddress = address
        updateWallet {
            $0.nodeReceiveAddress = address
            if $0.nodeChain == nil { $0.nodeChain = NodeChain() }
            if $0.nodeChain?.addresses.contains(address) != true { $0.nodeChain?.addresses.insert(address, at: 0) }
        }
    }

    /// Check the session again after a PIN or biometric prompt. The selected wallet
    /// and the reviewed payment must still belong to the same connection.
    func performNodeAction(epoch: UUID, action: @escaping (NodeClient) async throws -> Void,
                           completed: @escaping () -> Void = {}) {
        guard networkID == epoch, !spending, !lockedWallet, status.active, let client = nodeClient else {
            report(WalletError.stale)
            return
        }
        spending = true
        Task {
            defer { spending = false }
            do {
                try await action(client)
                guard networkID == epoch else { return }
                completed()
                syncNode()
            } catch {
                if networkID == epoch { report(error as? WalletError ?? WalletError.network) }
            }
        }
    }
}
#endif
