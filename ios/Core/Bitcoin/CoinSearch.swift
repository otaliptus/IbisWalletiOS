import Foundation

/// Matches a specific output. Monetary terms use integer base units so a
/// search remains exact above the range where Double can represent each unit.
struct CoinSearch {
    let labels: WalletLabels.Section
    private let query: String
    private let amountQuery: String
    private let statuses: [String: String]

    init(_ input: String, labels: WalletLabels.Section? = nil, translate: (String) -> String = { $0 }) {
        self.labels = labels ?? WalletLabels.Section()
        query = input.trimmed.lowercased()
        amountQuery = Self.normalizeAmount(query)
        statuses = Dictionary(uniqueKeysWithValues:
            ["Confirmed", "Pending", "Frozen", "Spendable", "Reserved for transfer", "Silent payment"].map {
                ($0, $0.lowercased() + " " + translate($0).lowercased())
            })
    }

    func matches(_ coin: Coin, frozen: Bool, reserved: Bool, silent: Bool = false,
                 silentLabel: String? = nil) -> Bool {
        guard !query.isEmpty else { return true }
        if silent && (query == "sp" || matchesStatus("Silent payment") || contains(silentLabel)) { return true }
        return matches(id: coin.id, address: coin.address, amount: coin.value, asset: nil,
                       confirmed: coin.confirmed, frozen: frozen, reserved: reserved)
    }

    func matches(_ coin: LiquidCoin, frozen: Bool, reserved: Bool) -> Bool {
        matches(id: coin.id, address: coin.address, amount: coin.amount, asset: coin.asset,
                confirmed: coin.confirmed, frozen: frozen, reserved: reserved)
    }

    func matches(_ row: CoinControl.Row) -> Bool {
        guard !query.isEmpty else { return true }
        if row.silent && (query == "sp" || matchesStatus("Silent payment") || contains(row.silentLabel)) { return true }
        return matches(id: row.id, address: row.address, amount: row.amount, asset: row.asset,
                       confirmed: row.confirmed, frozen: row.frozen, reserved: row.reserved)
    }

    private func matches(id: String, address: String, amount: UInt64, asset: String?,
                         confirmed: Bool, frozen: Bool, reserved: Bool) -> Bool {
        guard !query.isEmpty else { return true }
        if contains(id) || contains(address) || contains(labels.addresses[address]) { return true }
        if let end = id.lastIndex(of: ":"), contains(labels.transactions[String(id[..<end])]) { return true }
        if matchesStatus(confirmed ? "Confirmed" : "Pending") { return true }
        if matchesStatus(reserved ? "Reserved for transfer" : (frozen ? "Frozen" : "Spendable")) { return true }
        if let asset, contains(asset) || contains(LiquidAsset.symbol(asset)) { return true }
        guard !amountQuery.isEmpty else { return false }
        let raw = String(amount)
        if raw.contains(amountQuery) { return true }
        if let asset, asset != LiquidAsset.bitcoin {
            let decimal = AmountUnit.bitcoin.format(amount)
            return (decimal + LiquidAsset.symbol(asset).lowercased()).contains(amountQuery)
        }
        let fraction = String(format: "%08llu", amount % 100_000_000)
        let fixed = "\(amount / 100_000_000).\(fraction)"
        let decimal = AmountUnit.bitcoin.format(amount)
        return (raw + "sats").contains(amountQuery) || (fixed + "btc").contains(amountQuery)
            || (decimal + "btc").contains(amountQuery)
    }

    private func matchesStatus(_ status: String) -> Bool {
        statuses[status]?.contains(query) == true
    }

    private func contains(_ value: String?) -> Bool {
        value?.lowercased().contains(query) == true
    }

    private static func normalizeAmount(_ text: String) -> String {
        text.filter { !$0.isWhitespace && $0 != "," }
    }
}
