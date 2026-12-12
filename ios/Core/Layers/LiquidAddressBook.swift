#if os(iOS)
import Foundation
import LiquidWalletKit

/// Built on the LiquidWallet actor. Only the requested addresses cross
/// into the UI, never the wallet handle or private blinding keys.
struct LiquidAddressBook {
    let wallet: Wollet

    private struct Position: Hashable {
        let index: UInt32
        let change: Bool
    }

    func rows(group: WalletAddressGroup, count: Int?, asset: String,
              gap: UInt32, revealed: UInt32) throws -> [AddressEntry] {
        if let count, !(1...5000).contains(count) { throw WalletError.invalidAmount }
        var activity = [Position: Set<String>]()
        for output in try wallet.txos() {
            let key = Position(index: output.wildcardIndex(), change: output.extInt() == .internal)
            activity[key, default: []].insert(output.outpoint().txid().description)
        }
        var balances = [Position: UInt64]()
        var otherAssets = Set<Position>()
        for coin in try wallet.utxos() {
            let key = Position(index: coin.wildcardIndex(), change: coin.extInt() == .internal)
            activity[key, default: []].insert(coin.outpoint().txid().description)
            let value = coin.unblinded()
            guard value.asset() == asset else { otherAssets.insert(key); continue }
            let sum = balances[key, default: 0].addingReportingOverflow(value.value())
            guard !sum.overflow else { throw WalletError.invalidAmount }
            balances[key] = sum.partialValue
        }
        let positions: [Position]
        switch group {
        case .used:
            positions = activity.keys.sorted { $0.change == $1.change ? $0.index < $1.index : !$0.change }
        case .receive, .change:
            let change = group == .change
            let used = Set(activity.keys.filter { $0.change == change }.map(\.index))
            let target = count ?? AddressBrowser.unusedCount(used: used, revealed: change ? nil : revealed,
                                                             gap: gap, minimum: 60)
            positions = (0..<LiquidReceiveAddress.indexLimit).lazy.filter { !used.contains($0) }
                .prefix(target).map { Position(index: $0, change: change) }
        }
        let descriptor = try wallet.descriptor()
        let curve = try Curve()
        var rows = try positions.map { key -> AddressEntry in
            try Task.checkCancellation()
            let address: String
            if key.change {
                address = try Self.confidentialAddress(descriptor: descriptor, chain: .internal, index: key.index, curve: curve)
            } else {
                address = try wallet.address(index: key.index).address().description
            }
            return AddressEntry(address: address, index: key.index, change: key.change,
                                transactionCount: activity[key]?.count ?? 0, balance: balances[key] ?? 0,
                                holdsOtherAssets: otherAssets.contains(key))
        }
        if group == .used { rows.sort(by: AddressEntry.fundedFirst) }
        return count.map { Array(rows.prefix($0)) } ?? rows
    }

    static func confidentialAddress(descriptor: WolletDescriptor, chain: Chain, index: UInt32, curve: Curve) throws -> String {
        let script = try descriptor.scriptPubkey(extInt: chain, index: index)
        guard let blinding = descriptor.deriveBlindingKey(scriptPubkey: script) else { throw WalletError.invalidKey }
        let key = try curve.publicKey(blinding.bytes())
        let value = try LiquidConfidentialAddress.encode(script: script.bytes(), blindingKey: key)
        let parsed = try LiquidWalletKit.Address(s: value)
        guard parsed.isBlinded(), parsed.network().isMainnet(), parsed.scriptPubkey().bytes() == script.bytes() else {
            throw WalletError.invalidAddress
        }
        return parsed.description
    }
}
#endif
