import BitcoinDevKit
import XCTest
@testable import IbisKit

/// An in-memory Electrum history with one funding transaction. No transactions
/// leave the listener on the loopback interface. The tip is the genesis block.
final class ElectrumChain {
    let funding: Transaction
    let address: String
    private var transactions = [String: Transaction]()
    private var broadcasts = [String]()
    private var failNext: Bool

    init(address: String, value: UInt64 = 100_000, rejectFirstBroadcast: Bool = false,
         additionalAddresses: [String] = []) throws {
        self.address = address
        self.failNext = rejectFirstBroadcast
        let payees = try ([address] + additionalAddresses).map {
            try Address(address: $0, network: .bitcoin).scriptPubkey().toBytes()
        }
        // BDK requests the complete previous transaction to calculate the fee.
        let parent = try Self.payment(previous: Data(repeating: 0x11, count: 32),
                                      value: value * UInt64(payees.count) + 1_000,
                                      scripts: [Data([0, 20]) + Data(repeating: 0x22, count: 20)])
        let previous = try XCTUnwrap(Data(hex: parent.computeTxid().description))
        funding = try Self.payment(previous: Data(previous.reversed()), value: value, scripts: payees)
        transactions[parent.computeTxid().description] = parent
        transactions[funding.computeTxid().description] = funding
    }

    private static func payment(previous: Data, value: UInt64, scripts: [Data]) throws -> Transaction {
        var bytes = Data([1, 0, 0, 0, 1]) + previous
        bytes += Data([0, 0, 0, 0, 0, 255, 255, 255, 255])
        bytes += BitcoinEncoding.compact(UInt64(scripts.count))
        for script in scripts {
            bytes += BitcoinEncoding.little(value) + BitcoinEncoding.sized(script)
        }
        bytes += Data(repeating: 0, count: 4)
        return try Transaction(transactionBytes: bytes)
    }

    func history(_ hash: String) -> [JSONObject] {
        let ids = [funding.computeTxid().description] + broadcasts
        return ids.compactMap { id in
            guard let tx = transactions[id] else { return nil }
            let spent = tx.input().compactMap { input -> TxOut? in
                let point = input.previousOutput
                guard let outputs = transactions[point.txid.description]?.output(),
                      outputs.indices.contains(Int(point.vout)) else { return nil }
                return outputs[Int(point.vout)]
            }
            guard (spent + tx.output()).contains(where: {
                Data(Cryptography.sha256($0.scriptPubkey.toBytes()).reversed()).hex == hash
            }) else { return nil }
            return ["tx_hash": id, "height": 0]
        }
    }

    func transaction(_ id: String) throws -> String {
        guard let tx = transactions[id] else { throw WalletError.invalidTransaction }
        return tx.serialize().hex
    }

    func broadcast(_ hex: String) throws -> String {
        let tx = try Transaction(transactionBytes: XCTUnwrap(Data(hex: hex)))
        let id = tx.computeTxid().description
        if failNext {
            failNext = false
            // A well-formed response for a different transaction must be rejected.
            return String(repeating: "00", count: 32)
        }
        let spent = Set(broadcasts.flatMap { transactions[$0]?.input().map(\.previousOutput.identifier) ?? [] })
        guard !tx.input().isEmpty,
              tx.input().allSatisfy({ input in
                  let point = input.previousOutput
                  return !spent.contains(point.identifier) &&
                    transactions[point.txid.description]?.output().indices.contains(Int(point.vout)) == true
              }) else { throw WalletError.stale }
        transactions[id] = tx
        broadcasts.append(id)
        return id
    }
}
