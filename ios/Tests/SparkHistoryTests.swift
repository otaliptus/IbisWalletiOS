import BreezSdkSpark
import XCTest
@testable import IbisKit

final class SparkHistoryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_750_000_000)

    func testInvoiceRequiresSettledIncomingPayment() {
        let invoice = SparkReceipt(request: "  LNBC123example ", fee: "0", expiry: nil)
        let received = Activity(id: "receive", rail: .spark, delta: 1_000, invoice: "lnbc123EXAMPLE")
        XCTAssertTrue(invoice.isPaid(in: [received]))
        XCTAssertFalse(SparkReceipt(request: " ", fee: "0", expiry: nil).isPaid(in: [received]))
        var change = received
        change.pending = true
        XCTAssertFalse(invoice.isPaid(in: [change]))
        change.pending = false
        change.failed = true
        XCTAssertFalse(invoice.isPaid(in: [change]))
        change.failed = false
        change.delta = -1_000
        XCTAssertFalse(invoice.isPaid(in: [change]))
        change.delta = 1_000
        change.invoice = "lnbc123Example2"
        XCTAssertFalse(invoice.isPaid(in: [change]))
    }

    func testCreditedDepositRequiresTheRightOutputEvenWhenThereIsAClaimFee() throws {
        let txid = String(repeating: "fa", count: 32)
        let deposit = SparkDeposit(DepositInfo(txid: txid, vout: 2, amountSats: 10_000, isMature: true,
                                              refundTx: nil, refundTxId: nil, refundState: nil, claimError: nil,
                                              instantClaimStatus: nil, maxClaimFee: nil))
        var payment = Payment(id: "deposit", paymentType: .receive, status: .completed, amount: 9_750,
                              fees: 250, timestamp: 100, method: .deposit,
                              details: .deposit(txId: txid.uppercased(), vout: 2), conversionDetails: nil)
        XCTAssertTrue(try deposit.wasCredited(in: [SparkSnapshot.activity(payment)]))
        payment.details = .deposit(txId: txid, vout: 1)
        XCTAssertFalse(try deposit.wasCredited(in: [SparkSnapshot.activity(payment)]))
        payment.details = .deposit(txId: txid, vout: 2)
        payment.status = .pending
        XCTAssertFalse(try deposit.wasCredited(in: [SparkSnapshot.activity(payment)]))
        payment.status = .completed
        payment.paymentType = .send
        XCTAssertFalse(try deposit.wasCredited(in: [SparkSnapshot.activity(payment)]))
    }

    func testIncrementalHistoryOverlapsAndMergesByPaymentID() async throws {
        var previous = SparkSnapshot()
        previous.historyUpdated = now
        let older = Activity(id: "older", rail: .spark, delta: 1, timestamp: now.addingTimeInterval(-600))
        let item = Activity(id: "updated", rail: .spark, delta: 2, timestamp: now)
        previous.payments = [item, older]
        var fresh = item
        fresh.memo = "Revised description"
        let merged = try await SparkHistory.load(previous: previous, full: false, now: now) { offset, limit, since in
            XCTAssertEqual(offset, 0)
            XCTAssertEqual(limit, 50)
            XCTAssertEqual(since, 1_749_999_700)
            return [fresh, fresh]
        }
        XCTAssertEqual(merged, [fresh, older])
        XCTAssertNil(SparkHistory.since(previous, full: true, now: now))
        previous.payments[0].pending = true
        XCTAssertNil(SparkHistory.since(previous, full: false, now: now))
        previous.payments[0].pending = false
        previous.partial = true
        XCTAssertNil(SparkHistory.since(previous, full: false, now: now))
    }

    func testFullHistoryPagesThroughTheAndroidLimit() async throws {
        var offsets: [UInt32] = []
        let history = try await SparkHistory.load(previous: SparkSnapshot(), full: true, now: now) { offset, limit, since in
            XCTAssertNil(since)
            offsets.append(offset)
            return (offset..<(offset + limit)).map { index in
                Activity(id: String(index), rail: .spark, delta: 1, timestamp: self.now.addingTimeInterval(-Double(index)))
            }
        }
        XCTAssertEqual(offsets, Array(stride(from: UInt32(0), to: UInt32(1000), by: 50)))
        XCTAssertEqual(history.count, 1_000)
        XCTAssertEqual(history.last?.id, "999")
    }

    func testSDKEventSchedulesRefresh() async {
        let received = expectation(description: "Breez sync event")
        let listener = SparkEvents { received.fulfill() }
        await listener.onEvent(event: .synced)
        await fulfillment(of: [received], timeout: 1)
    }
}
