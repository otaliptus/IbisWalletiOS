import Foundation

extension Vault {
    /// Called only after the SDK closes its handles. Preserve the old directory
    /// for rollback and create an independently verifiable encrypted checkpoint
    /// before making a new generation available to the profile.
    func rebuildArk(_ record: WalletRecord, session: Session) throws -> WalletRecord {
        try record.requireSettledExits()
        guard record.arkBoardTransaction == nil else { throw WalletError.accountBusy }
        guard let phrase = record.source.recovery else { throw WalletError.unavailable }
        let source = try arkDirectory(for: record, session: session)
        let archive = try exportArk(record, session: session)
        let backup = source.appending(component: "before-rebuild.ibis")
        #if os(iOS)
        try archive.write(to: backup, options: [.atomic, .completeFileProtection])
        #else
        try archive.write(to: backup, options: .atomic)
        #endif
        let saved = try WalletFile.read(backup, maximum: ArkArchive.maxBytes)
        _ = try ArkArchive(phrase: phrase).decode(saved)

        var next = record
        var restored = ArkSnapshot()
        if let prior = record.arkSnapshot {
            restored.movements = prior.movements
            restored.history = prior.history
            restored.addresses = prior.addresses
            restored.seedFingerprint = prior.seedFingerprint
            restored.serverKey = prior.serverKey
            restored.server = prior.server
            restored.onchain = prior.onchain
            restored.confirmed = prior.confirmed
        }
        next.switchArkDatabase(to: UUID(), state: restored, sidecars: nil)
        let target = try arkDirectory(for: next, session: session)
        try ArkDatabase.createPrivateDirectory(target)
        do {
            // On-chain data uses a separate SQLite store. Copy it only after
            // disconnect, retaining its scan marker and any journal files.
            let onchain = source.appending(component: "onchain")
            if FileManager.default.fileExists(atPath: onchain.path) {
                try FileManager.default.copyItem(at: onchain, to: target.appending(component: "onchain"))
            }
            return next
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }
}
