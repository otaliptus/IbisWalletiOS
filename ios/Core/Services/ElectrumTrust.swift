#if os(iOS)
import Foundation

struct ElectrumTrustRequest: Identifiable {
    let id = UUID()
    let epoch: UUID
    let server: ElectrumServer
    let presented: ElectrumCertificate
    let liquid: Bool
    let tor: Bool
    var transfer: TransferTrustDecision?
}

/// Dismissing a transfer prompt, disconnecting and cancelling the sync can
/// race. Only the first outcome may resume the waiting task.
@MainActor
final class TransferTrustDecision {
    let rail: PaymentRail
    private var reply: CheckedContinuation<ElectrumServer, Error>?

    init(rail: PaymentRail, reply: CheckedContinuation<ElectrumServer, Error>) {
        self.rail = rail
        self.reply = reply
    }

    func finish(_ result: Result<ElectrumServer, Error>) {
        reply?.resume(with: result)
        reply = nil
    }
}

extension WalletModel {
    /// A temporary sync must leave the active Ark or Spark provider connected.
    /// Only open the Bitcoin wallet after the selected endpoint is approved.
    func transferServer(epoch: UUID) async throws -> BitcoinServer {
        guard let selected = preferences.bitcoinServer else { throw WalletError.offline }
        let tor = preferences.plan(selected, liquid: false).usesTor(selected)
        try validateTransferServer(selected, tor: tor, epoch: epoch)
        let scoped = OnionRouter()
        do {
            let route = try await scoped.route(tor: tor)
            try validateTransferServer(selected, tor: tor, epoch: epoch)
            var settings = selected
            if selected.useSsl {
                let presented = try await ElectrumProbe.certificate(for: selected, route: route)
                if selected.certificate != presented {
                    settings = try await reviewTransferCertificate(presented, for: selected, tor: tor, epoch: epoch)
                }
            }
            try validateTransferServer(settings, tor: tor, epoch: epoch)
            return BitcoinServer(settings: settings, route: route, ownedRouter: scoped)
        } catch {
            await scoped.stop()
            throw error
        }
    }

    func dismissCertificateReview(_ request: ElectrumTrustRequest) {
        guard certificateReview?.id == request.id else { return }
        certificateReview = nil
        if request.transfer == nil, status == .offline {
            Task { await router.stop() }
        }
    }

    private func validateTransferServer(_ settings: ElectrumServer, tor: Bool, epoch: UUID) throws {
        try Task.checkCancellation()
        guard phase == .wallet, !lockedWallet, !spending, [.ark, .spark].contains(rail), networkID == epoch,
              preferences.bitcoinServer == settings, preferences.plan(settings, liquid: false).usesTor(settings) == tor
        else { throw WalletError.stale }
    }

    func reviewTransferCertificate(_ presented: ElectrumCertificate, for server: ElectrumServer,
                                   tor: Bool, epoch: UUID) async throws -> ElectrumServer {
        try validateTransferServer(server, tor: tor, epoch: epoch)
        guard certificateReview == nil, presented.belongs(to: server) else { throw WalletError.stale }
        let request = ElectrumTrustRequest(epoch: epoch, server: server, presented: presented, liquid: false, tor: tor)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reply in
                var prompt = request
                prompt.transfer = TransferTrustDecision(rail: rail, reply: reply)
                certificateReview = prompt
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                if self?.certificateReview?.id == request.id { self?.certificateReview = nil }
            }
        }
    }

    func approveCertificate(_ request: ElectrumTrustRequest) async throws {
        guard certificateReview?.id == request.id, networkID == request.epoch, phase == .wallet,
              !lockedWallet, !spending, request.presented.belongs(to: request.server),
              rail == (request.transfer?.rail ?? (request.liquid ? .liquid : .bitcoin)),
              preferences.plan(request.server, liquid: request.liquid).usesTor(request.server) == request.tor else {
            throw WalletError.stale
        }
        if request.transfer != nil {
            try validateTransferServer(request.server, tor: request.tor, epoch: request.epoch)
        } else if status.working { throw WalletError.stale }
        let path: WritableKeyPath<Preferences, [ElectrumServer]> = request.liquid ? \.liquidServers : \.bitcoinServers
        var next = profile
        guard let index = next.preferences[keyPath: path].firstIndex(of: request.server) else {
            throw WalletError.stale
        }
        var approved = request.server
        approved.certificate = request.presented
        next.preferences[keyPath: path][index] = approved
        try await commit(next)
        guard networkID == request.epoch, certificateReview?.id == request.id else { return }
        request.transfer?.finish(.success(approved))
        certificateReview = nil
        if request.transfer != nil { return }
        if request.liquid { connectLiquid(approved) }
        else { connect(approved) }
    }
}
#endif
