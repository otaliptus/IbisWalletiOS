import BitcoinDevKit
import Foundation

/// Swift representations of BDK's persisted changes. This goes inside the authenticated vault.
/// We never write descriptors, transaction history or unspent outputs to a plaintext SQLite cache.
struct ChainSnapshot: Codable {
    struct Block: Codable {
        let height: UInt32
        let hash: String?
    }
    struct Confirmation: Codable {
        let txid: String
        let height: UInt32
        let hash: String
        let timestamp: UInt64
    }
    struct PreviousOutput: Codable {
        let txid: String
        let index: UInt32
        let value: UInt64
        let script: Data
    }

    let external: String
    let change: String?
    let blocks: [Block]
    let history: [Data]
    let previous: [PreviousOutput]
    let confirmations: [Confirmation]
    let firstSeen: [String: UInt64]
    let lastSeen: [String: UInt64]
    let evicted: [String: UInt64]
    let revealed: [String: UInt32]

    init(_ changes: ChangeSet) throws {
        guard let descriptor = changes.descriptor() else { throw WalletError.storage }
        external = descriptor.description
        change = changes.changeDescriptor()?.description
        blocks = changes.localchainChangeset().changes.map { Block(height: $0.height, hash: $0.hash?.description) }
        let graph = changes.txGraphChangeset()
        history = graph.txs.map { $0.serialize() }
        previous = graph.txouts.map { key, output in
            let point = key.outpoint()
            return PreviousOutput(txid: point.txid.description, index: point.vout,
                                  value: output.value.toSat(), script: output.scriptPubkey.toBytes())
        }
        confirmations = graph.anchors.map { anchor in
            let time = anchor.confirmationBlockTime
            return Confirmation(txid: anchor.txid.description, height: time.blockId.height,
                                hash: time.blockId.hash.description, timestamp: time.confirmationTime)
        }
        firstSeen = Dictionary(uniqueKeysWithValues: graph.firstSeen.map { ($0.key.description, $0.value) })
        lastSeen = Dictionary(uniqueKeysWithValues: graph.lastSeen.map { ($0.key.description, $0.value) })
        evicted = Dictionary(uniqueKeysWithValues: graph.lastEvicted.map { ($0.key.description, $0.value) })
        revealed = Dictionary(uniqueKeysWithValues: changes.indexerChangeset().lastRevealed.map { ($0.key.description, $0.value) })
    }

    func restore() throws -> ChangeSet {
        let local = try blocks.map { block in
            try ChainChange(height: block.height, hash: block.hash.map { try BlockHash.fromString(hex: $0) })
        }
        let anchors = try confirmations.map { item in
            let block = try BlockId(height: item.height, hash: BlockHash.fromString(hex: item.hash))
            let time = ConfirmationBlockTime(blockId: block, confirmationTime: item.timestamp)
            return try Anchor(confirmationBlockTime: time, txid: Txid.fromString(hex: item.txid))
        }
        var outputs: [HashableOutPoint: TxOut] = [:]
        for output in previous {
            let point = try OutPoint(txid: Txid.fromString(hex: output.txid), vout: output.index)
            outputs[HashableOutPoint(outpoint: point)] = TxOut(
                value: .fromSat(satoshi: output.value), scriptPubkey: Script(rawOutputScript: output.script))
        }
        func times(_ values: [String: UInt64]) throws -> [Txid: UInt64] {
            var result: [Txid: UInt64] = [:]
            for (id, value) in values { result[try Txid.fromString(hex: id)] = value }
            return result
        }
        let graph = try TxGraphChangeSet(
            txs: history.map { try Transaction(transactionBytes: $0) }, txouts: outputs, anchors: anchors,
            lastSeen: times(lastSeen), firstSeen: times(firstSeen), lastEvicted: times(evicted))
        var indices: [DescriptorId: UInt32] = [:]
        for (id, value) in revealed {
            indices[try DescriptorId.fromString(hex: id)] = value
        }
        return try ChangeSet.fromAggregate(
            descriptor: Descriptor(descriptor: external, networkKind: .main),
            changeDescriptor: change.map { try Descriptor(descriptor: $0, networkKind: .main) },
            network: .bitcoin, localChain: LocalChainChangeSet(changes: local), txGraph: graph,
            indexer: IndexerChangeSet(lastRevealed: indices))
    }
}

/// BDK may call back from native threads. Serialize merges and only export a complete aggregate.
final class ChainMemory: Persistence, @unchecked Sendable {
    private let lock = NSLock()
    private var changes: ChangeSet

    init(snapshot: ChainSnapshot?) throws {
        changes = try snapshot?.restore() ?? ChangeSet()
    }

    func initialize() -> ChangeSet {
        lock.withLock { changes }
    }

    func persist(changeset: ChangeSet) {
        lock.withLock { changes = ChangeSet.fromMerge(left: changes, right: changeset) }
    }
}
