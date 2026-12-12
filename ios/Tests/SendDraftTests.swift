import XCTest
@testable import IbisKit

final class SendDraftTests: XCTestCase {
    func testBitcoinDraftKeepsPaymentAndUnitsAcrossChanges() throws {
        let payment = try PaymentRequest.parse("bitcoin:1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa?amount=0.000012&label=Coffee")
        var form = BitcoinSendDraft(unit: .bitcoin, payment: payment)
        XCTAssertEqual(form.entries[0].address, payment.destination)
        XCTAssertEqual(form.label, "Coffee")
        XCTAssertEqual(form.entries[0].amount, "0.000012")
        form.entries.append(.init(address: "another", amount: "0.00000001"))
        form.entries.append(.init(address: "unfinished", amount: "1."))
        form.rate = "2.75"
        form.use(.sats)
        XCTAssertEqual(form.entries.map(\.amount), ["1200", "1", ""])
        XCTAssertEqual(form.entries.last?.address, "unfinished")
        form.use(.bitcoin)
        XCTAssertEqual(form.entries.map(\.amount), ["0.000012", "0.00000001", ""])
        XCTAssertEqual(form.rate, "2.75")
        XCTAssertEqual(form.label, "Coffee")
    }

    func testLiquidDraftKeepsAssetPrecisionIndependentOfBitcoinUnit() {
        var form = LiquidSendDraft()
        form.entries = [.init(amount: "25000", asset: LiquidAsset.bitcoin),
                        .init(amount: "0.25", asset: LiquidAsset.tether),
                        .init(amount: "100", asset: "unknown")]
        form.use(.bitcoin)
        XCTAssertEqual(form.entries.map(\.amount), ["0.00025", "0.25", "100"])
        form.use(.sats)
        XCTAssertEqual(form.entries.map(\.amount), ["25000", "0.25", "100"])
    }

    func testLayerDraftKeepsRecipientsAcrossUnitsAndClearsAmountsWhenAssetChanges() throws {
        let payment = PaymentRequest(rail: .bitcoin, destination: "address", amount: 1_200, label: "Coffee")
        var form = LayerSendDraft(unit: .sats, payment: payment)
        form.entries.append(.init(address: "second", amount: "345"))
        form.entries.append(.init(address: "unfinished", amount: "1."))
        form.comment = "memo"
        form.use(.bitcoin)
        XCTAssertEqual(form.entries.map(\.amount), ["0.000012", "0.00000345", ""])
        form.entries[1].max = true
        form.use(.sats, tokenID: "test")
        XCTAssertTrue(form.entries.allSatisfy { $0.amount.isEmpty && !$0.max })
        form.entries[0].amount = "0.531"
        form.use(.bitcoin, tokenID: "test")
        XCTAssertEqual(form.entries[0].amount, "0.531")
        form.use(.bitcoin, tokenID: "other")
        XCTAssertTrue(form.entries[0].amount.isEmpty)
        form.entries[0].max = true
        form.use(.bitcoin)
        XCTAssertFalse(form.entries[0].max)
        XCTAssertEqual(form.entries.map(\.address), ["address", "second", "unfinished"])
        XCTAssertEqual(form.label, "Coffee")
        XCTAssertEqual(form.comment, "memo")
    }

    func testInvalidFiatIsNotTreatedAsAnAmountlessInvoice() {
        var entry = BitcoinSendDraft.Entry(address: "invoice")
        XCTAssertTrue(entry.readyForReview)
        entry.validAmount = false
        XCTAssertFalse(entry.readyForReview)
        entry.max = true
        XCTAssertTrue(entry.readyForReview)
        entry.max = false
        entry.apply(PaymentRequest(rail: .lightning, destination: "new", amount: 5), unit: .sats)
        XCTAssertTrue(entry.readyForReview)
        XCTAssertEqual(entry.amount, "5")
        entry.address = "  "
        XCTAssertFalse(entry.readyForReview)
    }

    func testFiatConversionRoundsNearestAndRejectsInvalidInputs() throws {
        let market = FiatMarket(source: .mempool, currency: "EUR")
        XCTAssertNil(FiatQuote(market: market, price: nil))
        XCTAssertNil(FiatQuote(market: market, price: .infinity))
        XCTAssertNil(FiatQuote(market: market, price: 0))
        XCTAssertNil(FiatQuote(market: FiatMarket(source: .off, currency: "EUR"), price: 100_000))
        let quote = try XCTUnwrap(FiatQuote(market: market, price: 80_000))
        XCTAssertEqual(quote.currency, "EUR")
        XCTAssertEqual(try quote.sats("1.11"), 1388)
        XCTAssertEqual(try quote.sats("1,11", decimalSeparator: ","), 1388)
        XCTAssertEqual(try quote.sats("0.01"), 13)
        XCTAssertEqual(quote.input(for: 1388, decimalSeparator: ","), "1,11")
        XCTAssertEqual(quote.input(for: 1), "0.00")
        XCTAssertEqual(quote.input(for: 1250), "1.00")
        XCTAssertEqual(try quote.sats("1680000000000"), AmountUnit.maxMoney)
        for text in ["1.111", "-1", "+0.1", "1,000", "1e2", "0", "1.", "1,23.1", "1680000000001", "2..2", ""] {
            XCTAssertThrowsError(try quote.sats(text), text)
        }
        let high = try XCTUnwrap(FiatQuote(market: market, price: 3_000_000))
        XCTAssertThrowsError(try high.sats("0.01"))
        XCTAssertEqual(try high.sats("0.02"), 1)
    }
}
