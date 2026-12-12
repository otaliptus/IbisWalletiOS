import Foundation

/// A notification is only a wake-up signal. The normal wallet sync still checks the
/// underlying transactions. Limit subscriptions and periodically scan beyond the set.
struct ElectrumWatch {
    enum Event: Equatable { case block, activity }
    private struct Tip: Decodable { let height: UInt32 }
    private let settings: ElectrumServer
    private let route: Route
    private let hashes: [String]
    private let genesis: String

    init(server: BitcoinServer, addresses: [String]) throws {
        self.settings = server.settings
        self.route = server.route
        genesis = BitcoinServer.mainnetGenesis
        var seen = Set<String>()
        hashes = try addresses.filter { !$0.isEmpty && seen.insert($0).inserted }
            .prefix(64).map(AddressHistory.scriptHash)
    }

    init(settings: ElectrumServer, route: Route, genesis: String, hashes: [String]) {
        self.settings = settings
        self.route = route
        self.genesis = genesis
        var seen = Set<String>()
        self.hashes = Array(hashes.filter { seen.insert($0).inserted }.prefix(64))
    }

    private func verifiedChannel() async throws -> (ElectrumRPC, ElectrumFeatures) {
        let rpc = try ElectrumRPC(settings: settings, route: route)
        do {
            let _: [String] = try await rpc.request("server.version", parameters: ["Ibis", "1.4"])
            let features: ElectrumFeatures = try await rpc.request("server.features")
            guard features.genesisHash == genesis.lowercased() else { throw WalletError.network }
            return (rpc, features)
        } catch {
            await rpc.close()
            throw error
        }
    }

    func verifyNetwork() async throws {
        try await verifiedChannel().0.close()
    }

    func run(onFeatures: (ElectrumFeatures) async -> Void = { _ in },
             update: @escaping (Event) async throws -> Void) async throws {
        let (rpc, features) = try await verifiedChannel()
        defer { Task { await rpc.close() } }
        await onFeatures(features)
        let _: Tip = try await rpc.request("blockchain.headers.subscribe")
        for hash in hashes {
            let _: String? = try await rpc.request("blockchain.scripthash.subscribe", parameters: [hash])
        }
        while !Task.isCancelled {
            let data = try await rpc.nextNotification(waitingForHistory: false)
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let parameters = object["params"] as? [Any] else { continue }
            switch object.string("method") {
            case "blockchain.scripthash.subscribe":
                guard let hash = parameters.first as? String, hashes.contains(hash) else { continue }
                try await update(.activity)
            case "blockchain.headers.subscribe":
                guard let header = parameters.first as? [String: Any], header["height"] is UInt32 else { continue }
                try await update(.block)
            default: continue
            }
        }
    }
}
