import BitcoinDevKit
import Foundation

struct SigningKey {
    let secret: Data
    let compressed: Bool

    static func resolve(_ address: String, in record: WalletRecord) throws -> Self {
        let target = try Address(address: address.trimmed, network: .bitcoin)
        if case .wif(let text, _) = record.source {
            let wif = try Base58Check.wif(text)
            return Self(secret: wif.key, compressed: wif.compressed)
        }
        let engine = try BitcoinWallet(source: record.source, snapshot: record.snapshot, gap: record.gap)
        let script = target.scriptPubkey()
        if let position = engine.wallet.derivationOfSpk(spk: script) {
            return try derive(source: record.source, change: position.keychain == .internal, index: position.index)
        }
        for chain in [KeychainKind.external, .internal] {
            let revealed = engine.wallet.derivationIndex(keychain: chain) ?? 0
            let limit = max(record.gap, revealed, 250) + 25
            for index in 0...limit {
                if index % 20 == 0 { try Task.checkCancellation() }
                if engine.wallet.peekAddress(keychain: chain, index: index).address == target {
                    return try derive(source: record.source, change: chain == .internal, index: index)
                }
            }
        }
        throw WalletError.invalidAddress
    }

    static func derive(source: WalletSource, change: Bool, index: UInt32) throws -> Self {
        let account: String
        switch source {
        case .mnemonic(let recovery, _, let path):
            guard let xprv = try recovery.account(path: path).xprv else { throw WalletError.invalidKey }
            account = xprv
        case .extendedKey(let text, _, _, _) where source.canSign:
            let payload = try Base58Check.decode(text)
            guard payload.count == 78, payload[45] == 0 else { throw WalletError.invalidKey }
            account = Base58Check.encode(Data([0x04, 0x88, 0xad, 0xe4]) + payload.dropFirst(4))
        case .wif(let text, _):
            let wif = try Base58Check.wif(text)
            return Self(secret: wif.key, compressed: wif.compressed)
        default: throw WalletError.unavailable
        }
        guard index < 0x80000000 else { throw WalletError.invalidKey }
        let root = try DescriptorSecretKey.fromString(privateKey: account)
        let path = try DerivationPath(path: "m/\(change ? 1 : 0)/\(index)")
        return Self(secret: try root.derive(path: path).secretBytes(), compressed: true)
    }
}

extension WalletSource {
    var supportsMessages: Bool {
        switch self {
        case .mnemonic, .wif, .extendedKey: canSign
        default: false
        }
    }
}
