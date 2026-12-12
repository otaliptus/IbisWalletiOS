import Foundation
import SQLite3
import XCTest
@testable import IbisKit

final class ArkArchiveTests: XCTestCase {
    func testAndroidEnvelopeRequiresCorrectPassphrase() throws {
        // JDK 17 PBKDF2WithHmacSHA512, HmacSHA256 and AES/GCM/NoPadding.
        let encoded = "SUJBUktFTkMBAAAAAAAAAAAAAAAAYdCfVuY22HQzF8ZhzeMoot0kqFnQSXKK9OwObH9L6awCtMm+gw=="
        var data = try XCTUnwrap(Data(base64Encoded: encoded))
        let cipher = try ArkArchive(phrase: RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: "TREZOR"))
        XCTAssertEqual(try cipher.open(data), Data("Android Ark fixture 1".utf8))
        let other = try ArkArchive(phrase: RecoveryPhrase(SeedPhraseTests.mnemonic))
        XCTAssertThrowsError(try other.open(data))
        data[data.count - 1] ^= 1
        XCTAssertThrowsError(try cipher.open(data))
        data[8] = 2
        XCTAssertThrowsError(try cipher.open(data))
        XCTAssertThrowsError(try cipher.open(Data()))
    }

    func testScopedFolderKeepsTwoGenerations() throws {
        let directory = URL.temporaryDirectory.appending(component: UUID().uuidString)
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: directory) }
        let bookmark = try ArkBackupFolder.bookmark(for: directory)
        let wallet = UUID()
        let cipher = try ArkArchive(phrase: RecoveryPhrase(SeedPhraseTests.mnemonic))
        let first = try cipher.seal(Data("first".utf8))
        let second = try cipher.seal(Data("second".utf8))
        try ArkBackupFolder.write(first, wallet: wallet, bookmark: bookmark, cipher: cipher)
        try ArkBackupFolder.write(second, wallet: wallet, bookmark: bookmark, cipher: cipher)
        let folder = directory.appending(component: "Ibis-Ark-\(wallet.uuidString)")
        XCTAssertEqual(try Data(contentsOf: folder.appending(component: "ibis-ark-db-latest.zip")), second)
        XCTAssertEqual(try Data(contentsOf: folder.appending(component: "ibis-ark-db-previous.zip")), first)
        let latest = folder.appending(component: "ibis-ark-db-latest.zip")
        var corrupt = second
        corrupt[corrupt.count - 1] ^= 0x80
        try corrupt.write(to: latest)
        try ArkBackupFolder.write(second, wallet: wallet, bookmark: bookmark, cipher: cipher)
        XCTAssertEqual(try Data(contentsOf: folder.appending(component: "ibis-ark-db-previous.zip")), first)
        XCTAssertThrowsError(try ArkBackupFolder.write(corrupt, wallet: wallet, bookmark: bookmark, cipher: cipher))
        XCTAssertThrowsError(try ArkBackupFolder.write(Data("raw".utf8), wallet: wallet, bookmark: bookmark, cipher: cipher))
        XCTAssertEqual(try Data(contentsOf: folder.appending(component: "ibis-ark-db-latest.zip")), second)
    }

    func testSnapshotIncludesWALAndStagingKeepsOriginal() throws {
        let manager = FileManager.default
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        let folder = root.appending(component: "wallet")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(component: "db.sqlite")
        var live: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &live), SQLITE_OK)
        defer { sqlite3_close(live) }
        try execute("PRAGMA journal_mode = WAL", on: live)
        try execute("CREATE TABLE example (value TEXT)", on: live)
        try execute("INSERT INTO example VALUES ('committed')", on: live)
        try execute("BEGIN", on: live)
        try execute("INSERT INTO example VALUES ('uncommitted')", on: live)
        let database = try ArkDatabase.snapshot(at: folder)
        try execute("COMMIT", on: live)
        let cipher = try ArkArchive(phrase: RecoveryPhrase(SeedPhraseTests.mnemonic))
        let wallet = UUID()
        let sidecars = [ArkArchive.historyName: Data("[]".utf8)]
        let fileData = try cipher.encode(database: database, wallet: wallet, snapshot: ArkSnapshot(), sidecars: sidecars)
        XCTAssertNil(fileData.range(of: Data("SQLite".utf8)))
        XCTAssertNil(fileData.range(of: Data("committed".utf8)))
        let contents = try cipher.decode(fileData)
        XCTAssertTrue(contents.encrypted)
        XCTAssertEqual(contents.database, database)
        XCTAssertEqual(contents.sidecars, sidecars)
        XCTAssertEqual(contents.manifest.walletId, wallet.uuidString)
        let plain = try cipher.open(fileData)
        XCTAssertFalse(try cipher.decode(plain).encrypted)
        let other = try ArkArchive(phrase: RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: "other"))
        XCTAssertThrowsError(try other.decode(plain))
        XCTAssertThrowsError(try other.decode(fileData))
        let staged = root.appending(component: "new")
        try ArkDatabase.stage(contents, at: staged)
        XCTAssertThrowsError(try ArkDatabase.stage(contents, at: staged))
        var reopened: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(staged.appending(path: "wallet/db.sqlite").path, &reopened,
                                       SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(reopened) }
        XCTAssertEqual(try count(reopened), 1)
        XCTAssertEqual(try count(live), 2)
        var corrupt = database
        corrupt[0] = 42
        let invalid = ArkArchive.Contents(manifest: contents.manifest, encrypted: true, database: corrupt,
                                          wal: nil, sidecars: [:])
        let target = root.appending(component: "bad")
        XCTAssertThrowsError(try ArkDatabase.stage(invalid, at: target))
        XCTAssertFalse(manager.fileExists(atPath: target.path))
        XCTAssertEqual(try count(live), 2)
    }

    private func execute(_ sql: String, on db: OpaquePointer?) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw WalletError.storage }
    }

    private func count(_ db: OpaquePointer?) throws -> Int32 {
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM example", -1, &query, nil) == SQLITE_OK,
              sqlite3_step(query) == SQLITE_ROW else { throw WalletError.storage }
        return sqlite3_column_int(query, 0)
    }
}
