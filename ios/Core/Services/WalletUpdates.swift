#if os(iOS)
import SwiftUI

extension WalletModel {
    func stopWalletUpdates() {
        refreshTimer?.cancel()
        refreshTimer = nil
        subscription?.cancel()
        subscription = nil
        subscribedAddresses = []
        pendingSync?.cancel()
        pendingSync = nil
        pendingBlock = false
        subscriptionID = UUID()
    }

    /// Keep a polling path available even when a server declines subscriptions.
    /// iOS can suspend the process whenever it is in the background.
    func startWalletUpdates() {
        guard status == .online, phase == .wallet, !lockedWallet, allowBackgroundWork || foreground else { return }
        if rail == .bitcoin, let server { subscribeToBitcoin(server) }
        if rail == .liquid, let liquid {
            let addresses = [receiveAddress] + liquidSnapshot.coins.prefix(63).map(\.address)
            subscribe(to: addresses) { try await liquid.watch(addresses: addresses) }
        }
        guard refreshTimer == nil, rail != .ark else { return }
        let epoch = networkID
        refreshTimer = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                let delay = self?.sparkWatch?.heartbeat ?? .seconds(60)
                do { try await Task.sleep(for: delay) } catch { return }
                guard let self, self.networkID == epoch else { return }
                guard self.status == .online, !self.spending, !self.committing,
                      self.allowBackgroundWork || self.foreground else { continue }
                ticks += 1
                // The subscription follows the current address and spendable coins.
                // A less frequent full scan discovers payments outside those scripts.
                if self.rail == .spark {
                    self.syncSpark(force: false)
                    await self.networkTask?.value
                } else if self.subscription == nil || ticks.isMultiple(of: 5) {
                    self.sync(full: ticks.isMultiple(of: 10))
                } else {
                    self.refreshMarket()
                    if self.silentTask == nil, self.scanError != nil { self.restartSilentScan() }
                }
            }
        }
    }

    private func subscribeToBitcoin(_ server: BitcoinServer) {
        let silent = bitcoin?.silentLedger
        var addresses = [receiveAddress]
        // A server switch must not leak detected Silent Payment outputs to an
        // endpoint which never received approval for that wallet's scan key.
        let historyApproved = silentEndpoint != nil && silentEndpoint == silent?.approvedServer
        addresses += balance.coins.filter { historyApproved || silent?.coins[$0.id] == nil }.prefix(63).map(\.address)
        subscribe(to: addresses) { try ElectrumWatch(server: server, addresses: addresses) }
    }

    private func subscribe(to addresses: [String], create: @escaping () async throws -> ElectrumWatch) {
        guard !receiveAddress.isEmpty, subscription == nil || subscribedAddresses != addresses else { return }
        subscription?.cancel()
        let id = UUID()
        subscriptionID = id
        subscribedAddresses = addresses
        subscription = Task { [weak self] in
            defer { if self?.subscriptionID == id { self?.subscription = nil } }
            do {
                let watch = try await create()
                try Task.checkCancellation()
                try await watch.run(onFeatures: { [weak self] features in
                    guard let self, self.subscriptionID == id, self.rail == .bitcoin else { return }
                    self.silentSupported = features.supportsSilentPayments
                }) { [weak self] event in
                    guard let self, self.subscriptionID == id else { throw CancellationError() }
                    self.scheduleSync(block: event == .block)
                }
            } catch {
                // A normal sync on the next timer tick will try subscribing again.
            }
        }
    }

    func scheduleSync(block: Bool) {
        pendingBlock = block || pendingBlock
        guard pendingSync == nil else { return }
        let epoch = networkID
        pendingSync = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, epoch == self.networkID else { return }
                guard self.status == .online, !self.spending, !self.committing else { continue }
                self.pendingSync = nil
                let full = self.pendingBlock
                self.pendingBlock = false
                if self.rail == .spark { self.syncSpark(force: false) }
                else { self.sync(full: full) }
                return
            }
        }
    }
}
#endif
