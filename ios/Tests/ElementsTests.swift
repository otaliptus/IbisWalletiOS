import BitcoinDevKit
import XCTest
@testable import IbisKit

final class ElementsTests: XCTestCase {
    // Same rust-elements fixture as Android's ElementsPsetSignerTest.
    func testConfidentialValueDigest() throws {
        let bytes = try XCTUnwrap(Data(hex: "010000000001715df5ccebaf02ff18d6fae7263fa69fed5de59c900f4749556eba41bc7bf2af0000000000000000000201230f4f5d4b7c6fa845806ee4f67713459e1b69e8e60fcee2e4940c7a0d5de1b2010000000124101100001f5175517551755175517551755175517551755175517551755175517551755101230f4f5d4b7c6fa845806ee4f67713459e1b69e8e60fcee2e4940c7a0d5de1b2010000000005f5e100000000000000"))
        let script = try XCTUnwrap(Data(hex: "76a914f54a5851e9372b87810a8e60cdd2e7cfd80b6e3188ac"))
        let value = try XCTUnwrap(Data(hex: "0850863ad64a87ae8a2fe83c1af1a8403cb53f53e486d8511dad8a04887e5b2352"))
        let commitment = try ElementsSigner.Commitment(bytes)
        let digest = try commitment.digest(index: 0, script: script, value: value)
        XCTAssertEqual(digest.hex, "e201b4019129a03ca0304989731c6dccde232c854d86fce999b7411da1e90048")
        XCTAssertThrowsError(try ElementsSigner.Commitment(Data(bytes.dropLast())))
        XCTAssertThrowsError(try commitment.digest(index: 1, script: script, value: value))
    }

    func testPassphraseMatchesOnlyItsOwnPSETInputs() throws {
        let words = SeedPhraseTests.mnemonic
        let phrase = try RecoveryPhrase(words, passphrase: "Liquid")
        let root = try SeedPhrase.root(seed: phrase.seed())
        let secret = try root.derive(path: DerivationPath(path: "m/84'/1776'/0'/0/2")).secretBytes()
        let pub = try Curve().publicKey(secret)
        let script = try Descriptor(descriptor: "wpkh(\(pub.hex))", networkKind: .main)
            .deriveAddress(index: 0, network: .bitcoin).scriptPubkey().toBytes()
        let txid = Data(repeating: 3, count: 32)
        let asset = Data([1]) + Data(repeating: 1, count: 32)
        let amount = Data([1, 0, 0, 0, 0, 0, 0, 3, 232])
        let txout = asset + amount + Data([0]) + BitcoinEncoding.sized(script)
        let version = BitcoinEncoding.little(UInt32(2))
        let zero = BitcoinEncoding.little(UInt32(0))
        var transaction = version + Data([0, 1]) + txid + zero
        transaction += Data([0]) + zero + Data([1]) + txout + zero
        let derivation: [UInt32] = [0x80000054, 0x800006f0, 0x80000000, 0, 2]
        let origin = try XCTUnwrap(Data(hex: root.asPublic().masterFingerprint()))
        let path = derivation.reduce(origin) { $0 + BitcoinEncoding.little($1) }
        func field(_ key: Data, _ data: Data) -> Data { BitcoinEncoding.sized(key) + BitcoinEncoding.sized(data) }
        var pset = Data([112, 115, 101, 116, 255])
        pset += field(Data([2]), version)
        pset += field(Data([4]), Data([1])) + field(Data([5]), Data([1])) + Data([0])
        pset += field(Data([1]), txout) + field(Data([6]) + pub, path)
        pset += field(Data([14]), txid) + field(Data([15]), zero) + field(Data([16]), zero)
        pset += Data([0, 0])
        let encoded = pset.base64EncodedString()
        let signed = try ElementsSigner.sign(encoded, transaction: transaction, phrase: phrase)
        XCTAssertNotNil(Data(base64Encoded: signed)?.range(of: Data([2]) + pub))
        XCTAssertThrowsError(try ElementsSigner.sign(encoded, transaction: transaction, phrase: RecoveryPhrase(words)))
        XCTAssertThrowsError(try ElementsSigner.sign(signed, transaction: transaction, phrase: phrase))
    }
}
