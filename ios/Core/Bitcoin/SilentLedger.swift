import BitcoinDevKit
import Foundation

struct SilentLabel: Identifiable, Codable, Equatable {
    let id: UInt32
    var name: String
    let address: String
    let created: Date
}

struct SilentCoin: Identifiable, Codable, Equatable {
    let txid: String
    let vout: UInt32
    let amount: UInt64
    let script: Data
    let tweak: Data
    let counter: UInt32
    let label: UInt32?
    var height: UInt32?
    var spentBy: String?
    var missing = false

    var id: String { "\(txid):\(vout)" }
    var available: Bool { spentBy == nil && !missing }
    var txout: TxOut {
        TxOut(value: .fromSat(satoshi: amount), scriptPubkey: Script(rawOutputScript: script))
    }
    var coin: Coin {
        let address = try? Address.fromScript(script: txout.scriptPubkey, network: .bitcoin).description
        return Coin(txid: txid, index: vout, value: amount, address: address ?? "", script: script,
                    isChange: label == 0, confirmed: height != nil)
    }

    func outpoint() throws -> OutPoint {
        try OutPoint(txid: Txid.fromString(hex: txid), vout: vout)
    }

    func input(previous: Transaction) throws -> Input {
        let outputs = previous.output()
        guard previous.computeTxid().description == txid, outputs.indices.contains(Int(vout)),
              outputs[Int(vout)].value.toSat() == amount, outputs[Int(vout)].scriptPubkey.toBytes() == script else {
            throw WalletError.invalidTransaction
        }
        return Input(nonWitnessUtxo: previous, witnessUtxo: txout, partialSigs: [:], sighashType: nil,
                     redeemScript: nil, witnessScript: nil, bip32Derivation: [:], finalScriptSig: nil,
                     finalScriptWitness: nil, ripemd160Preimages: [:], sha256Preimages: [:], hash160Preimages: [:],
                     hash256Preimages: [:], tapKeySig: nil, tapScriptSigs: [:], tapScripts: [:],
                     tapKeyOrigins: [:], tapInternalKey: nil, tapMerkleRoot: nil, proprietary: [:], unknown: [:])
    }
}

/// Private output keys are reconstructed from the unlocked seed only at signing time.
struct SilentLedger: Codable, Equatable {
    static let activation: UInt32 = 709_632
    static let maxLabels = 10
    var enabled = false
    // Disabling new receives keeps this endpoint for existing output history.
    // Only the explicit enable action permits sending a scan key.
    var approvedServer: String?
    var scanHeight: UInt32?
    var requestedStart: UInt32?
    var nextLabelID: UInt32?
    var labels: [SilentLabel] = []
    var coins = [String: SilentCoin]()
    var transactions = [String: Activity]()
    var pending = [String: SilentHistoryItem]()

    var spendable: [SilentCoin] { coins.values.filter(\.available) }
    var labelIndices: Set<UInt32> { Set(labels.map(\.id)) }

    mutating func addLabel(_ name: String, receiver: SilentReceiver) throws {
        let value = try validLabel(name)
        guard labels.count < Self.maxLabels else { throw WalletError.labelLimit }
        let last = max(nextLabelID ?? 0, max(labels.map(\.id).max() ?? 0, coins.values.compactMap(\.label).max() ?? 0))
        guard last < UInt32(Int32.max) else { throw WalletError.invalidAmount }
        let id = last + 1
        let address = try receiver.labeled(id).value
        labels.append(SilentLabel(id: id, name: value, address: address, created: Date()))
        nextLabelID = id
        scanHeight = nil
    }

