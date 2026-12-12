#if os(iOS)
import SwiftUI

struct IncomingPaymentView: View {
    @EnvironmentObject private var model: WalletModel
    let preview: IncomingPayment

    var body: some View {
        NavigationStack {
            Page(preview.origin == .link ? "Opened from a link" : "Payment request") {
                Panel {
                    Hint("Verify the recipient before sending.", color: Ibis.amber)
                    if let name = model.current?.name { LabeledContent(tr("Wallet"), value: name) }
                    VerbatimText(value: preview.original).privacySensitive()
                }
                ForEach(preview.choices) { choice in
                    Panel(choice.rail.rawValue) {
                        if choice.request.rail != choice.rail {
                            LabeledContent(tr("Network"), value: choice.request.rail.rawValue)
                        }
                        if let amount = choice.request.amount {
                            LabeledContent(tr("Amount"), value: amountText(amount, choice: choice))
                        }
                        if let asset = choice.request.assetID {
                            CopyText(text: asset)
                            LiquidPrecisionNote(asset: asset)
                        }
                        if let label = choice.request.label { LabeledContent(tr("Label"), value: label) }
                        if choice.request.payjoinRequired { Hint("Payjoin required", color: Ibis.amber) }
                        CopyText(text: choice.request.destination)
                        Button(tr("Continue") + " · " + choice.rail.rawValue) {
                            model.acceptPayment(choice, from: preview)
                        }
                        .buttonStyle(ActionStyle())
                        .accessibilityIdentifier("incoming.\(choice.rail.rawValue)")
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("Cancel")) { model.incomingPayment = nil }
                        .accessibilityIdentifier("incoming.cancel")
                }
            }
        }
        .presentationDetents([.large])
    }

    private func amountText(_ amount: UInt64, choice: PaymentRoute) -> String {
        if choice.rail == .liquid {
            return model.assetAmount(amount, asset: choice.request.assetID ?? LiquidAsset.bitcoin, hidden: false)
        }
        let unit = choice.rail == .bitcoin ? model.preferences.unit : model.preferences.layerUnit
        return unit.format(amount) + " " + unit.rawValue
    }
}
#endif
