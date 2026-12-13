import Foundation

/// A query is scoped to the current wallet and rail. Search only the in-memory
/// view of a wallet so the OS search index never receives the wallet history.
struct HistorySearch {
    let labels: WalletLabels.Section
    let metadata: HistoryMetadata
    private let silentRecipients: [String: [String: String]]
    private let query: String
    private let terms: [Substring]
    private let dates: DateTerms?

    init(_ input: String, wallet: WalletRecord?, rail: PaymentRail,
         locale: Locale = .current, timeZone: TimeZone = .current) {
        labels = wallet?.labels[rail] ?? WalletLabels.Section()
        metadata = wallet?[history: rail] ?? HistoryMetadata()
        silentRecipients = rail == .bitcoin ? wallet?.silentRecipients ?? [:] : [:]
        query = Self.normalize(input.trimmed)
        terms = Self.split(query)
        dates = terms.isEmpty ? nil : DateTerms(locale: locale, timeZone: timeZone)
    }

    func matches(_ item: Activity) -> Bool {
        guard !terms.isEmpty else { return true }
        let id = item.id
        var fields = [id, item.memo, item.searchableAmount, item.asset, item.rail.rawValue]
        if let label = labels.transactions[id] { fields.append(label) }
        if let source = metadata.transactionSources[id]?.title { fields.append(source) }
        if let reference = item.onchainID { fields.append(reference) }
        if let asset = item.token { fields.append(asset.id) }
        if item.rail == .liquid { fields.append(LiquidAsset.symbol(item.asset)) }

        func addAddress(_ address: String?) {
            guard let address else { return }
            fields.append(address)
            if let label = labels.addresses[address] { fields.append(label) }
        }
        addAddress(item.counterparty)
        addAddress(metadata.paymentRecipients[id])
        addAddress(metadata.depositAddresses[id])
        if let reference = item.onchainID { addAddress(metadata.depositAddresses[reference]) }
        if let swap = metadata.swapDetails[id] {
            fields.append(swap.swapId)
            addAddress(swap.depositAddress)
            addAddress(swap.receiveAddress)
            addAddress(swap.refundAddress)
        }
        for output in item.outputs {
            addAddress(output.destination)
            addAddress(silentRecipients[id]?[output.destination])
        }

        // Preserve substring lookup for partial transaction IDs and addresses.
        let text = Self.normalize(fields.joined(separator: " "))
        if text.contains(query) { return true }
        let tokens = Self.split(text)
        var missing = terms.filter { term in !tokens.contains { $0.hasPrefix(term) } }
        if missing.isEmpty { return true }
        guard let date = item.timestamp, let dates else { return false }
        let dateTokens = Self.split(Self.normalize(dates.text(for: date)))
        missing.removeAll { term in dateTokens.contains { $0.hasPrefix(term) } }
        return missing.isEmpty
    }

    private static func normalize(_ input: String) -> String {
        input.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    private static func split(_ input: String) -> [Substring] {
        input.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
    }
}

/// Android indexes short and long month names, padded and unpadded dates,
/// two- and four-digit years, and time to the minute. Build the month names
/// just once per query, even for wallets with thousands of transactions.
private struct DateTerms {
    let calendar: Calendar
    let months: [String]

    init(locale: Locale, timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
        var names = Array(repeating: "", count: 12)
        for language in Set([locale, Locale(identifier: "en_US")]) {
            calendar.locale = language
            for symbols in [calendar.monthSymbols, calendar.shortMonthSymbols,
                            calendar.standaloneMonthSymbols, calendar.shortStandaloneMonthSymbols] {
                for (index, value) in symbols.prefix(12).enumerated() {
                    names[index] += " " + value
                }
            }
        }
        months = names
    }

    func text(for date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        guard let year = parts.year, let month = parts.month, (1...12).contains(month),
              let day = parts.day, let hour = parts.hour, let minute = parts.minute else { return "" }
        let numeric = String(format: "%04d %02d %02d %02d %02d %02d", year, year % 100, month, day, hour, minute)
        return "\(numeric) \(month) \(day)" + months[month - 1]
    }
}
