import XCTest
@testable import IbisKit

final class SilentScanStartTests: XCTestCase {
    func testWalletBirthdayCanBeClearedAndIsBoundedByKnownTip() throws {
        XCTAssertNil(try XCTUnwrap(WalletBirthday(" ", tip: 100)).height)
        XCTAssertEqual(WalletBirthday("1", tip: 100)?.height, 1)
        XCTAssertEqual(WalletBirthday("100", tip: 100)?.height, 100)
        XCTAssertEqual(WalletBirthday("101", tip: nil)?.height, 101)
        XCTAssertEqual(WalletBirthday("101", tip: 0)?.height, 101)
        for value in ["0", "00", "-1", "+1", "12a", "1.5", "101", "2147483648"] {
            XCTAssertNil(WalletBirthday(value, tip: 100))
        }
        XCTAssertNil(WalletBirthday("2147483648", tip: nil))
    }

    func testManualHeightAcceptsOnlyTheTaprootRange() throws {
        for text in ["", " ", "0", "709631", "900001", "xyz", "99999999999", "740000.5"] {
            XCTAssertThrowsError(try SilentScanStart.custom(text).resolve(tip: 900_000))
        }
        XCTAssertEqual(try SilentScanStart.custom(" 709632 ").resolve(tip: 900_000), 709_632)
        XCTAssertEqual(try SilentScanStart.custom("900000").resolve(tip: 900_000), 900_000)
        XCTAssertEqual(try SilentScanStart.custom("900001").resolve(tip: nil), 900_001)
        XCTAssertThrowsError(try SilentScanStart.tip.resolve(tip: nil))
        XCTAssertEqual(try SilentScanStart.tip.resolve(tip: 900_000), 900_000)
    }

    func testResumeOverlapsOneHundredBlocksBeforeUsingBirthday() {
        var ledger = SilentLedger()
        XCTAssertEqual(ledger.startHeight(birthday: nil), SilentLedger.activation)
        XCTAssertEqual(ledger.startHeight(birthday: 100), SilentLedger.activation)
        XCTAssertEqual(ledger.startHeight(birthday: 840_000), 840_000)
        ledger.scanHeight = SilentLedger.activation + 100
        XCTAssertEqual(ledger.startHeight(birthday: 840_000), 840_000)
        ledger.scanHeight = 830_000
        XCTAssertEqual(ledger.startHeight(birthday: 840_000), 829_900)
        XCTAssertEqual(ledger.startHeight(birthday: 840_000, tip: 825_000), 825_000)
        XCTAssertEqual(SilentScanStart.recentStart(beforeFullScanFrom: 829_900, tip: 900_000), 899_900)
        XCTAssertNil(SilentScanStart.recentStart(beforeFullScanFrom: 899_900, tip: 900_000))
        XCTAssertNil(SilentScanStart.recentStart(beforeFullScanFrom: 829_900, tip: nil))
    }

    func testInterruptedRescanKeepsRequestedStartAndDoesNotAdvanceOnFailure() throws {
        var ledger = SilentLedger()
        ledger.scanHeight = 880_000
        try ledger.chooseStart(.resume, tip: 900_000)
        XCTAssertEqual(ledger.scanHeight, 880_000)
        XCTAssertThrowsError(try ledger.chooseStart(.custom("950000"), tip: 900_000))
        XCTAssertEqual(ledger.scanHeight, 880_000)
        try ledger.chooseStart(.activation, tip: 900_000)
        XCTAssertEqual(ledger.startHeight(birthday: 880_000), SilentLedger.activation)
        try ledger.chooseStart(.custom("850000"), tip: 900_000)
        var reopened = try JSONDecoder().decode(SilentLedger.self, from: JSONEncoder().encode(ledger))
        XCTAssertNil(reopened.scanHeight)
        XCTAssertEqual(reopened.startHeight(birthday: 880_000), 849_900)
        reopened.completeScan(through: 0)
        XCTAssertEqual(reopened.requestedStart, 850_000)
        reopened.completeScan(through: 900_000)
        XCTAssertNil(reopened.requestedStart)
        XCTAssertEqual(reopened.startHeight(birthday: 880_000), 899_900)
        reopened.completeScan(through: 899_998)
        XCTAssertEqual(reopened.scanHeight, 900_000)
    }
}
