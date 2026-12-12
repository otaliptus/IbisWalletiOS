import Bark
import XCTest
@testable import IbisKit

final class ArkTests: XCTestCase {
    func testMultiSendAcceptsOnlyPositiveArkPayments() throws {
        let address = "ark1qtestaddressonly"
        let entry = Recipient(address: address + "?amount=0.0001&label=Coffee", amount: nil)
        let parsed = try ArkTransfer.batchRecipient(entry)
        XCTAssertEqual(parsed.address, address)
        XCTAssertEqual(parsed.amount, 10_000)
        for input in [
            Recipient(address: address, amount: 0),
            Recipient(address: address, amount: nil),
            Recipient(address: entry.address, amount: 1),
            Recipient(address: "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa", amount: 10_000),
            Recipient(address: "spark1qqexamplepaymentrequest", amount: 10_000),
        ] { XCTAssertThrowsError(try ArkTransfer.batchRecipient(input)) }
    }

    func testInterruptedBatchNeverIncludesCompletedRecipientsInRetry() throws {
        for failure in ["timeout", "connection reset by peer", "", "vtxo is not spendable"] {
            let error = ArkBatchInterruption.failure(failure)
            let stopped = ArkBatchInterruption(completed: 2, total: 4, error: error)
            XCTAssertTrue(stopped.uncertain)
            XCTAssertEqual(stopped.skipped, 1)
            XCTAssertEqual(try stopped.remaining(["A", "B", "C", "D"]), ["C", "D"])
            XCTAssertThrowsError(try stopped.remaining(["A", "B", "C"]))
        }
        for failure in ["Insufficient funds", "invalid address", "No route to destination", "Expired invoice"] {
            let error = ArkBatchInterruption.failure(failure)
            let stopped = ArkBatchInterruption(completed: 1, total: 2, error: error)
            XCTAssertFalse(stopped.uncertain)
            XCTAssertEqual(stopped.skipped, 0)
            XCTAssertEqual(try stopped.remaining(["A", "B"]), ["B"])
        }
    }

    private func coin(_ id: String, _ amount: UInt64, expiry: UInt32) -> ArkCoin {
        ArkCoin(Vtxo(id: id, amountSats: amount, expiryHeight: expiry, kind: "pubkey", state: .spendable,
                     exitDepth: 0, exitTxWeightWu: 0, registered: true))
    }

    func testRebuildReceiveKeysAndPreserveAndroidIndex() async throws {
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        var record = WalletRecord(name: "Ark", source: try .fromWords(phrase, type: .segwit))
        record.recordArkKey(12)
        record.recordArkKey(4)
        let board = String(repeating: "f", count: 64)
        record.recordArkFunding([board, "bad"])
        record.labels[.ark].addresses["ark1sample"] = "One"
        let entry = try WalletBackup.walletObject(record)
        let wallet = try WalletBackup.parseWallet(entry)
        XCTAssertEqual(wallet.arkFundingIDs, [board])
        let keys = ArkKeyHistory(record: wallet)
        XCTAssertEqual(keys.highest, 12)
        var current: UInt32 = 0
        try await keys.rebuild(mint: { defer { current += 1 }; return current }, peek: { _ in "ark1other" })
        XCTAssertEqual(current, 21)
        var alreadyAhead: UInt32 = 60
        try await keys.rebuild(mint: { defer { alreadyAhead += 1 }; return alreadyAhead },
                               peek: { $0 == 8 ? "ark1sample" : "ark1other" })
        XCTAssertEqual(alreadyAhead, 61)

        record.arkMaxKeyIndex = .max
        do {
            try await ArkKeyHistory(record: record).rebuild(mint: { 0 }, peek: { _ in "ark1other" })
            XCTFail("An unbounded key allocation must be rejected")
        } catch { XCTAssertEqual(error as? WalletError, .arkKeyRecovery) }
    }

    func testRecoverLegacyArkLabelOnlyWhenDerivedByThisWallet() async throws {
        var record = WalletRecord(name: "Old", source: .address("legacy"))
        record.labels[.ark].addresses["ARK1KNOWN"] = "Older address"
        let keys = ArkKeyHistory(record: record)
        var index: UInt32 = 2
        try await keys.rebuild(mint: { defer { index += 1 }; return index }, peek: { _ in "ark1foreign" })
        XCTAssertEqual(index, 3)
        try await keys.rebuild(mint: { defer { index += 1 }; return index },
                               peek: { $0 == 3 ? "ark1known" : "ark1other" })
        XCTAssertEqual(index, 12)
    }

    func testFundingExpiry() {
        XCTAssertNil(ArkBoardQuote.expiry(tip: 0, lifetime: 600))
        XCTAssertNil(ArkBoardQuote.expiry(tip: .max, lifetime: 600))
        XCTAssertEqual(ArkBoardQuote.expiry(tip: 100, lifetime: 600), 532)
        XCTAssertEqual(ArkBoardQuote.expiry(tip: 100, lifetime: 400), 484)
        XCTAssertEqual(ArkBoardQuote.expiry(tip: 100, lifetime: 5), 101)
    }

