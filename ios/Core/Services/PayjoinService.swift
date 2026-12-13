#if os(iOS)
import BitcoinDevKit
import SwiftUI

extension WalletModel {
    var payjoins: [PayjoinSession] { current?.payjoins ?? [] }
    var payjoinServers: PayjoinServers { preferences.payjoinServers ?? PayjoinServers() }

    func payjoin(_ id: UUID) -> PayjoinSession? { payjoins.first { $0.id == id } }

    /// User review and offline sessions have no polling worker. They still
    /// expire, but an approved broadcast with an unknown outcome is retained.
    var payjoinDeadline: Date? {
        guard phase == .wallet else { return nil }
        return profile.wallets.compactMap(\.nextPayjoinDeadline).min()
    }

    func waitForPayjoinDeadline() async {
        while let deadline = payjoinDeadline, !Task.isCancelled {
            let delay = deadline.timeIntervalSinceNow
            if delay > 0 || committing || spending {
                do { try await Task.sleep(for: .seconds(min(3600, max(1, delay)))) }
                catch { return }
                continue
            }
            var next = profile
            let now = Date()
            var expired = [UUID]()
            for index in next.wallets.indices {
                expired += next.wallets[index].expirePayjoins(at: now)
            }
            guard !expired.isEmpty else { continue }
            for id in expired { stopPayjoin(id) }
            profile = next
            save()
        }
    }

    func requirePayjoin(sender: Bool) throws -> (BitcoinWallet, WalletRecord) {
        guard preferences.payjoin, rail == .bitcoin, let bitcoin, bitcoin.supportsPayjoin,
              let current, !lockedWallet, server != nil, status == .online else {
            throw WalletError.payjoinUnavailable
        }
        guard !payjoins.contains(where: { $0.sender == sender && $0.active }) else {
            throw WalletError.payjoinPending
        }
        return (bitcoin, current)
    }

    /// The mailbox, reservation and any revealed scripts form a single commit.
    /// A response from a cancelled session or previous wallet cannot overwrite it.
    func persistPayjoin(_ session: PayjoinSession, engine: BitcoinWallet, epoch: UUID,
                        expected: PayjoinSession?, change: (inout WalletRecord) throws -> Void = { _ in }) async throws {
        try Task.checkCancellation()
        var next = profile
        guard networkID == epoch, bitcoin === engine, !lockedWallet,
              let i = next.wallets.firstIndex(where: { $0.id == next.currentID }) else { throw WalletError.stale }
        var entries = next.wallets[i].payjoins ?? []
        if let expected {
            guard let j = entries.firstIndex(where: { $0.id == session.id }),
                  entries[j].phase == expected.phase, entries[j].events == expected.events,
                  entries[j].finalTransaction == expected.finalTransaction else { throw WalletError.stale }
            entries[j] = session
        } else {
            guard !entries.contains(where: { $0.sender == session.sender && $0.active }) else {
                throw WalletError.payjoinPending
            }
            guard !entries.contains(where: { $0.receiver == session.receiver }) else { throw WalletError.payjoinReused }
            entries.insert(session, at: 0)
        }
        next.wallets[i].payjoins = entries
        if session.phase == .completed, let id = session.finalID {
            next.wallets[i][history: .bitcoin].transactionSources[id] = .payjoin
        }
        try change(&next.wallets[i])
        try await commit(next)
        guard networkID == epoch, bitcoin === engine else { throw WalletError.stale }
        selectedCoins.subtract(session.reserved)
    }

    func startPayjoinSend(_ request: PaymentRequest, review: TransactionReview, label: String) async throws {
        let (engine, record) = try requirePayjoin(sender: true)
        let epoch = networkID
        guard let rate = review.requestedRate, let amount = request.amount, amount > 0 else {
            throw WalletError.invalidAmount
        }
        let invitation = try PayjoinProtocol.inspect(request)
        guard let host = URL(string: invitation.endpoint)?.host,
              let relay = try payjoinServers.compatible(with: host).randomElement() else { throw WalletError.invalidRequest }
        guard !payjoins.contains(where: { $0.receiver == invitation.receiver }) else { throw WalletError.payjoinReused }
        let tor = serviceUsesTor || preferences.payjoinTor || relay.onion || host.lowercased().hasSuffix(".onion")
        let excluded = record.unavailableCoins.union(engine.silentLedger.coins.keys)
        try engine.validateSpend(review, frozen: excluded)
        let signed = try engine.sign(review)
        try engine.validateSpend(signed, frozen: excluded)
        let update = try PayjoinProtocol.start(request, signed: signed, rate: rate)
        var session = try PayjoinSession(request: request, relay: relay, tor: tor, update: update, original: signed)
        session.label = label.trimmed.nonempty
        let snapshot = try engine.snapshot()
        try await persistPayjoin(session, engine: engine, epoch: epoch, expected: nil) {
            $0.snapshot = snapshot
        }
        resetDrafts()
        resumePayjoins()
    }

