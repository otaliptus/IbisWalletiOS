import BreezSdkSpark
import XCTest
@testable import IbisKit

final class SparkTests: XCTestCase {
    func testMaxWithdrawalRequiresSameBalanceAddressFeeAndUnexpiredQuote() throws {
        let target = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func quote(address: String = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa", sats: U128 = 1000,
                   cost: UInt64 = 20, expiry: UInt64 = 1_800_000_100) -> PrepareSendPaymentResponse {
            let item = BitcoinAddressDetails(address: address, network: .bitcoin,
                                             source: PaymentRequestSource(bip21Uri: nil, bip353Address: nil))
            let medium = SendOnchainSpeedFeeQuote(userFeeSat: cost, l1BroadcastFeeSat: 30)
            let other = SendOnchainSpeedFeeQuote(userFeeSat: 1, l1BroadcastFeeSat: 2)
            let fees = SendOnchainFeeQuote(id: UUID().uuidString, expiresAt: expiry, speedFast: other,
                                           speedMedium: medium, speedSlow: other, isEstimate: false)
            return PrepareSendPaymentResponse(paymentMethod: .bitcoinAddress(address: item, feeQuote: fees),
                                              amount: sats, tokenIdentifier: nil, conversionEstimate: nil,
                                              feePolicy: .feesIncluded)
        }
        let recipient = SparkRecipient(destination: target, amount: "950", drain: true)
        let plan = SparkReview(recipients: [recipient], token: nil, fee: "50", method: "Bitcoin",
                               expires: now.addingTimeInterval(60),
                               operation: .standard(quote(), .bitcoinAddress(confirmationSpeed: .medium)))
        try plan.validateWithdrawal(quote(), now: now)
        try plan.checkFunding(available: 1000, now: now)
        XCTAssertThrowsError(try plan.checkFunding(available: 1001, now: now))
        XCTAssertThrowsError(try plan.checkFunding(available: 999, now: now))
        XCTAssertThrowsError(try plan.validateWithdrawal(quote(address: "different"), now: now))
        XCTAssertThrowsError(try plan.validateWithdrawal(quote(sats: 1010), now: now))
        XCTAssertThrowsError(try plan.validateWithdrawal(quote(cost: 21), now: now))
        XCTAssertThrowsError(try plan.validateWithdrawal(quote(expiry: 1_800_000_000), now: now))
        XCTAssertThrowsError(try plan.validateWithdrawal(quote(), now: now.addingTimeInterval(61)))
    }

    func testMultiSendTotalsIncludePerRecipientFeesAndRespectBalance() throws {
        func quote(_ address: String) -> SparkReview {
            let prepared = PrepareSendPaymentResponse(
                paymentMethod: .sparkAddress(address: address, fee: 3, tokenIdentifier: nil),
                amount: 10_000, tokenIdentifier: nil, conversionEstimate: nil, feePolicy: .feesExcluded)
            let recipient = SparkRecipient(destination: address, amount: "10000")
            return SparkReview(recipients: [recipient], token: nil, fee: "3", method: "Spark",
                               expires: nil, operation: .standard(prepared, nil))
        }
        let items = [quote("A"), quote("B")]
        let reviewed = try SparkReview.batch(items, available: 20_006)
        XCTAssertEqual(reviewed.totalDebit, "20006")
        XCTAssertEqual(reviewed.fee, "6")
        try reviewed.checkFunding(available: 25_000)
        XCTAssertThrowsError(try reviewed.checkFunding(available: 20_005))
        XCTAssertEqual(reviewed.recipients.map(\.destination), ["A", "B"])
        XCTAssertThrowsError(try SparkReview.batch(items, available: 20_005))
        XCTAssertThrowsError(try SparkReview.batch([items[0], items[0]], available: 50_000))
        XCTAssertThrowsError(try SparkReview.batch([reviewed, items[1]], available: 50_000))
    }

