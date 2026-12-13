import BitcoinDevKit
import Foundation

struct FeeEstimates: Equatable {
    let fast: Double
    let medium: Double
    let slow: Double
    let minimum: Double

    init(fast: Double, medium: Double, slow: Double, minimum: Double) throws {
        guard [fast, medium, slow, minimum].allSatisfy({ $0.isFinite && $0 > 0 && $0 <= 2000 }) else {
            throw WalletError.network
        }
        self.fast = fast
        self.medium = min(fast, medium)
        self.slow = min(self.medium, slow)
        self.minimum = min(self.slow, minimum)
    }

    static func fetch(from base: URL, route: Route) async throws -> FeeEstimates {
        let client = WalletHTTP(route: route)
        for path in ["api/v1/fees/precise", "api/v1/fees/recommended"] {
            try Task.checkCancellation()
            let request = URLRequest(url: base.appending(path: path))
            if let data = try? await client.data(request), let rates = try? FeeEstimates(mempool: data) {
                return rates
            }
        }
        throw WalletError.network
    }

    init(mempool bytes: Data) throws {
        struct Response: Decodable {
            let fastestFee, halfHourFee, hourFee, minimumFee: Double
        }
        let reply = try JSONDecoder().decode(Response.self, from: bytes)
        try self.init(fast: reply.fastestFee, medium: reply.halfHourFee, slow: reply.hourFee, minimum: reply.minimumFee)
    }
}

