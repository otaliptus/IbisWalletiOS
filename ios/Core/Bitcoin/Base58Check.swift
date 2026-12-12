import Foundation

/// Used for WIF, BIP32 and SLIP-132 version conversion. The wallet engine validates the keys.
enum Base58Check {
    private static let alphabet = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz".utf8)
    private static let values = Dictionary(uniqueKeysWithValues: alphabet.enumerated().map { ($1, UInt8($0)) })

    private static func checksum(_ payload: Data) -> Data {
        Cryptography.sha256(Cryptography.sha256(payload)).prefix(4)
    }

    private static func convert(_ bytes: [UInt8], from: Int, to: Int) -> [UInt8] {
        let zeros = bytes.prefix(while: { $0 == 0 }).count
        var digits = [UInt8]()
        for byte in bytes.dropFirst(zeros) {
            var carry = Int(byte)
            for i in digits.indices {
                carry += Int(digits[i]) * from
                digits[i] = UInt8(carry % to)
                carry /= to
            }
            while carry > 0 {
                digits.append(UInt8(carry % to))
                carry /= to
            }
        }
        return [UInt8](repeating: 0, count: zeros) + digits.reversed()
    }

    static func encode(_ payload: Data) -> String {
        let digits = convert(Array(payload + checksum(payload)), from: 256, to: 58)
        return String(decoding: digits.map { alphabet[Int($0)] }, as: UTF8.self)
    }

    static func decode(_ text: String) throws -> Data {
        guard (5...128).contains(text.utf8.count) else { throw WalletError.invalidKey }
        let digits = text.utf8.compactMap { values[$0] }
        guard digits.count == text.utf8.count else { throw WalletError.invalidKey }
        let bytes = Data(convert(digits, from: 58, to: 256))
        let payload = Data(bytes.dropLast(4))
        guard bytes.count > 4, checksum(payload) == bytes.suffix(4) else { throw WalletError.invalidKey }
        return payload
    }

    static func xpub(_ value: String) throws -> String {
        let payload = try decode(value)
        let versions = ["0488b21e", "049d7cb2", "04b24746", "0295b43f", "02aa7ed3"]
        guard payload.count == 78, versions.contains(payload.prefix(4).hex),
              [2, 3].contains(payload[45]) else { throw WalletError.invalidKey }
        return encode(Data([0x04, 0x88, 0xb2, 0x1e]) + payload.dropFirst(4))
    }

    static func wif(_ value: String) throws -> (key: Data, compressed: Bool) {
        let bytes = try decode(value)
        guard bytes.first == 0x80, bytes.count == 33 || (bytes.count == 34 && bytes.last == 1) else {
            throw WalletError.invalidKey
        }
        return (Data(bytes[1...32]), bytes.count == 34)
    }
}
