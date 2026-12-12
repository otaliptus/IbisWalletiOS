import BreezSdkSpark
import XCTest
@testable import IbisKit

final class SparkClaimTests: XCTestCase {
    private let txid = String(repeating: "fa", count: 32)

    private var deposit: DepositInfo {
        DepositInfo(txid: txid, vout: 2, amountSats: 10_000, isMature: false,
                    refundTx: nil, refundTxId: nil, refundState: nil, claimError: nil,
                    instantClaimStatus: nil, maxClaimFee: nil)
    }

    private var offers: FetchClaimDepositQuoteResponse {
        let instant = ClaimDepositQuote(confirmationsRequired: 1, creditAmountSats: 9_800, feeSats: 150,
                                        maxFeeSats: nil, isEstimate: false)
        let mature = ClaimDepositQuote(confirmationsRequired: 3, creditAmountSats: 9_900, feeSats: 100,
                                       maxFeeSats: 90, isEstimate: true)
        return FetchClaimDepositQuoteResponse(amountSats: 10_000, confirmations: 0, instant: instant, mature: mature)
    }

    private func review(_ response: FetchClaimDepositQuoteResponse) throws -> SparkClaimQuote {
        try SparkClaimQuote(deposit: SparkDeposit(deposit), response: response)
    }

    func testFeeAndNetCreditFollowTheSelectedOffer() throws {
        var response = offers
        let first = try review(response)
        XCTAssertEqual(first.preferred, .standard)
        XCTAssertEqual(first.options.map(\.remaining), [1, 3])
        XCTAssertEqual(first.automaticFeeLimit, 90)
        XCTAssertEqual(first.options.map(\.credit), [9_800, 9_900])
        XCTAssertEqual(first.options.map(\.estimate), [false, true])
        for option in first.options {
            let request = try first.request(for: option.id)
            XCTAssertEqual(request.txid, txid)
            XCTAssertEqual(request.vout, 2)
            let fee: UInt64 = option.id == .early ? 150 : 100
            XCTAssertEqual(request.maxFee, MaxFee(onchain: .fixed(amount: fee)))
        }
        response.confirmations = 1
        let early = try review(response)
        XCTAssertEqual(early.preferred, .early)
        XCTAssertEqual(early.options.map(\.remaining), [0, 2])
        response.confirmations = 5
        response.instant = nil
        let standard = try review(response)
        XCTAssertEqual(standard.preferred, .standard)
        XCTAssertEqual(standard.options.map(\.remaining), [0])
        XCTAssertThrowsError(try standard.request(for: .early))
    }

    func testBadAmountsAndNonPositiveOrExcessiveCeilings() throws {
        var response = offers
        response.amountSats += 1
        XCTAssertThrowsError(try review(response))
        for fee in [0, 10_000, UInt64.max] {
            response = offers
            response.mature.feeSats = fee
            XCTAssertThrowsError(try review(response))
            response = offers
            response.instant?.feeSats = fee
            XCTAssertThrowsError(try review(response))
        }
        for credit in [0, 10_000, UInt64.max] {
            response = offers
            response.instant?.creditAmountSats = credit
            XCTAssertThrowsError(try review(response))
        }
    }

    func testClaimApprovalIsSingleUseAndSupersededByARefundOrNewQuote() throws {
        var book = SparkClaimBook()
        let first = try review(offers)
        let second = try review(offers)
        book.record(first)
        book.record(second)
        XCTAssertThrowsError(try book.consume(first, choice: .standard))
        XCTAssertEqual(try book.consume(second, choice: .early).maxFee, MaxFee(onchain: .fixed(amount: 150)))
        XCTAssertThrowsError(try book.consume(second, choice: .standard))
        let replacement = try review(offers)
        book.record(replacement)
        book.invalidate(replacement.deposit)
        XCTAssertThrowsError(try book.consume(replacement, choice: .early))
    }

    func testListMustStillContainTheSameUnclaimedOutput() throws {
        let original = SparkDeposit(deposit)
        try original.checkCurrent(in: [deposit])
        XCTAssertThrowsError(try original.checkCurrent(in: []))
        XCTAssertThrowsError(try original.checkCurrent(in: [deposit, deposit]))
        var changed = deposit
        changed.txid = txid.uppercased()
        try original.checkCurrent(in: [changed])
        changed.vout = 3
        XCTAssertThrowsError(try original.checkCurrent(in: [changed]))
        changed = deposit
        changed.amountSats = 9_900
        XCTAssertThrowsError(try original.checkCurrent(in: [changed]))
        changed = deposit
        changed.maxClaimFee = MaxFee(onchain: .fixed(amount: 100))
        XCTAssertThrowsError(try original.checkCurrent(in: [changed]))
        for status in [InstantClaimStatus.claimed, .submitted(claimId: "test")] {
            changed = deposit
            changed.instantClaimStatus = status
            XCTAssertFalse(SparkDeposit(changed).canClaim)
            XCTAssertFalse(SparkDeposit(changed).canRefund)
            XCTAssertThrowsError(try original.checkCurrent(in: [changed]))
        }
        changed = deposit
        changed.refundTxId = txid
        XCTAssertFalse(SparkDeposit(changed).canClaim)
        XCTAssertFalse(SparkDeposit(changed).canRefund)
        XCTAssertThrowsError(try original.checkCurrent(in: [changed]))
        changed = deposit
        changed.claimError = .depositTooSmall(tx: txid, vout: 2)
        XCTAssertFalse(SparkDeposit(changed).canClaim)
        XCTAssertTrue(SparkDeposit(changed).canRefund)
        changed.claimError = .missingUtxo(tx: txid, vout: 2)
        XCTAssertFalse(SparkDeposit(changed).canRefund)
    }

    func testPersistedCeilingsAndDeferredResults() {
        var output = deposit
        output.claimError = .maxDepositClaimFeeExceeded(tx: txid, vout: 2, maxFeeSats: 90, requiredFeeSats: 100)
        output.maxClaimFee = MaxFee(onchain: .fixed(amount: 90))
        XCTAssertEqual(SparkDeposit(output).maximumFee, 90)
        XCTAssertEqual(SparkDeposit(output).requiredFee, 100)
        for limit in [MaxOnchainFee.fixed(amount: 0), .rate(satPerVbyte: 5), .networkRecommended(leewaySatPerVbyte: 1)] {
            output.maxClaimFee = MaxFee(onchain: limit)
            XCTAssertNil(SparkDeposit(output).maximumFee)
        }
        XCTAssertEqual(SparkClaimResult(.submitted), .submitted)
        XCTAssertEqual(SparkClaimResult(.deferred(reason: .noEarlyClaimAvailable)), .waiting)
        XCTAssertEqual(SparkClaimResult(.deferred(reason: .providerDeclined(message: "test"))), .declined)
        let fee = ClaimDeferredReason.maxFeeExceeded(requiredFeeSats: 100, maxFeeSats: 90)
        XCTAssertEqual(SparkClaimResult(.deferred(reason: fee)), .higherFee(100))
    }
}