/// BDK's synchronous calls stay off the UI actor. Connections are constructed only on explicit user action.
actor BitcoinServer {
    let settings: ElectrumServer
    let route: Route
    private let ownedRouter: OnionRouter?
    private var connection: ElectrumClient?
    private var tunnel: ElectrumTunnel?
    static let mainnetGenesis = "000000000019d6689c085ae165831e934ff763ae46a2a6c172b3f1b60a8ce26f"

    init(settings: ElectrumServer, route: Route, ownedRouter: OnionRouter? = nil) {
        self.settings = settings
        self.route = route
        self.ownedRouter = ownedRouter
    }

    func connect() async throws -> UInt32 {
        guard route.proxy != nil || (!settings.useTor && !settings.onion) else { throw WalletError.network }
        try Task.checkCancellation()
        do {
            let endpoint: String
            if settings.useSsl {
                let bridge = try ElectrumTunnel(server: settings, route: route)
                tunnel = bridge
                let port = try await bridge.start()
                guard tunnel === bridge else { throw CancellationError() }
                endpoint = "tcp://127.0.0.1:\(port)"
            } else {
                endpoint = try settings.endpoint()
            }
            try Task.checkCancellation()
            let server = try ElectrumClient(url: endpoint, socks5: settings.useSsl ? nil : route.proxy,
                                            timeout: 20, retry: 1, validateDomain: true)
            guard try server.serverFeatures().genesisHash.description == Self.mainnetGenesis else {
                throw WalletError.network
            }
            let tip = try server.blockHeadersSubscribe()
            try Task.checkCancellation()
            connection = server
            return UInt32(clamping: tip.height)
        } catch {
            await disconnect()
            throw error
        }
    }

    func scan(_ request: FullScanRequest, gap: UInt32) throws -> Update {
        guard let connection else { throw WalletError.offline }
        try Task.checkCancellation()
        // Avoid fetching the unrelated input transactions of every payment received.
        return try connection.fullScan(request: request, stopGap: UInt64(gap),
                                       batchSize: ElectrumSync.scanBatch(route: route), fetchPrevTxouts: false)
    }

    func synchronize(_ request: SyncRequest, batchSize: UInt64 = ElectrumSync.standardBatch) throws -> Update {
        guard let connection else { throw WalletError.offline }
        try Task.checkCancellation()
        return try connection.sync(request: request, batchSize: batchSize, fetchPrevTxouts: false)
    }

    func fees() throws -> FeeEstimates {
        guard let connection else { throw WalletError.offline }
        try Task.checkCancellation()
        func perByte(_ blocks: UInt64) throws -> Double {
            try connection.estimateFee(number: blocks) * 100_000
        }
        return try FeeEstimates(fast: perByte(1), medium: perByte(3), slow: perByte(6),
                                minimum: max(0.1, connection.relayFee() * 100_000))
    }

    func broadcast(_ transaction: Transaction) throws -> String {
        guard let connection else { throw WalletError.offline }
        try Task.checkCancellation()
        let expected = transaction.computeTxid()
        do {
            let result = try connection.transactionBroadcast(tx: transaction)
            guard result == expected else { throw WalletError.invalidTransaction }
            return result.description
        } catch let error as ElectrumError {
            switch BitcoinBroadcastRejection(error) {
            case .knownTransaction: return expected.description
            case .staleInputs: throw WalletError.spentInputs
            case .other: throw WalletError.paymentUnknown
            }
        }
    }

    func watch(_ address: String, previous: AddressHistory?) async throws -> AddressHistory {
        guard let connection else { throw WalletError.offline }
        let channel = try ElectrumRPC(settings: settings, route: route)
        defer { Task { await channel.close() } }
        let _: [String] = try await channel.request("server.version", parameters: ["Ibis", "1.4"])
        let features: Features = try await channel.request("server.features")
        guard features.genesis_hash == Self.mainnetGenesis else { throw WalletError.network }
        let tip: Tip = try await channel.request("blockchain.headers.subscribe")
        let hash = try AddressHistory.scriptHash(address)
        let history: [HistoryItem] = try await channel.request("blockchain.scripthash.get_history", parameters: [hash])
        guard history.count <= 100_000 else { throw WalletError.invalidFile }
        var cached = [String: AddressHistory.Entry]()
        for entry in previous?.entries ?? [] {
            let tx = try Transaction(transactionBytes: entry.bytes)
            cached[tx.computeTxid().description] = entry
        }
        var entries = [AddressHistory.Entry]()
        var times = [UInt32: Date]()
        for item in history {
            try Task.checkCancellation()
            let id = try Txid.fromString(hex: item.tx_hash)
            let height = UInt32(exactly: item.height).flatMap { $0 == 0 ? nil : $0 }
            guard (height ?? 0) <= tip.height else { throw WalletError.network }
            if let existing = cached[item.tx_hash], let height, existing.height == height,
               tip.height - height > 144 {
                entries.append(existing)
                continue
            }
            let tx = try connection.fetchTx(txid: id)
            guard tx.computeTxid() == id else { throw WalletError.invalidTransaction }
            var date: Date?
            if let height {
                if times[height] == nil {
                    let header = try connection.blockHeader(height: UInt64(height))
                    times[height] = Date(timeIntervalSince1970: TimeInterval(header.time))
                }
                date = times[height]
            }
            entries.append(AddressHistory.Entry(bytes: tx.serialize(), height: height, time: date))
        }
        return AddressHistory(entries: entries, tip: tip.height)
    }

    private struct Features: Decodable { let genesis_hash: String }
    private struct Tip: Decodable { let height: UInt32 }
    private struct HistoryItem: Decodable {
        let tx_hash: String
        let height: Int
    }

    func silentTransaction(_ id: String, height: UInt32?) throws -> (Transaction, Date?) {
        guard let connection else { throw WalletError.offline }
        let hash = try Txid.fromString(hex: id)
        let transaction = try connection.fetchTx(txid: hash)
        guard transaction.computeTxid() == hash else { throw WalletError.invalidTransaction }
        let time = height.flatMap { try? connection.blockHeader(height: UInt64($0)).time }
        return (transaction, time.map { Date(timeIntervalSince1970: TimeInterval($0)) })
    }

    func disconnect() async {
        connection = nil
        tunnel?.close()
        tunnel = nil
        await ownedRouter?.stop()
    }
}
