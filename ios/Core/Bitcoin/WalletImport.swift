import BitcoinDevKit
import Foundation

/// Shared by the file picker, QR scanner and manual import. Classification is
/// local and never submits the scanned text to a third party.
enum WalletImport {
    case words(String, SeedFormat)
    case account(String, AddressType, fingerprint: String, path: String)
    case descriptor(String)
    case liquid(String)
    case address(String)
    case wif(String)

    static func decode(_ data: Data, preferred: AddressType, electrum: Bool = false,
                       compactSeed: Bool = false) throws -> Self {
        guard !data.isEmpty, data.count <= 512_000 else { throw WalletError.invalidFile }
        if compactSeed, [16, 32].contains(data.count), data.contains(where: { !(32...126).contains($0) }) {
            return .words(try Mnemonic.fromEntropy(entropy: data).description, .bip39)
        }
        guard let raw = String(data: data, encoding: .utf8) else { throw WalletError.invalidFile }
        let text = raw.trimmed
        if text.hasPrefix("{") { return try json(text, preferred: preferred) }
        if text.hasPrefix("ct(") { return .liquid(text) }
        if text.contains("multi(") || text.contains("multi_a(") || text.hasPrefix("BSMS 1.0") ||
            text.localizedCaseInsensitiveContains("Policy:") {
            _ = try MultisigImport.parse(text)
            return .descriptor(text)
        }
        if text.contains("(") {
            _ = try DescriptorPair.imported(text)
            return .descriptor(text)
        }
        if text.hasPrefix("[") || WalletSource.isPrivateAccount(text) || (try? Base58Check.xpub(text)) != nil {
            return try ImportedAccount(text, preferred: preferred, inferType: true).decoded
        }
        if (try? Base58Check.wif(text)) != nil { return .wif(text) }
        if (try? Address(address: text, network: .bitcoin)) != nil { return .address(text) }
        if text.isASCIIDigits { return .words(try SeedPhrase.fromQR(text), .bip39) }
        guard text.utf8.count <= 1024 else { throw WalletError.invalidFile }
        if !electrum, let words = try? SeedPhrase.canonical(text, format: .bip39) {
            return .words(words, .bip39)
        }
        if (electrum || text.split(whereSeparator: \.isWhitespace).count >= 12),
           let format = SeedPhrase.electrumFormat(text) {
            return .words(try SeedPhrase.canonical(text, format: format), format)
        }
        throw WalletError.invalidSeed
    }

    private static func json(_ text: String, preferred: AddressType) throws -> Self {
        guard let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw WalletError.invalidFile
        }
        let fields: [AddressType: String] = [.legacy: "p2pkh", .nested: "p2sh_p2wpkh", .segwit: "p2wpkh", .taproot: "p2tr"]
        if fields.values.contains(where: { object[$0] != nil }) {
            // Coldcard stores several unrelated public accounts in one file.
            // Never substitute a different key if the requested script is missing.
            guard let field = fields[preferred], let key = object[field] as? String,
                  let fingerprint = object["xfp"] as? String, !fingerprint.trimmed.isEmpty else {
                throw WalletError.invalidKey
            }
            return try publicAccount(key, fingerprint: fingerprint, path: object[field + "_deriv"] as? String,
                                     preferred: preferred, exact: true)
        }
        if let key = object["ExtPubKey"] as? String, let fingerprint = object["MasterFingerprint"] as? String,
           !fingerprint.trimmed.isEmpty {
            return try publicAccount(key, fingerprint: fingerprint, path: object["AccountKeyPath"] as? String,
                                     preferred: preferred)
        }
        _ = try MultisigImport.parse(text)
        return .descriptor(text)
    }

    private static func publicAccount(_ key: String, fingerprint: String, path: String?,
                                      preferred: AddressType, exact: Bool = false) throws -> Self {
        // Public hardware-wallet JSON must never introduce signing material.
        guard !key.contains("["), !WalletSource.isPrivateAccount(key.trimmed) else { throw WalletError.invalidKey }
        return try ImportedAccount(key, preferred: preferred, fingerprint: fingerprint,
                                   path: path, inferType: !exact).decoded
    }
}
