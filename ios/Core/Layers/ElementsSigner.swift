import BitcoinDevKit
import Foundation

/// Sign ordinary Liquid P2WPKH inputs for passphrase accounts. LWK supplies the extracted
/// transaction, including commitments and resolved locktime, and validates the final PSET.
/// Issuance, peg-ins, non-default sighashes and unrelated derivation paths are refused.
enum ElementsSigner {
    private typealias Wire = BitcoinEncoding
    private static let magic = Data([0x70, 0x73, 0x65, 0x74, 0xff])

    private struct Map {
        var pairs: [(key: Data, value: Data)] = []

        init(reader: inout Wire.Reader) throws {
            var seen = Set<Data>()
            while true {
                let key = try reader.sized(maximum: 10_000)
                if key.isEmpty { break }
                guard seen.insert(key).inserted, seen.count < 10_000 else { throw WalletError.invalidFile }
                pairs.append((key, try reader.sized(maximum: TransactionReview.maxBytes)))
            }
        }

        subscript(_ type: UInt8) -> Data? {
            pairs.first { $0.key == Data([type]) }?.value
        }

        func serialize() -> Data {
            var output = Data()
            for item in pairs {
                output += Wire.sized(item.key)
                output += Wire.sized(item.value)
            }
            return output + Data([0])
        }
    }

    fileprivate struct Input {
        let prevout: Data
        let sequence: Data
    }

    private struct Output {
        let asset: Data
        let value: Data
        let nonce: Data
        let script: Data

        init(_ reader: inout Wire.Reader) throws {
            let assetTag = try reader.next()
            guard [1, 10, 11].contains(assetTag) else { throw WalletError.invalidFile }
            asset = try Data([assetTag]) + reader.take(32)
            let valueTag = try reader.next()
            guard [1, 8, 9].contains(valueTag) else { throw WalletError.invalidFile }
            value = try Data([valueTag]) + reader.take(valueTag == 1 ? 8 : 32)
            let nonceTag = try reader.next()
            guard [0, 2, 3].contains(nonceTag) else { throw WalletError.invalidFile }
            nonce = try Data([nonceTag]) + reader.take(nonceTag == 0 ? 0 : 32)
            script = try reader.sized(maximum: 10_000)
        }

        var serialized: Data { asset + value + nonce + Wire.sized(script) }
    }

    struct Commitment {
        fileprivate let version: Data
        fileprivate let inputs: [Input]
        let outputCount: Int
        let lockTime: Data
        let prevouts: Data
        let sequences: Data
        let issuances: Data
        let outputs: Data

        init(_ raw: Data) throws {
            guard raw.count <= TransactionReview.maxBytes else { throw WalletError.invalidFile }
            var reader = Wire.Reader(raw)
            version = try reader.take(4)
            let flag = try reader.next()
            let count = try reader.compact()
            guard flag <= 1, (1...10_000).contains(count) else { throw WalletError.invalidTransaction }
            inputs = try (0..<count).map { _ in
                let prevout = try reader.take(36)
                guard prevout[35] & 0xc0 == 0 else { throw WalletError.unavailable }
                _ = try reader.sized(maximum: 10_000)
                return try Input(prevout: prevout, sequence: reader.take(4))
            }
            let n = try reader.compact()
            guard (1...10_000).contains(n) else { throw WalletError.invalidTransaction }
            outputCount = Int(n)
            var outputBytes = Data()
            for _ in 0..<n { outputBytes += try Output(&reader).serialized }
            lockTime = try reader.take(4)
            guard flag == 1 || reader.isEmpty else { throw WalletError.invalidTransaction }
            prevouts = Wire.doubleSHA(inputs.reduce(into: Data()) { $0 += $1.prevout })
            sequences = Wire.doubleSHA(inputs.reduce(into: Data()) { $0 += $1.sequence })
            issuances = Wire.doubleSHA(Data(repeating: 0, count: inputs.count))
            outputs = Wire.doubleSHA(outputBytes)
        }

