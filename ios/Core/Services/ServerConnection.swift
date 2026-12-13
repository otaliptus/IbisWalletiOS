#if os(iOS)
import SwiftUI

extension WalletModel {
    /// All attempts share one epoch. Disconnecting or switching wallets invalidates
    /// the entire sequence, including an in-flight connection to a fallback server.
    func connect(_ settings: ElectrumServer, skippingFirst: Bool = false) {
        guard !status.working, !spending, !lockedWallet, rail == .bitcoin, !isRemoteNode else { return }
        let plan = preferences.plan(settings, liquid: false)
        attempt(plan, first: settings, skippingFirst: skippingFirst) { candidate, route, epoch in
            let backend = BitcoinServer(settings: candidate, route: route)
            self.server = backend
            _ = try await backend.connect()
            guard self.networkID == epoch else {
                await backend.disconnect()
                throw CancellationError()
            }
            try await self.refresh(epoch: epoch, full: true)
        }
    }

    func connectLiquid(_ settings: ElectrumServer, skippingFirst: Bool = false) {
        guard let liquid, rail == .liquid, !status.working, !spending, !lockedWallet else { return }
        let plan = preferences.plan(settings, liquid: true)
        attempt(plan, first: settings, skippingFirst: skippingFirst) { candidate, route, epoch in
            try await liquid.connect(candidate, route: route)
            guard self.networkID == epoch else { throw CancellationError() }
            self.status = .syncing
            guard let record = self.current else { throw WalletError.stale }
            let snapshot = try await liquid.sync(index: max(record.liquidScanThrough, self.liquidSnapshot.index),
                                                 reserved: record.reservedLiquidAddresses)
            guard self.networkID == epoch else { throw CancellationError() }
            self.applyLiquid(snapshot, synced: true)
        }
    }

    private func attempt(_ plan: ServerPlan, first: ElectrumServer, skippingFirst: Bool,
                         open: @escaping (ElectrumServer, Route, UUID) async throws -> Void) {
        disconnect()
        let epoch = networkID
        let candidates = plan.servers.filter { !skippingFirst || $0.id != first.id }
        status = .connecting
        networkTask = Task {
            await disconnectTask?.value
            for candidate in candidates {
                guard epoch == networkID, !Task.isCancelled else { return }
                let tor = plan.usesTor(candidate)
                status = tor ? .tor : .connecting
                do {
                    let route = try await router.route(tor: tor)
                    guard epoch == networkID else { return }
                    status = .connecting
                    if candidate.useSsl {
                        let presented = try await ElectrumProbe.certificate(for: candidate, route: route)
                        guard epoch == networkID else { return }
                        if candidate.certificate != presented {
                            status = .offline
                            certificateReview = ElectrumTrustRequest(epoch: epoch, server: candidate, presented: presented,
                                                                     liquid: rail == .liquid, tor: tor)
                            return
                        }
                    }
                    try await open(candidate, route, epoch)
                    guard epoch == networkID else { return }
                    if rail == .liquid { profile.preferences.liquidServerID = candidate.id }
                    else { profile.preferences.bitcoinServerID = candidate.id }
                    save()
                    status = .online
                    if rail == .bitcoin, bitcoin != nil { resumePayjoins() }
                    if first.id != candidate.id {
                        message = tr("Switched to") + " " + (candidate.name.nonempty ?? candidate.host)
                    }
                    return
                } catch {
                    guard epoch == networkID else { return }
                    let previous = server
                    let previousLiquid = liquid
                    server = nil
                    await previous?.disconnect()
                    await previousLiquid?.disconnect()
                }
            }
            guard epoch == networkID else { return }
            await router.stop()
            guard epoch == networkID else { return }
            status = .failed
            report(WalletError.network)
        }
    }

    func syncFailed() {
        let liquid = rail == .liquid
        let selected = liquid ? preferences.liquidServer : preferences.bitcoinServer
        if let selected, !spending, preferences.plan(selected, liquid: liquid).servers.count > 1 {
            status = .offline
            if liquid { connectLiquid(selected, skippingFirst: true) }
            else { connect(selected, skippingFirst: true) }
        } else {
            disconnect()
            status = .failed
            report(WalletError.network)
        }
    }
}
#endif
