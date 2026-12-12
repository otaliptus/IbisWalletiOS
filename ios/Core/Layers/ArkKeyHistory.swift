import Foundation

/// Bark needs local VTXO keys to recognize payments during mailbox replay.
/// Android saves the largest revealed index independently of the database.
struct ArkKeyHistory {
    let highest: UInt32?
    let addresses: Set<String>
    let fingerprint: String?
    let recovery: ArkRecovery?
    let generatedHere: Bool

    private static let scanLimit: UInt32 = 1_024
    private static let lookahead: UInt32 = 8
    private static let allocationLimit: UInt32 = 1_040

    init(record: WalletRecord) {
        let snapshot = record.arkSnapshot
        fingerprint = snapshot?.seedFingerprint
        recovery = snapshot?.recovery
        generatedHere = record.arkGeneratedHere == true && snapshot == nil && record.arkMaxKeyIndex == nil
        highest = [record.arkMaxKeyIndex, snapshot?.index].compactMap { $0 }.max()
        var known = Set(record.labels[.ark].addresses.keys)
        known.formUnion(snapshot?.addresses ?? [])
        if let address = snapshot?.address { known.insert(address) }
        for movement in snapshot?.movements ?? [] {
            known.formUnion(movement.receivedOnAddresses)
            known.formUnion(movement.sentToAddresses)
        }
        addresses = Set(known.map { $0.trimmed.lowercased() }.filter { $0.hasPrefix("ark1") })
    }

    func shouldScan(existing: Bool) -> Bool {
        !existing && (!generatedHere || !addresses.isEmpty)
    }

    static func verify(fingerprint live: String, bound: String?) throws -> String {
        let value = live.trimmed.lowercased()
        let expected = bound?.trimmed.lowercased().nonempty
        guard !value.isEmpty, expected == nil || expected == value else { throw WalletError.arkKeyRecovery }
        return value
    }

    /// Mint locally derived keys only. A backup supplies hints, never a usable
    /// receive address. Bound all work even if given an invalid index or labels.
    func rebuild(mint: () async throws -> UInt32, peek: (UInt32) async throws -> String) async throws {
        guard highest != nil || !addresses.isEmpty else { return }
        let current = try await mint()
        var target = highest
        if !addresses.isEmpty {
            for index in 0...min(current, Self.scanLimit) {
                try Task.checkCancellation()
                let address = try await peek(index)
                if addresses.contains(address.trimmed.lowercased()) { target = max(target ?? 0, index) }
            }
        }
        guard let target, current <= target else { return }
        guard target <= Self.allocationLimit - Self.lookahead else { throw WalletError.arkKeyRecovery }
        let goal = target + Self.lookahead
        var last = current
        while last < goal {
            try Task.checkCancellation()
            let next = try await mint()
            guard next == last + 1 else { throw WalletError.arkKeyRecovery }
            last = next
        }
    }
}

/// Memory-only evidence that a live Bark wallet verified the seed for this
/// profile and database generation. Never trust a cached address on cold start.
struct ArkSessionIdentity: Equatable {
    let wallet: UUID
    let generation: UUID?
    let fingerprint: String

    init?(_ record: WalletRecord, state: ArkSnapshot) {
        guard let fingerprint = state.seedFingerprint?.trimmed.lowercased().nonempty else { return nil }
        wallet = record.id
        generation = record.arkGeneration
        self.fingerprint = fingerprint
    }
}

extension WalletRecord {
    mutating func recordArkKey(_ index: UInt32?) {
        guard let index else { return }
        arkMaxKeyIndex = max(index, arkMaxKeyIndex ?? 0)
    }

    mutating func recordArkFunding(_ ids: [String]) {
        let valid = ids.filter { $0.utf8.count == 64 && Data(hex: $0)?.count == 32 }
        guard !valid.isEmpty else { return }
        arkFundingIDs = (arkFundingIDs ?? []).union(valid.map { $0.lowercased() })
    }
}
