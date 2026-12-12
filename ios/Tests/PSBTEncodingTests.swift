import BitcoinDevKit
import XCTest
@testable import IbisKit

final class PSBTEncodingTests: XCTestCase {
    private let wire = BitcoinEncoding.self

    func testAndroidOversizeFixtureKeepsUnsignedTransactionAndWitnesses() throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let folder = "app/src/test/java/github/aeonbtc/ibiswallet/util"
        let path = project.appending(path: folder + "/PsbtExportOptimizerTest.kt")
        let fixture = try String(contentsOf: path, encoding: .utf8)
        let suffix = try XCTUnwrap(fixture.components(separatedBy: "private const val oversizedPsbtBase64 =").last)
        let base64 = try XCTUnwrap(suffix.split(separator: "\"").dropFirst().first)
        let original = try XCTUnwrap(Data(base64Encoded: String(base64)))
        let full = try TransactionReview.decode(original)
        XCTAssertEqual(full.inputs.count, 4)
        let compact = try XCTUnwrap(full.compactPSBT)
        XCTAssertEqual(original.count, 7020)
        XCTAssertEqual(compact.count, 655)
        let lean = try TransactionReview.decode(compact)
        XCTAssertNil(lean.compactPSBT)
        XCTAssertEqual(lean.inputs, full.inputs)
        XCTAssertEqual(lean.outputs, full.outputs)
        XCTAssertEqual(lean.txid, full.txid)
        XCTAssertEqual(lean.fee, full.fee)
        let inputs = try Psbt(psbtBase64: XCTUnwrap(lean.psbt)).input()
        XCTAssertTrue(inputs.allSatisfy { $0.witnessUtxo != nil && $0.nonWitnessUtxo == nil })
        let originalInputs = try Psbt(psbtBase64: XCTUnwrap(full.psbt)).input()
        XCTAssertTrue(originalInputs.allSatisfy { $0.witnessUtxo != nil && $0.nonWitnessUtxo != nil })
    }

    func testOnlyRedundantInputFieldsChange() throws {
        let magic = TransactionReview.psbtMagic
        let global = Data([1, 0, 3, 10, 20, 30, 0])
        let legacy = Data([1, 0, 2, 1, 2, 0])
        let previous = Data([1, 0]) + wire.sized(Data(repeating: 0xbb, count: 300))
        let witness = Data([1, 1, 2, 3, 4])
        let unknown = Data([3, 0xfc, 2, 1, 3, 4, 5, 6, 0])
        let output = Data([1, 0, 1, 22, 1, 1, 1, 11, 0])
        let full = magic + global + legacy + previous + witness + unknown + output
        let compact = try PSBTEncoding.compactExport(full, inputs: 2, outputs: 1)
        XCTAssertEqual(compact, magic + global + legacy + witness + unknown + output)
        XCTAssertEqual(try PSBTEncoding.compactExport(compact, inputs: 2, outputs: 1), compact)
        XCTAssertThrowsError(try PSBTEncoding.compactExport(full.dropLast(), inputs: 2, outputs: 1))
        XCTAssertThrowsError(try PSBTEncoding.compactExport(full + Data([0]), inputs: 2, outputs: 1))
        XCTAssertThrowsError(try PSBTEncoding.compactExport(full, inputs: 1, outputs: 1))
    }
}
