import BitcoinDevKit
import Foundation

enum SeedFormat: String, Codable, CaseIterable {
    case bip39 = "BIP39"
    case electrumLegacy = "ELECTRUM_STANDARD"
    case electrumSegwit = "ELECTRUM_SEGWIT"
}

/// Keep all representations on the backup screen tied to a single generation.
struct GeneratedSeed {
    let recovery: RecoveryPhrase
    let fingerprint: String
    let qr: String

    init(count: Int, dice: String, passphrase: String) throws {
        let words = try SeedPhrase.generate(count: count, dice: dice)
        recovery = try RecoveryPhrase(words, passphrase: passphrase)
        fingerprint = try SeedPhrase.root(seed: recovery.seed()).asPublic().masterFingerprint().lowercased()
        qr = try SeedPhrase.seedQR(words)
    }
}

enum SeedPhrase {
    static let wordlist: [String] = {
        guard let url = Bundle.module.url(forResource: "bip39_english", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isWhitespace).map(String.init)
    }()
    private static let positions = Dictionary(uniqueKeysWithValues: wordlist.enumerated().map { ($1, $0) })

    static func generate(count: Int, dice: String = "") throws -> String {
        guard count == 12 || count == 24 else { throw WalletError.invalidSeed }
        let size = count == 12 ? 16 : 32
        let digits = dice.removingWhitespace
        let bytes: Data
        if digits.isEmpty {
            bytes = try Cryptography.random(size)
        } else {
            // Android hashes only the ASCII rolls, with no extra device randomness.
            guard digits.count >= (count == 12 ? 50 : 100),
                  digits.utf8.allSatisfy({ (49...54).contains($0) }) else { throw WalletError.invalidDice }
            bytes = Cryptography.sha256(Data(digits.utf8)).prefix(size)
        }
        return try Mnemonic.fromEntropy(entropy: bytes).description
    }

    static func expand(_ phrase: String) -> [String] {
        phrase.lowercased().split(whereSeparator: \.isWhitespace).map { token in
            let word = String(token)
            guard positions[word] == nil, word.count >= 4 else { return word }
            let matches = wordlist.filter { $0.hasPrefix(word) }
            return matches.count == 1 ? matches[0] : word
        }
    }

    /// The remaining 7 or 3 entropy bits determine the remaining checksum bits.
    static func checksumCandidates(_ phrase: String) throws -> [String] {
        let words = expand(phrase)
        let indices = words.compactMap { positions[$0] }
        guard wordlist.count == 2048, words.count == indices.count,
              [11, 23].contains(words.count) else { throw WalletError.invalidSeed }
        let checksumBits = (words.count + 1) / 3
        var entropy = Data(repeating: 0, count: checksumBits * 4)
        for (i, index) in indices.enumerated() {
            for j in 0..<11 where index & (1 << (10 - j)) != 0 {
                let position = i * 11 + j
                entropy[position / 8] |= 0x80 >> (position % 8)
            }
        }
        let last = entropy.count - 1
        let known = entropy[last]
        return (0..<(1 << (11 - checksumBits))).map { tail in
            entropy[last] = known | UInt8(tail)
            let checksum = Int(Cryptography.sha256(entropy)[0]) >> (8 - checksumBits)
            return wordlist[tail << checksumBits | checksum]
        }
    }

    static func choose(_ candidates: [String], dice: String) throws -> String {
        let digits = dice.removingWhitespace
        guard [8, 128].contains(candidates.count), digits.count >= 5,
              digits.utf8.allSatisfy({ (49...54).contains($0) }) else { throw WalletError.invalidDice }
        let value = Cryptography.sha256(Data(digits.utf8)).prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        return candidates[value % candidates.count]
    }

    static func seedQR(_ phrase: String) throws -> String {
        let words = try canonical(phrase, format: .bip39).split(separator: " ")
        let indices = words.compactMap { positions[String($0)] }
        guard words.count == indices.count else { throw WalletError.invalidSeed }
        return indices.map { String(format: "%04d", $0) }.joined()
    }

    static func fromQR(_ text: String) throws -> String {
        let digits = text.removingWhitespace
        guard [48, 60, 72, 84, 96].contains(digits.count), digits.isASCIIDigits else {
            throw WalletError.invalidSeed
        }
        let words = try stride(from: 0, to: digits.count, by: 4).map { i in
            guard let index = Int(digits.dropFirst(i).prefix(4)), wordlist.indices.contains(index)
            else { throw WalletError.invalidSeed }
            return wordlist[index]
        }
        return try canonical(words.joined(separator: " "), format: .bip39)
    }

    static func normalizedElectrum(_ text: String) -> String {
        let normalized = text.decomposedStringWithCompatibilityMapping.lowercased().unicodeScalars.filter {
            ![.nonspacingMark, .spacingMark, .enclosingMark].contains($0.properties.generalCategory)
        }
        func cjk(_ scalar: Unicode.Scalar?) -> Bool {
            guard let code = scalar?.value else { return false }
            switch code {
            case 0x3400...0x4dbf, 0x4e00...0x9fff, 0xf900...0xfaff, 0x3040...0x30ff,
                 0xac00...0xd7af, 0x1100...0x11ff, 0x20000...0x2ffff: return true
            default: return false
            }
        }
        return String(normalized).split(whereSeparator: \.isWhitespace).reduce(into: "") { result, part in
            if !result.isEmpty && !(cjk(result.unicodeScalars.last) && cjk(part.unicodeScalars.first)) {
                result.append(" ")
            }
            result.append(contentsOf: part)
        }
    }

    static func electrumFormat(_ phrase: String) -> SeedFormat? {
        let seed = normalizedElectrum(phrase)
        guard !seed.isEmpty else { return nil }
        let hash = Cryptography.hmac512(key: "Seed version", data: Data(seed.utf8)).hex
        if hash.hasPrefix("100") { return .electrumSegwit }
        if hash.hasPrefix("01") { return .electrumLegacy }
        return nil
    }

    static func canonical(_ phrase: String, format: SeedFormat) throws -> String {
        if format != .bip39 {
            guard electrumFormat(phrase) == format else { throw WalletError.invalidSeed }
            return normalizedElectrum(phrase)
        }
        let expanded = expand(phrase).joined(separator: " ")
        guard let mnemonic = try? Mnemonic.fromString(mnemonic: expanded) else { throw WalletError.invalidSeed }
        return mnemonic.description
    }

    static func seed(_ phrase: String, passphrase: String, format: SeedFormat) throws -> Data {
        let words = try canonical(phrase, format: format)
        let salt = format == .bip39
            ? "mnemonic" + passphrase.decomposedStringWithCompatibilityMapping
            : "electrum" + normalizedElectrum(passphrase)
        return try Cryptography.derive(words, salt: Data(salt.utf8), rounds: 2048, seed: true)
    }

    /// BDK accepts a master extended key, so Electrum and BIP39 share all child derivation code.
    static func root(seed: Data) throws -> DescriptorSecretKey {
        let material = Cryptography.hmac512(key: "Bitcoin seed", data: seed)
        var payload = Data([0x04, 0x88, 0xad, 0xe4]) + Data(repeating: 0, count: 9)
        payload.append(material.suffix(32))
        payload.append(0)
        payload.append(material.prefix(32))
        return try DescriptorSecretKey.fromString(privateKey: Base58Check.encode(payload))
    }
}
