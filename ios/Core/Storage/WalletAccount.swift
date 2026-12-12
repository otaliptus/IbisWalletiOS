import Foundation

/// Empty clears the birthday. Zero is also the unsynced chain height, so
/// until a tip is known only the lower limit and Android's integer range apply.
struct WalletBirthday {
    let height: UInt32?

    init?(_ text: String, tip: UInt32?) {
        let value = text.trimmed
        if value.isEmpty { height = nil; return }
        guard value.isASCIIDigits, let parsed = UInt32(value), parsed > 0, parsed <= Int32.max else { return nil }
        if let tip, tip > 0, parsed > tip { return nil }
        height = parsed
    }
}

extension WalletRecord {
    /// A script or path change replaces the BDK descriptors. Preserve the last
    /// receive position for each account so a later switch back works offline.
    mutating func changeAccount(to candidate: WalletSource) throws {
        guard candidate != source else { return }
        guard payjoins?.contains(where: \.active) != true else { throw WalletError.payjoinPending }
        guard swaps?.contains(where: { !$0.completed && !$0.discarded }) != true,
              arkBoardTransaction == nil, arkSignedClaim == nil,
              sparkExit == nil || sparkExit?.status == .complete,
              pendingSparkDeposit == nil, pendingPSBT == nil else { throw WalletError.accountBusy }

        switch (source, candidate) {
        case let (.mnemonic(previous, oldType, oldPath), .mnemonic(updated, newType, newPath)):
            guard previous == updated, updated.format == .bip39 else { throw WalletError.invalidKey }
            var indices = accountIndices ?? [:]
            indices[oldType.rawValue + ":" + oldPath] = receiveIndex
            let nextIndex = indices[newType.rawValue + ":" + newPath] ?? 0
            guard nextIndex < 1_000_000 else { throw WalletError.invalidKey }
            accountIndices = indices
            receiveIndex = nextIndex
        case let (.extendedKey(key, type, _, path), .extendedKey(newKey, newType, _, newPath)):
            // The master fingerprint changes the origin but not any addresses.
            guard key == newKey, type == newType, path == newPath else { throw WalletError.invalidKey }
        default: throw WalletError.invalidKey
        }
        source = candidate
        snapshot = nil
        lastSync = nil
        saveSigningDraft(nil)
    }
}
