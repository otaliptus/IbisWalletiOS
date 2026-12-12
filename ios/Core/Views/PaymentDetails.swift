#if os(iOS)
import SwiftUI

struct PaymentDetails: View {
    @EnvironmentObject private var model: WalletModel
    let inspection: PaymentInspection
    private var request: PaymentRequest { inspection.request }

    var body: some View {
        Panel("Payment request") {
            LabeledContent(tr("Network"), value: request.rail.rawValue)
            LabeledContent(tr("Type"), value: tr(inspection.type))
            if let amount = request.amount {
                let unit = request.rail == .bitcoin ? model.preferences.unit : model.preferences.layerUnit
                let value = request.rail == .liquid
                    ? model.assetAmount(amount, asset: request.assetID ?? LiquidAsset.bitcoin, hidden: false)
                    : unit.format(amount) + " " + unit.rawValue
                LabeledContent(tr("Amount"), value: value)
            }
            if let invoice = inspection.invoice { invoiceDetails(invoice) }
            if let offer = inspection.offer { offerDetails(offer) }
            if let label = request.label { field("Label", label) }
            if let message = request.message { field("Message", message) }
            if let asset = request.assetID {
                field("Asset ID", asset)
                LiquidPrecisionNote(asset: asset)
            }
            if let id = inspection.identity { field("Identity public key", id.hex) }
            if let url = inspection.endpoint { field("URL", url.absoluteString) }
            if let lightning = request.lightning { field("Lightning", lightning) }
            if let offer = request.offer { field("Offer", offer) }
            if let pj = request.payjoin {
                field(request.payjoinRequired ? "Payjoin required" : "Payjoin", pj)
                if request.disableOutputSubstitution { Hint("Output substitution disabled") }
            }
            field(inspection.invoice != nil ? "Invoice" : inspection.offer != nil ? "Offer" : "Destination",
                  request.destination)
        }
        .accessibilityIdentifier("decoder.result")
    }

    @ViewBuilder private func field(_ label: String, _ value: String) -> some View {
        Hint(label)
        CopyText(text: value)
    }

    @ViewBuilder private func invoiceDetails(_ invoice: Bolt11) -> some View {
        if let amount = invoice.amountMsat {
            LabeledContent(tr("Amount"), value: LightningPayment.format(amount))
        } else { Hint("No fixed amount") }
        if let memo = invoice.memo { field("Description", memo) }
        LabeledContent(tr("Created"), value: model.preferences.displayDate(invoice.created, time: true))
        expiry(invoice.expires)
        field("Payment hash", invoice.hash.hex)
        if let hash = invoice.descriptionHash { field("Description hash", hash.hex) }
        field("Payee", invoice.payee.hex)
    }

    @ViewBuilder private func offerDetails(_ offer: Bolt12Offer) -> some View {
        if !offer.supportsBitcoin { Hint("This offer does not support Bitcoin mainnet.", color: Ibis.amber) }
        if let amount = offer.amount {
            if let currency = offer.currency {
                LabeledContent(tr("Amount in minor units"), value: "\(amount) \(currency)")
            } else { LabeledContent(tr("Amount"), value: LightningPayment.format(amount)) }
        }
        if let description = offer.description { field("Description", description) }
        if let issuer = offer.issuer { field("Issuer", issuer) }
        if let id = offer.issuerID { field("Issuer public key", id.hex) }
        if let quantity = offer.quantity {
            LabeledContent(tr("Maximum quantity"), value: quantity == 0 ? tr("Unlimited") : String(quantity))
        }
        if let date = offer.expiry { expiry(date) }
    }

    @ViewBuilder private func expiry(_ date: Date) -> some View {
        LabeledContent(tr("Expiry"), value: model.preferences.displayDate(date, time: true))
        if date <= Date() { Hint("Expired", color: Ibis.amber) }
    }
}
#endif