    func testMultiSendCheckpointSurvivesInterruptAndRejectsDuplicateReceipts() throws {
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        var record = try WalletRecord(name: "Fixture", source: .fromWords(phrase, type: .segwit))
        let batch = UUID()
        try record.startSparkBatch(id: batch, total: 2)
        let first = Activity(id: "one", rail: .spark, delta: -100)
        let second = Activity(id: "two", rail: .spark, delta: -200)
        try record.recordSparkPayment(first, recipient: "A", label: "Rent", batchID: batch)
        record = try JSONDecoder().decode(WalletRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(record.sparkBatch?.receipts, ["one"])
        XCTAssertThrowsError(try record.startSparkBatch(id: UUID(), total: 2))
        XCTAssertThrowsError(try record.recordSparkPayment(second, recipient: "B", label: "", batchID: UUID(), index: 1))
        XCTAssertThrowsError(try record.recordSparkPayment(first, recipient: "B", label: "", batchID: batch, index: 1))
        XCTAssertThrowsError(try record.recordSparkPayment(second, recipient: "B", label: "", batchID: batch, index: 0))
        var failed = second
        failed.failed = true
        XCTAssertThrowsError(try record.recordSparkPayment(failed, recipient: "B", label: "", batchID: batch, index: 1))
        XCTAssertEqual(record.sparkBatch?.receipts, ["one"])
        try record.recordSparkPayment(second, recipient: "B", label: "Rent", batchID: batch, index: 1)
        XCTAssertNil(record.sparkBatch)
        XCTAssertEqual(record.sparkSnapshot?.payments.map(\.id), ["two", "one"])
        XCTAssertEqual(record[history: .spark].paymentRecipients, ["one": "A", "two": "B"])
        XCTAssertEqual(record.labels[.spark].transactions["one"], "Rent")
        XCTAssertEqual(record.labels[.spark].addresses["B"], "Rent")
        try record.startSparkBatch(id: UUID(), total: 3)
    }

    func testSparkConfigurationMatchesAndroid() throws {
        XCTAssertThrowsError(try SparkWallet.configuration(apiKey: ""))
        let config = try SparkWallet.configuration(apiKey: "fixture")
        XCTAssertTrue(config.privateEnabledDefault)
        XCTAssertTrue(config.exitChainAutoFetchEnabled)
        XCTAssertEqual(config.maxDepositClaimFee?.proportionalPpm, 1000)
        XCTAssertEqual(config.maxDepositClaimFee?.onchain, .networkRecommended(leewaySatPerVbyte: 1))
    }

    func testTokenDecimalPrecision() throws {
        let metadata = TokenMetadata(identifier: "btkn1qqqqqq", issuerPublicKey: "", name: "Example", ticker: "T",
                                     decimals: 8, maxSupply: 1000, isFreezable: true, extraMetadata: nil)
        let token = SparkToken(metadata: metadata, balance: 0)
        let raw = "340282366920938463463374607431768211455"
        let maximum = "3402823669209384634633746074317.68211455"
        XCTAssertEqual(String(describing: try token.parse(maximum)), raw)
        XCTAssertEqual(token.format(raw), maximum + " T")
        let payment = Activity(id: "token", rail: .spark, delta: 0, token: token, tokenUnits: raw, tokenSent: true)
        XCTAssertEqual(payment.searchableAmount, maximum + " T")
        XCTAssertTrue(payment.sent)
        XCTAssertFalse(payment.received)
        var alerts = WalletAlerts()
        _ = alerts.incoming([payment], rail: .spark)
        let incoming = Activity(id: "new", rail: .spark, delta: 0, token: token, tokenUnits: raw, tokenSent: false)
        XCTAssertEqual(alerts.incoming([payment, incoming], rail: .spark), ["new"])
        XCTAssertEqual(token.format("7"), "0.00000007 T")
        XCTAssertEqual(String(describing: try token.parse("0,00000007")), "7")
        for bad in ["0", "1.000000001", "-1", "1e2", "3402823669209384634633746074317.68211456"] {
            XCTAssertThrowsError(try token.parse(bad))
        }
    }

    func testDrainFeeAndExitEncoding() throws {
        XCTAssertEqual(try SparkReview.net(gross: 1200, fee: 100, drain: true), "1100")
        XCTAssertEqual(try SparkReview.net(gross: 1200, fee: 100, drain: false), "1200")
        XCTAssertThrowsError(try SparkReview.net(gross: 10, fee: 10, drain: true))
        XCTAssertEqual(try SparkWallet.normalizedExit(Data(" 00AB\n cd".utf8)), "00abcd")
        for bad in ["", "a", "ffx0"] { XCTAssertThrowsError(try SparkWallet.normalizedExit(Data(bad.utf8))) }
        XCTAssertFalse(TransactionReview.signsAllOutputs("SIGHASH_SINGLE"))
        XCTAssertFalse(TransactionReview.signsAllOutputs("SIGHASH_ALL|SIGHASH_ANYONECANPAY"))
    }
}
