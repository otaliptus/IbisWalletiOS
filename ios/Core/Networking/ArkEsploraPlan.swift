import Foundation

enum ArkEsploraProvider: String, CaseIterable {
    case second = "mempool.second.tech"
    case mempool = "mempool.space"
    case mempoolTor = "mempool.space (Tor)"
    case rbitcoin = "rbitcoin.space"
    case rbitcoinTor = "rbitcoin.space (Tor)"
    case custom = "Custom"

    var base: String? {
        switch self {
        case .second: "https://mempool.second.tech/api"
        case .mempool: ServiceHost.mempool + "/api"
        case .mempoolTor: ServiceHost.mempoolOnion + "/api"
        case .rbitcoin: ServiceHost.rbitcoin + "/api"
        case .rbitcoinTor: ServiceHost.rbitcoinOnion + "/api"
        case .custom: nil
        }
    }

    static func match(_ raw: String) -> Self {
        guard let address = try? ServiceHost.base(raw).absoluteString else { return .custom }
        return allCases.first(where: { $0.base == address }) ?? .custom
    }
}

struct ArkEsploraPlan {
    let server: String
    let preferred: URL
    let candidates: [URL]
    var onion: Bool { preferred.host?.lowercased().hasSuffix(".onion") == true }

    init(_ preferences: Preferences) throws {
        let asp = try ServiceHost.base(preferences.arkServer)
        try Route.direct.validate(asp)
        server = asp.absoluteString
        preferred = try ServiceHost.base(preferences.arkEsplora)
        guard preferences.arkEsplora.utf8.count <= 4096, server.utf8.count <= 4096,
              Self.networkMarker(asp) == Self.networkMarker(preferred) else {
            throw WalletError.invalidAddress
        }
        let external = preferred.host?.lowercased().hasSuffix(".onion") == false
        var options = [preferred]
        if external, preferences.esploraFallback {
            // Never mix onion and direct connections, and never retry with
            // an old custom server after the user has replaced it.
            let defaults: [ArkEsploraProvider] = [.second, .mempool, .rbitcoin]
            let recent = ArkEsploraProvider.match(preferences.lastArkEsplora ?? "")
            for item in [recent] + defaults where defaults.contains(item) {
                guard let text = item.base, let url = URL(string: text), !options.contains(url) else { continue }
                options.append(url)
            }
        }
        candidates = options
    }

    /// Match Android’s host markers. Paths and pieces of ordinary hostnames
    /// that happen to contain "testnet" are not network indicators.
    private static func networkMarker(_ url: URL) -> String? {
        let words = (url.host ?? "").lowercased().split { !$0.isLetter && !$0.isNumber }
        return ["testnet4", "testnet", "signet", "mutinynet", "regtest"].first { words.contains(Substring($0)) }
    }

    /// Resolve once per explicit connection. A later write is never replayed
    /// on another explorer just because a response went missing.
    func select(probe: (URL) async throws -> Bool) async throws -> URL {
        if candidates.count == 1 { return preferred }
        for option in candidates {
            try Task.checkCancellation()
            do {
                if try await probe(option) { return option }
            } catch is CancellationError { throw CancellationError() }
            catch { continue }
        }
        throw WalletError.network
    }

    static func reachable(_ base: URL) async throws -> Bool {
        let http = WalletHTTP(route: .direct)
        func read(_ path: String) async throws -> String {
            var request = URLRequest(url: base.appending(path: path))
            request.timeoutInterval = 5
            let bytes = try await http.data(request, limit: 256)
            return String(decoding: bytes, as: UTF8.self).trimmed
        }
        guard let height = try await UInt32(read("blocks/tip/height")), height > 0 else { return false }
        return try await read("block-height/0") == BitcoinServer.mainnetGenesis
    }
}

extension Preferences {
    var esploraFallback: Bool {
        get { arkEsploraFallback ?? (ArkEsploraProvider.match(arkEsplora) != .custom) }
        set { arkEsploraFallback = newValue }
    }
}
