import BitcoinDevKit
import Foundation

/// BIP 322 single-signature proofs. The two virtual transactions never go to a network.
struct MessageProof {
    enum Variant: String { case simple = "BIP 322 · Simple", full = "BIP 322 · Full", legacy = "BIP 137" }

    private typealias Wire = BitcoinEncoding
    private let challenge: Data
    private let kind: ScriptKind
    private let message: Data
    private let prevout: Data
    private let zero = Data(repeating: 0, count: 4)
    private let amount = Data(repeating: 0, count: 8)
    private let output = Data(repeating: 0, count: 8) + Data([1, 0x6a])
    private let curve: Curve

    init(address: String, message: String) throws {
        guard message.utf8.count <= 1_048_576 else { throw WalletError.invalidRequest }
        challenge = try Address(address: address.trimmed, network: .bitcoin).scriptPubkey().toBytes()
        kind = ScriptKind(challenge)
        switch kind {
        case .p2pkh, .p2wpkh, .p2sh, .p2tr: break
        default: throw WalletError.unavailable
        }
        curve = try Curve()
        self.message = Data(message.utf8)
        let commitment = Data([0, 32]) + Wire.tagged("BIP0322-signed-message", self.message)
        var toSpend = zero + Data([1]) + Data(repeating: 0, count: 32)
        toSpend += Data(repeating: 0xff, count: 4) + Wire.sized(commitment) + zero
        toSpend += Data([1]) + amount + Wire.sized(challenge) + zero
        prevout = Wire.doubleSHA(toSpend) + zero
    }

    private func toSign(script: Data = Data(), witness: [Data] = []) -> Data {
        var bytes = zero
        if !witness.isEmpty { bytes += Data([0, 1]) }
        bytes += Data([1]) + prevout + Wire.sized(script) + zero
        bytes += Data([1]) + output
        if !witness.isEmpty { bytes += encodeWitness(witness) }
        return bytes + zero
    }

    private func encodeWitness(_ witness: [Data]) -> Data {
        witness.reduce(Wire.compact(UInt64(witness.count))) { $0 + Wire.sized($1) }
    }

    private func witnessStack(_ data: Data) throws -> [Data] {
        var reader = Wire.Reader(data)
        let count = try reader.compact()
        guard (1...2).contains(count) else { throw WalletError.invalidFile }
        let items = try (0..<count).map { _ in try reader.sized(maximum: 73) }
        guard reader.isEmpty else { throw WalletError.invalidFile }
        return items
    }

    /// Ask BDK to derive script bytes from the supplied public key, including HASH160 and P2SH wrapping.
    private func script(_ type: AddressType, _ key: Data) throws -> Data {
        let descriptor = try Descriptor(descriptor: type.descriptor(key.hex), networkKind: .main)
        return try descriptor.deriveAddress(index: 0, network: .bitcoin).scriptPubkey().toBytes()
    }

    private func digest(key: Data) throws -> Data {
        let all = Data([1, 0, 0, 0])
        switch kind {
        case .p2pkh:
            return Wire.doubleSHA(toSign(script: challenge) + all)
        case .p2sh, .p2wpkh:
            let code = try script(.legacy, key)
            var bytes = zero + Wire.doubleSHA(prevout) + Wire.doubleSHA(zero)
            bytes += prevout + Wire.sized(code) + amount + zero
            bytes += Wire.doubleSHA(output) + zero + all
            return Wire.doubleSHA(bytes)
        case .p2tr:
            // BIP 341 epoch, SIGHASH_DEFAULT, version, lock time, five hashes, spend type and input index.
            let hash = Cryptography.sha256
            var bytes = Data([0, 0]) + zero + zero
            bytes += hash(prevout) + hash(amount) + hash(Wire.sized(challenge))
            bytes += hash(zero) + hash(output) + Data([0]) + zero
            return Wire.tagged("TapSighash", bytes)
        default: throw WalletError.unavailable
        }
    }

