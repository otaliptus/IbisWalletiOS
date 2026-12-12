#if os(iOS)
import Foundation

extension WalletModel {
    func removeWallet(_ id: UUID) async throws {
        guard let session, !spending, !committing, !writingArkBackup,
              let record = profile.wallets.first(where: { $0.id == id }), !isLocked(record) else {
            throw WalletError.stale
        }
        try record.requireSettledExits()
        spending = true
        defer { spending = false }
        let wasActive = profile.currentID == id
        if wasActive {
            if let ark {
                guard status == .online else { throw WalletError.stale }
                try await ark.requireSettledExits()
                guard ark === self.ark else { throw WalletError.stale }
            }
            disconnect()
        }
        await disconnectTask?.value
        guard self.session?.id == session.id, (current?.id == id) == wasActive,
              let latest = profile.wallets.first(where: { $0.id == id }), !isLocked(latest),
              latest.source == record.source, latest.arkGeneration == record.arkGeneration else {
            throw WalletError.stale
        }
        var next = profile
        try next.remove(id)
        try await commit(next)
        forgetAccess(id)
        if wasActive { try activate() }
        try await vault.removeProviderData(for: latest, session: session)
    }
}
#endif
