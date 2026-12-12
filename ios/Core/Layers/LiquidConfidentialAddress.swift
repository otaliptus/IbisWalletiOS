import Foundation

/// Encode the script and public blinding key returned by LWK for the
/// internal branch. Mainnet witness v0 uses Blech32, v1+ uses Blech32m.
/// https://github.com/ElementsProject/rust-elements/blob/master/src/blech32/mod.rs
enum LiquidConfidentialAddress {
    private static let generators: [UInt64] = [
        0x7d52fba40bd886, 0x5e8dbf1a03950c, 0x1c3a3c74072a18, 0x385d72fa0e5139, 0x7093e5a608865b
    ]
    private static let alphabet = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l".utf8)

    static func encode(script: Data, blindingKey: Data) throws -> String {
        guard blindingKey.count == 33, blindingKey.first == 2 || blindingKey.first == 3 else {
            throw WalletError.invalidKey
        }
        let bytes = Array(script)
        if bytes.count == 23, bytes.starts(with: [0xa9, 0x14]), bytes.last == 0x87 {
            return Base58Check.encode(Data([12, 39]) + blindingKey + Data(bytes[2..<22]))
        }
        if bytes.count == 25, bytes.starts(with: [0x76, 0xa9, 0x14]), bytes.suffix(2) == [0x88, 0xac] {
            return Base58Check.encode(Data([12, 57]) + blindingKey + Data(bytes[3..<23]))
        }
        guard (4...42).contains(bytes.count), bytes[1] == bytes.count - 2 else { throw WalletError.invalidAddress }
        let version: UInt8
        switch bytes[0] {
        case 0 where bytes[1] == 20 || bytes[1] == 32: version = 0
        case 0x51...0x60: version = bytes[0] - 0x50
        default: throw WalletError.invalidAddress
        }
        let words = try [version] + Bech32.words(blindingKey + Data(bytes.dropFirst(2)))
        let check = checksum(words, modified: version != 0)
        return "lq1" + String(decoding: (words + check).map { alphabet[Int($0)] }, as: UTF8.self)
    }

    private static func checksum(_ words: [UInt8], modified: Bool) -> [UInt8] {
        let prefix = "lq".utf8
        let expanded = prefix.map { $0 >> 5 } + [0] + prefix.map { $0 & 31 }
        var state: UInt64 = 1
        for word in expanded + words + Array(repeating: 0, count: 12) {
            let top = state >> 55
            state = (state & 0x7f_ffff_ffff_ffff) << 5 ^ UInt64(word)
            for bit in generators.indices where top & (1 << bit) != 0 { state ^= generators[bit] }
        }
        state ^= modified ? 0x455_972a_3350_f7a1 : 1
        return (0..<12).map { UInt8((state >> (5 * (11 - $0))) & 31) }
    }
}
