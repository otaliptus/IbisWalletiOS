import CryptoKit
import Foundation
import libcrypto

/// NIP-44 v2 for Nostr Wallet Connect. The transport also verifies the outer
/// NIP-01 signature and request tags before attempting decryption.
struct NIP44 {
    private let conversation: SymmetricKey
    private static let maximum = 2 * 1024 * 1024

    init(secret: Data, peer: Data) throws {
        guard peer.count == 32 else { throw WalletError.invalidKey }
        let shared = try Curve().multiply(Data([2]) + peer, by: secret).dropFirst()
        let key = HKDF<SHA256>.extract(inputKeyMaterial: SymmetricKey(data: shared), salt: Data("nip44-v2".utf8))
        conversation = SymmetricKey(data: key)
    }

    private func keys(_ nonce: Data) throws -> (cipher: Data, iv: Data, mac: SymmetricKey) {
        guard nonce.count == 32 else { throw WalletError.invalidRequest }
        let key = HKDF<SHA256>.expand(pseudoRandomKey: conversation, info: nonce, outputByteCount: 76)
        let material = key.withUnsafeBytes { Data($0) }
        return (Data(material[0..<32]), Data(repeating: 0, count: 4) + material[32..<44],
                SymmetricKey(data: material[44..<76]))
    }

    func encrypt(_ plaintext: Data) throws -> String {
        try encrypt(plaintext, nonce: Cryptography.random(32))
    }

    func encrypt(_ plaintext: Data, nonce: Data) throws -> String {
        let length = plaintext.count
        guard (1...Self.maximum).contains(length), String(data: plaintext, encoding: .utf8) != nil else {
            throw WalletError.invalidRequest
        }
        let keys = try keys(nonce)
        let prefix = length < 65536 ? BitcoinEncoding.little(UInt16(length).byteSwapped)
            : Data([0, 0]) + BitcoinEncoding.little(UInt32(length).byteSwapped)
        let padding = Data(repeating: 0, count: Self.paddedLength(length) - length)
        let encrypted = try Self.chacha20(prefix + plaintext + padding, key: keys.cipher, iv: keys.iv)
        let mac = HMAC<SHA256>.authenticationCode(for: nonce + encrypted, using: keys.mac)
        return (Data([2]) + nonce + encrypted + mac).base64EncodedString()
    }

    func decrypt(_ payload: String) throws -> Data {
        guard (132...Self.maximum * 2).contains(payload.utf8.count),
              let data = Data(base64Encoded: payload), data.count >= 99, data.first == 2 else {
            throw WalletError.invalidRequest
        }
        let keys = try keys(Data(data[1..<33]))
        let authenticated = data.dropFirst().dropLast(32)
        guard HMAC<SHA256>.isValidAuthenticationCode(data.suffix(32), authenticating: authenticated, using: keys.mac) else {
            throw WalletError.invalidRequest
        }
        let padded = try Self.chacha20(Data(authenticated.dropFirst(32)), key: keys.cipher, iv: keys.iv)
        let extended = padded[0] == 0 && padded[1] == 0
        let prefix = extended ? 6 : 2
        let count = padded[(extended ? 2 : 0)..<prefix].reduce(0) { ($0 << 8) | Int($1) }
        guard (1...Self.maximum).contains(count), (count >= 65536) == extended,
              padded.count == prefix + Self.paddedLength(count),
              padded.dropFirst(count + prefix).allSatisfy({ $0 == 0 }) else { throw WalletError.invalidRequest }
        let plaintext = Data(padded[prefix..<(count + prefix)])
        guard String(data: plaintext, encoding: .utf8) != nil else { throw WalletError.invalidRequest }
        return plaintext
    }

    private static func paddedLength(_ count: Int) -> Int {
        let power = 1 << (Int.bitWidth - (count - 1).leadingZeroBitCount)
        let chunk = max(32, power / 8)
        return chunk * ((count - 1) / chunk + 1)
    }

    // OpenSSL uses a 16-byte IV. Start at block zero, followed by the 12-byte
    // NIP-44 nonce. The payload bound prevents the low 32-bit counter overflowing.
    private static func chacha20(_ bytes: Data, key: Data, iv: Data) throws -> Data {
        guard let context = EVP_CIPHER_CTX_new() else { throw WalletError.unavailable }
        defer { EVP_CIPHER_CTX_free(context) }
        var result = [UInt8](repeating: 0, count: bytes.count + 16)
        var length: Int32 = 0
        var extra = [UInt8](repeating: 0, count: 16)
        var remaining: Int32 = 0
        guard EVP_EncryptInit_ex(context, EVP_chacha20(), nil, Array(key), Array(iv)) == 1,
              EVP_EncryptUpdate(context, &result, &length, Array(bytes), Int32(bytes.count)) == 1,
              EVP_EncryptFinal_ex(context, &extra, &remaining) == 1, remaining == 0, length == bytes.count else {
            throw WalletError.invalidRequest
        }
        return Data(result.prefix(bytes.count))
    }
}