    private func validLabel(_ name: String, excluding id: UInt32? = nil) throws -> String {
        guard let value = name.trimmed.nonempty, value.count <= 100 else { throw WalletError.labelName }
        guard !labels.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(value) == .orderedSame })
        else { throw WalletError.labelDuplicate }
        return value
    }

    mutating func rename(_ id: UInt32, to name: String) throws {
        guard let index = labels.firstIndex(where: { $0.id == id }) else { throw WalletError.stale }
        labels[index].name = try validLabel(name, excluding: id)
    }

    mutating func delete(_ id: UInt32) throws {
        guard !coins.values.contains(where: { $0.label == id && $0.spentBy == nil }) else {
            throw WalletError.labelInUse
        }
        nextLabelID = max(nextLabelID ?? 0, id)
        labels.removeAll { $0.id == id }
    }

    mutating func evict(_ txid: String) {
        for (key, coin) in coins where coin.spentBy == txid {
            coins[key]?.spentBy = nil
        }
        for (key, coin) in coins where coin.txid == txid && coin.height == nil {
            coins[key]?.missing = true
        }
        transactions[txid] = nil
    }

    /// Unavailable transactions are retried for seven days after the last
    /// advertisement. Only sightings on the live connection reset the clock.
    mutating func queue(_ items: [SilentHistoryItem], now: Date = Date()) throws {
        let ms = Int64(now.timeIntervalSince1970 * 1000)
        let oldest = ms - 7 * 24 * 60 * 60 * 1000
        for var item in items {
            item.firstSeenMs = pending[item.txid]?.firstSeenMs ?? ms
            item.lastSeenMs = ms
            pending[item.txid] = item
        }
        pending = pending.filter { _, item in
            max(item.firstSeenMs ?? ms, item.lastSeenMs ?? 0) >= oldest
        }
        guard pending.count <= 100_000 else { throw WalletError.invalidRequest }
    }

    mutating func receive(_ tx: Transaction, item: SilentHistoryItem, receiver: SilentReceiver, date: Date?) throws {
        let id = tx.computeTxid().description
        guard id == item.txid, let tweak = Data(hex: item.tweak), tweak.count == 33 else {
            throw WalletError.invalidTransaction
        }
        let outputs = tx.output()
        let found = try receiver.scan(tweak: tweak, outputs: outputs.map { $0.scriptPubkey.toBytes() }, labels: labelIndices)
        guard !found.isEmpty else { pending[id] = nil; return }
        var amount: UInt64 = 0
        for match in found {
            let txout = outputs[match.index]
            let value = txout.value.toSat()
            guard value <= AmountUnit.maxMoney - amount else { throw WalletError.invalidTransaction }
            amount += value
            let key = "\(id):\(match.index)"
            coins[key] = SilentCoin(txid: id, vout: UInt32(match.index), amount: value,
                                    script: txout.scriptPubkey.toBytes(), tweak: tweak, counter: match.counter,
                                    label: match.label, height: item.confirmation, spentBy: coins[key]?.spentBy)
        }
        record(tx, height: item.confirmation, date: date, fee: nil)
        pending[id] = nil
    }

    mutating func record(_ tx: Transaction, height: UInt32?, date: Date?, fee: UInt64?) {
        let id = tx.computeTxid().description
        let inputs = tx.input().map { $0.previousOutput.identifier }
        var delta: Int64 = 0
        var involved = false
        for key in inputs {
            guard let coin = coins[key] else { continue }
            coins[key]?.spentBy = id
            delta -= Int64(coin.amount)
            involved = true
        }
        var outputs = [TransferOutput]()
        for (index, txout) in tx.output().enumerated() {
            let key = "\(id):\(index)"
            if let coin = coins[key] {
                delta += Int64(coin.amount)
                involved = true
                outputs.append(TransferOutput(destination: coin.coin.address, amount: coin.amount, mine: true))
            } else { outputs.append(TransferOutput(txout, wallet: nil)) }
        }
        guard involved else { return }
        let old = transactions[id]
        transactions[id] = Activity(id: id, rail: .bitcoin, delta: delta, fee: fee ?? old?.fee, timestamp: date ?? old?.timestamp,
                                    height: height, pending: height == nil, replaceable: tx.isExplicitlyRbf(),
                                    outputs: outputs, memo: "Silent payment", bytes: tx.serialize())
    }

    func adding(to balance: WalletBalance) -> WalletBalance {
        guard !coins.isEmpty else { return balance }
        var result = balance
        let existing = Set(result.coins.map(\.id))
        for item in spendable where !existing.contains(item.id) {
            result.coins.append(item.coin)
            result.total += item.amount
            if item.height != nil { result.confirmed += item.amount }
        }
        let activeTxIDs = Set(coins.values.filter { !$0.missing }.flatMap { coin -> [String] in
            coin.spentBy.map { [coin.txid, $0] } ?? [coin.txid]
        })
        let known = Dictionary(uniqueKeysWithValues: result.history.enumerated().map { ($1.id, $0) })
        for item in transactions.values where activeTxIDs.contains(item.id) {
            if let index = known[item.id] {
                result.history[index].delta += item.delta
                result.history[index].memo = item.memo
                let original = result.history[index].outputs
                result.history[index].outputs = original.enumerated().map { offset, output in
                    guard item.outputs.indices.contains(offset), item.outputs[offset].mine else { return output }
                    return item.outputs[offset]
                }
            } else { result.history.append(item) }
        }
        result.history.sort { ($0.timestamp ?? .distantPast) > ($1.timestamp ?? .distantPast) }
        result.coins.sort { $0.value > $1.value }
        return result
    }
}

struct SilentHistoryItem: Codable, Equatable {
    let txid: String
    let tweak: String
    let height: Int64

    var firstSeenMs: Int64?
    var lastSeenMs: Int64?

    var confirmation: UInt32? { height > 0 ? UInt32(exactly: height) : nil }

    enum CodingKeys: String, CodingKey {
        case txid = "tx_hash"
        case tweak = "tweak_key"
        case height, firstSeenMs, lastSeenMs
    }
}
