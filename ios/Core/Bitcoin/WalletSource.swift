import BitcoinDevKit
import Foundation

enum AddressType: String, Codable, CaseIterable {
    case legacy = "LEGACY"
    case nested = "NESTED_SEGWIT"
    case segwit = "SEGWIT"
    case taproot = "TAPROOT"

    var title: String {
        switch self {
        case .legacy: "Legacy"
        case .nested: "Nested SegWit"
        case .segwit: "SegWit"
        case .taproot: "Taproot"
        }
    }

    var purpose: Int {
        switch self {
        case .legacy: 44
        case .nested: 49
        case .segwit: 84
        case .taproot: 86
        }
    }

    var path: String { "m/\(purpose)'/0'/0'" }

    func descriptor(_ key: String) -> String {
        switch self {
        case .legacy: "pkh(\(key))"
        case .nested: "sh(wpkh(\(key)))"
        case .segwit: "wpkh(\(key))"
        case .taproot: "tr(\(key))"
        }
    }
}

struct RecoveryPhrase: Codable, Equatable {
    let words: String
    let passphrase: String
    let format: SeedFormat

    init(_ phrase: String, passphrase: String = "", format: SeedFormat = .bip39) throws {
        self.words = try SeedPhrase.canonical(phrase, format: format)
        self.passphrase = passphrase
        self.format = format
    }

    func seed() throws -> Data {
        try SeedPhrase.seed(words, passphrase: passphrase, format: format)
    }

    func account(path: String) throws -> AccountKey {
        let root = try SeedPhrase.root(seed: seed())
        let normalized = try AccountKey.canonicalPath(path)
        let derived = normalized == "m" ? root : try root.derive(path: DerivationPath(path: normalized))
        let fingerprint = root.asPublic().masterFingerprint()
        let xprv = String(derived.description.split(separator: "]").last ?? "")
        let xpub = String(derived.asPublic().description.split(separator: "]").last ?? "")
        guard xprv.hasPrefix("xprv"), xpub.hasPrefix("xpub") else { throw WalletError.invalidKey }
        return AccountKey(fingerprint: fingerprint, path: normalized, xpub: xpub, xprv: xprv)
    }
}

struct AccountKey {
    let fingerprint: String
    let path: String
    let xpub: String
    var xprv: String?

    var origin: String { fingerprint.isEmpty ? "" : "[\(fingerprint)\(path.dropFirst())]" }

    /// BIP32 origins and already-normalized account paths are literal. A
    /// terminal non-hardened 0 or 1 may be a real part of an account path.
    static func canonicalPath(_ path: String) throws -> String {
        var value = path.trimmed.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "h", with: "'")
        if value.hasSuffix("/") { value.removeLast() }
        if value == "m" { return "m" }
        var segments = value.components(separatedBy: "/")
        if segments.first == "m" { segments.removeFirst() }
        guard !segments.isEmpty, segments.count <= 16 else { throw WalletError.invalidKey }
        for item in segments {
            let digits = item.hasSuffix("'") ? String(item.dropLast()) : item
            guard digits.isASCIIDigits, let number = UInt32(digits), number < 0x80000000 else {
                throw WalletError.invalidKey
            }
        }
        return (["m"] + segments).joined(separator: "/")
    }

    /// Android accepts either an account or a receive/change branch in
    /// the seed import field. Strip at most one suffix, only at that boundary.
    static func normalize(_ input: String) throws -> String {
        let value = try canonicalPath(input)
        return isBranch(value) ? String(value.dropLast(2)) : value
    }

    static func androidPath(for account: String) -> String {
        isBranch(account) ? account + "/0" : account
    }

    private static func isBranch(_ path: String) -> Bool {
        path.hasSuffix("/0") || path.hasSuffix("/1")
    }

    /// An encoded account key identifies its own depth. Do not remove a
    /// child from a complete hardware-wallet origin with the same depth.
    static func originPath(_ path: String, key: String) throws -> String {
        let value = try canonicalPath(path)
        let data = try Base58Check.decode(key)
        guard data.count == 78 else { throw WalletError.invalidKey }
        let depth = Int(data[4])
        if value.split(separator: "/").count == depth + 2 && isBranch(value) {
            return String(value.dropLast(2))
        }
        return value
    }

    static func watch(_ text: String, fingerprint: String, path: String) throws -> Self {
        let key = try Base58Check.xpub(text)
        guard fingerprint.isEmpty || Data(hex: fingerprint)?.count == 4 else { throw WalletError.invalidKey }
        _ = try DescriptorPublicKey.fromString(publicKey: key)
        return Self(fingerprint: fingerprint.lowercased(), path: try originPath(path, key: key), xpub: key)
    }
}

/// Keep the original recovery material for export. Rebuild signing descriptors only while unlocked.
enum WalletSource: Equatable, Codable {
    case mnemonic(RecoveryPhrase, AddressType, path: String)
    case extendedKey(String, AddressType, fingerprint: String, path: String)
    case wif(String, AddressType)
    case descriptors(external: String, change: String?, signingPair: String?)
    case address(String)
    case liquid(String)
    case lightning

    var recovery: RecoveryPhrase? {
        if case .mnemonic(let recovery, _, _) = self { return recovery }
        return nil
    }

