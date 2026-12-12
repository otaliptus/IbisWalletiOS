#if os(iOS)
import SwiftUI

struct BitcoinAmountField: View {
    @EnvironmentObject private var model: WalletModel
    @Binding var amount: String
    let max: Bool
    let unit: AmountUnit
    var ticker: String?
    var onValidation: (Bool) -> Void = { _ in }

    @State private var enteredFiat: String?
    @State private var convertedAmount: String?

    private var quote: FiatQuote? {
        FiatQuote(market: model.preferences.market, price: model.price)
    }

    private var separator: String { Locale.current.decimalSeparator ?? "." }

    var body: some View {
        let symbol = ticker ?? unit.rawValue
        VStack(alignment: .leading, spacing: 6) {
            if let quote, enteredFiat != nil {
                Field(tr("Amount") + " (\(quote.currency))", fiatBinding(quote), keyboard: .decimalPad)
            } else {
                Field(tr("Amount") + " (\(symbol))", bitcoinBinding, keyboard: .decimalPad)
            }
            if let quote {
                if let hint = model.conversionHint(amount, unit: unit, symbol: symbol, enteringFiat: enteredFiat != nil) {
                    Hint(hint)
                }
                Button {
                    if enteredFiat == nil {
                        // Toggling the display alone must never round a satoshi amount.
                        enteredFiat = (try? unit.parse(amount)).map {
                            quote.input(for: $0, decimalSeparator: separator)
                        } ?? ""
                        convertedAmount = amount
                    } else { endConversion() }
                } label: {
                    Label(enteredFiat == nil ? quote.currency : symbol, systemImage: "arrow.left.arrow.right")
                        .font(Ibis.font(14, .medium)).frame(minHeight: 36)
                }
                .accessibilityIdentifier("send.currency")
            }
        }
        .disabled(max)
        .onAppear { if enteredFiat == nil { onValidation(true) } }
        .onChange(of: unit) { endConversion() }
        .onChange(of: max) { endConversion() }
        .onChange(of: quote?.currency) { endConversion() }
        .onChange(of: amount) { _, value in
            if value != convertedAmount { endConversion() }
        }
    }

    private var bitcoinBinding: Binding<String> {
        Binding(get: { amount }, set: { value in
            if unit == .bitcoin && separator == "," {
                amount = value.replacingOccurrences(of: ",", with: ".")
            } else { amount = value }
        })
    }

    private func fiatBinding(_ quote: FiatQuote) -> Binding<String> {
        Binding(get: { enteredFiat ?? "" }, set: { value in
            enteredFiat = value
            let sats = try? quote.sats(value, decimalSeparator: separator)
            let result = sats.map(unit.format) ?? ""
            convertedAmount = result
            amount = result
            onValidation(value.isEmpty || sats != nil)
        })
    }

    private func endConversion() {
        enteredFiat = nil
        convertedAmount = nil
        onValidation(true)
    }
}

extension WalletModel {
    /// Hide only the conversion preview. The user still needs to see the value being typed.
    func conversionHint(_ amount: String, unit: AmountUnit, symbol: String, enteringFiat: Bool) -> String? {
        guard let sats = try? unit.parse(amount), sats > 0 else { return nil }
        if preferences.hidden { return "≈ ••••••" }
        if enteringFiat { return "≈ \(amount) \(symbol)" }
        return fiat(sats).map { "≈ " + $0 }
    }
}

/// Keep an invalid fiat entry distinct from a genuinely blank amount. A blank
/// amount is valid for some invoices and may be filled by the payment provider.
struct RecipientAmountField: View {
    @Binding var entry: BitcoinSendDraft.Entry
    let unit: AmountUnit

    var body: some View {
        BitcoinAmountField(amount: $entry.amount, max: entry.max, unit: unit) {
            entry.validAmount = $0
        }
    }
}
#endif
