import Bark
import Foundation

/// A pending unilateral exit depends on records in the Bark database. Check
/// both the SDK and the persisted state before an individual wallet is removed.
struct ArkExitSafety: Codable, Equatable {
    let pending: Bool
    let claimable: Bool
    let unknown: Bool

    static let unavailable = Self(pending: false, claimable: false, unknown: true)
    var requiresDatabase: Bool { pending || claimable || unknown }
}

extension ArkSnapshot {
    var missingExitIDs: [String] {
        let known = Set(exits.map(\.id))
        return (recovery?.exited ?? []).filter { !known.contains($0) }
    }

    var requiresExitDatabase: Bool {
        exitSafety?.requiresDatabase == true || exiting > 0 ||
            exits.contains { !$0.complete } || !missingExitIDs.isEmpty
    }
}

extension WalletRecord {
    var hasArkActivity: Bool {
        arkSnapshot != nil || arkBackupState != nil || arkGeneration != nil ||
            arkRollback != nil || arkBoardTransaction != nil || arkSignedClaim != nil
    }

    func requireSettledExits() throws {
        if arkSignedClaim != nil || arkExitRegistrationPending == true ||
            arkSnapshot?.requiresExitDatabase == true ||
            arkRollback?.registrationPending == true ||
            arkRollback?.snapshot?.requiresExitDatabase == true {
            throw WalletError.arkExitPending
        }
    }

    func requireActiveExitsSettled() throws {
        if arkSignedClaim != nil || arkExitRegistrationPending == true ||
            arkSnapshot?.requiresExitDatabase == true {
            throw WalletError.arkExitPending
        }
    }
}

extension ArkWallet {
    func exitSafety() async throws -> ArkExitSafety {
        let wallet = try active().wallet
        let pending = try await wallet.hasPendingExits()
        let claimable = try await !wallet.listClaimableExits().isEmpty
        return ArkExitSafety(pending: pending, claimable: claimable, unknown: false)
    }

    func requireSettledExits() async throws {
        let wallet = try active().wallet
        let status = try await exitSafety()
        let amount = try await wallet.pendingExitsTotalSats()
        let exits = try await wallet.listAllExits(includeHistory: false, includeTransactions: false)
        _ = try active()
        guard !status.requiresDatabase, amount == 0, exits.map(ArkExitStatus.init).allSatisfy(\.complete) else {
            throw WalletError.arkExitPending
        }
    }
}
