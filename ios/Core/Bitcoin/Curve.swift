import Foundation
import libsecp256k1

/// Checked bindings for the operations shared by BIP 322, BIP 352 and Nostr.
/// Each context is randomized once, then used without mutation.
final class Curve {
    let context: OpaquePointer

    init() throws {
        let seed = try Cryptography.random(32)
        guard let pointer = secp256k1_context_create(UInt32(SECP256K1_CONTEXT_NONE)) else { throw WalletError.signing }
        guard secp256k1_context_randomize(pointer, Array(seed)) == 1 else {
            secp256k1_context_destroy(pointer)
            throw WalletError.signing
        }
        context = pointer
    }

    deinit { secp256k1_context_destroy(context) }

    func point(_ key: Data) throws -> secp256k1_pubkey {
        guard key.count == 33 || key.count == 65 else { throw WalletError.invalidKey }
        var parsed = secp256k1_pubkey()
        guard secp256k1_ec_pubkey_parse(context, &parsed, Array(key), key.count) == 1 else { throw WalletError.invalidKey }
        return parsed
    }

    func serialize(_ point: secp256k1_pubkey, compressed: Bool = true) throws -> Data {
        var key = point
        var length = compressed ? 33 : 65
        var output = [UInt8](repeating: 0, count: length)
        let flag = compressed ? SECP256K1_EC_COMPRESSED : SECP256K1_EC_UNCOMPRESSED
        guard secp256k1_ec_pubkey_serialize(context, &output, &length, &key, UInt32(flag)) == 1 else {
            throw WalletError.invalidKey
        }
        return Data(output)
    }

    func publicKey(_ secret: Data, compressed: Bool = true) throws -> Data {
        guard secret.count == 32 else { throw WalletError.invalidKey }
        var key = secp256k1_pubkey()
        guard secp256k1_ec_pubkey_create(context, &key, Array(secret)) == 1 else { throw WalletError.invalidKey }
        return try serialize(key, compressed: compressed)
    }

    func evenSecret(_ secret: Data) throws -> Data {
        guard try publicKey(secret).first == 3 else { return secret }
        var key = Array(secret)
        guard secp256k1_ec_seckey_negate(context, &key) == 1 else { throw WalletError.invalidKey }
        return Data(key)
    }

    func add(_ tweak: Data, to secret: Data) throws -> Data {
        var result = Array(secret)
        guard result.count == 32, tweak.count == 32,
              secp256k1_ec_seckey_tweak_add(context, &result, Array(tweak)) == 1 else { throw WalletError.invalidKey }
        return Data(result)
    }

    func taprootSecret(_ secret: Data) throws -> Data {
        let internalKey = try publicKey(secret).dropFirst()
        let tweak = BitcoinEncoding.tagged("TapTweak", Data(internalKey))
        return try add(tweak, to: evenSecret(secret))
    }

    func addPublicTweak(_ tweak: Data, to publicKey: Data) throws -> Data {
        var key = try point(publicKey)
        guard tweak.count == 32, secp256k1_ec_pubkey_tweak_add(context, &key, Array(tweak)) == 1 else {
            throw WalletError.invalidKey
        }
        return try serialize(key)
    }

    /// Combine all points at once. A partial sum can be the point at infinity
    /// even when the final sum is a valid key.
    func combine(_ keys: [Data]) throws -> Data {
        guard !keys.isEmpty else { throw WalletError.invalidKey }
        let points = try keys.map(point)
        return try points.withUnsafeBufferPointer { buffer in
            guard let start = buffer.baseAddress else { throw WalletError.invalidKey }
            var references: [UnsafePointer<secp256k1_pubkey>?] = buffer.indices.map { start.advanced(by: $0) }
            var result = secp256k1_pubkey()
            guard secp256k1_ec_pubkey_combine(context, &result, &references, points.count) == 1 else {
                throw WalletError.invalidKey
            }
            return try serialize(result)
        }
    }

    func multipliedSecret(_ secret: Data, by factor: Data) throws -> Data {
        var key = Array(secret)
        guard key.count == 32, factor.count == 32,
              secp256k1_ec_seckey_tweak_mul(context, &key, Array(factor)) == 1 else {
            throw WalletError.invalidKey
        }
        return Data(key)
    }

