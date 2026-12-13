import Foundation

/// BIP 380 is also used for BSMS templates, which contain /** and cannot
/// be parsed as spendable descriptors by BDK.
enum DescriptorChecksum {
    private static let alphabet = Array(("0123456789()[],'/*abcdefgh@:$%{}IJKLMNOPQRSTUVWXYZ&+-.;<=>?!^_|~" +
        "ijklmnopqrstuvwxyzABCDEFGH\u{60}#\"\\ ").utf8)
    private static let encoded = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l".utf8)
    private static let generators: [UInt64] = [0xf5dee51989, 0xa9fdca3312, 0x1bab10e32d, 0x3706b1677a, 0x644d626ffd]

    static func checked(_ input: String) throws -> String {
        let body = String(input.prefix { $0 != "#" })
        guard !body.isEmpty else { throw WalletError.invalidPolicy }
        var state: UInt64 = 1
        func feed(_ bits: Int) {
            let top = state >> 35
            state = (state & 0x7ffffffff) << 5 ^ UInt64(bits)
            for (index, generator) in generators.enumerated() where top & (1 << index) != 0 {
                state ^= generator
            }
        }
        var group = 0
        var length = 0
        for byte in body.utf8 {
            guard let index = alphabet.firstIndex(of: byte) else { throw WalletError.invalidPolicy }
            feed(index & 31)
            group = group * 3 + (index >> 5)
            length += 1
            if length == 3 {
                feed(group)
                group = 0
                length = 0
            }
        }
        if length > 0 { feed(group) }
        for _ in 0..<8 { feed(0) }
        state ^= 1
        let checksum = (0..<8).reversed().map { encoded[Int(state >> (5 * $0) & 31)] }
        return body + "#" + String(decoding: checksum, as: UTF8.self)
    }
}

/// Public-only coordinator material. Each signer keeps its own origin path.
struct MultisigExport {
    let descriptor: String
    let multipath: String
    let bsms: String
    let receive: [String]
    let change: String
    let duplicateFingerprints: Bool
    let unusualPaths: Bool
    let script: MultisigScript
    private let caravanKeys: [[String: String]]?
    private let threshold: Int

    init(_ policy: MultisigImport) throws {
        let pair = try policy.source.descriptors()
        guard let internalBranch = pair.change else { throw WalletError.invalidPolicy }
        let external = pair.external.description
        let sorted = external.contains("sortedmulti(")
        descriptor = [external, internalBranch.description].joined(separator: "\n")
        let body = String(external.prefix { $0 != "#" })
        let privatePrefixes = ["]xprv", "]yprv", "]zprv", "]Yprv", "]Zprv", "]tprv", ",xprv", ",yprv", ",zprv", ",tprv"]
        guard body.components(separatedBy: "/0/*").count == policy.accounts.count + 1,
              !privatePrefixes.contains(where: body.contains),
              try policy.accounts.allSatisfy({ try !Base58Check.xpub($0.xpub).isEmpty }) else {
            throw WalletError.invalidPolicy
        }
        multipath = try DescriptorChecksum.checked(body.replacingOccurrences(of: "/0/*", with: "/<0;1>/*"))
        let template = try DescriptorChecksum.checked(body.replacingOccurrences(of: "/0/*", with: "/**"))
        receive = try (0..<3).map { try pair.external.deriveAddress(index: UInt32($0), network: .bitcoin).description }
        change = try internalBranch.deriveAddress(index: 0, network: .bitcoin).description
        bsms = ["BSMS 1.0", template, "/0/*,/1/*", receive[0]].joined(separator: "\n")
        duplicateFingerprints = Set(policy.accounts.map(\.fingerprint)).count != policy.accounts.count
        unusualPaths = policy.accounts.contains { !policy.script.matches(path: $0.path) }
        script = policy.script
        threshold = policy.threshold
        // Caravan can only represent sorted, non-Taproot multisig.
        if sorted && policy.script != .taproot {
            caravanKeys = policy.accounts.enumerated().map { index, account in
                ["name": "Cosigner \(index + 1)", "bip32Path": account.path, "xpub": account.xpub, "xfp": account.fingerprint]
            }
        } else { caravanKeys = nil }
    }

    var supportsCaravan: Bool { caravanKeys != nil }

    func caravan(name: String) throws -> Data {
        guard let caravanKeys else { throw WalletError.invalidPolicy }
        let object: [String: Any] = [
            "name": name.trimmed.nonempty ?? "Multisig",
            "addressType": script == .nested ? "P2SH_P2WSH" : script.rawValue,
            "network": "mainnet",
            "quorum": ["requiredSigners": threshold, "totalSigners": caravanKeys.count],
            "extendedPublicKeys": caravanKeys,
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}

private extension MultisigScript {
    func matches(path: String) -> Bool {
        let parts = path.split(separator: "/")
        switch self {
        case .taproot:
            return (parts.count == 4 && path.hasPrefix("m/87'/0'/")) ||
                (parts.count == 5 && path.hasPrefix("m/48'/0'/") && path.hasSuffix("/3'"))
        case .native: return path.hasSuffix("/2'")
        case .nested: return path.hasSuffix("/1'")
        case .legacy: return path.hasSuffix("/0'")
        }
    }
}
