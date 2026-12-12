import Foundation
import SQLite3
import XCTest
@testable import IbisKit

private final class TestKeys: KeyStorage {
    var values = [String: Data]()
    var rejectWrites = false
    func get(_ id: String, reason: String?) throws -> Data? { values[id] }
    func put(_ bytes: Data, id: String, biometric: Bool) throws {
        if rejectWrites { throw WalletError.storage }
        values[id] = bytes
    }
    func delete(_ id: String?) throws {
        if let id { values[id] = nil } else { values.removeAll() }
    }
}

final class VaultTests: XCTestCase {
    private let secondary = WalletRecord(name: "Travel", source: .address("1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"))

    func testClipboardTimingAndShuffledKeypadPersistOutsideTheProfile() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keys = TestKeys()
        let vault = Vault(directory: folder, keys: keys)
        let opened = try await vault.openAutomatic()
        let owner = try XCTUnwrap(opened)
        let initial = try await vault.configuration()
        XCTAssertFalse(initial.randomizePINPad)
        XCTAssertEqual(initial.clipboardMode, .onClose)

        let events: [(ClipboardMode, Bool, Bool, Bool)] = [
            (.disabled, false, false, false), (.onLock, true, false, false),
            (.onClose, false, true, false), (.onLockAndClose, true, true, false),
            (.whenMinimized, true, true, true),
        ]
        for (mode, lock, close, minimize) in events {
            try await vault.configure(.clipboard(mode), session: owner.session)
            let config = try await vault.configuration()
            XCTAssertEqual(config.clipboardMode, mode)
            XCTAssertEqual(mode.clearsOnLock, lock)
            XCTAssertEqual(mode.clearsOnClose, close)
            XCTAssertEqual(mode.clearsInBackground, minimize)
        }
        try await vault.configure(.randomizePINPad(true), session: owner.session)
        let next = Vault(directory: folder, keys: keys)
        let settings = try await next.configuration()
        XCTAssertTrue(settings.randomizePINPad)
        XCTAssertEqual(settings.clipboardMode, .whenMinimized)
        for enabled in [false, true] {
            var old = AccessPolicy()
            old.clearClipboard = enabled
            let restored = try JSONDecoder().decode(AccessPolicy.self, from: JSONEncoder().encode(old))
            XCTAssertEqual(restored.effectiveClipboardMode, enabled ? .whenMinimized : .disabled)
            XCTAssertNil(restored.randomizePINPad)
        }
    }

    func testLockAppearanceSurvivesRelaunchWithoutExposingEitherProfile() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keys = TestKeys()
        let vault = Vault(directory: folder, keys: keys)
        let opened = try await vault.openAutomatic()
        let owner = try XCTUnwrap(opened)
        var profile = owner.profile
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        try profile.add(WalletRecord(name: "Household", source: .fromWords(phrase, type: .segwit)))
        profile.preferences.language = "es"
        profile.preferences.theme = .amoled
        profile.preferences.typeface = .atkinson
        profile.preferences.sparkAPIKey = "fixture-only"
        profile.preferences.feeURL = "https://private.example"
        try await vault.save(profile, session: owner.session)
        try await vault.configure(.pin("100001"), session: owner.session)
        try await vault.configure(.addDuress(pin: "200002", wallet: DuressWallet(secondary)), session: owner.session)
        await vault.lock()

        let relaunched = Vault(directory: folder, keys: keys)
        let config = try await relaunched.configuration()
        XCTAssertEqual(config.appearance, LockAppearance(profile.preferences))
        let locked = config.appearance.lockedProfile
        XCTAssertTrue(locked.wallets.isEmpty)
        XCTAssertNil(locked.currentID)
        XCTAssertTrue(locked.preferences.sparkAPIKey.isEmpty)
        XCTAssertTrue(locked.preferences.feeURL.isEmpty)
        let decoy = try await relaunched.openPIN("200002")
        var travel = decoy.profile
        travel.preferences.language = "fr"
        try await relaunched.save(travel, session: decoy.session)
        await relaunched.lock()
        let after = try await relaunched.configuration()
        XCTAssertEqual(after.appearance.language, "es")
        try await relaunched.erase()
        let clear = try await relaunched.configuration()
        XCTAssertEqual(clear.appearance, LockAppearance())
    }

    func testBiometricOnlyOwnerCanConfigureAndReopenDuressWallet() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keys = TestKeys()
        let vault = Vault(directory: folder, keys: keys)
        let unlocked = try await vault.openAutomatic()
        let main = try XCTUnwrap(unlocked)
        var profile = main.profile
        let owner = WalletRecord(name: "Main", source: .address("1BoatSLRHtKNngkdXEeobR76b53LETtpyT"))
        try profile.add(owner)
        try await vault.save(profile, session: main.session)
        let create = Vault.Change.addDuress(pin: "200002", wallet: DuressWallet(secondary))
        do {
            try await vault.configure(create, session: main.session)
            XCTFail("No owner lock")
        } catch { XCTAssertEqual(error as? WalletError, .invalidPin) }
        try await vault.configure(.biometrics(true), session: main.session)
        try await vault.configure(create, session: main.session)
        for change in [Vault.Change.biometrics(false), .pin("200002"), .wipe("400004"), .threshold(1)] {
            do {
                try await vault.configure(change, session: main.session)
                XCTFail("Must preserve the only owner unlock and keep wipe PIN-only")
            } catch { XCTAssertEqual(error as? WalletError, .invalidPin) }
        }
        await vault.lock()
        let relaunched = Vault(directory: folder, keys: keys)
        let config = try await relaunched.configuration()
        XCTAssertFalse(config.hasPIN)
        XCTAssertTrue(config.acceptsUnlockPIN)
        XCTAssertTrue(config.biometrics)
        XCTAssertFalse(config.promptsForBiometrics)
        XCTAssertTrue(config.biometricsOnClear)
        let automatic = try await relaunched.openAutomatic()
        XCTAssertNil(automatic)
        let other = try await relaunched.openPIN("200002")
        XCTAssertTrue(other.session.decoy)
        XCTAssertEqual(other.profile.current?.source, secondary.source)
        let verified = try await relaunched.verifyOwner(session: other.session, pin: "200002")
        XCTAssertTrue(verified)
        await relaunched.lock()
        let real = try await relaunched.openBiometric(reason: "Test")
        XCTAssertEqual(real.profile.current?.id, owner.id)
        try await relaunched.configure(.pin("100001"), session: real.session)
        try await relaunched.configure(.pin(nil), session: real.session)
        try await relaunched.configure(.removeDuress, session: real.session)
        let normal = try await relaunched.configuration()
        XCTAssertTrue(normal.promptsForBiometrics)
        XCTAssertFalse(normal.biometricsOnClear)
        XCTAssertFalse(normal.acceptsUnlockPIN)
        try await relaunched.configure(.biometrics(false), session: real.session)
    }

    func testSecondarySetupRequiresDifferentWalletAndRollsBackOnFailure() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keys = TestKeys()
        let vault = Vault(directory: folder, keys: keys)
        let automatic = try await vault.openAutomatic()
        let main = try XCTUnwrap(automatic)
        let change = Vault.Change.addDuress(pin: "200002", wallet: DuressWallet(secondary))
        try await vault.configure(.pin("100001"), session: main.session)
        do {
            try await vault.configure(change, session: main.session)
            XCTFail("No primary wallet")
        } catch { XCTAssertEqual(error as? WalletError, .walletRequired) }
        var owner = main.profile
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        try owner.add(WalletRecord(name: "Owner", source: try .fromWords(phrase, type: .segwit)))
        try await vault.save(owner, session: main.session)
        let duplicate = WalletRecord(name: "Other", source: try .fromWords(phrase, type: .taproot))
        XCTAssertThrowsError(try DuressWallet(duplicate).profile(for: owner))
        keys.rejectWrites = true
        do {
            try await vault.configure(change, session: main.session)
            XCTFail("Simulated Keychain failure")
        } catch { XCTAssertEqual(error as? WalletError, .storage) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(component: "secondary.ibis").path))
        keys.rejectWrites = false
        let config = try await vault.configuration()
        XCTAssertFalse(config.hasDuress)
        try await vault.configure(change, session: main.session)
        do {
            try await vault.configure(change, session: main.session)
            XCTFail("Setup cannot overwrite an existing profile")
        } catch { XCTAssertEqual(error as? WalletError, .invalidPin) }
        let restored = try await vault.openPIN("100001")
        XCTAssertEqual(restored.profile.current?.source.recovery, phrase)
    }

    func testArkRecoveryStagesSeparateGenerationAndExcludesFolderFromFullBackup() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = Vault(directory: root, keys: TestKeys())
        let automatic = try await vault.openAutomatic()
        let session = try XCTUnwrap(automatic).session
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        var record = WalletRecord(name: "Ark", source: try .fromWords(phrase, type: .segwit))
        record.enabled.insert(.ark)
        record.autoBackupArk = true
        record.autoRefreshArk = true
        record.arkBackupFolder = Data("private-bookmark".utf8)
        let current = try await vault.arkDirectory(for: record, session: session)
        let folder = current.appending(component: "wallet")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(folder.appending(component: "db.sqlite").path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE example (value INTEGER)", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let data = try await vault.exportArk(record, session: session)
        let recovered = try await vault.stageArk(data, current: record, session: session)
        let staged = try await vault.arkDirectory(for: recovered, session: session)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appending(component: "db.sqlite").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.appending(path: "wallet/db.sqlite").path))
        XCTAssertNotEqual(current, staged)
        XCTAssertNotNil(recovered.arkRollback)
        XCTAssertEqual(recovered.autoRefreshArk, false)
        XCTAssertEqual(recovered.autoBackupArk, false)
        let output = try JSONSerialization.data(withJSONObject: WalletBackup.walletObject(recovered))
        XCTAssertNil(output.range(of: Data("arkBackupFolder".utf8)))
        XCTAssertNil(output.range(of: Data("arkGeneration".utf8)))
        XCTAssertNil(output.range(of: Data("arkData".utf8)))
        await vault.lock()
        do {
            _ = try await vault.exportArk(recovered, session: session)
            XCTFail("Locked session exported a database")
        } catch { XCTAssertEqual(error as? WalletError, .locked) }
    }

    func testArkRebuildKeepsOriginalAndRejectsExitLoss() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = Vault(directory: root, keys: TestKeys())
        let automatic = try await vault.openAutomatic()
        let session = try XCTUnwrap(automatic).session
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        var record = WalletRecord(name: "Ark", source: try .fromWords(phrase, type: .segwit))
        record.enabled.insert(.ark)
        record.arkSnapshot = ArkSnapshot()
        record.arkSnapshot?.seedFingerprint = "abcd1234"
        record.arkSnapshot?.index = 14
        record.arkSnapshot?.address = "ark1current"
        record.arkSnapshot?.balance = 15_000
        record.arkSnapshot?.history = [Activity(id: "one", rail: .ark, delta: 500, pending: false)]
        let original = try await vault.arkDirectory(for: record, session: session)
        let chain = original.appending(component: "onchain")
        let folder = original.appending(component: "wallet")
        try FileManager.default.createDirectory(at: chain, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("scanned".utf8).write(to: chain.appending(component: "scanned"))
        let dbPath = folder.appending(component: "db.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE example (value INTEGER)", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let originalBytes = try Data(contentsOf: dbPath)
        for risk in [ArkExitSafety(pending: true, claimable: false, unknown: false),
                     ArkExitSafety(pending: false, claimable: true, unknown: false), .unavailable] {
            record.arkSnapshot?.exitSafety = risk
            do {
                _ = try await vault.rebuildArk(record, session: session)
                XCTFail("An unsettled exit cannot be rebuilt")
            } catch { XCTAssertEqual(error as? WalletError, .arkExitPending) }
            do {
                try await vault.removeProviderData(for: record, session: session)
                XCTFail("An unsettled exit must keep its database")
            } catch { XCTAssertEqual(error as? WalletError, .arkExitPending) }
            XCTAssertTrue(FileManager.default.fileExists(atPath: dbPath.path))
        }
        record.arkSnapshot?.exitSafety = ArkExitSafety(pending: false, claimable: false, unknown: false)
        var updated = try await vault.rebuildArk(record, session: session)
        let active = try await vault.arkDirectory(for: updated, session: session)
        XCTAssertNotEqual(active, original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: active.appending(path: "wallet/db.sqlite").path))
        XCTAssertEqual(try Data(contentsOf: active.appending(path: "onchain/scanned")), Data("scanned".utf8))
        let archive = try Data(contentsOf: original.appending(component: "before-rebuild.ibis"))
        XCTAssertTrue(try ArkArchive(phrase: phrase).decode(archive).encrypted)
        XCTAssertEqual(try Data(contentsOf: dbPath), originalBytes)
        XCTAssertEqual(updated.arkSnapshot?.balance, 0)
        XCTAssertEqual(updated.arkSnapshot?.address, "")
        XCTAssertEqual(updated.arkSnapshot?.history.first?.id, "one")
        XCTAssertTrue(ArkKeyHistory(record: updated).shouldScan(existing: false))
        XCTAssertEqual(updated.arkMaxKeyIndex, 14)
        try updated.rollBackArk()
        XCTAssertEqual(updated.arkSnapshot?.balance, 15_000)
        let restored = try await vault.arkDirectory(for: updated, session: session)
        XCTAssertEqual(restored, original)
    }

    func testProviderDataIsScopedToProfileAndClearedOnRemoval() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let vault = Vault(directory: folder, keys: TestKeys())
        let automatic = try await vault.openAutomatic()
        let main = try XCTUnwrap(automatic)
        let record = WalletRecord(name: "Temporary", source: secondary.source)
        let id = record.id
        let spark = try await vault.providerDirectory(for: id, rail: .spark, session: main.session)
        let ark = try await vault.providerDirectory(for: id, rail: .ark, session: main.session)
        XCTAssertNotEqual(spark, ark)
        try await vault.configure(.pin("100001"), session: main.session)
        var profile = main.profile
        try profile.add(WalletRecord(name: "Primary", source: .address("1BoatSLRHtKNngkdXEeobR76b53LETtpyT")))
        try await vault.save(profile, session: main.session)
        try await vault.configure(.addDuress(pin: "200002", wallet: DuressWallet(secondary)), session: main.session)
        await vault.lock()
        let other = try await vault.openPIN("200002")
        let secondary = try await vault.providerDirectory(for: id, rail: .spark, session: other.session)
        XCTAssertNotEqual(secondary, spark)
        do {
            try await vault.removeProviderData(for: record, session: main.session)
            XCTFail("Stale session removed another profile's data")
        } catch { XCTAssertEqual(error as? WalletError, .locked) }
        let real = try await vault.openPIN("100001")
        try await vault.configure(.removeDuress, session: real.session)
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondary.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: spark.path))
        try await vault.removeProviderData(for: record, session: real.session)
        XCTAssertFalse(FileManager.default.fileExists(atPath: spark.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ark.path))
    }

    func testPINAndDecoyIsolationAndWipe() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keys = TestKeys()
        let vault = Vault(directory: folder, keys: keys)
        let first = try await vault.openAutomatic()
        let real = try XCTUnwrap(first)
        var profile = real.profile
        let recovery = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        try profile.add(WalletRecord(name: "Personal", source: .fromWords(recovery, type: .segwit)))
        profile.preferences.language = "es"
        profile.preferences.feeURL = "https://private.example"
        profile.preferences.notifications = true
        try await vault.save(profile, session: real.session)
        let contents = try Data(contentsOf: folder.appendingPathComponent("primary.ibis"))
        XCTAssertNil(contents.range(of: Data("abandon".utf8)))
        XCTAssertNil(contents.range(of: Data("Personal".utf8)))
        try await vault.configure(.pin("100001"), session: real.session)
        try await vault.configure(.addDuress(pin: "200002", wallet: DuressWallet(secondary)), session: real.session)
        let protected = try Data(contentsOf: folder.appending(component: "secondary.ibis"))
        XCTAssertNil(protected.range(of: Data("Travel".utf8)))
        try await vault.configure(.wipe("300003"), session: real.session)
        do {
            try await vault.configure(.pin("300003"), session: real.session)
            XCTFail("Wipe and unlock PINs must differ")
        } catch { XCTAssertEqual(error as? WalletError, .invalidPin) }
        await vault.lock()
        let automatic = try await vault.openAutomatic()
        XCTAssertNil(automatic)
        let decoy = try await vault.openPIN("200002")
        XCTAssertEqual(decoy.profile.wallets.count, 1)
        XCTAssertEqual(decoy.profile.current?.source, secondary.source)
        XCTAssertEqual(decoy.profile.preferences.language, "es")
        XCTAssertEqual(decoy.profile.preferences.feeURL, "")
        XCTAssertFalse(decoy.profile.preferences.notifications)
        do {
            try await vault.configure(.pin(nil), session: decoy.session)
            XCTFail("A secondary session cannot change primary protection")
        } catch { XCTAssertEqual(error as? WalletError, .locked) }
        try await vault.save(decoy.profile, session: decoy.session)
        do {
            try await vault.save(profile, session: real.session)
            XCTFail("A stale session cannot write")
        } catch { XCTAssertEqual(error as? WalletError, .locked) }
        let reopened = try await vault.openPIN("100001")
        XCTAssertEqual(reopened.profile.current?.source.recovery, recovery)
        do {
            _ = try await vault.openPIN("300003")
            XCTFail("Wipe must deny entry")
        } catch is Vault.Erased {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertTrue(keys.values.isEmpty)
    }

    func testCalculatorEligibilityAndWipeOrdering() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keys = TestKeys()
        let vault = Vault(directory: folder, keys: keys)
        let first = try await vault.openAutomatic()
        let owner = try XCTUnwrap(first)
        try await vault.save(owner.profile, session: owner.session)
        try await vault.configure(.pin("654321"), session: owner.session)
        try await vault.configure(.threshold(1), session: owner.session)
        try await vault.configure(.cloak("006123"), session: owner.session)
        do {
            try await vault.configure(.wipe("006123"), session: owner.session)
            XCTFail("Wipe cannot equal the calculator code")
        } catch { XCTAssertEqual(error as? WalletError, .invalidPin) }
        try await vault.configure(.wipe("098765"), session: owner.session)
        do {
            try await vault.configure(.cloak("098765"), session: owner.session)
            XCTFail("The calculator code cannot equal wipe")
        } catch { XCTAssertEqual(error as? WalletError, .invalidPin) }
        let inactive = try await vault.checkCloak("098765")
        XCTAssertFalse(inactive)
        await vault.lock()
        for _ in 0..<6 {
            let blank = try await vault.checkCloak("")
            XCTAssertFalse(blank)
        }
        let accepted = try await vault.checkCloak("006123")
        XCTAssertTrue(accepted)
        for _ in 0..<5 {
            let invalid = try await vault.checkCloak("0000")
            XCTAssertFalse(invalid)
        }
        let blocked = try await vault.checkCloak("006123")
        XCTAssertFalse(blocked)
        let current = try await vault.openPIN("654321")
        XCTAssertFalse(current.session.decoy)
        await vault.lock()
        do {
            _ = try await vault.checkCloak("098765")
            XCTFail("A matching wipe PIN should erase the isolated fixture")
        } catch is Vault.Erased {}
        XCTAssertTrue(keys.values.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testAutoWipeOnlyCountsFailedUnlocks() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keys = TestKeys()
        let vault = Vault(directory: folder, keys: keys)
        let first = try await vault.openAutomatic()
        let owner = try XCTUnwrap(first)
        try await vault.save(owner.profile, session: owner.session)
        try await vault.configure(.pin("166366"), session: owner.session)
        try await vault.configure(.threshold(3), session: owner.session)
        for _ in 0..<3 {
            let confirmed = try await vault.verifyOwner(session: owner.session, pin: "654321")
            XCTAssertFalse(confirmed)
        }
        await vault.lock()
        for _ in 0..<2 {
            do {
                _ = try await vault.openPIN("654321")
                XCTFail("Wrong PIN")
            } catch { XCTAssertEqual(error as? WalletError, .declined) }
        }
        XCTAssertFalse(keys.values.isEmpty)
        do {
            _ = try await vault.openPIN("654321")
            XCTFail("Threshold reached")
        } catch is Vault.Erased {}
        XCTAssertTrue(keys.values.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testFailureThresholdAndBackoff() throws {
        var counter = FailureCounter()
        let now = Date()
        for _ in 0..<5 { counter.record(now: now, uptime: 50) }
        XCTAssertTrue(counter.locked(now: now.addingTimeInterval(31), uptime: 51))
        XCTAssertFalse(counter.locked(now: now.addingTimeInterval(31), uptime: 81))
        counter.record(now: now.addingTimeInterval(31), uptime: 81)
        XCTAssertTrue(counter.locked(now: now.addingTimeInterval(70), uptime: 120))
        XCTAssertFalse(counter.locked(now: now.addingTimeInterval(92), uptime: 142))
        var policy = AccessPolicy(autoWipe: 5)
        for _ in 0..<4 { XCTAssertEqual(policy.decide("0000"), .deny) }
        XCTAssertEqual(policy.decide("0000"), .erase)
    }

    func testKeyLossDoesNotReplaceWallet() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keys = TestKeys()
        let vault = Vault(directory: folder, keys: keys)
        let opened = try await vault.openAutomatic()
        let owner = try XCTUnwrap(opened)
        try await vault.save(owner.profile, session: owner.session)
        try keys.delete(nil)
        do {
            _ = try await vault.openAutomatic()
            XCTFail("Do not replace a missing vault key")
        } catch { XCTAssertEqual(error as? WalletError, .storage) }
        XCTAssertTrue(keys.values.isEmpty)
    }
}