    func sign(_ signingKey: SigningKey) throws -> String {
        let key = try curve.publicKey(signingKey.secret, compressed: signingKey.compressed)
        let digest = try digest(key: key)
        let proof: String
        if kind == .p2tr {
            let secret = try curve.taprootSecret(signingKey.secret)
            guard try curve.publicKey(secret).dropFirst() == challenge.dropFirst(2) else { throw WalletError.invalidAddress }
            let signature = try curve.signSchnorr(digest, secret: secret)
            proof = "smp" + encodeWitness([signature]).base64EncodedString()
        } else {
            guard try matches(key: key) else { throw WalletError.invalidAddress }
            let signature = try curve.signECDSA(digest, secret: signingKey.secret) + Data([1])
            let stack = [signature, key]
            switch kind {
            case .p2pkh:
                let pushes = Wire.sized(signature) + Wire.sized(key)
                proof = "ful" + toSign(script: pushes).base64EncodedString()
            case .p2sh:
                let redeem = try script(.segwit, key)
                proof = "ful" + toSign(script: Wire.sized(redeem), witness: stack).base64EncodedString()
            case .p2wpkh: proof = "smp" + encodeWitness(stack).base64EncodedString()
            default: throw WalletError.unavailable
            }
        }
        guard verify(proof) != nil else { throw WalletError.signing }
        return proof
    }

    func verify(_ proof: String) -> Variant? {
        let value = proof.trimmed
        guard value.utf8.count <= 4096 else { return nil }
        let full = value.hasPrefix("ful")
        let simple = value.hasPrefix("smp")
        let payload = full || simple ? String(value.dropFirst(3)) : value
        guard let bytes = Data(base64Encoded: payload), !bytes.isEmpty else { return nil }
        if full {
            return verifyFull(bytes) ? .full : nil
        }
        if let stack = try? witnessStack(bytes),
           (try? verify(scriptSig: Data(), witness: stack, full: false)) == true { return .simple }
        if !simple {
            if verifyFull(bytes) { return .full }
            if (try? legacy(bytes)) == true { return .legacy }
        }
        return nil
    }

    private func verifyFull(_ bytes: Data) -> Bool {
        guard let tx = try? Transaction(transactionBytes: bytes), tx.input().count == 1,
              let input = tx.input().first else { return false }
        let sig = input.scriptSig.toBytes()
        // Exact reconstruction also checks the prevout, version, sequence, outputs and lock time.
        return bytes == toSign(script: sig, witness: input.witness)
            && (try? verify(scriptSig: sig, witness: input.witness, full: true)) == true
    }

    private func matches(key: Data) throws -> Bool {
        switch kind {
        case .p2pkh: return try challenge == script(.legacy, key)
        case .p2sh: return try key.count == 33 && challenge == script(.nested, key)
        case .p2wpkh: return try key.count == 33 && challenge == script(.segwit, key)
        default: return false
        }
    }

    private func verify(scriptSig: Data, witness: [Data], full: Bool) throws -> Bool {
        if kind == .p2tr {
            guard scriptSig.isEmpty, witness.count == 1 else { return false }
            return try curve.verifySchnorr(witness[0], digest: digest(key: Data()), xOnly: Data(challenge.dropFirst(2)))
        }
        let key: Data
        let signature: Data
        if kind == .p2pkh {
            guard full, witness.isEmpty else { return false }
            var reader = Wire.Reader(scriptSig)
            signature = try reader.sized(maximum: 73)
            key = try reader.sized(maximum: 65)
            guard reader.isEmpty else { return false }
        } else {
            guard witness.count == 2, witness[1].count == 33 else { return false }
            key = witness[1]
            signature = witness[0]
            if kind == .p2sh && full {
                guard scriptSig == (try Wire.sized(script(.segwit, key))) else { return false }
            } else if !scriptSig.isEmpty { return false }
        }
        guard signature.last == 1, try matches(key: key) else { return false }
        return try curve.verifyECDSA(Data(signature.dropLast()), digest: digest(key: key), key: key)
    }

    private func legacy(_ bytes: Data) throws -> Bool {
        guard bytes.count == 65, let header = bytes.first, (27...42).contains(header) else { return false }
        let family = (header - 27) / 4
        guard (family < 2 && kind == .p2pkh) || (family == 2 && kind == .p2sh) ||
                (family == 3 && kind == .p2wpkh) else { return false }
        let prefix = Wire.sized(Data("Bitcoin Signed Message:\n".utf8))
        let hash = Wire.doubleSHA(prefix + Wire.sized(message))
        let key = try curve.recover(Data(bytes.dropFirst()), recID: Int32((header - 27) % 4),
                                    digest: hash, compressed: family != 0)
        return try matches(key: key)
    }
}
