import BitcoinDevKit
import XCTest
@testable import IbisKit

final class SilentPaymentTests: XCTestCase {
    /// Use the same upstream BIP 352 file as the Android suite. The fixture
    /// lives in the repository and is never shipped in the app bundle.
    private func vectors() throws -> [JSONObject] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appending(path: "app/src/test/resources/bip352/send_and_receive_test_vectors.json")
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [JSONObject])
    }

    private func stack(_ hex: String) throws -> [Data] {
        if hex.isEmpty { return [] }
        var reader = try BitcoinEncoding.Reader(XCTUnwrap(Data(hex: hex)))
        let count = try reader.compact()
        XCTAssertLessThan(count, 1000)
        let result = try (0..<count).map { _ in try reader.sized(maximum: 10_000) }
        XCTAssertTrue(reader.isEmpty)
        return result
    }

    func testUpstreamSendingVectors() throws {
        let curve = try Curve()
        let cases = try vectors()
        XCTAssertGreaterThanOrEqual(cases.count, 28)
        for group in cases {
            let name = group.string("comment")
            for sample in group.rows("sending") {
                let given = sample.object("given")
                let expected = sample.object("expected")
                var all = [String]()
                var inputs = [SilentPayment.Input]()
                var points = [Data]()
                for vin in given.rows("vin") {
                    let vout = try XCTUnwrap(vin.unsigned("vout"))
                    all.append(vin.string("txid") + ":\(vout)")
                    let script = try XCTUnwrap(vin.object("prevout").object("scriptPubKey").bytes("hex"))
                    let sig = Data(hex: vin.string("scriptSig")) ?? Data()
                    let witness = try stack(vin.string("txinwitness"))
                    guard let key = try SilentPayment.publicInput(prevout: script, scriptSig: sig,
                                                                  witness: witness, curve: curve) else { continue }
                    let secret = try XCTUnwrap(vin.bytes("private_key"))
                    inputs.append(.init(secret: secret, taproot: ScriptKind(script) == .p2tr))
                    points.append(key)
                }
                let recipients = given.rows("recipients").flatMap {
                    Array(repeating: $0.string("address"), count: Int($0.unsigned("count") ?? 1))
                }
                let alternatives = expected["outputs"] as? [[String]] ?? []
                if alternatives.allSatisfy(\.isEmpty) {
                    XCTAssertThrowsError(try SilentPayment.create(inputs: inputs, outpoints: all,
                                                                   recipients: recipients, curve: curve), name)
                    continue
                }
                let created = try SilentPayment.create(inputs: inputs, outpoints: all, recipients: recipients, curve: curve)
                let actual = created.map { $0.key.hex }.sorted()
                XCTAssertTrue(alternatives.contains(where: { $0.sorted() == actual }), name)
                if let expectedTweak = group.rows("receiving").first?.object("expected").bytes("tweak") {
                    XCTAssertEqual(try SilentPayment.tweakKey(publicKeys: points, outpoints: all, curve: curve), expectedTweak, name)
                }
            }
        }
    }

    func testUpstreamReceivingVectorsIncludingLabels() throws {
        let curve = try Curve()
        let digest = Cryptography.sha256(Data("message".utf8))
        for group in try vectors() {
            let name = group.string("comment")
            for sample in group.rows("receiving") {
                let given = sample.object("given")
                let expected = sample.object("expected")
                guard let tweak = expected.bytes("tweak"), !tweak.isEmpty else {
                    XCTAssertTrue(expected.rows("outputs").isEmpty, name)
                    continue
                }
                let keys = given.object("key_material")
                let spend = try XCTUnwrap(keys.bytes("spend_priv_key"))
                let receiver = try SilentReceiver(scan: XCTUnwrap(keys.bytes("scan_priv_key")), spend: spend)
                let labels = try Set(XCTUnwrap(given["labels"] as? [UInt32]))
                let addresses = try XCTUnwrap(expected["addresses"] as? [String])
                let candidates = try labels.map { try receiver.labeled($0).value } + [receiver.address.value]
                XCTAssertEqual(Set(candidates), Set(addresses), name)
                let keysToScan = try XCTUnwrap(given["outputs"] as? [String])
                let scripts = try keysToScan.map { try SilentPayment.taprootPrefix + XCTUnwrap(Data(hex: $0)) }
                let matches = try receiver.scan(tweak: tweak, outputs: scripts, labels: labels)
                let references = expected.rows("outputs")
                XCTAssertEqual(matches.count, Int(expected.unsigned("n_outputs") ?? UInt64(references.count)), name)
                for reference in references {
                    let output = try XCTUnwrap(reference.bytes("pub_key"))
                    let found = try XCTUnwrap(matches.first { $0.output == output }, name)
                    let scalar = try XCTUnwrap(reference.bytes("priv_key_tweak"))
                    XCTAssertEqual(found.secret, try curve.add(scalar, to: spend), name)
                    XCTAssertEqual(Data(try curve.publicKey(found.secret).dropFirst()), output, name)
                    XCTAssertTrue(curve.verifySchnorr(try XCTUnwrap(reference.bytes("signature")), digest: digest,
                                                      xOnly: output), name)
                    XCTAssertEqual(found.isChange, found.label == 0)
                }
            }
        }
    }

    func testReceiverUsesFullPathsAndChecksum() throws {
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        let receiver = try SilentReceiver(phrase: phrase)
        let curve = try Curve()
        let parsed = try SilentAddress(receiver.address.value.uppercased(), curve: curve)
        XCTAssertEqual(parsed, receiver.address)
        let root = try SeedPhrase.root(seed: phrase.seed())
        let path = try DerivationPath(path: "m/352'/0'/0'/1'/0")
        XCTAssertEqual(parsed.scan, try curve.publicKey(root.derive(path: path).secretBytes()))
        XCTAssertNotEqual(receiver.address, try receiver.labeled(0))
        XCTAssertThrowsError(try SilentAddress("sp1invalid", curve: curve))
        XCTAssertThrowsError(try SilentAddress(receiver.address.value + "x", curve: curve))
    }
}
