import Foundation

/// A snapshot for the picker. Transaction construction checks the live wallet
/// again, since a sync can change confirmations and reservations during review.
struct CoinControl {
    struct Row: Identifiable {
        let id: String
        let amount: UInt64
        let asset: String? // nil for Bitcoin, asset ID for Liquid
        let address: String
        let confirmed: Bool
        let change: Bool
        let index: UInt32?
        let frozen: Bool
        let reserved: Bool
        let selectable: Bool
        var payjoin = false
        var dust = false
        var silent = false
        var silentLabel: String?

        var shortOutpoint: String {
            guard let separator = id.lastIndex(of: ":") else { return id }
            let txid = id[..<separator]
            guard txid.count > 24 else { return id }
            return "\(txid.prefix(16))...\(txid.suffix(8))\(id[separator...])"
        }
    }

    let rows: [Row]

    init(bitcoin coins: [Coin], record: WalletRecord?, policy: CoinPolicy,
         rate: Double?, ledger: SilentLedger? = nil, excludeSilent: Bool = false) {
        let reservations = record?.reservedCoins() ?? []
        let payjoins = record?.payjoinReservations ?? []
        let frozen = record?.frozen ?? []
        rows = coins.map { coin in
            let silent = ledger?.coins[coin.id]
            let available = !frozen.contains(coin.id) && !reservations.contains(coin.id)
            let selectable = available && (coin.confirmed || !policy.confirmedOnly) && !(excludeSilent && silent != nil)
            var row = Row(id: coin.id, amount: coin.value, asset: nil, address: coin.address,
                          confirmed: coin.confirmed, change: coin.isChange, index: nil,
                          frozen: frozen.contains(coin.id), reserved: reservations.contains(coin.id), selectable: selectable)
            row.payjoin = payjoins.contains(coin.id)
            row.dust = policy.suspectedDust(coin, feeRate: rate)
            row.silent = silent != nil
            if let label = silent?.label { row.silentLabel = ledger?.labels.first { $0.id == label }?.name }
            return row
        }
    }

    init(liquid coins: [LiquidCoin], record: WalletRecord?, policy: CoinPolicy) {
        let reservations = record?.reservedCoins() ?? []
        let frozen = record?.frozen ?? []
        rows = coins.map { coin in
            let available = !frozen.contains(coin.id) && !reservations.contains(coin.id)
            return Row(id: coin.id, amount: coin.amount, asset: coin.asset, address: coin.address,
                       confirmed: coin.confirmed, change: coin.change, index: coin.index,
                       frozen: frozen.contains(coin.id), reserved: reservations.contains(coin.id),
                       selectable: available && (coin.confirmed || !policy.confirmedOnly))
        }
    }

    var selectable: Set<String> { Set(rows.filter(\.selectable).map(\.id)) }

    func reconcile(_ selection: Set<String>) -> Set<String> {
        selection.isEmpty ? [] : selection.intersection(selectable)
    }

    /// Group separately so L-BTC, USDt and unknown asset units are never added together.
    func totals(_ selection: Set<String>) -> [String: UInt64] {
        var result = [String: UInt64]()
        for row in rows where row.selectable && selection.contains(row.id) {
            let key = row.asset ?? "BTC"
            let (total, overflow) = result[key, default: 0].addingReportingOverflow(row.amount)
            guard !overflow else { return [:] }
            result[key] = total
        }
        return result
    }
}
