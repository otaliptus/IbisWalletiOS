import Bark
import Foundation

struct ArkBackupState: Codable {
    let written: Date
    let size: Int
    let digest: Data
    let exits: Set<String>
}

struct ArkRollback: Codable {
    let generation: UUID?
    let sidecars: [String: Data]?
    let snapshot: ArkSnapshot?
    let registrationPending: Bool?

    init(_ record: WalletRecord) {
        generation = record.arkGeneration
        sidecars = record.arkSidecars
        snapshot = record.arkSnapshot
        registrationPending = record.arkExitRegistrationPending
    }
}

extension WalletRecord {
    mutating func switchArkDatabase(to generation: UUID?, state: ArkSnapshot?, sidecars: [String: Data]?,
                                    registrationPending: Bool? = nil, canRollback: Bool = true) {
        arkRollback = canRollback ? ArkRollback(self) : nil
        recordArkKey(arkSnapshot?.index)
        arkGeneration = generation
        arkSnapshot = state
        arkSidecars = sidecars
        arkGeneratedHere = nil
        arkExitRegistrationPending = registrationPending
        autoBackupArk = false
        autoRefreshArk = false
        autoBoardArk = nil
        arkBackupState = nil
    }

    mutating func rollBackArk() throws {
        guard let prior = arkRollback else { throw WalletError.unavailable }
        switchArkDatabase(to: prior.generation, state: prior.snapshot, sidecars: prior.sidecars,
                          registrationPending: prior.registrationPending)
    }
}

/// The history JSON in an Android Ark archive is a portable copy of Bark
/// movements. The mailbox alone cannot reconstruct every historical movement.
struct ArkMovement: Codable {
    let id: UInt32
    let status: String
    let subsystemName: String
    let subsystemKind: String
    let metadataJson: String?
    let intendedBalanceSats: Int64
    let effectiveBalanceSats: Int64
    let offchainFeeSats: UInt64
    let sentToAddresses: [String]
    let receivedOnAddresses: [String]
    let inputVtxoIds: [String]?
    let outputVtxoIds: [String]?
    let exitedVtxoIds: [String]?
    let createdAt: String
    let updatedAt: String
    let completedAt: String?
    let paymentHash: String?
    let lightningInvoice: String?
    let lightningOffer: String?

    init(_ movement: Movement) {
        id = movement.id
        status = movement.status
        subsystemName = movement.subsystemName
        subsystemKind = movement.subsystemKind
        metadataJson = movement.metadataJson
        intendedBalanceSats = movement.intendedBalanceSats
        effectiveBalanceSats = movement.effectiveBalanceSats
        offchainFeeSats = movement.offchainFeeSats
        sentToAddresses = movement.sentToAddresses
        receivedOnAddresses = movement.receivedOnAddresses
        inputVtxoIds = movement.inputVtxoIds
        outputVtxoIds = movement.outputVtxoIds
        exitedVtxoIds = movement.exitedVtxoIds
        createdAt = movement.createdAt
        updatedAt = movement.updatedAt
        completedAt = movement.completedAt
        paymentHash = movement.paymentHash
        lightningInvoice = movement.lightningInvoice
        lightningOffer = movement.lightningOffer
    }
}

extension ArkSnapshot {
    mutating func setMovements(_ items: [ArkMovement], previous: [ArkMovement] = []) {
        var seen = Set<UInt32>()
        let combined = (items + previous).filter { seen.insert($0.id).inserted }
        movements = combined
        history = combined.map(Self.movement)
            .sorted { ($0.timestamp ?? .distantPast) > ($1.timestamp ?? .distantPast) }
    }
}

extension WalletRecord {
    var arkBackupFingerprint: Data {
        guard let state = arkSnapshot else { return Data() }
        var values = state.coins.map { "coin:\($0.id):\($0.state):\($0.registered)" }
        if let index = arkMaxKeyIndex ?? state.index { values.append("address:\(index)") }
        values += state.exits.map { "exit:\($0.id):\($0.status):\($0.txid ?? "")" }
        values += state.history.map { "tx:\($0.id):\($0.delta):\($0.pending):\($0.failed)" }
        return Cryptography.sha256(Data(values.sorted().joined(separator: "\n").utf8))
    }
}
