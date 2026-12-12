import Foundation

/// Shared encoding for Lightning invoices, LNURL, and BIP 352 addresses. BDK validates
/// standard Bitcoin addresses separately, including their witness program constraints.
enum Bech32 {
    enum Checksum: UInt32 { case original = 1, modified = 0x2bc830a3 }

    private static let alphabet = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l".utf8)
    private static let digits = Dictionary(uniqueKeysWithValues: alphabet.enumerated().map { ($1, UInt8($0)) })
    private static let generators: [UInt32] = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3]

    static func decode(_ text: String, checksum: Checksum) throws -> (prefix: String, words: [UInt8]) {
        guard (8...65_536).contains(text.utf8.count), text.utf8.allSatisfy({ (33...126).contains($0) }),
              text.lowercased() == text || text.uppercased() == text else { throw WalletError.invalidRequest }
        let value = text.lowercased()
        guard let separator = value.lastIndex(of: "1"), separator != value.startIndex else { throw WalletError.invalidRequest }
        let prefix = String(value[..<separator])
        let payload = value[value.index(after: separator)...]
        let words = payload.utf8.compactMap { digits[$0] }
        guard words.count == payload.utf8.count, words.count >= 6, polymod(prefix, words) == checksum.rawValue else {
            throw WalletError.invalidRequest
        }
        return (prefix, Array(words.dropLast(6)))
    }

    /// BIP 77 fragments omit the Bech32 checksum. Do not use this for addresses.
    static func uncheckedPayload(_ text: String, prefix: String) throws -> Data {
        guard text.lowercased() == text || text.uppercased() == text,
              text.lowercased().hasPrefix(prefix + "1") else { throw WalletError.invalidRequest }
        let characters = text.lowercased().utf8.dropFirst(prefix.utf8.count + 1)
        let payload = characters.compactMap { digits[$0] }
        guard !payload.isEmpty, payload.count == characters.count else { throw WalletError.invalidRequest }
        return try bytes(payload)
    }

    static func encode(_ prefix: String, words: [UInt8], checksum: Checksum) throws -> String {
        guard prefix == prefix.lowercased(), !prefix.isEmpty, prefix.utf8.allSatisfy({ (33...126).contains($0) }),
              words.allSatisfy({ $0 < 32 }) else { throw WalletError.invalidRequest }
        let check = polymod(prefix, words + Array(repeating: 0, count: 6)) ^ checksum.rawValue
        let tail = (0..<6).map { UInt8((check >> (5 * (5 - $0))) & 31) }
        return prefix + "1" + String(decoding: (words + tail).map { alphabet[Int($0)] }, as: UTF8.self)
    }

    static func bytes(_ words: [UInt8], pad: Bool = false) throws -> Data {
        try Data(convert(words, from: 5, to: 8, pad: pad))
    }

    static func words(_ bytes: Data) throws -> [UInt8] {
        try convert(Array(bytes), from: 8, to: 5, pad: true)
    }

    private static func polymod(_ prefix: String, _ words: [UInt8]) -> UInt32 {
        var check: UInt32 = 1
        let expanded = prefix.utf8.map { $0 >> 5 } + [0] + prefix.utf8.map { $0 & 31 }
        for word in expanded + words {
            let top = check >> 25
            check = ((check & 0x1ffffff) << 5) ^ UInt32(word)
            for i in generators.indices where top & (1 << i) != 0 { check ^= generators[i] }
        }
        return check
    }

    private static func convert(_ values: [UInt8], from: Int, to: Int, pad: Bool) throws -> [UInt8] {
        var result = [UInt8]()
        var accumulator: UInt32 = 0
        var bits = 0
        let mask: UInt32 = (1 << to) - 1
        for value in values {
            guard UInt32(value) < (1 << from) else { throw WalletError.invalidRequest }
            accumulator = (accumulator << from) | UInt32(value)
            bits += from
            while bits >= to {
                bits -= to
                result.append(UInt8((accumulator >> bits) & mask))
            }
        }
        let rest = (accumulator << (to - bits)) & mask
        if pad && bits != 0 { result.append(UInt8(rest)) }
        else if !pad && (bits >= from || rest != 0) { throw WalletError.invalidRequest }
        return result
    }
}