    var canSign: Bool {
        switch self {
        case .mnemonic, .wif: true
        case .descriptors(_, _, let signingPair): signingPair != nil
        case .extendedKey(let key, _, _, _): Self.isPrivateAccount(key)
        default: false
        }
    }

    static func isPrivateAccount(_ key: String) -> Bool {
        ["xprv", "yprv", "zprv"].contains(where: key.hasPrefix)
    }

    var isBitcoin: Bool {
        switch self {
        case .liquid, .lightning: false
        default: true
        }
    }

    static func fromWords(_ phrase: RecoveryPhrase, type: AddressType, customPath: String = "") throws -> Self {
        let script: AddressType
        let path: String
        switch phrase.format {
        case .bip39: (script, path) = (type, type.path)
        case .electrumLegacy: (script, path) = (.legacy, "m")
        case .electrumSegwit: (script, path) = (.segwit, "m/0'")
        }
        if customPath.trimmed.isEmpty { return .mnemonic(phrase, script, path: path) }
        let custom = try AccountKey.normalize(customPath)
        return .mnemonic(phrase, custom == path ? script : type, path: custom)
    }

    func descriptors() throws -> DescriptorPair {
        switch self {
        case let .mnemonic(phrase, type, path):
            return try DescriptorPair(account: phrase.account(path: path), type: type)
        case let .extendedKey(text, type, fingerprint, path):
            if Self.isPrivateAccount(text) {
                let payload = try Base58Check.decode(text)
                guard payload.count == 78, payload[45] == 0,
                      ["0488ade4", "049d7878", "04b2430c"].contains(payload.prefix(4).hex) else {
                    throw WalletError.invalidKey
                }
                let xprv = Base58Check.encode(Data([0x04, 0x88, 0xad, 0xe4]) + payload.dropFirst(4))
                let secret = try DescriptorSecretKey.fromString(privateKey: xprv)
                var account = try AccountKey.watch(secret.asPublic().description, fingerprint: fingerprint, path: path)
                account.xprv = xprv
                return try DescriptorPair(account: account, type: type)
            }
            return try DescriptorPair(account: AccountKey.watch(text, fingerprint: fingerprint, path: path), type: type)
        case let .wif(text, type):
            let decoded = try Base58Check.wif(text)
            guard decoded.compressed || type == .legacy else { throw WalletError.invalidKey }
            return try DescriptorPair(external: type.descriptor(text), change: nil)
        case let .descriptors(external, change, signingPair):
            let pair = try DescriptorPair(external: external, change: change)
            guard let signingPair else { return pair }
            let lines = signingPair.split(whereSeparator: \.isNewline).map(String.init)
            guard lines.count == 2, signingPair.contains("xprv") else { throw WalletError.invalidPolicy }
            let signed = try DescriptorPair(external: lines[0], change: lines[1])
            guard signed.external.description == pair.external.description,
                  signed.change?.description == pair.change?.description else { throw WalletError.invalidPolicy }
            return signed
        default: throw WalletError.unavailable
        }
    }
}

struct DescriptorPair {
    let external: Descriptor
    let change: Descriptor?

    init(account: AccountKey, type: AddressType) throws {
        // Android includes the derivation path even if the signer has not
        // provided its master fingerprint. Use its explicit placeholder.
        let origin = account.origin.nonempty ?? "[00000000\(account.path.dropFirst())]"
        let key = origin + (account.xprv ?? account.xpub)
        try self.init(external: type.descriptor("\(key)/0/*"), change: type.descriptor("\(key)/1/*"))
    }

    init(external: String, change: String?) throws {
        let receiving = try Descriptor(descriptor: external, networkKind: .main)
        if receiving.isMultipath() {
            let branches = try receiving.toSingleDescriptors()
            guard branches.count == 2, change == nil else { throw WalletError.invalidPolicy }
            self.external = branches[0]
            self.change = branches[1]
        } else {
            self.external = receiving
            self.change = try change.map { try Descriptor(descriptor: $0, networkKind: .main) }
        }
        if let change = self.change {
            let receivePolicy = self.external.description.prefix { $0 != "#" }
            // In a BIP 389 single-key descriptor the first branch receives.
            // Explicit <1;0> therefore has the opposite roles to <0;1>.
            let reversed = !receivePolicy.contains("multi") && receivePolicy.contains("/1/*")
            let expected = receivePolicy.replacingOccurrences(of: reversed ? "/1/*" : "/0/*",
                                                              with: reversed ? "/0/*" : "/1/*")
            guard expected != String(receivePolicy), expected == String(change.description.prefix { $0 != "#" }),
                  !change.isMultipath() else {
                throw WalletError.invalidPolicy
            }
        }
    }

    func makeWallet(_ persister: Persister, lookahead: UInt32 = 25, load: Bool = false) throws -> Wallet {
        if let change {
            if load {
                return try Wallet.load(descriptor: external, changeDescriptor: change, persister: persister, lookahead: lookahead)
            }
            return try Wallet(descriptor: external, changeDescriptor: change, network: .bitcoin, persister: persister, lookahead: lookahead)
        }
        if load {
            return try Wallet.loadSingle(descriptor: external, persister: persister, lookahead: lookahead)
        }
        return try Wallet.createSingle(descriptor: external, network: .bitcoin, persister: persister, lookahead: lookahead)
    }
}
