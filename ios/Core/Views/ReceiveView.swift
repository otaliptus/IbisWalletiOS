#if os(iOS)
import SwiftUI

struct ReceiveView: View {
    @EnvironmentObject private var model: WalletModel
    @State private var form = ReceiveRequest()
    @State private var advanced = false

    private var unit: AmountUnit {
        if model.rail == .liquid {
            return LiquidAsset.unit(model.liquidAsset, bitcoinUnit: model.preferences.layerUnit)
        }
        return model.preferences.unit
    }

    private var payload: String? {
        try? form.payload(address: model.receiveAddress, rail: model.rail, unit: unit,
                          asset: model.rail == .liquid ? model.liquidAsset : nil)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Panel {
                    HStack {
                        Text(tr("Receive")).font(Ibis.font(19, .semibold))
                        Spacer()
                        if model.rail == .liquid {
                            let index = model.liquidSnapshot.index
                            Button { if index > 0 { model.liquidAddress(index - 1) } } label: { Image(systemName: "chevron.left") }
                                .disabled(index == 0).frame(width: 32, height: 40)
                            Text("#\(index)").monospacedDigit()
                            Button { model.liquidAddress(index + 1, fresh: true) } label: { Image(systemName: "chevron.right") }
                                .disabled(model.status.working || index >= LiquidReceiveAddress.indexLimit - 1)
                                .accessibilityLabel(tr("New address"))
                                .accessibilityIdentifier("liquid.nextAddress")
                                .frame(width: 32, height: 40)
                        } else if let engine = model.bitcoin, engine.descriptors.external.hasWildcard(),
                           let index = model.current?.receiveIndex {
                            Button { model.changeAddress(index - 1) } label: { Image(systemName: "chevron.left") }
                                .disabled(index == 0).frame(width: 32, height: 40)
                            Text("#\(index)").monospacedDigit()
                            Button { model.changeAddress(index + 1, fresh: true) } label: { Image(systemName: "chevron.right") }
                                .disabled(index >= 999_999)
                                .accessibilityLabel(tr("New address"))
                                .accessibilityIdentifier("bitcoin.nextAddress")
                                .frame(width: 32, height: 40)
                        }
                    }
                    if model.isRemoteNode && model.preferences.hidden { Hint("Hidden") }
                    else if let payload {
                        QRCodeView(content: payload, dimension: 256)
                        CopyText(text: payload).accessibilityIdentifier("receive.address")
                        NFCWriteButton(content: .request(payload))
                        ShareLink(item: payload) { Label(tr("Share"), systemImage: "square.and.arrow.up") }
                            .frame(maxWidth: .infinity, minHeight: 40)
                    } else { Hint("Enter a valid amount.", color: Ibis.red) }
                }
                if model.rail == .bitcoin, model.bitcoin?.supportsPayjoin == true, model.preferences.payjoin {
                    Button { model.navigate(.payjoin) } label: {
                        Label(tr("Payjoin"), systemImage: "arrow.triangle.merge")
                    }.buttonStyle(ActionStyle(filled: false)).accessibilityIdentifier("receive.payjoin")
                }
                if model.rail == .bitcoin, model.bitcoin?.source.recovery != nil {
                    Button { model.navigate(.silentPayments) } label: {
                        Label(tr("Silent Payments"), systemImage: "waveform.slash")
                    }.buttonStyle(ActionStyle(filled: false)).accessibilityIdentifier("receive.silent")
                }
                if model.rail == .liquid { LiquidAssetPicker() }
                Panel {
                    DisclosureGroup(tr("Payment request"), isExpanded: $advanced) {
                        VStack(spacing: 14) {
                            let ticker = model.rail == .liquid && model.liquidAsset != LiquidAsset.bitcoin
                                ? LiquidAsset.symbol(model.liquidAsset) : unit.rawValue
                            if model.rail == .bitcoin || model.liquidAsset == LiquidAsset.bitcoin {
                                BitcoinAmountField(amount: $form.amount, max: false, unit: unit, ticker: ticker) {
                                    form.validAmount = $0
                                }
                            } else {
                                Field(tr("Amount") + " (\(ticker))", $form.amount, keyboard: .decimalPad)
                            }
                            Field("Message", $form.message)
                        }.padding(.top, 12)
                    }
                    ReceiveLabelField(form: $form, address: model.receiveAddress)
                }
                Button { model.navigate(.addresses) } label: { Label(tr("Addresses"), systemImage: "list.bullet") }
                    .buttonStyle(ActionStyle(filled: false))
            }.frame(maxWidth: 620).padding(16).frame(maxWidth: .infinity)
        }.scrollDismissesKeyboard(.interactively)
            .onChange(of: model.receiveAddress, initial: true) {
                form.setAddressLabel(model.current?.labels[model.rail].addresses[model.receiveAddress])
            }
            .onChange(of: model.liquidAsset) { form.clearAmount() }
            .onChange(of: unit) { form.clearAmount() }
    }
}

struct ReceiveLabelField: View {
    @EnvironmentObject private var model: WalletModel
    @Binding var form: ReceiveRequest
    var address: String?
    var invoice = false

    var body: some View {
        VStack(spacing: 10) {
            HStack(alignment: .bottom) {
                Field("Label", $form.label)
                if let address, !address.isEmpty {
                    Button(tr("Save")) {
                        let rail = model.rail
                        let label = form.label.trimmed.nonempty
                        model.updateWallet { $0.labels[rail].addresses[address] = label }
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                        to: nil, from: nil, for: nil)
                    }.frame(minHeight: 46)
                }
            }
            Toggle(tr(invoice ? "Embed in invoice" : "Embed in QR"), isOn: $form.embedLabel)
                .tint(Ibis.orange)
                .disabled(form.label.trimmed.isEmpty)
                .accessibilityIdentifier("receive.embed")
        }
        .onChange(of: form.label) {
            if form.label.trimmed.isEmpty { form.embedLabel = false }
        }
    }
}
#endif
