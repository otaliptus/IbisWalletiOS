import BitcoinDevKit
import BreezSdkSpark
import XCTest
@testable import IbisKit

final class SparkExitTests: XCTestCase {
    let wallet = UUID()
    let destination = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"

    private func coin(_ index: UInt32, _ value: UInt64) -> Coin {
        Coin(txid: String(repeating: "fa", count: 32), index: index, value: value, address: "",
             script: Data([0, 20]) + Data(repeating: 1, count: 20), isChange: false, confirmed: true)
    }

    private func terms(_ fee: UInt64 = 1000) -> PrepareRecoverFundsResponse {
        let fees = RecoveryFunding(singleUtxoSats: 10_000, perBranch: [
            PerBranchFunding(leafId: "a", fundingSats: 6_000),
            PerBranchFunding(leafId: "b", fundingSats: 3_000)
        ], strategy: .perBranch)
        let state = ExitChainState(confirmedNodes: [], refunds: [], stoppedLeafIds: [],
                                   unverifiedNodeIds: [], unverifiableConfirmedNodeIds: [])
        return PrepareRecoverFundsResponse(
            leaves: [RecoverFundsLeaf(leafId: "a", valueSats: 5_000, method: .unilateral),
                     RecoverFundsLeaf(leafId: "b", valueSats: 5_000, method: .unilateral)],
            skipped: [], recoverableValueSats: 10_000, totalFeeSats: fee, cooperativeFeeSats: 100,
            cpfpFeeSats: fee - 700, fanoutFeeSats: 200, refundFeeSats: 150, sweepFeeSats: 250,
            funding: fees, feeRateSatPerVbyte: 2, destination: destination, exitChainState: state)
    }

    private func quote(_ fee: UInt64, _ values: [UInt64]) throws -> SparkExitQuote {
        try SparkExitQuote(prepared: terms(fee), funding: values.enumerated().map { coin(UInt32($0.offset), $0.element) },
                           walletID: wallet)
    }

    func testTenPercentMarginNeedsExactlyOneCoinAndSeparatesBitcoinFees() throws {
        let plan = try quote(9_000, [10_000])
        XCTAssertTrue(plan.fundingReady)
        XCTAssertEqual(plan.rule, .single)
        XCTAssertEqual(plan.arrival, 9_500)
        XCTAssertTrue(plan.economic)
        XCTAssertFalse(try quote(9_000, [9_999]).fundingReady)
        XCTAssertFalse(try quote(9_000, [10_000, 10_000]).fundingReady)
        XCTAssertFalse(try quote(10_000, [10_000, 10_000]).economic)
    }

    func testPerBranchRequiresDistinctAdequateInputsInAnyOrder() throws {
        let plan = try quote(9_001, [3_000, 6_000])
        XCTAssertEqual(plan.rule, .perBranch(2))
        XCTAssertEqual(plan.required, 9_000)
        XCTAssertTrue(plan.fundingReady)
        XCTAssertTrue(try quote(9_001, [6_001, 3_000]).fundingReady)
        XCTAssertFalse(try quote(9_001, [15_000]).fundingReady)
        XCTAssertFalse(try quote(9_001, [8_000, 2_000]).fundingReady)
        XCTAssertFalse(try quote(9_001, [2_999, 5_999]).fundingReady)
        let duplicate = coin(1, 7_000)
        XCTAssertFalse(try SparkExitQuote(prepared: terms(9_001), funding: [duplicate, duplicate], walletID: wallet).fundingReady)
    }

    func testCooperativeOnlyNeedsNoBitcoinFundingAndReportsCoverage() throws {
        var data = terms()
        data.funding = nil
        data.cpfpFeeSats = 0
        data.fanoutFeeSats = 0
        data.totalFeeSats = 500
        data.leaves[0].method = .cooperative
        data.leaves[1].method = .cooperative
        data.exitChainState.refunds = [ExitRefund(leafId: "a", state: .swept)]
        data.exitChainState.unverifiedNodeIds = ["n"]
        let plan = try SparkExitQuote(prepared: data, funding: [coin(1, 1_000)], walletID: wallet, fullBalance: 11_001)
        XCTAssertTrue(plan.funding.isEmpty)
        XCTAssertTrue(plan.fundingReady)
        XCTAssertEqual(plan.missingBalance, 1_001)
        XCTAssertEqual(plan.onChainSteps, 1)
        XCTAssertTrue(plan.hasUnverifiedSteps)
        XCTAssertNil(try SparkExitQuote(prepared: data, funding: [], walletID: wallet, fullBalance: 11_000).missingBalance)
    }

    func testRejectsOverflowDuplicateLeavesAndWrongTotal() throws {
        var data = terms()
        data.refundFeeSats = .max
        XCTAssertThrowsError(try SparkExitQuote(prepared: data, funding: [], walletID: wallet))
        data = terms()
        data.leaves[0].leafId = "b"
        XCTAssertThrowsError(try SparkExitQuote(prepared: data, funding: [], walletID: wallet))
        data = terms()
        data.totalFeeSats = 900
        XCTAssertThrowsError(try SparkExitQuote(prepared: data, funding: [], walletID: wallet))
    }

    private func response() throws -> RecoverFundsResponse {
        let parent = "0100000001" + String(repeating: "11", count: 32) + "0000000000ffffffff010100000000000000015100000000"
        let txid = try Transaction(transactionBytes: XCTUnwrap(Data(hex: parent))).computeTxid().description
        let child = "0100000001" + Data(try XCTUnwrap(Data(hex: txid)).reversed()).hex + "0000000000ffffffff010000000000000000015100000000"
        let row = RecoveryTransaction(kind: .node, nodeId: "n", txid: txid, txHex: parent, cpfpTxHex: child,
                                      csvTimelockBlocks: nil, dependsOn: [], status: .ready)
        return RecoverFundsResponse(recoverableValueSats: 10_000, totalFeeSats: 1_000, cooperativeFeeSats: 100,
                                    cpfpFeeSats: 300, fanoutFeeSats: 200, refundFeeSats: 150, sweepFeeSats: 250,
                                    leaves: terms().leaves, failed: [], transactions: [row], fundingInputs: [],
                                    feeRateSatPerVbyte: 2, destination: destination)
    }

    func testBindsResultToReviewedLeavesDestinationAndFee() throws {
        let plan = try quote(1_000, [10_000])
        var result = try response()
        try plan.validateResult(result)
        result.leaves[0].leafId = "other"
        XCTAssertThrowsError(try plan.validateResult(result))
        result = try response()
        result.destination = "other"
        XCTAssertThrowsError(try plan.validateResult(result))
        result = try response()
        result.totalFeeSats += 1
        XCTAssertThrowsError(try plan.validateResult(result))
    }

    func testStatusCheckPreservesSignedChildWhenParentConfirms() throws {
        var reply = try response()
        let plan = try SparkExitPlan(reply, funding: [])
        reply.transactions[0].cpfpTxHex = nil
        XCTAssertThrowsError(try plan.updatingStatuses(from: reply))
        reply.transactions[0].status = .confirmed(blockHeight: 55)
        let updated = try plan.updatingStatuses(from: reply)
        XCTAssertEqual(updated.id, plan.id)
        XCTAssertEqual(updated.transactions[0].status, .confirmed)
        XCTAssertEqual(updated.transactions[0].height, 55)
        XCTAssertEqual(updated.transactions[0].child, plan.transactions[0].child)
        reply.transactions[0].dependsOn = ["new"]
        XCTAssertThrowsError(try plan.updatingStatuses(from: reply))
    }
}
