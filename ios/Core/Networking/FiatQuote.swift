import Foundation

/// Fiat is an input aid. Drafts and transaction builders always carry a
/// Bitcoin amount, so a later price update cannot change an approved payment.
struct FiatQuote: Equatable {
    let currency: String
    private let price: Decimal
    private static let posix = Locale(identifier: "en_US_POSIX")

    init?(market: FiatMarket, price: Double?) {
        guard market.source != .off, let price, price.isFinite, (1e-8...1e18).contains(price),
              let decimal = Decimal(string: String(price), locale: Self.posix), decimal > 0 else { return nil }
        self.price = decimal
        currency = market.currency
    }

    func sats(_ input: String, decimalSeparator: String = ".") throws -> UInt64 {
        // Accept an ungrouped decimal with up to two fraction digits. Reject
        // signs, scientific notation, grouping and multiple separators.
        let raw = input.trimmed
        let normalized = decimalSeparator == "," ? raw.replacingOccurrences(of: ",", with: ".") : raw
        let parts = normalized.components(separatedBy: ".")
        guard raw.utf8.count <= 30, parts[0].isASCIIDigits, parts[0].count <= 26,
              parts.count == 1 || (parts.count == 2 && parts[1].isASCIIDigits && parts[1].count <= 2),
              let money = Decimal(string: normalized, locale: Self.posix) else { throw WalletError.invalidAmount }
        var exact = money * 100_000_000 / price
        var rounded = Decimal()
        NSDecimalRound(&rounded, &exact, 0, .plain)
        guard !rounded.isNaN, rounded > 0, rounded <= Decimal(AmountUnit.maxMoney) else {
            throw WalletError.invalidAmount
        }
        return NSDecimalNumber(decimal: rounded).uint64Value
    }

    func input(for sats: UInt64, decimalSeparator: String = ".") -> String {
        var exact = Decimal(sats) * price / 100_000_000
        var rounded = Decimal()
        NSDecimalRound(&rounded, &exact, 2, .plain)
        let components = NSDecimalNumber(decimal: rounded).stringValue.components(separatedBy: ".")
        let fraction = components.count == 2 ? components[1] : ""
        return components[0] + decimalSeparator + String((fraction + "00").prefix(2))
    }
}