    func sumSecrets(_ keys: [Data]) throws -> Data {
        var sum: Data?
        for key in keys {
            guard key.count == 32, secp256k1_ec_seckey_verify(context, Array(key)) == 1 else {
                throw WalletError.invalidKey
            }
            // With two valid scalars, an invalid sum can only mean zero modulo n.
            if let prior = sum { sum = try? add(key, to: prior) }
            else { sum = key }
        }
        guard let sum else { throw WalletError.invalidKey }
        return sum
    }

    func signECDSA(_ digest: Data, secret: Data) throws -> Data {
        var signature = secp256k1_ecdsa_signature()
        guard digest.count == 32, secret.count == 32,
              secp256k1_ecdsa_sign(context, &signature, Array(digest), Array(secret), nil, nil) == 1 else {
            throw WalletError.signing
        }
        return try der(signature)
    }

    private func der(_ signature: secp256k1_ecdsa_signature) throws -> Data {
        var sig = signature
        var count = 72
        var result = [UInt8](repeating: 0, count: count)
        guard secp256k1_ecdsa_signature_serialize_der(context, &result, &count, &sig) == 1 else { throw WalletError.signing }
        return Data(result.prefix(count))
    }

    func verifyECDSA(_ signature: Data, digest: Data, key: Data) throws -> Bool {
        var publicKey = try point(key)
        var parsed = secp256k1_ecdsa_signature()
        guard digest.count == 32, (8...72).contains(signature.count),
              secp256k1_ecdsa_signature_parse_der(context, &parsed, Array(signature), signature.count) == 1,
              try der(parsed) == signature else { return false }
        return secp256k1_ecdsa_verify(context, &parsed, Array(digest), &publicKey) == 1
    }

    func verifyCompact(_ signature: Data, digest: Data, key: Data) throws -> Bool {
        var parsed = secp256k1_ecdsa_signature()
        var publicKey = try point(key)
        guard digest.count == 32, signature.count == 64,
              secp256k1_ecdsa_signature_parse_compact(context, &parsed, Array(signature)) == 1 else { return false }
        return secp256k1_ecdsa_verify(context, &parsed, Array(digest), &publicKey) == 1
    }

    func multiply(_ key: Data, by scalar: Data) throws -> Data {
        var point = try self.point(key)
        guard scalar.count == 32,
              secp256k1_ec_pubkey_tweak_mul(context, &point, Array(scalar)) == 1 else { throw WalletError.invalidKey }
        return try serialize(point)
    }

    func recover(_ signature: Data, recID: Int32, digest: Data, compressed: Bool = true) throws -> Data {
        var publicKey = secp256k1_pubkey()
        var parsed = secp256k1_ecdsa_recoverable_signature()
        guard (0...3).contains(recID), signature.count == 64, digest.count == 32,
              secp256k1_ecdsa_recoverable_signature_parse_compact(context, &parsed, Array(signature), recID) == 1,
              secp256k1_ecdsa_recover(context, &publicKey, &parsed, Array(digest)) == 1 else { throw WalletError.invalidKey }
        return try serialize(publicKey, compressed: compressed)
    }

    func signSchnorr(_ digest: Data, secret: Data) throws -> Data {
        var pair = secp256k1_keypair()
        var result = [UInt8](repeating: 0, count: 64)
        let entropy = try Cryptography.random(32)
        guard digest.count == 32, secret.count == 32,
              secp256k1_keypair_create(context, &pair, Array(secret)) == 1,
              secp256k1_schnorrsig_sign32(context, &result, Array(digest), &pair, Array(entropy)) == 1 else {
            throw WalletError.signing
        }
        return Data(result)
    }

    func verifySchnorr(_ signature: Data, digest: Data, xOnly: Data) -> Bool {
        var key = secp256k1_xonly_pubkey()
        guard xOnly.count == 32, signature.count == 64, digest.count == 32,
              secp256k1_xonly_pubkey_parse(context, &key, Array(xOnly)) == 1 else { return false }
        return secp256k1_schnorrsig_verify(context, Array(signature), Array(digest), digest.count, &key) == 1
    }
}
