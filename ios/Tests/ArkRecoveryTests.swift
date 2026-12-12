import Bark
import XCTest
@testable import IbisKit

final class ArkRecoveryTests: XCTestCase {
    private func report(recovered: [String] = [], sats: UInt64 = 0, skipped: [String] = [],
                        failed: [String] = [], foreign: [String] = [], abandoned: [String] = [],
                        exited: [String] = [], missing: [String] = []) -> RecoveryReport {
        func bucket(_ ids: [String]) -> RecoveryBucket { RecoveryBucket(vtxoIds: ids, totalSats: 0) }
        return RecoveryReport(recovered: RecoveryBucket(vtxoIds: recovered, totalSats: sats),
                              skipped: bucket(skipped), foreign: bucket(foreign), failed: bucket(failed),
                              exited: bucket(exited), notFound: bucket(missing), abandoned: bucket(abandoned),
                              isComplete: failed.isEmpty && foreign.isEmpty && abandoned.isEmpty)
    }

    func testOpeningExistingGeneratedAndRestoredWallets() throws {
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        var record = WalletRecord(name: "New", source: try .fromWords(phrase, type: .segwit))
        record.arkGeneratedHere = true
        XCTAssertFalse(ArkKeyHistory(record: record).shouldScan(existing: false))
        let restored = try WalletBackup.parseWallet(WalletBackup.walletObject(record))
        let history = ArkKeyHistory(record: restored)
        XCTAssertTrue(history.shouldScan(existing: false))
        XCTAssertFalse(history.shouldScan(existing: true))
        XCTAssertEqual(history.recoveryGap, 1024)
        record.recordArkKey(4)
        XCTAssertEqual(ArkKeyHistory(record: record).recoveryGap, 250)
        record.recordArkKey(500)
        XCTAssertEqual(ArkKeyHistory(record: record).recoveryGap, 508)
        record.recordArkKey(.max)
        XCTAssertEqual(ArkKeyHistory(record: record).recoveryGap, 1024)
        XCTAssertTrue(ArkKeyHistory(record: record).shouldScan(existing: false))
        XCTAssertFalse(ArkKeyHistory(record: record).shouldScan(existing: true))
    }

    func testOpeningStatusAndLiveProgressDoNotForgetUnresolvedOutputs() throws {
        XCTAssertNil(ArkRecovery.opened(.notRun, expected: false, prior: nil))
        XCTAssertEqual(ArkRecovery.opened(.notRun, expected: true, prior: nil)?.issue, .notStarted)
        XCTAssertEqual(ArkRecovery.opened(.failed(message: "offline"), expected: true, prior: nil)?.issue, .notStarted)
        let initial = report(failed: ["a", "b"])
        var state = try XCTUnwrap(ArkRecovery.opened(.inProgress(report: initial), expected: true, prior: nil))
        state.updatePending(report(recovered: ["a"], sats: 500, failed: ["b"]))
        XCTAssertEqual(state.issue, .pending)
        state.updatePending(nil)
        XCTAssertNil(state.issue)
        XCTAssertFalse(state.complete)
        XCTAssertEqual(state.retryIDs, ["b"])
        state = state.merging(report(recovered: ["b"], sats: 20), retried: [" b "])
        XCTAssertTrue(state.complete)
        XCTAssertEqual(state.recovered, 520)
        XCTAssertEqual(ArkRecovery.opened(.notRun, expected: false, prior: state), state)
        state.checkImport(hasLiveFunds: false)
        XCTAssertFalse(state.complete)
        XCTAssertEqual(state.issue, .notApplied)
        state.checkImport(hasLiveFunds: true)
        XCTAssertTrue(state.complete)
    }

