#if os(iOS)
import BitcoinDevKit
import SwiftUI

extension WalletModel {
    func stopPayjoin(_ id: UUID) {
        payjoinGenerations[id] = nil
        payjoinTasks.removeValue(forKey: id)?.cancel()
        payjoinErrors[id] = nil
    }

    func stopPayjoins() {
        for task in payjoinTasks.values { task.cancel() }
        payjoinTasks.removeAll()
        payjoinGenerations.removeAll()
        payjoinErrors = [:]
    }

    func resumePayjoins() {
        guard preferences.payjoin, status.active, server != nil, let bitcoin, !lockedWallet, rail == .bitcoin else { return }
        let epoch = networkID
        for session in payjoins where session.needsWorker {
            let id = session.id
            guard payjoinTasks[id] == nil else { continue }
            let generation = UUID()
            payjoinGenerations[id] = generation
            payjoinErrors[id] = nil
            payjoinTasks[id] = Task { [weak self] in
                defer {
                    if self?.payjoinGenerations[id] == generation {
                        self?.payjoinTasks[id] = nil
                        self?.payjoinGenerations[id] = nil
                    }
                }
                while !Task.isCancelled, let self, self.networkID == epoch,
                      self.payjoinGenerations[id] == generation, self.preferences.payjoin,
                      self.bitcoin === bitcoin, let current = self.payjoin(id), current.needsWorker {
                    do {
                        let delay = try await self.advancePayjoin(current, engine: bitcoin, epoch: epoch)
                        if self.payjoinErrors[id] != nil { self.payjoinErrors[id] = nil }
                        if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                    } catch is CancellationError { return }
                    catch {
                        guard self.payjoinGenerations[id] == generation, self.networkID == epoch,
                              self.payjoin(id)?.needsWorker == true else { return }
                        let reason = error as? WalletError ?? .network
                        self.payjoinErrors[id] = reason
                        guard [.network, .stale, .offline].contains(reason) else { return }
                        try? await Task.sleep(for: .seconds(5))
                    }
                }
            }
        }
    }

    private func advancePayjoin(_ prior: PayjoinSession, engine: BitcoinWallet, epoch: UUID) async throws -> Int {
        guard let record = current, !lockedWallet, status.active else { throw WalletError.stale }
        if committing || spending { return 1 }
        var session = prior
        if session.expires <= Date() {
            session.end(.expired)
            try await persistPayjoin(session, engine: engine, epoch: epoch, expected: prior)
            return 0
        }
        if prior.phase == .monitoring {
            if status == .online { sync() }
            return 30
        }

        let update: PayjoinUpdate
        if prior.phase == .checkingOriginal {
            let selection = try engine.payjoinSelection(session: prior, record: record,
                                                       policy: preferences.coinPolicy, feeRate: fees?.medium)
            update = try PayjoinProtocol.contribute(events: prior.events, selection: selection)
        } else {
            // Respect the original transport even after a preference change.
            let scoped = OnionRouter()
            do {
                let route = try await scoped.route(tor: prior.tor)
                try Task.checkCancellation()
                guard epoch == networkID, bitcoin === engine else { throw WalletError.stale }
                let relay = try PayjoinEndpoint(prior.relay)
                update = try await PayjoinTransport(relay: relay, route: route)
                    .exchange(sender: prior.sender, events: prior.events)
                await scoped.stop()
            } catch {
                await scoped.stop()
                throw error
            }
        }
        try Task.checkCancellation()
        guard epoch == networkID, bitcoin === engine, payjoin(prior.id)?.phase == prior.phase else {
            throw WalletError.stale
        }
        try session.apply(update)
        if update.phase == .reviewReceiver || update.phase == .reviewSender {
            guard let live = current else { throw WalletError.stale }
            _ = try PayjoinReview(session: session, engine: engine, record: live)
        }
        if session.phase != prior.phase || session.events != prior.events {
            try await persistPayjoin(session, engine: engine, epoch: epoch, expected: prior) { wallet in
                if session.phase == .reviewReceiver, let data = session.fallback {
                    let references = try Transaction(transactionBytes: data).input().map(\.previousOutput.identifier)
                    var seen = wallet.payjoinSeenInputs ?? []
                    guard seen.isDisjoint(with: references) else { throw WalletError.stale }
                    seen.formUnion(references)
                    wallet.payjoinSeenInputs = seen
                }
            }
        }
        return [.awaitingOriginal, .awaitingProposal].contains(session.phase) ? 4 : 0
    }

