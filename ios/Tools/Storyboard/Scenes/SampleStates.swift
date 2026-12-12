#if DEBUG && targetEnvironment(simulator)
import SwiftUI
@testable import IbisKit

/// Display-only data. No SDK sessions, service accounts or submissions.
/// These frames are identified separately from the end-to-end UI test captures.
extension ScreenBook {
    var watchAddress: String { "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4" }

    func liquidReview() async throws {
        guard let wallet = model.liquid, let current = model.current else { throw WalletError.walletRequired }
        let deposit = try await wallet.address(3)
        let payment = LiquidRecipient(address: deposit, asset: LiquidAsset.bitcoin, amount: 125_000)
        let review = LiquidReview(
            identifier: "example", pset: Data("preview only".utf8).base64EncodedString(),
            fee: 210, recipients: [payment], inputs: [String(repeating: "ab", count: 32) + ":0"], raw: nil, txid: nil
        )
        try await detail("liquid-review", LiquidReviewView(initial: review, label: ""))
        let terms = try SideSwapTerms(direction: .pegOut, status: [
            "min_peg_out_amount": 10_000, "server_fee_percent_peg_out": 0.1
        ], values: [:])
        var order = try SideSwapOrder(response: ["order_id": "Example", "peg_addr": deposit],
                                      quote: terms.quote(amount: 125_000), destination: watchAddress)
        order.fundingFee = review.fee
        let plan = SwapReview(order: order, funding: .liquid(review), epoch: model.networkID, walletID: current.id, route: .direct)
        model.status = .online
        try await detail("swap-review", Page("Swap") {
            SwapReviewPanel(plan: plan, onEdit: {}, onChange: { _ in }, onSent: { _ in })
        })
        model.status = .offline
        try await detail("swap-history", Page("Swap") { SwapHistoryCard(order: order, onResume: {}) })
    }

    func sparkDeposit() async throws {
        let deposit = SparkDeposit(.init(
            txid: String(repeating: "fa", count: 32), vout: 2, amountSats: 10_000, isMature: false,
            refundTx: nil, refundTxId: nil, refundState: nil, claimError: nil, instantClaimStatus: nil, maxClaimFee: nil
        ))
        model.sparkState.deposits = [deposit]
        model.status = .online
        try await detail("spark-deposits", SparkDepositsView())
        try await detail("spark-claim", SparkDepositView(depositID: deposit.id))
        model.status = .offline
    }

    func arkCoins() async throws {
        let json = """
        {
          "id": "\(String(repeating: "cc", count: 32)):0",
          "amount": 20000, "expiry": 880300, "kind": "pubkey", "depth": 2,
          "registered": true, "state": "Spendable", "spendable": true, "manuallyLocked": false
        }
        """
        model.arkState.coins = [try JSONDecoder().decode(ArkCoin.self, from: Data(json.utf8))]
        model.arkState.tip = 880_000
        model.arkState.recovery = .opened(.notRun, expected: true, prior: nil)
        model.status = .online
        try await detail("ark-coins", ArkCoinsView())
        try await detail("ark-exit-ready", ArkExitView())
        model.status = .offline
    }
}
#endif