    func testAndroidExitPlan() throws {
        let fee = ExitFeeInfo(feeRateSatPerKwu: 250, totalFeeSats: 225)
        let parent = ExitTransactionInfo(txid: "parent", txHex: "11")
        let child = PresignedExitChild(txid: "child", txHex: "22", feeInfo: fee)
        let package = PresignedExitPackage(vtxoId: "a", exit: parent, child: child)
        let exit = PresignedExit(vtxoId: "a", status: .fullySigned(exitedInWave: 0, feeInfo: fee), unsigned: [])
        let plan = PresignedExits(exits: [exit], waves: [PresignedWave(packages: [package], inMempool: [])])
        let data = try ArkExitFile.encode(plan, ids: ["a"], tip: nil, rate: 1)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["format"] as? String, "ibis-ark-presigned-exit")
        XCTAssertTrue(json["chainTipHeight"] is NSNull)
        let waves = try XCTUnwrap(json["waves"] as? [[String: Any]])
        let packages = try XCTUnwrap(waves.first?["packages"] as? [[String: Any]])
        let parsed = try XCTUnwrap(packages.first?["child"] as? [String: Any])
        XCTAssertEqual(parsed["txid"] as? String, "child")
        XCTAssertEqual(parsed["feeSats"] as? Int, 225)
    }

    func testTargetSelectionExcludesFrozenOutputs() {
        let earliest = coin("a", 1600, expiry: 1200)
        let later = coin("b", 2400, expiry: 1300)
        let frozen = ArkCoin(Vtxo(id: "c", amountSats: 3200, expiryHeight: 1200, kind: "pubkey",
                                  state: .locked(holder: nil), exitDepth: 0, exitTxWeightWu: 0, registered: true))
        var state = ArkSnapshot()
        state.coins = [earliest, later, frozen]
        state.firstExpiry = 1200
        state.nextRefresh = 1073
        state.tip = 1000
        XCTAssertTrue(state.autoRefreshCoins.isEmpty)
        state.tip = 1001
        XCTAssertEqual(state.autoRefreshCoins, [earliest])
        state.due = ["b", "c"]
        XCTAssertEqual(state.autoRefreshCoins, [later])
        state.tip = 1100
        XCTAssertEqual(state.autoRefreshCoins, [later])
    }

    func testBudgetUsesUTCMidnightAndAttemptCooldown() throws {
        let midnight = Date(timeIntervalSince1970: 20_000 * 86_400)
        let before = midnight.addingTimeInterval(-1)
        var budget = ArkRefreshBudget()
        try budget.reserve(4800, now: before)
        XCTAssertFalse(budget.canAttempt(at: midnight))
        XCTAssertTrue(budget.canAttempt(at: before.addingTimeInterval(900)))
        budget.lastFailure = true
        XCTAssertTrue(budget.canAttempt(at: before.addingTimeInterval(120)))
        try budget.reserve(200, now: midnight)
        XCTAssertEqual(budget.spent, 200)
    }

    func testCredentialsPreservePassphrase() throws {
        let plain = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        let normal = try ArkCredentials(plain)
        XCTAssertEqual(normal.mnemonicOrSeed, plain.words)
        XCTAssertEqual(normal.onchainWords, plain.words)
        let protected = try RecoveryPhrase(plain.words, passphrase: "TREZOR")
        let credentials = try ArkCredentials(protected)
        XCTAssertEqual(credentials.mnemonicOrSeed, try protected.seed().hex)
        XCTAssertNil(credentials.onchainWords)
    }

    func testEndpointPolicy() throws {
        let explorer = "https://explorer.example/api/"
        let endpoints = try ArkEndpoints(server: " https://asp.example/ ", explorer: explorer)
        XCTAssertEqual(endpoints.server, "https://asp.example")
        XCTAssertEqual(endpoints.explorer, "https://explorer.example/api")
        XCTAssertEqual(endpoints.config.autoRefreshStrategy, .disabled)
        XCTAssertEqual(endpoints.config.daemonManualSync, true)
        for invalid in ["http://asp.example", "https://user@asp.example", "https://asp.example?q=x", "ftp://example.com"] {
            XCTAssertThrowsError(try ArkEndpoints(server: invalid, explorer: explorer))
        }
    }

    func testMaximumAmountIncludesFee() async throws {
        let (amount, quote) = try await ArkWallet.maximum(budget: 10_000) { value in
            FeeEstimate(grossAmountSats: value + 123, feeSats: 123, netAmountSats: value, vtxosSpent: ["selection"])
        }
        XCTAssertEqual(amount, 9877)
        XCTAssertEqual(quote.grossAmountSats, 10_000)
    }

    func testScheduledFeeUsesFractionalSumAndExpiryTier() throws {
        let terms = RefreshFees(baseFeeSats: 3, ppmExpiryTable: [
            PpmExpiryFeeEntry(expiryBlocksThreshold: 40, ppm: 2000),
            PpmExpiryFeeEntry(expiryBlocksThreshold: 10, ppm: 1000)
        ])
        let coins = [coin("a", 321, expiry: 120), coin("b", 200, expiry: 140), coin("c", 1_000, expiry: 105)]
        XCTAssertEqual(try ArkRenewal.fee(coins, at: 100, terms: terms), 4)
        XCTAssertEqual(try ArkRenewal.fee(coins, at: 95, terms: terms), 5)
        XCTAssertThrowsError(try ArkRenewal.fee(coins, at: 105, terms: terms))
        var state = ArkSnapshot()
        state.firstExpiry = 105
        state.tip = 100
        state.nextRefresh = 97
        XCTAssertNil(state.scheduledHeight(for: coins))
        XCTAssertEqual(state.scheduledHeight(for: [coins[0], coins[1]]), 112)
    }

    func testRefreshBudgetRejectsClockRollbackAndOverspending() throws {
        var budget = ArkRefreshBudget()
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        XCTAssertThrowsError(try budget.reserve(5001, now: date))
        for _ in 0..<5 { try budget.reserve(5000, now: date) }
        XCTAssertThrowsError(try budget.reserve(1, now: date))
        XCTAssertThrowsError(try budget.reserve(1, now: date.addingTimeInterval(-86_400)))
        try budget.reserve(1, now: date.addingTimeInterval(86_400))
        XCTAssertEqual(budget.spent, 1)
    }
}