    func startPayjoinReceive(amount: UInt64?, label: String) async throws {
        let (engine, record) = try requirePayjoin(sender: false)
        let epoch = networkID
        let candidates = try engine.payjoinCandidates(record: record, policy: preferences.coinPolicy, feeRate: fees?.medium)
        guard !candidates.isEmpty else { throw WalletError.insufficientFunds }
        let servers = payjoinServers
        try servers.validate()
        let defaults = serviceUsesTor || preferences.payjoinTor
        let address = receiveAddress
        for directory in try servers.directories.shuffled().map(PayjoinEndpoint.init) {
            for relay in try servers.compatible(with: directory.host).shuffled() {
                let tor = defaults || directory.onion || relay.onion
                let offer: PayjoinUpdate
                let scoped = OnionRouter()
                do {
                    try Task.checkCancellation()
                    guard epoch == networkID, bitcoin === engine, preferences.payjoin else { throw WalletError.stale }
                    let route = try await scoped.route(tor: tor)
                    let transport = PayjoinTransport(relay: relay, route: route)
                    let key = try await transport.keys(directory: directory)
                    await scoped.stop()
                    offer = try PayjoinProtocol.offer(address: address, amount: amount,
                                                      directory: directory.url.absoluteString, keys: key)
                } catch {
                    await scoped.stop()
                    guard epoch == networkID, !Task.isCancelled, preferences.payjoin else { throw WalletError.stale }
                    continue
                }
                guard epoch == networkID, bitcoin === engine, current?.id == record.id,
                      receiveAddress == address, preferences.payjoin, let uri = offer.uri else { throw WalletError.stale }
                let request = try PaymentRequest.parse(uri)
                guard request.destination == address, request.amount == amount else { throw WalletError.invalidRequest }
                var session = try PayjoinSession(request: request, relay: relay, tor: tor, update: offer)
                session.label = label.trimmed.nonempty
                if engine.descriptors.change?.hasWildcard() == true {
                    let change = engine.wallet.revealNextAddress(keychain: .internal)
                    session.substitute = change.address.scriptPubkey().toBytes()
                }
                let nextAddress: AddressEntry?
                if engine.descriptors.external.hasWildcard() {
                    let last = engine.wallet.derivationIndex(keychain: .external) ?? record.receiveIndex
                    guard last < 999_999 else { throw WalletError.invalidAddress }
                    nextAddress = try engine.freshReceive(from: last + 1, reserved: current?.reservedBitcoinAddresses ?? [])
                } else { nextAddress = nil }
                let snapshot = try engine.snapshot()
                try await persistPayjoin(session, engine: engine, epoch: epoch, expected: nil) {
                    $0.snapshot = snapshot
                    if let nextAddress { $0.receiveIndex = nextAddress.index }
                }
                if let nextAddress { receiveAddress = nextAddress.address }
                resumePayjoins()
                return
            }
        }
        throw WalletError.network
    }

    func setPayjoinEnabled(_ enabled: Bool) {
        profile.preferences.payjoin = enabled
        save()
        if enabled { resumePayjoins() } else { stopPayjoins() }
    }

    func cancelPayjoin(_ session: PayjoinSession) async throws {
        guard let engine = bitcoin, session.finalTransaction == nil else { throw WalletError.stale }
        stopPayjoin(session.id)
        var cancelled = session
        cancelled.end(.cancelled)
        try await persistPayjoin(cancelled, engine: engine, epoch: networkID, expected: session)
    }

    func discardPayjoinBroadcast(_ session: PayjoinSession) async throws {
        guard let engine = bitcoin, session.finalTransaction != nil else { throw WalletError.stale }
        stopPayjoin(session.id)
        var cleared = session
        cleared.finalTransaction = nil
        cleared.broadcastingFallback = false
        try await persistPayjoin(cleared, engine: engine, epoch: networkID, expected: session)
    }

    func dismissPayjoin(_ id: UUID) {
        updateWallet {
            guard let i = $0.payjoins?.firstIndex(where: { $0.id == id && !$0.active }) else { return }
            $0.payjoins?[i].dismissed = true
        }
    }
}
#endif