        func digest(index: Int, script: Data, value: Data) throws -> Data {
            guard inputs.indices.contains(index) else { throw WalletError.invalidTransaction }
            let input = inputs[index]
            var preimage = version + prevouts + sequences + issuances
            preimage += input.prevout + Wire.sized(script) + value + input.sequence
            preimage += outputs + lockTime + Wire.little(UInt32(1))
            return Wire.doubleSHA(preimage)
        }
    }

    static func sign(_ pset: String, transaction: Data, phrase: RecoveryPhrase) throws -> String {
        guard pset.utf8.count <= TransactionReview.maxBytes * 2,
              let bytes = Data(base64Encoded: pset) else { throw WalletError.invalidFile }
        var reader = Wire.Reader(bytes)
        guard try reader.take(magic.count) == magic else { throw WalletError.invalidFile }
        let tx = try Commitment(transaction)
        let globals = try Map(reader: &reader)
        guard globals[4] == Wire.compact(UInt64(tx.inputs.count)), globals[5] == Wire.compact(UInt64(tx.outputCount)) else {
            throw WalletError.invalidTransaction
        }
        let curve = try Curve()
        let root = try SeedPhrase.root(seed: phrase.seed())
        let fingerprint = root.asPublic().masterFingerprint()
        var signed = magic + globals.serialize()
        var added = 0
        for (i, input) in tx.inputs.enumerated() {
            var fields = try Map(reader: &reader)
            guard let witness = fields[1], let txid = fields[14], let vout = fields[15],
                  txid + vout == input.prevout, (fields[16] ?? Data(repeating: 255, count: 4)) == input.sequence,
                  (fields[3] ?? Wire.little(UInt32(1))) == Wire.little(UInt32(1)) else { throw WalletError.invalidTransaction }
            var outputReader = Wire.Reader(witness)
            let output = try Output(&outputReader)
            guard outputReader.isEmpty, ScriptKind(output.script) == .p2wpkh else { throw WalletError.invalidTransaction }
            for item in fields.pairs where item.key.first == 6 && item.value.prefix(4).hex == fingerprint {
                guard item.value.count == 24, item.key.count == 34 else { throw WalletError.invalidKey }
                var pathReader = Wire.Reader(Data(item.value.dropFirst(4)))
                let path = try (0..<5).map { _ in try pathReader.take(4).reversed().reduce(UInt32.zero) { ($0 << 8) | UInt32($1) } }
                guard Array(path.prefix(3)) == [0x80000054, 0x800006f0, 0x80000000],
                      path[3] <= 1, path[4] < 0x80000000 else { throw WalletError.invalidKey }
                let derivation = try DerivationPath(path: "m/84'/1776'/0'/\(path[3])/\(path[4])")
                let secret = try root.derive(path: derivation).secretBytes()
                let pub = try curve.publicKey(secret)
                let descriptor = try Descriptor(descriptor: "wpkh(\(pub.hex))", networkKind: .main)
                let expected = try descriptor.deriveAddress(index: 0, network: .bitcoin).scriptPubkey().toBytes()
                guard pub == item.key.dropFirst(), expected == output.script else { throw WalletError.invalidKey }
                let code = Data([0x76, 0xa9, 20]) + expected.dropFirst(2) + Data([0x88, 0xac])
                let digest = try tx.digest(index: i, script: code, value: output.value)
                let signature = try curve.signECDSA(digest, secret: secret)
                guard try curve.verifyECDSA(signature, digest: digest, key: pub) else { throw WalletError.signing }
                let key = Data([2]) + pub
                guard !fields.pairs.contains(where: { $0.key == key }) else { throw WalletError.signing }
                fields.pairs.append((key, signature + Data([1])))
                added += 1
            }
            signed += fields.serialize()
        }
        guard added > 0 else { throw WalletError.signing }
        for _ in 0..<tx.outputCount { signed += try Map(reader: &reader).serialize() }
        guard reader.isEmpty else { throw WalletError.invalidFile }
        return signed.base64EncodedString()
    }
}