    func testPartialRetryPreservesOtherBucketsAndAvoidsDoubleCounting() throws {
        let opening = report(recovered: ["a"], sats: 500, skipped: ["spent"], failed: ["b", "c"],
                             foreign: ["d"], abandoned: ["e"], exited: ["exit"], missing: ["unknown"])
        let state = ArkRecovery(opening)
        let retry = report(recovered: ["b", "d"], sats: 350)
        let updated = state.merging(retry, retried: ["b", "d", "b", "c"])
        XCTAssertEqual(updated.recoveredIDs, ["a", "b", "d"])
        XCTAssertEqual(updated.recovered, 850)
        XCTAssertEqual(updated.failed, ["c"])
        XCTAssertEqual(updated.retryIDs, ["c", "e"])
        XCTAssertEqual(updated.skipped, ["spent"])
        XCTAssertEqual(updated.exited, ["exit"])
        XCTAssertEqual(updated.missing, ["unknown"])
        XCTAssertFalse(updated.complete)
        let repeated = updated.merging(retry, retried: ["b", "d"])
        XCTAssertEqual(repeated.recoveredIDs, updated.recoveredIDs)
        XCTAssertEqual(repeated.recovered, 850)
        let finished = repeated.merging(report(skipped: ["c"], exited: ["e"]), retried: ["c", "e"])
        XCTAssertTrue(finished.complete)
        XCTAssertEqual(finished.exited, ["exit", "e"])
        XCTAssertEqual(finished.skipped, ["spent", "c"])
        let encoded = try JSONEncoder().encode(finished)
        XCTAssertEqual(try JSONDecoder().decode(ArkRecovery.self, from: encoded), finished)
        let old = Data(#"{"recovered":500,"missing":["x"],"failed":["b"],"complete":false}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(ArkRecovery.self, from: old).retryIDs, ["b"])
    }

    func testRescanRequiresEachRecoveredOutputInLiveWallet() {
        var result = ArkRecovery(report(recovered: ["a", "b"], sats: 100))
        result.checkRescan(held: ["a", "unrelated"])
        XCTAssertEqual(result.recoveredIDs, ["a"])
        XCTAssertFalse(result.complete)
        XCTAssertEqual(result.issue, .notApplied)
        XCTAssertEqual(result.retryIDs, ["b"])
        XCTAssertEqual(result.approximateAmount, true)
    }

    func testDeletionRequiresAllExitsToBeAccountedFor() throws {
        var record = WalletRecord(name: "Protected", source: .address("1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"))
        record.arkSnapshot = ArkSnapshot()
        record.arkSnapshot?.recovery = ArkRecovery(report(exited: ["missing-exit"]))
        var profile = Profile()
        try profile.add(record)
        XCTAssertThrowsError(try profile.remove(record.id))
        XCTAssertEqual(profile.currentID, record.id)
        profile.wallets[0].arkSnapshot?.recovery = nil
        profile.wallets[0].arkSnapshot?.exiting = 1
        XCTAssertThrowsError(try profile.remove(record.id))
        profile.wallets[0].arkSnapshot?.exiting = 0
        profile.wallets[0].arkExitRegistrationPending = true
        XCTAssertThrowsError(try profile.remove(record.id))
        profile.wallets[0].arkExitRegistrationPending = nil
        profile.wallets[0].arkSignedClaim = Data([1])
        XCTAssertThrowsError(try profile.remove(record.id))
        profile.wallets[0].arkSignedClaim = nil
        try profile.remove(record.id)
        XCTAssertTrue(profile.wallets.isEmpty)
        XCTAssertNil(profile.currentID)
    }

    func testReceiveVerificationBindsWalletGenerationAndLiveFingerprint() throws {
        var record = WalletRecord(name: "Cold", source: .address("legacy"))
        var state = ArkSnapshot()
        XCTAssertNil(ArkSessionIdentity(record, state: state))
        XCTAssertThrowsError(try ArkKeyHistory.verify(fingerprint: "", bound: nil))
        XCTAssertThrowsError(try ArkKeyHistory.verify(fingerprint: "ffffee01", bound: "ffffee02"))
        state.seedFingerprint = try ArkKeyHistory.verify(fingerprint: " FFFFEE01 ", bound: "ffffee01")
        let live = try XCTUnwrap(ArkSessionIdentity(record, state: state))
        XCTAssertEqual(live, ArkSessionIdentity(record, state: state))
        record.arkGeneration = UUID()
        XCTAssertNotEqual(live, ArkSessionIdentity(record, state: state))
        record.arkGeneration = nil
        record.id = UUID()
        XCTAssertNotEqual(live, ArkSessionIdentity(record, state: state))
    }
}
