import XCTest
@testable import IbisKit

final class LiquidAddressTests: XCTestCase {
    func testRustElementsConfidentialMainnetAddress() throws {
        // Public vector from rust-elements, src/address.rs, test_addresses.
        let key = try XCTUnwrap(Data(hex: "024f91abc7cea64671cb42625ceb2e63713970332f4fa18826d5284a7ef65bdddf"))
        let script = try XCTUnwrap(Data(hex: "0014f22d924b8b7ec66c464fb4bebf0f789b2177a175"))
        let expected = "lq1qqf8er278e6nyvuwtgf39e6ewvdcnjupn9a86rzpx655y5lhkt0walu3djf9cklkxd3ryld97hu8h3xepw7sh2rlu7q45dcew5"
        XCTAssertEqual(try LiquidConfidentialAddress.encode(script: script, blindingKey: key), expected)
        XCTAssertThrowsError(try LiquidConfidentialAddress.encode(script: script, blindingKey: Data(repeating: 1, count: 33)))
        XCTAssertThrowsError(try LiquidConfidentialAddress.encode(script: Data([0, 20, 1, 2]), blindingKey: key))
        XCTAssertThrowsError(try LiquidConfidentialAddress.encode(script: Data([0, 2, 1, 2]), blindingKey: key))
        XCTAssertThrowsError(try LiquidConfidentialAddress.encode(script: Data([0x50, 2, 1, 2]), blindingKey: key))
    }

    func testEarliestHoleAmongUsedIndicesAndReservations() throws {
        func first(_ used: Set<UInt32>, reserved: Set<String> = [], from: UInt32 = 0) throws -> UInt32 {
            try LiquidReceiveAddress.firstUnused(from: from, used: used, reserved: reserved) { "lq1\($0)" }.index
        }
        XCTAssertEqual(try first([]), 0)
        XCTAssertEqual(try first([0, 1, 2]), 3)
        XCTAssertEqual(try first([0, 2, 4, 99_999]), 1)
        XCTAssertEqual(try first([2, 3]), 0)
        XCTAssertEqual(try first([0, 2, 3], reserved: ["lq11", "lq14"]), 5)
        XCTAssertEqual(try first([2, 3], reserved: ["lq14"], from: 2), 5)
        XCTAssertThrowsError(try first([], from: 1_000_000))
        XCTAssertThrowsError(try first([999_999], from: 999_999))
    }

    func testLiquidLabelsAndOnlyRelevantSwapPayoutsReserveReceiveAddresses() throws {
        var record = WalletRecord(name: "Fixture", source: .address("1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"))
        record.labels[.liquid].addresses = ["LQ1TEST": "Label", "VjEF": "Legacy", "lq1other": " "]
        record.labels[.bitcoin].addresses = ["bc1x": "Bitcoin"]
        let status: JSONObject = ["min_peg_in_amount": 1286, "min_peg_out_amount": 100_000,
                                  "server_fee_percent_peg_in": 0.1, "server_fee_percent_peg_out": 0.1,
                                  "elements_fee_rate": 0.000001, "bitcoin_fee_rates": [["value": 2.5]]]
        func order(_ direction: SwapDirection, _ destination: String) throws -> SideSwapOrder {
            let terms = try SideSwapTerms(direction: direction, status: status, values: [:])
            return try SideSwapOrder(response: ["order_id": destination, "peg_addr": "fixture"],
                                     quote: terms.quote(amount: 120_000), destination: destination)
        }
        var discarded = try order(.pegIn, "lq1cancelled")
        discarded.discarded = true
        record.swaps = try [order(.pegIn, "lq1swap"), order(.pegOut, "bc1payment"), discarded]
        XCTAssertEqual(record.reservedLiquidAddresses, ["lq1test", "VjEF", "lq1swap"])
        XCTAssertNotEqual(LiquidReceiveAddress.key("VjEF"), LiquidReceiveAddress.key("vjef"))
    }

    func testRevealedRangeSurvivesNavigationAndPortableRestore() throws {
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        var record = try WalletRecord(name: "Liquid", source: .fromWords(phrase, type: .segwit))
        record.enabled.insert(.liquid)
        record.rememberLiquidAddress(27)
        record.rememberLiquidAddress(2)
        XCTAssertEqual(record.liquidIndex, 2)
        XCTAssertEqual(record.liquidScanThrough, 27)
        var profile = Profile()
        try profile.add(record)
        let bytes = try WalletBackup.encode(profile, password: nil)
        let restore = try WalletBackup.decode(bytes, password: "")
        let reopened = try XCTUnwrap(restore.wallets.first)
        XCTAssertEqual(reopened.liquidIndex, 2)
        XCTAssertEqual(reopened.liquidScanThrough, 27)
        record.rememberLiquidAddress(1_000_000)
        XCTAssertThrowsError(try record.validate())
    }
}
