#if os(iOS)
import SwiftUI

extension ArkWallet {
    func registeredExits() async throws -> Set<String> {
        try await Set(active().wallet.getExitVtxos().map(\.vtxoId))
    }
}

extension WalletModel {
    func writeArkSnapshot(registered: Set<String>? = nil, force: Bool) async throws {
        guard let session, let record = current, rail == .ark, !lockedWallet, !writingArkBackup else {
            throw WalletError.stale
        }
        let exits = registered ?? Set(arkState.exits.map(\.id))
        if !force, let last = record.arkBackupState, exits == last.exits,
           record.arkBackupFingerprint == last.digest { return }
        guard record.arkBackupFolder != nil else { throw WalletError.arkArchiveFolder }
        writingArkBackup = true
        defer { writingArkBackup = false }
        let state = try await vault.writeArkBackup(record, session: session, exits: exits)
        guard self.session?.id == session.id, current?.id == record.id,
              current?.arkGeneration == record.arkGeneration, current?.arkBackupFolder == record.arkBackupFolder else {
            throw WalletError.stale
        }
        arkBackupFailed = false
        updateWallet { $0.arkBackupState = state }
    }

    /// An exit registration must be externally recoverable before the first
    /// fee-paying transaction. Never advance on a failed or revoked folder write.
    func startArkExit(_ plan: ArkExitQuote, wallet: ArkWallet) async throws {
        guard current?.arkBackupFolder != nil else { throw WalletError.arkArchiveFolder }
        // A crash between registration and the next sync must not make this
        // wallet look safe to remove. A conclusive live refresh clears the flag.
        try await commitArk(wallet) { $0.arkExitRegistrationPending = true }
        try await wallet.startExit(plan)
        guard wallet === ark else { throw WalletError.stale }
        let registered = try await wallet.registeredExits()
        guard wallet === ark, Set(plan.inputs).isSubset(of: registered) else { throw WalletError.paymentUnknown }
        try await writeArkSnapshot(registered: registered, force: true)
    }

    func advanceArkExits(rate: UInt64, wallet: ArkWallet) async throws {
        let registered = try await wallet.registeredExits()
        guard wallet === ark, !registered.isEmpty else { throw WalletError.stale }
        try await writeArkSnapshot(registered: registered, force: true)
        guard wallet === ark, try await wallet.registeredExits() == registered, wallet === ark else {
            throw WalletError.stale
        }
        try await wallet.progressExits(rate: rate)
    }

    enum ArkDatabaseAction {
        case restore(Data)
        case rollback
        case rebuild
    }

    func changeArkDatabase(_ action: ArkDatabaseAction) async throws {
        guard let session, let record = current, rail == .ark, !spending, !lockedWallet,
              !writingArkBackup, !status.working, !committing else { throw WalletError.stale }
        spending = true
        defer { spending = false }
        guard record.arkBoardTransaction == nil, record.arkSignedClaim == nil else {
            throw WalletError.accountBusy
        }
        switch action {
        case .rebuild:
            try record.requireSettledExits()
            if let ark {
                try await ark.requireSettledExits()
                guard ark === self.ark else { throw WalletError.stale }
            }
        case .restore, .rollback:
            try record.requireActiveExitsSettled()
            if let ark {
                try await ark.requireSettledExits()
                guard ark === self.ark else { throw WalletError.stale }
            }
        }
        disconnect()
        await disconnectTask?.value
        guard self.session?.id == session.id, current?.id == record.id else { throw WalletError.stale }
        let updated: WalletRecord
        switch action {
        case .rebuild:
            updated = try await vault.rebuildArk(record, session: session)
        case .restore(let bytes):
            updated = try await vault.stageArk(bytes, current: record, session: session)
        case .rollback:
            var restored = record
            try restored.rollBackArk()
            updated = restored
        }
        guard self.session?.id == session.id, current?.id == record.id, current?.arkGeneration == record.arkGeneration,
              let index = profile.wallets.firstIndex(where: { $0.id == record.id }) else { throw WalletError.stale }
        var next = profile
        next.wallets[index] = updated
        try await commit(next)
        verifiedArk = nil
        try activate(rail: .ark)
        home()
        if case .rebuild = action {
            message = tr("Connect to recover Ark funds from the mailbox.")
        } else {
            message = tr("Ark database restored. Connect to reconcile it with the server.")
        }
    }
}
#endif
