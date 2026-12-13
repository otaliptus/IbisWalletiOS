import BitcoinDevKit
import Foundation

struct SilentSubscription: Decodable, Equatable {
    let address: String
    let labels: [UInt32]?
    let start: UInt32

    enum CodingKeys: String, CodingKey {
        case address, labels
        case start = "start_height"
    }

    struct MissingLabels: Error {}

    func covers(_ requested: Set<UInt32>) -> Bool { requested.isSubset(of: Set(labels ?? [])) }

    func verify(address expected: String, labels requested: Set<UInt32>, start requestedHeight: UInt32) throws {
        guard address.lowercased() == expected, start <= requestedHeight else { throw WalletError.invalidRequest }
        guard covers(requested) else { throw MissingLabels() }
    }
}

struct SilentUpdate: Decodable {
    let subscription: SilentSubscription
    let progress: Double
    let history: [SilentHistoryItem]

    enum CodingKeys: String, CodingKey { case subscription, progress, history }

    private init(subscription: SilentSubscription, progress: Double, history: [SilentHistoryItem]) {
        self.subscription = subscription
        self.progress = progress
        self.history = history
    }

    /// A preview can contribute verified outputs, but it does not prove that
    /// earlier blocks have been scanned.
    var preview: SilentUpdate { SilentUpdate(subscription: subscription, progress: 0, history: history) }

    var retry: SilentUpdate { SilentUpdate(subscription: subscription, progress: progress, history: []) }

    init(from decoder: Decoder) throws {
        if var values = try? decoder.unkeyedContainer() {
            subscription = try values.decode(SilentSubscription.self)
            progress = try values.decode(Double.self)
            history = try values.decode([SilentHistoryItem].self)
            guard values.isAtEnd else { throw WalletError.invalidRequest }
        } else {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            subscription = try values.decode(SilentSubscription.self, forKey: .subscription)
            progress = try values.decode(Double.self, forKey: .progress)
            history = try values.decode([SilentHistoryItem].self, forKey: .history)
        }
        guard (0...1).contains(progress), history.count <= 100_000,
              history.allSatisfy({ item in
                  Data(hex: item.txid)?.count == 32 && Data(hex: item.tweak)?.count == 33 &&
                      (-1...500_000_000).contains(item.height)
              }) else { throw WalletError.invalidRequest }
    }
}

struct SilentScanner {
    private static let method = "blockchain.silentpayments.subscribe"
    private struct Notification: Decodable {
        let method: String
        let params: SilentUpdate
    }

    let server: BitcoinServer
    let receiver: SilentReceiver
    let start: UInt32
    let ledger: SilentLedger

    /// A scan key can reveal the wallet's payment history. Approval is bound to
    /// the actual endpoint and transport, even if a saved server entry is edited.
    static func approvalID(settings: ElectrumServer, tor: Bool) throws -> String {
        guard settings.useSsl || (tor && settings.onion) || ["127.0.0.1", "localhost"].contains(settings.host) else {
            throw WalletError.network
        }
        let endpoint = try (tor ? "tor+" : "") + settings.endpoint()
        guard settings.useSsl else { return endpoint }
        // Consent to share a private scan key must not transfer to a new certificate.
        guard let certificate = settings.certificate, certificate.belongs(to: settings) else {
            throw WalletError.reviewCertificate
        }
        return endpoint + "\nSHA-256 · " + certificate.fingerprint
    }

    func run(tip: UInt32? = nil, onLabels: (Bool) async -> Void = { _ in },
             update: @escaping (SilentUpdate) async throws -> Void) async throws {
        do {
            try await scan(tip: tip, labels: ledger.labelIndices, onLabels: onLabels, update: update)
        } catch is SilentSubscription.MissingLabels {
            // Retry just once on the same approved endpoint. A new channel
            // discards queued notifications from the rejected subscription.
            await onLabels(false)
            try Task.checkCancellation()
            try await scan(tip: tip, labels: [], onLabels: onLabels, update: update)
        }
    }

    private func scan(tip: UInt32?, labels: Set<UInt32>, onLabels: (Bool) async -> Void,
                      update: (SilentUpdate) async throws -> Void) async throws {
        let settings = server.settings
        let route = server.route
        let expected = try Self.approvalID(settings: settings, tor: route.proxy != nil)
        guard ledger.enabled, ledger.approvedServer == expected else { throw WalletError.declined }
        let channel = try ElectrumRPC(settings: settings, route: route)
        defer { Task { await channel.close() } }
        let _: [String] = try await channel.request("server.version", parameters: ["Ibis", "1.4"])
        let features: ElectrumFeatures = try await channel.request("server.features")
        guard features.genesisHash == BitcoinServer.mainnetGenesis else { throw WalletError.network }
        guard features.supportsSilentPayments else { throw WalletError.silentUnsupported }
        func subscribe(from height: UInt32) async throws -> SilentSubscription {
            let arguments = try receiver.subscriptionArguments(start: height, labels: labels)
            do {
                let value: SilentSubscription = try await channel.request(Self.method, parameters: arguments)
                try value.verify(address: receiver.address.value, labels: labels, start: height)
                return value
            } catch is ElectrumRPC.Rejection where !labels.isEmpty {
                throw SilentSubscription.MissingLabels()
            }
        }
        var preview: SilentSubscription?
        if let recent = SilentScanStart.recentStart(beforeFullScanFrom: start, tip: tip) {
            preview = try await subscribe(from: recent)
        }
        let subscription = try await subscribe(from: start)
        if labels == ledger.labelIndices { await onLabels(true) }
        var caughtUp = false
        while !Task.isCancelled {
            let data = try await channel.nextNotification(waitingForHistory: !caughtUp, stallTimeout: 180)
            let message = try JSONDecoder().decode(Notification.self, from: data)
            guard message.method == Self.method else { throw WalletError.invalidRequest }
            if message.params.subscription != subscription {
                guard message.params.subscription == preview else { throw WalletError.invalidRequest }
                if !caughtUp, !message.params.history.isEmpty { try await update(message.params.preview) }
                continue
            }
            if message.params.progress == 1 { caughtUp = true }
            try await update(message.params)
        }
    }

