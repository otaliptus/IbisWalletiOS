import BitcoinDevKit
import Foundation

/// A watched script may have no public key or descriptor. Reconstruct its outputs and spends
/// from the referenced transactions, without trusting a separate server-provided balance.
struct AddressHistory: Codable {
    struct Entry: Codable {
        let bytes: Data
        let height: UInt32?
        let time: Date?
    }
    let entries: [Entry]
    let tip: UInt32

    static func scriptHash(_ address: String) throws -> String {
        let script = try Address(address: address, network: .bitcoin).scriptPubkey().toBytes()
        return Data(Cryptography.sha256(script).reversed()).hex
    }

    func balance(for address: String) throws -> WalletBalance {
        let script = try Address(address: address, network: .bitcoin).scriptPubkey().toBytes()
        let transactions = try entries.map { try Transaction(transactionBytes: $0.bytes) }
        var owned = [String: Coin]()
        var outputs = [String: UInt64]()
        var spent = Set<String>()
        var ids = Set<String>()
        for (index, tx) in transactions.enumerated() {
            let txid = tx.computeTxid().description
            guard ids.insert(txid).inserted else { throw WalletError.invalidTransaction }
            var sum: UInt64 = 0
            for (position, output) in tx.output().enumerated() {
                let value = output.value.toSat()
                guard value <= AmountUnit.maxMoney - sum else { throw WalletError.invalidAmount }
                sum += value
                let ref = "\(txid):\(position)"
                outputs[ref] = value
                if output.scriptPubkey.toBytes() == script {
                    owned[ref] = Coin(txid: txid, index: UInt32(position), value: value, address: address,
                                      script: script, isChange: false, confirmed: entries[index].height != nil)
                }
            }
            if !tx.isCoinbase() {
                for input in tx.input() {
                    guard spent.insert(input.previousOutput.identifier).inserted else { throw WalletError.invalidTransaction }
                }
            }
        }

        var balance = WalletBalance(height: tip)
        for coin in owned.values where !spent.contains(coin.id) {
            guard coin.value <= AmountUnit.maxMoney - balance.total else { throw WalletError.invalidAmount }
            balance.coins.append(coin)
            balance.total += coin.value
            if coin.confirmed { balance.confirmed += coin.value }
        }
        balance.coins.sort { $0.value > $1.value }
        for (entry, tx) in zip(entries, transactions) {
            let refs = tx.input().map { $0.previousOutput.identifier }
            let inputValues = refs.compactMap { outputs[$0] }
            var totalIn: UInt64 = 0
            for value in inputValues {
                guard value <= AmountUnit.maxMoney - totalIn else { throw WalletError.invalidAmount }
                totalIn += value
            }
            let paid = refs.compactMap { owned[$0]?.value }.reduce(0, +)
            let received = tx.output().filter { $0.scriptPubkey.toBytes() == script }.reduce(UInt64.zero) { $0 + $1.value.toSat() }
            let totalOut = tx.output().reduce(UInt64.zero) { $0 + $1.value.toSat() }
            let fee = inputValues.count == refs.count && totalIn >= totalOut ? totalIn - totalOut : nil
            let outputs = tx.output().map { output in
                TransferOutput(output, wallet: nil, watched: script)
            }
            guard paid > 0 || outputs.contains(where: \.mine) else { throw WalletError.invalidTransaction }
            balance.history.append(Activity(id: tx.computeTxid().description, rail: .bitcoin,
                delta: Int64(received) - Int64(paid), fee: fee, timestamp: entry.time, height: entry.height,
                pending: entry.height == nil, replaceable: tx.isExplicitlyRbf(), outputs: outputs, bytes: entry.bytes))
        }
        balance.history.sort { ($0.height ?? .max) > ($1.height ?? .max) }
        return balance
    }
}
