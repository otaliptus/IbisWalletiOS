import Foundation
import libsecp256k1
@testable import IbisKit

/// Generate a fresh invoice with a known test payment hash for settlement checks.
enum BoltFixture {
    static let preimage = Data(repeating: 0x31, count: 32)

    static func invoice(amount: String = "12u", metadata: Data? = nil) throws -> String {
        let prefix = "lnbc" + amount
        let now = Int(Date().timeIntervalSince1970)
        var words = (0..<7).reversed().map { UInt8((now >> (5 * $0)) & 31) }
        func field(_ type: UInt8, _ bytes: Data) throws {
            let payload = try Bech32.words(bytes)
            words += [type, UInt8(payload.count / 32), UInt8(payload.count % 32)] + payload
        }
        try field(1, Cryptography.sha256(preimage))
        try field(16, Data(repeating: 0x42, count: 32))
        if let metadata { try field(23, Cryptography.sha256(metadata)) }
        else { try field(13, Data("Coffee".utf8)) }
        let hash = try Cryptography.sha256(Data(prefix.utf8) + Bech32.bytes(words, pad: true))
        let curve = try Curve()
        let key = [UInt8](repeating: 1, count: 32)
        var signature = secp256k1_ecdsa_recoverable_signature()
        var bytes = [UInt8](repeating: 0, count: 64)
        var recovery: Int32 = 0
        guard secp256k1_ecdsa_sign_recoverable(curve.context, &signature, Array(hash), key, nil, nil) == 1,
              secp256k1_ecdsa_recoverable_signature_serialize_compact(curve.context, &bytes, &recovery, &signature) == 1 else {
            throw WalletError.signing
        }
        words += try Bech32.words(Data(bytes + [UInt8(recovery)]))
        return try Bech32.encode(prefix, words: words, checksum: .original)
    }
}
