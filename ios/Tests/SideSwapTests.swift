import XCTest
@testable import IbisKit

final class SideSwapTests: XCTestCase {
    let status: JSONObject = [
        "min_peg_in_amount": 1286, "min_peg_out_amount": 100_000,
        "server_fee_percent_peg_in": 0.1, "server_fee_percent_peg_out": 0.1,
        "elements_fee_rate": 0.000001, "bitcoin_fee_rates": [["value": 2.5]]
    ]

    func testPayoutFeesAndLiveMinimum() throws {
        let terms = try SideSwapTerms(direction: .pegIn, status: status, values: [
            "PegInWalletBalance": ["available": 40_000], "PegInMinAmount": ["min_amount": 2500]
        ])
        XCTAssertEqual(terms.liquidRate, 0.1)
        XCTAssertEqual(terms.minimum, 2500)
        XCTAssertThrowsError(try terms.quote(amount: 2499))
        let preview = try terms.quote(amount: 50_500)
        XCTAssertEqual(preview.service, 50)
        XCTAssertEqual(preview.payoutFee, 286)
        XCTAssertEqual(preview.credit, 50_164)
        XCTAssertEqual(preview.withinHotBalance, false)
        let reverse = try SideSwapTerms(direction: .pegOut, status: status, values: [:])
        XCTAssertEqual(try reverse.quote(amount: 100_000).credit, 99_547)
    }

    func testWebSocketResponseMatching() throws {
        let requests = [SideSwapClient.Request(method: "server_status")]
        let request = try JSON.parse(Data(requests[0].encode(id: 1).utf8))
        XCTAssertTrue(request["params"] is NSNull)
        var response = SideSwapClient.Response()
        let notification: JSONObject = [
            "method": "subscribed_value", "params": ["value": ["PegOutMinAmount": ["min_amount": 123]]]
        ]
        try response.receive(JSON.encode(notification), requests: requests)
        XCTAssertEqual((response.values["PegOutMinAmount"] as? JSONObject)?.sats("min_amount"), 123)
        let reply = try JSON.encode(["id": 1, "result": status] as JSONObject)
        try response.receive(reply, requests: requests)
        XCTAssertThrowsError(try response.receive(reply, requests: requests))
        XCTAssertThrowsError(try response.receive(JSON.encode(["id": 2, "result": status] as JSONObject), requests: requests))
    }

    func testOrderBindsDestinationsAndTracksSeparateOutputs() async throws {
        let terms = try SideSwapTerms(direction: .pegOut, status: status, values: [:])
        let quote = try terms.quote(amount: 110_000)
        let client = SideSwapClient { requests, _ in
            let request = try XCTUnwrap(requests.first)
            XCTAssertEqual(request.params?["peg_in"] as? Bool, false)
            switch request.method {
            case "peg":
                XCTAssertEqual(request.params?["recv_addr"] as? String, "recipient")
                return .init(results: [1: ["order_id": "id", "peg_addr": "funding"]])
            case "peg_status":
                XCTAssertEqual(request.params?["order_id"] as? String, "id")
                return .init(results: [1: ["order_id": "id", "peg_in": false, "addr": "funding",
                                          "addr_recv": "recipient", "list": []]])
            default: throw WalletError.invalidRequest
            }
        }
        var order = try await client.create(quote, destination: "recipient")
        XCTAssertTrue(order.canFund)
        var status: JSONObject = ["order_id": "id", "peg_in": false, "addr": "funding",
                                  "addr_recv": "other", "list": []]
        XCTAssertThrowsError(try order.update(status))
        status["addr_recv"] = "recipient"
        let txid = String(repeating: "22", count: 32)
        var first: JSONObject = ["vout": 1, "tx_hash": txid, "tx_state": "Detected", "amount": 110_000]
        var second = first
        second["vout"] = 2
        status["list"] = [first, second]
        try order.update(status)
        XCTAssertEqual(order.deposits.count, 2)
        XCTAssertFalse(order.canFund)
        XCTAssertFalse(order.completed)
        first["tx_state"] = "Done"
        first["payout_txid"] = String(repeating: "11", count: 32)
        first["payout"] = 109_537
        status["list"] = [first]
        try order.update(status)
        XCTAssertTrue(order.completed)
        XCTAssertEqual(try JSONDecoder().decode(SideSwapOrder.self, from: JSONEncoder().encode(order)), order)
    }

    func testMaximumDepositUsesBuiltTransactionAndCannotFundTwice() throws {
        let terms = try SideSwapTerms(direction: .pegOut, status: status, values: [:])
        let quote = try terms.quote(amount: 110_000)
        var order = try SideSwapOrder(response: ["order_id": "id", "peg_addr": "funding"],
                                      quote: quote, destination: "recipient")
        let payment = LiquidRecipient(address: "funding", asset: LiquidAsset.bitcoin, amount: 109_950)
        let tx = LiquidReview(identifier: "fixture", pset: "AQI=", fee: 50, recipients: [payment],
                              inputs: ["input"], raw: Data([1]), txid: "txid")
        let funding = SwapFunding.liquid(tx)
        XCTAssertThrowsError(try order.recordProposal(funding, rate: 0.1, maximum: false, selected: []))
        try order.recordProposal(funding, rate: 0.1, maximum: true, selected: [])
        XCTAssertEqual(order.quote.amount, 109_950)
        XCTAssertEqual(order.fundingFee, 50)
        try order.reserveFunding(funding)
        XCTAssertFalse(order.canFund)
        XCTAssertEqual(order.fundingInputs, ["input"])
        var wallet = WalletRecord(name: "Swap", source: .liquid("fixture"))
        wallet.swaps = [order]
        let bytes = try JSONEncoder().encode(wallet)
        var restored = try JSONDecoder().decode(WalletRecord.self, from: bytes)
        XCTAssertEqual(restored.unavailableCoins, ["input"])
        XCTAssertTrue(restored.unavailableCoins(except: .swap(order.id)).isEmpty)
        XCTAssertEqual(restored.unavailableCoins(except: .swap("other")), ["input"])
        restored.frozen = ["input"]
        XCTAssertEqual(restored.unavailableCoins(except: .swap(order.id)), ["input"])
        restored.frozen = []
        let paymentActivity = Activity(id: "txid", rail: .liquid, delta: -110_000)
        restored.reconcileFunding([paymentActivity], on: .bitcoin)
        XCTAssertEqual(restored.unavailableCoins, ["input"])
        restored.reconcileFunding([paymentActivity], on: .liquid)
        XCTAssertEqual(restored.unavailableCoins, [])
        XCTAssertNil(restored.swaps?.first?.signedProposal)
        XCTAssertNotNil(restored.swaps?.first?.broadcastAt)
        XCTAssertEqual(restored.swaps?.first?.fundingID, "txid")
        XCTAssertThrowsError(try order.reserveFunding(funding))
        XCTAssertThrowsError(try funding.deposited(to: "wrong", direction: .pegOut))
        XCTAssertThrowsError(try funding.deposited(to: "funding", direction: .pegIn))
    }

    func testDisabledAndTorRoutesNeverUseDirectConnection() {
        XCTAssertThrowsError(try SideSwapClient(route: .direct, mode: .tor))
        XCTAssertThrowsError(try SideSwapClient(route: .direct, mode: .disabled))
    }
}