    /// The server may return false positives. Check txids and derive all matching
    /// outputs locally before crediting them. Keep failed lookups for the next update.
    func process(_ update: SilentUpdate, prior: SilentLedger, tip: UInt32) async throws -> SilentLedger {
        var result = prior
        try result.queue(update.history)
        try await fetchPending(in: &result, only: update.progress < 1 ? update.history : nil)
        if update.progress == 1 {
            result = try await reconcile(result)
            // A default-address scan says nothing about missed labeled
            // receives. Keep their earlier checkpoint for a compatible server.
            if update.subscription.covers(result.labelIndices) { result.completeScan(through: tip) }
        }
        return result
    }

    private func fetchPending(in state: inout SilentLedger, only updates: [SilentHistoryItem]? = nil) async throws {
        let pending = updates ?? state.pending.values.sorted { $0.height < $1.height }
        for item in pending {
            try Task.checkCancellation()
            do {
                let (tx, date) = try await server.silentTransaction(item.txid, height: item.confirmation)
                try state.receive(tx, item: item, receiver: receiver, date: date)
            } catch is CancellationError { throw CancellationError() }
            catch { continue }
        }
    }

    /// A block notification or manual sync can confirm a known output even
    /// when Frigate sends no new notification. Never resubscribe or send a
    /// scan key here. Incomplete history checks leave the last snapshot intact.
    func refreshKnownOutputs(timeout: Duration = .seconds(90)) async throws -> SilentLedger {
        let endpoint = try Self.approvalID(settings: server.settings, tor: server.route.proxy != nil)
        guard ledger.approvedServer == endpoint else { throw WalletError.declined }
        guard !ledger.coins.isEmpty || !ledger.pending.isEmpty else { return ledger }
        return try await withThrowingTaskGroup(of: SilentLedger.self) { group in
            group.addTask {
                var state = ledger
                try state.queue([])
                try await fetchPending(in: &state)
                return try await reconcile(state)
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw WalletError.network
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
    }

    private struct History: Decodable {
        let tx_hash: String
        let height: Int64
        var confirmed: UInt32? { height > 0 ? UInt32(exactly: height) : nil }
    }

    /// Check actual spending inputs. A second deposit to the same script does
    /// not spend the original output. Recheck unconfirmed spends after a reorg.
    func reconcile(_ source: SilentLedger) async throws -> SilentLedger {
        guard !source.coins.isEmpty else { return source }
        let channel = try ElectrumRPC(settings: server.settings, route: server.route)
        defer { Task { await channel.close() } }
        let _: [String] = try await channel.request("server.version", parameters: ["Ibis", "1.4"])
        let features: ElectrumFeatures = try await channel.request("server.features")
        guard features.genesisHash == BitcoinServer.mainnetGenesis else { throw WalletError.network }
        var result = source
        for item in source.coins.values {
            try Task.checkCancellation()
            let hash = Data(Cryptography.sha256(item.script).reversed()).hex
            let history: [History] = try await channel.request("blockchain.scripthash.get_history", parameters: [hash])
            guard history.count <= 100_000 else { throw WalletError.invalidFile }
            guard let received = history.first(where: { $0.tx_hash == item.txid }) else {
                result.coins[item.id]?.missing = true
                continue
            }
            result.coins[item.id]?.missing = false
            result.coins[item.id]?.height = received.confirmed
            result.transactions[item.txid]?.height = received.confirmed
            result.transactions[item.txid]?.pending = received.confirmed == nil
            if let height = received.confirmed, source.transactions[item.txid]?.height != height ||
                source.transactions[item.txid]?.timestamp == nil {
                if let date = try? await server.silentTransaction(item.txid, height: height).1 {
                    result.transactions[item.txid]?.timestamp = date
                }
            }
            var spendingID: String?
            for entry in history where entry.tx_hash != item.txid {
                try Task.checkCancellation()
                let (tx, date) = try await server.silentTransaction(entry.tx_hash, height: entry.confirmed)
                guard tx.input().contains(where: { $0.previousOutput.identifier == item.id }) else { continue }
                result.record(tx, height: entry.confirmed, date: date, fee: nil)
                spendingID = entry.tx_hash
                break
            }
            if let old = item.spentBy {
                if let spendingID, spendingID != old {
                    if !result.coins.values.contains(where: { !$0.missing && $0.spentBy == old }) {
                        result.transactions[old] = nil
                    }
                } else if spendingID == nil {
                    // A just-broadcast transaction may not be indexed yet. Retain
                    // the local reservation during propagation.
                    if let activity = result.transactions[old], activity.pending,
                       let time = activity.timestamp, time.timeIntervalSinceNow > -3600 { continue }
                    result.coins[item.id]?.spentBy = nil
                    if !result.coins.values.contains(where: { !$0.missing && $0.spentBy == old }) {
                        result.transactions[old] = nil
                    }
                }
            }
        }
        return result
    }
}
