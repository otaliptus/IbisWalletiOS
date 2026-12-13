import Foundation
import SQLite3

/// Use SQLite's online backup API to include committed WAL data in one coherent
/// file, independent of the lifetime of the live Bark connection.
enum ArkDatabase {
    static func snapshot(at folder: URL) throws -> Data {
        let source = folder.appending(component: "db.sqlite")
        guard FileManager.default.fileExists(atPath: source.path) else { throw WalletError.arkArchiveMissing }
        let temporary = folder.deletingLastPathComponent().appending(component: "snapshot-\(UUID().uuidString)")
        try createPrivateDirectory(temporary)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let destination = temporary.appending(component: "db.sqlite")
        try copyDatabase(from: source, to: destination)
        return try WalletFile.read(destination, maximum: ArkArchive.maxBytes)
    }

    /// The caller commits a new generation ID only after staging and verification
    /// succeed. The prior generation remains available if opening the new one fails.
    static func stage(_ contents: ArkArchive.Contents, at folder: URL) throws {
        guard !FileManager.default.fileExists(atPath: folder.path) else { throw WalletError.stale }
        let manager = FileManager.default
        do {
            try createPrivateDirectory(folder)
            let temporary = folder.appending(component: "incoming")
            try createPrivateDirectory(temporary)
            let incoming = temporary.appending(component: "db.sqlite")
            try contents.database.write(to: incoming, options: [.atomic])
            if let wal = contents.wal, !wal.isEmpty {
                try wal.write(to: temporary.appending(component: "db.sqlite-wal"), options: [.atomic])
            }
            let wallet = folder.appending(component: "wallet")
            try createPrivateDirectory(wallet)
            let destination = wallet.appending(component: "db.sqlite")
            try copyDatabase(from: incoming, to: destination)
            try manager.removeItem(at: temporary)
            // Reopen this database as-is. Bark resumes pending recovery during
            // sync. The user can also request a separate mailbox scan.
        } catch {
            try? manager.removeItem(at: folder)
            throw error
        }
    }

    static func createPrivateDirectory(_ url: URL) throws {
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.complete
        #endif
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: attributes)
    }

    private static func copyDatabase(from source: URL, to destination: URL) throws {
        let input = try open(source, flags: SQLITE_OPEN_READONLY)
        defer { sqlite3_close(input) }
        let output = try open(destination, flags: SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE)
        defer { sqlite3_close(output) }
        guard let backup = sqlite3_backup_init(output, "main", input, "main") else { throw WalletError.invalidFile }
        let result = sqlite3_backup_step(backup, -1)
        let finished = sqlite3_backup_finish(backup)
        if result == SQLITE_BUSY || result == SQLITE_LOCKED { throw WalletError.stale }
        guard result == SQLITE_DONE, finished == SQLITE_OK else { throw WalletError.invalidFile }
        try checkIntegrity(output)
    }

    private static func open(_ file: URL, flags: Int32) throws -> OpaquePointer {
        var db: OpaquePointer?
        // Darwin's /var is a symlink. Resolve the parent while keeping NOFOLLOW
        // for the database leaf, including on iOS container paths.
        guard let parent = realpath(file.deletingLastPathComponent().path, nil) else { throw WalletError.storage }
        defer { free(parent) }
        let path = String(cString: parent) + "/" + file.lastPathComponent
        let code = sqlite3_open_v2(path, &db, flags | SQLITE_OPEN_NOFOLLOW, nil)
        guard code == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            throw WalletError.storage
        }
        sqlite3_busy_timeout(db, 1000)
        sqlite3_exec(db, "PRAGMA trusted_schema = OFF", nil, nil, nil)
        return db
    }

    private static func checkIntegrity(_ db: OpaquePointer) throws {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "PRAGMA quick_check(1)", -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0),
              String(cString: text) == "ok" else { throw WalletError.invalidFile }
    }
}

extension Vault {
    func arkDirectory(for wallet: WalletRecord, session: Session) throws -> URL {
        let root = try providerDirectory(for: wallet.id, rail: .ark, session: session)
        if let generation = wallet.arkGeneration { return root.appending(component: generation.uuidString) }
        return root
    }

    func exportArk(_ record: WalletRecord, session: Session) throws -> Data {
        guard let phrase = record.source.recovery else { throw WalletError.unavailable }
        let folder = try arkDirectory(for: record, session: session).appending(component: "wallet")
        let database = try ArkDatabase.snapshot(at: folder)
        let cipher = try ArkArchive(phrase: phrase)
        let snapshot = record.arkSnapshot ?? ArkSnapshot()
        var exportSnapshot = snapshot
        var sidecars = record.arkSidecars ?? [:]
        let hidden = record.hiddenIDs(on: .ark)
        if let movements = snapshot.movements {
            let visible = movements.filter { !hidden.contains(String($0.id)) }
            exportSnapshot.setMovements(visible)
            sidecars[ArkArchive.historyName] = try JSONEncoder().encode(visible)
        } else {
            exportSnapshot.history.removeAll { hidden.contains($0.id) }
        }
        return try cipher.encode(database: database, wallet: record.id, snapshot: exportSnapshot, sidecars: sidecars)
    }

    func stageArk(_ file: Data, current: WalletRecord, session: Session) throws -> WalletRecord {
        guard let phrase = current.source.recovery else { throw WalletError.unavailable }
        guard current.arkBoardTransaction == nil, current.arkSignedClaim == nil else { throw WalletError.accountBusy }
        try current.requireActiveExitsSettled()
        let root = try providerDirectory(for: current.id, rail: .ark, session: session)
        let contents = try ArkArchive(phrase: phrase).decode(file)
        let generation = UUID()
        let folder = root.appending(component: generation.uuidString)
        try ArkDatabase.stage(contents, at: folder)
        var record = current
        let prior = try arkDirectory(for: current, session: session).appending(path: "wallet/db.sqlite")
        var restored = ArkSnapshot()
        if let data = contents.sidecars[ArkArchive.historyName],
           let movements = try? JSONDecoder().decode([ArkMovement].self, from: data) {
            restored.setMovements(movements)
        }
        record.switchArkDatabase(to: generation, state: restored, sidecars: contents.sidecars,
                                 canRollback: FileManager.default.fileExists(atPath: prior.path))
        return record
    }
}
