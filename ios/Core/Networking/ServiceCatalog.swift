import Foundation

enum ServiceHost {
    static let mempool = "https://mempool.space"
    static let mempoolOnion = "http://mempoolhqx4isw62xs7abwphsq7ldayuidyx2v2oethdhhj6mlo2r6ad.onion"
    static let rbitcoin = "https://rbitcoin.space"
    static let rbitcoinOnion = "http://7zsiqhi2bnfvwxwpvxu7zfjqra7boz6xahhjaq3nr4dehepfgt2sjtqd.onion"
    static let liquid = "https://liquid.network"
    static let liquidOnion = "http://liquidmom47f6s3m53ebfxn47p76a6tlnxib3wp6deux7wuzotdr6cyd.onion"
    static let blockstream = "https://blockstream.info/liquid"

    static func base(_ value: String) throws -> URL {
        var text = value.trimmed
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.contains("\\"), let url = URL(string: text, encodingInvalidCharacters: false),
              url.query == nil, url.fragment == nil, url.user == nil, url.password == nil,
              let host = url.host?.lowercased(), !host.isEmpty, !host.hasSuffix("."), (1...65535).contains(url.port ?? 443),
              url.scheme?.lowercased() == "https" ||
                (url.scheme?.lowercased() == "http" && (host.hasSuffix(".onion") || ["localhost", "127.0.0.1"].contains(host))) else {
            throw WalletError.invalidRequest
        }
        return url
    }
}

enum FeeProvider: String, Codable, CaseIterable {
    case off = "OFF"
    case electrum = "ELECTRUM_SERVER"
    case mempool = "MEMPOOL_SPACE", mempoolOnion = "MEMPOOL_ONION"
    case rbitcoin = "RBITCOIN", rbitcoinOnion = "RBITCOIN_ONION"
    case custom = "CUSTOM"

    var title: String {
        switch self {
        case .off: "Disabled"
        case .electrum: "Electrum server"
        case .mempool: "mempool.space"
        case .mempoolOnion: "mempool.space (Tor)"
        case .rbitcoin: "rbitcoin.space"
        case .rbitcoinOnion: "rbitcoin.space (Tor)"
        case .custom: "Custom"
        }
    }

    func service(custom: String) throws -> URL? {
        switch self {
        case .off, .electrum: return nil
        case .mempool: return try ServiceHost.base(ServiceHost.mempool)
        case .mempoolOnion: return try ServiceHost.base(ServiceHost.mempoolOnion)
        case .rbitcoin: return try ServiceHost.base(ServiceHost.rbitcoin)
        case .rbitcoinOnion: return try ServiceHost.base(ServiceHost.rbitcoinOnion)
        case .custom: return try ServiceHost.base(custom)
        }
    }
}

enum ExplorerProvider: String, Codable, CaseIterable {
    case bitcoinOff = "MEMPOOL_DISABLED", bitcoin = "MEMPOOL_SPACE", bitcoinTor = "MEMPOOL_ONION"
    case bitcoinCustom = "MEMPOOL_CUSTOM"
    case liquidOff = "LIQUID_EXPLORER_DISABLED", liquid = "LIQUID_EXPLORER_LIQUID_NETWORK"
    case liquidTor = "LIQUID_EXPLORER_LIQUID_NETWORK_ONION", blockstream = "LIQUID_EXPLORER_BLOCKSTREAM"
    case liquidCustom = "LIQUID_EXPLORER_CUSTOM"
    case arkOff = "ARK_EXPLORER_DISABLED", ark = "ARK_EXPLORER_RBITCOIN"
    case arkTor = "ARK_EXPLORER_RBITCOIN_ONION", arkCustom = "ARK_EXPLORER_CUSTOM"

    var rail: PaymentRail {
        switch self {
        case .ark, .arkTor, .arkOff, .arkCustom: .ark
        case .liquid, .liquidTor, .liquidOff, .blockstream, .liquidCustom: .liquid
        default: .bitcoin
        }
    }

    var custom: Bool { [.bitcoinCustom, .liquidCustom, .arkCustom].contains(self) }
    var title: String {
        switch self {
        case .bitcoinOff, .liquidOff, .arkOff: "Disabled"
        case .bitcoin: "mempool.space"
        case .bitcoinTor: "mempool.space (Tor)"
        case .liquid: "liquid.network"
        case .liquidTor: "liquid.network (Tor)"
        case .blockstream: "Blockstream"
        case .ark: "rbitcoin.space"
        case .arkTor: "rbitcoin.space (Tor)"
        default: "Custom"
        }
    }

    func link(_ reference: String, custom: String, address: Bool = false) -> URL? {
        let host: String
        switch self {
        case .bitcoinOff, .liquidOff, .arkOff: return nil
        case .bitcoin: host = ServiceHost.mempool
        case .bitcoinTor: host = ServiceHost.mempoolOnion
        case .liquid: host = ServiceHost.liquid
        case .liquidTor: host = ServiceHost.liquidOnion
        case .blockstream: host = ServiceHost.blockstream
        case .ark: host = ServiceHost.rbitcoin
        case .arkTor: host = ServiceHost.rbitcoinOnion
        default: host = custom
        }
        guard let base = try? ServiceHost.base(host) else { return nil }
        if rail == .ark {
            let parts = reference.split(separator: ":", omittingEmptySubsequences: false)
            guard !address, parts.count == 2, Data(hex: String(parts[0]))?.count == 32,
                  String(parts[1]).isASCIIDigits, let vout = UInt32(parts[1]) else { return nil }
            return base.appending(path: "ark/bark/vtxo/\(parts[0].lowercased()):\(vout)")
        }
        if address {
            guard (14...160).contains(reference.count), reference.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
            else { return nil }
            return base.appending(path: "address/\(reference)")
        }
        guard Data(hex: reference)?.count == 32 else { return nil }
        return base.appending(path: "tx/\(reference.lowercased())")
    }
}

extension Preferences {
    var selectedFees: FeeProvider {
        get { feeProvider ?? (feeURL.isEmpty ? .off : .custom) }
        set { feeProvider = newValue }
    }
    var selectedExplorer: ExplorerProvider {
        get { bitcoinProvider ?? (explorer.isEmpty ? .bitcoinOff : .bitcoinCustom) }
        set { bitcoinProvider = newValue }
    }
    var selectedLiquidExplorer: ExplorerProvider {
        get { liquidProvider ?? (liquidExplorer.isEmpty ? .liquidOff : .liquidCustom) }
        set { liquidProvider = newValue }
    }
    var selectedArkExplorer: ExplorerProvider {
        get { arkProvider ?? .ark }
        set { arkProvider = newValue }
    }
    var customArkExplorer: String {
        get { arkExplorer ?? "" }
        set { arkExplorer = newValue }
    }

    func link(_ reference: String, rail: PaymentRail, address: Bool) -> URL? {
        switch rail {
        case .bitcoin: selectedExplorer.link(reference, custom: explorer, address: address)
        case .liquid: selectedLiquidExplorer.link(reference, custom: liquidExplorer, address: address)
        case .ark: selectedArkExplorer.link(reference, custom: customArkExplorer, address: address)
        default: nil
        }
    }
}
