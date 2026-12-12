import XCTest
@testable import IbisKit

final class NFCTransferTests: XCTestCase {
    let payload = TransactionReview.psbtMagic + Data([1, 2, 3])
    let checksumType = "bitcoin.org:sha256"

    func testColdcardFramingAndChecksum() throws {
        let records = try NFCTransfer.records(for: .psbt(payload))
        XCTAssertEqual(records.count, 3)
        XCTAssertEqual(records[0].format, .wellKnown)
        XCTAssertEqual(records[0].type, "T")
        XCTAssertEqual(records[0].payload, Data([2, 101, 110]) + Data("Partly signed PSBT".utf8))
        XCTAssertEqual(records[1].type, checksumType)
        XCTAssertEqual(records[1].payload, Cryptography.sha256(payload))
        XCTAssertEqual(records[2].format, .external)
        XCTAssertEqual(records[2].type, "bitcoin.org:psbt")
        XCTAssertEqual(try NFCTransfer.parse(records), .init(content: .psbt(payload), verified: true))
        let corrupt = TagRecord(format: .external, type: records[2].type, payload: payload + Data([0]))
        XCTAssertThrowsError(try NFCTransfer.parse([records[1], records[0], corrupt])) {
            XCTAssertEqual($0 as? WalletError, .nfcChecksum)
        }
        let invalid = TagRecord(format: .external, type: checksumType, payload: Data([3]))
        XCTAssertThrowsError(try NFCTransfer.parse([invalid, records[2]]))
        XCTAssertFalse(try NFCTransfer.parse([records[2]]).verified)
    }

    func testPSBTPreferredOverTransactionAndGenericText() throws {
        let txn = TagRecord(format: .external, type: "bitcoin.org:txn", payload: Data([1, 2]))
        let text = try NFCTransfer.records(for: .request("bitcoin:address"))[0]
        let records = try NFCTransfer.records(for: .psbt(payload))
        XCTAssertEqual(try NFCTransfer.parse([text, txn] + records).data, payload)
        XCTAssertEqual(try NFCTransfer.parse([text, txn]).content, .transaction(Data([1, 2])))
        XCTAssertEqual(try NFCTransfer.parse([text]).content, .request("bitcoin:address"))
        let uri = TagRecord(format: .wellKnown, type: "U", payload: Data([0]) + Data("lightning:lnbc".utf8))
        XCTAssertEqual(try NFCTransfer.parse([text, uri]).content, .request("lightning:lnbc"))
        let utf16 = TagRecord(format: .wellKnown, type: "T",
                              payload: try Data([0x82, 101, 110]) + XCTUnwrap("invoice".data(using: .utf16)))
        XCTAssertEqual(try NFCTransfer.parse([utf16]).content, .request("invoice"))
    }

    func testExportBoundaryAndMalformedText() throws {
        let full = payload + Data(repeating: 0, count: NFCTransfer.maxBytes - payload.count)
        XCTAssertEqual(try NFCTransfer.records(for: .psbt(full)).last?.payload, full)
        XCTAssertThrowsError(try NFCTransfer.records(for: .psbt(full + Data([0]))))
        XCTAssertThrowsError(try NFCTransfer.records(for: .psbt(Data())))
        XCTAssertThrowsError(try NFCTransfer.parse([]))
        XCTAssertThrowsError(try NFCTransfer.parse([TagRecord(format: .wellKnown, type: "T", payload: Data([63, 0]))]))
    }
}
