import XCTest
@testable import IbisKit

final class WalletSearchTests: XCTestCase {
    private let coin = Coin(txid: "abc123", index: 4, value: 50_000, address: "bc1qExample",
                            script: Data(), isChange: false, confirmed: true)
    private let liquid = LiquidCoin(id: "def456:1", asset: LiquidAsset.tether, amount: 125_000_000,
                                    address: "lq1Example", confirmed: false, index: 7, change: true)
    private let labels = WalletLabels.Section(addresses: ["bc1qExample": "Savings", "lq1Example": "Café"],
                                              transactions: ["abc123": "Salary"])

    func testCoinSearchMatchesAndroidAmountsStateAndLabels() {
        for term in ["", "  ", "SAVINGS", "salary", "qexample", "abc123:4", "50000", "50,000 sats", "0.00050000 BTC",
                     "0.0005 BTC", "confirmed", "spendable", "SP", "Silent", "blue"] {
            let query = CoinSearch(term, labels: labels)
            XCTAssertTrue(query.matches(coin, frozen: false, reserved: false,
                                        silent: true, silentLabel: "Blue"), term)
        }
        for term in ["Pending", "frozen", "silent", "zzz-no-match", "wrong:0", "USDT"] {
            XCTAssertFalse(CoinSearch(term).matches(coin, frozen: false, reserved: false), term)
        }
        XCTAssertFalse(CoinSearch("spendable").matches(coin, frozen: false, reserved: true))
        XCTAssertTrue(CoinSearch("reserved").matches(coin, frozen: false, reserved: true))
        XCTAssertTrue(CoinSearch("frozen").matches(coin, frozen: true, reserved: false))
        let translated = CoinSearch("confirmado") { $0 == "Confirmed" ? "Confirmado" : $0 }
        XCTAssertTrue(translated.matches(coin, frozen: false, reserved: false))
    }

    func testLiquidCoinSearchUsesAssetAndTransactionReferences() {
        for term in ["USDt", "1.25 usdt", "def456:1", "Café", "pending", "125000000", LiquidAsset.tether] {
            XCTAssertTrue(CoinSearch(term, labels: labels).matches(liquid, frozen: true, reserved: false), term)
        }
        XCTAssertFalse(CoinSearch("BTC").matches(liquid, frozen: true, reserved: false))
        XCTAssertFalse(CoinSearch("spendable").matches(liquid, frozen: true, reserved: false))
    }

    func testSelectionReconcilesByOutpointAndGroupsAssets() {
        var record = WalletRecord(name: "Book", source: .address(coin.address))
        let lbtc = LiquidCoin(id: "abc:0", asset: LiquidAsset.bitcoin, amount: 27_000,
                              address: "lq1qsample", confirmed: true, index: 4, change: false)
        let selection: Set = [liquid.id, lbtc.id, "spent:0"]
        let snapshot = CoinControl(liquid: [liquid, lbtc], record: record, policy: CoinPolicy())
        XCTAssertEqual(snapshot.reconcile(selection), [liquid.id, lbtc.id])
        XCTAssertEqual(snapshot.totals(selection), [LiquidAsset.bitcoin: 27_000, LiquidAsset.tether: 125_000_000])
        var policy = CoinPolicy()
        policy.confirmedOnly = true
        let confirmed = CoinControl(liquid: [liquid, lbtc], record: record, policy: policy)
        XCTAssertEqual(confirmed.reconcile(selection), [lbtc.id])
        record.frozen.insert(lbtc.id)
        let frozen = CoinControl(liquid: [liquid, lbtc], record: record, policy: policy)
        XCTAssertTrue(frozen.selectable.isEmpty)
        XCTAssertTrue(frozen.totals(selection).isEmpty)
    }

    func testSelectionUsesLatestMetadataAndRecognizesDust() throws {
        let txid = String(repeating: "0123456789abcdef", count: 4)
        let dust = Coin(txid: txid, index: 3, value: 42, address: "bc1qsmall",
                        script: Data(), isChange: false, confirmed: false)
        let snapshot = CoinControl(bitcoin: [coin, dust], record: nil, policy: CoinPolicy(), rate: 3)
        let small = try XCTUnwrap(snapshot.rows.last)
        XCTAssertEqual(small.shortOutpoint, "0123456789abcdef...89abcdef:3")
        XCTAssertTrue(small.dust)
        XCTAssertTrue(small.selectable)
        XCTAssertEqual(snapshot.rows.first?.shortOutpoint, "abc123:4")
        let updated = Coin(txid: txid, index: 3, value: 42, address: "bc1qsmall",
                           script: Data(), isChange: false, confirmed: true)
        let current = CoinControl(bitcoin: [updated], record: nil, policy: CoinPolicy(), rate: 3)
        XCTAssertEqual(current.reconcile(snapshot.selectable), [dust.id])
        XCTAssertEqual(current.totals(snapshot.selectable), ["BTC": 42])
        let first = try XCTUnwrap(current.rows.first)
        XCTAssertTrue(CoinSearch("confirmed").matches(first))
        XCTAssertFalse(CoinSearch("pending").matches(first))
    }

    func testHistoryDateTokensAndPrefixesMatchAcrossFields() throws {
        let stamp = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-04-14T12:05:00Z"))
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        var wallet = WalletRecord(name: "Test", source: .address(coin.address))
        wallet.labels[.bitcoin] = labels
        wallet[history: .bitcoin].transactionSources[coin.txid] = .payjoin
        let output = TransferOutput(destination: coin.address, amount: coin.value, mine: true)
        let item = Activity(id: coin.txid, rail: .bitcoin, delta: 50_000, timestamp: stamp, outputs: [output])
        func matches(_ text: String) -> Bool {
            HistorySearch(text, wallet: wallet, rail: .bitcoin,
                          locale: Locale(identifier: "es"), timeZone: utc).matches(item)
        }
        for query in [" /  - ", "Apr 14/2026", "April 14 26", "abril 14", "14/4/26", "12:05",
                      "2026-04-14", "savi sala", "sal payj abril", "c123", "Example", "50000"] {
            XCTAssertTrue(matches(query), query)
        }
        for query in ["May 2026", "Apr 15", "26 2025", "sal otra", "12:06", "Café"] {
            XCTAssertFalse(matches(query), query)
        }
        XCTAssertFalse(HistorySearch("Salary", wallet: wallet, rail: .liquid).matches(item))
    }

    func testHistorySearchMatchesSilentAddressesAndLocalDates() throws {
        var wallet = WalletRecord(name: "Test", source: .address(coin.address))
        wallet.silentRecipients = [coin.txid: ["bc1poutput": "sp1qrecipient"]]
        let stamp = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-05-01T00:01:00Z"))
        let western = try XCTUnwrap(TimeZone(secondsFromGMT: -3600))
        let output = TransferOutput(destination: "bc1poutput", amount: 1_000, mine: false)
        let item = Activity(id: coin.txid, rail: .bitcoin, delta: -1_000, timestamp: stamp, outputs: [output])
        XCTAssertTrue(HistorySearch("sp1qrecipient Apr 30", wallet: wallet, rail: .bitcoin, timeZone: western).matches(item))
        XCTAssertFalse(HistorySearch("May 1", wallet: wallet, rail: .bitcoin, timeZone: western).matches(item))
    }
}
