import Foundation

/// A folder chosen in Files is scoped to a single wallet. Never store this
/// device-specific bookmark in an exported wallet or send it to the provider.
enum ArkBackupFolder {
    static func bookmark(for directory: URL) throws -> Data {
        guard directory.isFileURL else { throw WalletError.arkArchiveFolder }
        let access = directory.startAccessingSecurityScopedResource()
        defer { if access { directory.stopAccessingSecurityScopedResource() } }
        guard try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw WalletError.arkArchiveFolder
        }
        return try directory.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// Keep a second verified generation so a failed provider write does not
    /// replace the last usable snapshot. Only the two wallet-specific files rotate.
    static func write(_ bytes: Data, wallet: UUID, bookmark: Data, cipher: ArkArchive) throws {
        guard bytes.starts(with: Data("IBARKENC".utf8)), bytes.count <= ArkArchive.maxBytes else {
            throw WalletError.invalidFile
        }
        _ = try cipher.open(bytes)
        var stale = false
        let root = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
        guard root.isFileURL, !stale else { throw WalletError.arkArchiveFolder }
        let access = root.startAccessingSecurityScopedResource()
        defer { if access { root.stopAccessingSecurityScopedResource() } }

        let directory = root.appending(component: "Ibis-Ark-\(wallet.uuidString)")
        var coordinationError: NSError?
        var written = false
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: directory, options: .forMerging, error: &coordinationError) { url in
            do {
                let manager = FileManager.default
                try manager.createDirectory(at: url, withIntermediateDirectories: true)
                guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { return }
                let latest = url.appending(component: "ibis-ark-db-latest.zip")
                let previous = url.appending(component: "ibis-ark-db-previous.zip")
                if manager.fileExists(atPath: latest.path),
                   let old = try? WalletFile.read(latest, maximum: ArkArchive.maxBytes) {
                    if old == bytes { written = true; return }
                    // A corrupt or unrelated file must never displace a valid previous copy.
                    if (try? cipher.open(old)) != nil {
                        try old.write(to: previous, options: .atomic)
                        guard try WalletFile.read(previous, maximum: ArkArchive.maxBytes) == old else { return }
                    }
                }
                try bytes.write(to: latest, options: .atomic)
                written = try WalletFile.read(latest, maximum: ArkArchive.maxBytes) == bytes
            } catch { written = false }
        }
        guard coordinationError == nil, written else { throw WalletError.arkArchiveFolder }
    }
}

extension Vault {
    func writeArkBackup(_ record: WalletRecord, session: Session, exits: Set<String>) async throws -> ArkBackupState {
        guard let bookmark = record.arkBackupFolder, let phrase = record.source.recovery else { throw WalletError.arkArchiveFolder }
        let data = try exportArk(record, session: session)
        try Task.checkCancellation()
        let walletID = record.id
        let fingerprint = record.arkBackupFingerprint
        let cipher = try ArkArchive(phrase: phrase)
        try await Task.detached(priority: .utility) {
            try ArkBackupFolder.write(data, wallet: walletID, bookmark: bookmark, cipher: cipher)
        }.value
        return ArkBackupState(written: Date(), size: data.count, digest: fingerprint, exits: exits)
    }
}