    /// Signing requires a fresh, foreground confirmation for either participant.
    func approvePayjoin(_ id: UUID) async throws {
        guard let session = payjoin(id), let current, let engine = bitcoin, !spending,
              !lockedWallet, preferences.payjoin, status == .online else { throw WalletError.stale }
        let epoch = networkID
        let review = try PayjoinReview(session: session, engine: engine, record: current)
        let signed = try review.sign(engine: engine, session: session)
        if session.sender {
            try await broadcastPayjoin(session, approved: signed, fallback: false)
        } else {
            guard let psbt = signed.psbt else { throw WalletError.signing }
            var updated = session
            try updated.apply(PayjoinProtocol.finalize(events: session.events, psbt: psbt))
            try await persistPayjoin(updated, engine: engine, epoch: epoch, expected: session)
            resumePayjoins()
        }
    }

    func submitPayjoinFallback(_ id: UUID) async throws {
        guard let session = payjoin(id), let engine = bitcoin, let current else { throw WalletError.stale }
        let fallback = try session.fallbackTransaction(engine: engine, record: current)
        try await broadcastPayjoin(session, approved: fallback, fallback: true)
    }

    func retryPayjoinBroadcast(_ id: UUID) async throws {
        guard let session = payjoin(id), session.finalTransaction != nil else { throw WalletError.stale }
        try await broadcastPayjoin(session, approved: nil, fallback: session.broadcastingFallback)
    }

    private func broadcastPayjoin(_ prior: PayjoinSession, approved: TransactionReview?, fallback: Bool) async throws {
        guard !spending, let server, status == .online, !lockedWallet, let engine = bitcoin,
              let current, !fallback || !prior.required else { throw WalletError.offline }
        spending = true
        defer { spending = false }
        let epoch = networkID
        var session = prior
        stopPayjoin(prior.id)
        if let approved {
            guard prior.finalTransaction == nil, approved.finalized, let raw = approved.raw else { throw WalletError.stale }
            session.finalTransaction = raw
            session.broadcastingFallback = fallback
            try await persistPayjoin(session, engine: engine, epoch: epoch, expected: prior)
        }
        guard let raw = session.finalTransaction, networkID == epoch, bitcoin === engine,
              !lockedWallet, self.current?.id == current.id else { throw WalletError.stale }
        let tx = try Transaction(transactionBytes: raw)
        let inputs = Set(tx.input().map(\.previousOutput.identifier))
        let local = inputs.intersection(engine.payjoinOwnedOutputs)
        let expected = session.sender ? session.reserved : []
        guard local == expected, local.isSubset(of: Set(engine.coins().map(\.id))),
              let latest = self.current, local.isDisjoint(with: latest.unavailableCoins(except: .payjoin(session.id))) else { throw WalletError.stale }
        do { _ = try await server.broadcast(tx) }
        catch WalletError.spentInputs {
            guard epoch == networkID else { throw WalletError.paymentUnknown }
            scheduleSync(block: true)
            throw WalletError.spentInputs
        } catch { throw WalletError.paymentUnknown }
        guard epoch == networkID, bitcoin === engine else { throw WalletError.paymentUnknown }
        engine.recordBroadcast(tx)
        try refreshBitcoin(engine)
        if payjoin(session.id)?.active == true {
            var settled = session
            settled.end(fallback ? .fallback : .completed, txid: tx.computeTxid().description)
            try await persistPayjoin(settled, engine: engine, epoch: epoch, expected: session)
        }
    }
}
#endif
