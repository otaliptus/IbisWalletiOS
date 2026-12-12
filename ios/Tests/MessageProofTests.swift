import BitcoinDevKit
import XCTest
@testable import IbisKit

final class MessageProofTests: XCTestCase {
    // https://github.com/bitcoin/bips/blob/master/bip-0322/basic-test-vectors.json
    func testPublishedWitness() throws {
        let address = "bc1q9vza2e8x573nczrlzms0wvx3gsqjx7vavgkx0l"
        let signature = "smpAkcwRAIgZRfIY3p7/DoVTty6YZbWS71bc5Vct9p9Fia83eRmw2QCICK/ENGfwLtptFluMGs2KsqoNSk89pO7F29zJLUx9a/sASECx/EgAxlkQpQ9hYjgGu6EBCPMVPwVIVJqO4XCsMvViHI="
        let verifier = try MessageProof(address: address, message: "Hello World")
        XCTAssertEqual(verifier.verify(signature), .simple)
        XCTAssertEqual(verifier.verify(String(signature.dropFirst(3))), .simple)
        XCTAssertNil(try MessageProof(address: address, message: "Hello World ").verify(signature))
        XCTAssertNil(verifier.verify(signature + "AAAA"))
        XCTAssertNil(verifier.verify("fulAA=="))
    }

    // Android Tools → Sign Message with the first BIP84 address of the public
    // BIP39 vector in SeedPhraseTests. No network or wallet file is required.
    func testAndroidMessageProof() throws {
        let address = "bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu"
        let signature = "smpAkgwRQIhAMb8iVIlbMaULEGY2PbRT/4xGnXij9mEWq9G7IWd+TmxAiAQTJfDBtFrP9c9reM"
            + "U7MLRduhHHlqifE7g36ovlby0zQEhAzDVT9DdQgpuX402JPXzSCyuNQ951fB1O/W+75wtka88"
        let proof = try MessageProof(address: address, message: "IbisOfflineTest")
        XCTAssertEqual(proof.verify(signature), .simple)
        XCTAssertNil(try MessageProof(address: address, message: "IbisOfflineTest ").verify(signature))

        let source = try WalletSource.fromWords(RecoveryPhrase(SeedPhraseTests.mnemonic), type: .segwit)
        let key = try SigningKey.derive(source: source, change: false, index: 0)
        XCTAssertEqual(try proof.sign(key), signature)
    }

    func testMessageProofsForBothChains() throws {
        let recovery = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        for type in AddressType.allCases {
            let source = try WalletSource.fromWords(recovery, type: type)
            let wallet = WalletRecord(name: "Messages", source: source)
            let descriptors = try source.descriptors()
            for descriptor in [descriptors.external, try XCTUnwrap(descriptors.change)] {
                let address = try descriptor.deriveAddress(index: 14, network: .bitcoin).description
                let key = try SigningKey.resolve(address, in: wallet)
                let verifier = try MessageProof(address: address, message: "Ibis 🪶\nHello 🌍")
                let proof = try verifier.sign(key)
                XCTAssertEqual(verifier.verify(proof), [.legacy, .nested].contains(type) ? .full : .simple)
                XCTAssertNil(try MessageProof(address: address, message: "Ibis").verify(proof))
                let wrong = try SigningKey.derive(source: source, change: false, index: 1)
                XCTAssertThrowsError(try verifier.sign(wrong))
                XCTAssertNil(verifier.verify("smpnot-base64"))
            }
        }
    }

    func testCanonicalLengthsAndBounds() throws {
        for value in [UInt64(0), 252, 253, 65535, 65536, 0xffffffff, UInt64.max] {
            var reader = BitcoinEncoding.Reader(BitcoinEncoding.compact(value))
            XCTAssertEqual(try reader.compact(), value)
            XCTAssertTrue(reader.isEmpty)
        }
        var nonCanonical = BitcoinEncoding.Reader(Data([253, 5, 0]))
        XCTAssertThrowsError(try nonCanonical.compact())
        var large = BitcoinEncoding.Reader(BitcoinEncoding.compact(UInt64.max))
        XCTAssertThrowsError(try large.sized(maximum: 20))
    }
}
