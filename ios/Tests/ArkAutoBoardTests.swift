import XCTest
@testable import IbisKit

final class ArkAutoBoardTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_750_000_000)

    private func wallet() throws -> WalletRecord {
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        var record = try WalletRecord(name: "Ark", source: .fromWords(phrase, type: .segwit))
        record.enabled.insert(.ark)
        var state = ArkSnapshot()
        state.server = Preferences().arkServer
        state.serverKey = "fixture"
        state.boardMinimum = 10_000
        state.confirmed = 10_000
        state.onchain = 10_000
        state.exitSafety = ArkExitSafety(pending: false, claimable: false, unknown: false)
        record.arkSnapshot = state
        return record
    }

    func testAutoBoardRequiresApprovalForTheSameServerAndAnUnprotectedSpend() throws {
        var record = try wallet()
        let approval = try XCTUnwrap(ArkAutoBoard(try XCTUnwrap(record.arkSnapshot)))
        var settings = Preferences()
        XCTAssertFalse(approval.permits(record, preferences: settings))
        record.autoBoardArk = approval
        XCTAssertTrue(approval.permits(record, preferences: settings))
        settings.biometricSpend = true
        XCTAssertFalse(approval.permits(record, preferences: settings))
        settings.biometricSpend = false
        settings.spendPin = try PINEnvelope.verifier("301205")
        XCTAssertFalse(approval.permits(record, preferences: settings))
        settings.spendPin = nil
        record.arkSnapshot?.serverKey = "changed"
        XCTAssertFalse(approval.permits(record, preferences: settings))
    }

    func testUnknownExitsPendingBalancesAndIncompleteSyncPreventAutomaticBoard() throws {
        var record = try wallet()
        let approval = try XCTUnwrap(ArkAutoBoard(try XCTUnwrap(record.arkSnapshot)))
        record.autoBoardArk = approval
        let edits: [(inout ArkSnapshot) -> Void] = [
            { $0.partial = true }, { $0.exitSafety = .unavailable }, { $0.exitSafety = nil },
            { $0.exiting = 1 }, { $0.exitSafety = ArkExitSafety(pending: false, claimable: true, unknown: false) },
            { $0.confirmed = 9_999 }, { $0.boardMinimum = 10_001 }, { $0.onchain = 10_001 },
            { $0.boards = [ArkBoard(id: "pending", amount: 1, vtxo: "vtxo", movement: 1)] }
        ]
        for edit in edits {
            var changed = record
            var state = try XCTUnwrap(changed.arkSnapshot)
            edit(&state)
            changed.arkSnapshot = state
            XCTAssertFalse(approval.permits(changed, preferences: Preferences()))
        }
        record.arkExitRegistrationPending = true
        XCTAssertFalse(approval.permits(record, preferences: Preferences()))
    }

    func testAttemptCooldownAndNoAutomaticAuthorizationThroughRestore() throws {
        var record = try wallet()
        var approval = try XCTUnwrap(ArkAutoBoard(try XCTUnwrap(record.arkSnapshot)))
        approval.lastAttempt = now
        record.autoBoardArk = approval
        XCTAssertFalse(approval.permits(record, preferences: Preferences(), now: now.addingTimeInterval(59)))
        XCTAssertTrue(approval.permits(record, preferences: Preferences(), now: now.addingTimeInterval(60)))
        let restored = try WalletBackup.parseWallet(WalletBackup.walletObject(record))
        XCTAssertNil(restored.autoBoardArk)
        record.switchArkDatabase(to: UUID(), state: nil, sidecars: nil)
        XCTAssertNil(record.autoBoardArk)
    }
}
