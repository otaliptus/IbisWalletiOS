#if os(iOS)
import SwiftUI

struct NodeReceiveView: View {
    @EnvironmentObject private var model: WalletModel
    @State private var amount = ""
    @State private var memo = ""
    @State private var validAmount = true
    @State private var working = false

    var body: some View {
        if model.rail == .bitcoin, !model.receiveAddress.isEmpty {
            ReceiveView()
                .safeAreaInset(edge: .bottom) {
                    if model.status.active {
                        Button(tr("New address")) { generate() }
                            .buttonStyle(ActionStyle(filled: false)).padding(.horizontal).disabled(working)
                    }
                }
        } else {
            ScrollView {
                VStack(spacing: 16) {
                    if model.rail == .lightning, let invoice = model.nodeInvoice {
                        invoiceView(invoice)
                    } else if !model.status.active {
                        ConnectNodeButton()
                    } else if model.rail == .bitcoin {
                        Button(tr("New address")) { generate() }.buttonStyle(ActionStyle())
                    } else {
                        Panel("Lightning invoice") {
                            BitcoinAmountField(amount: $amount, max: false, unit: model.preferences.layerUnit) {
                                validAmount = $0
                            }
                            Hint("Leave blank for the payer to choose the amount.")
                            Field("Description", $memo)
                            Button(tr("Create invoice")) { generate() }.buttonStyle(ActionStyle()).disabled(!validAmount)
                        }
                    }
                    if working { ProgressView() }
                }.frame(maxWidth: 620).padding(16).frame(maxWidth: .infinity)
            }.disabled(working).scrollDismissesKeyboard(.interactively)
        }
    }

    private func invoiceView(_ invoice: Bolt11) -> some View {
        let settled = model.balance.history.contains {
            $0.id == invoice.hash.hex && $0.delta >= 0 && !$0.failed && !$0.pending
        }
        return Panel("Lightning invoice") {
            if settled {
                Label(tr("Payment received"), systemImage: "checkmark.circle.fill").foregroundStyle(Ibis.green)
            } else {
                TimelineView(.explicit([Date(), invoice.expires])) { context in
                    if invoice.expires <= context.date { Hint("Invoice expired", color: Ibis.amber) }
                    else if model.preferences.hidden { Hint("Hidden") }
                    else {
                        QRCodeView(content: invoice.encoded.uppercased(), dimension: 256)
                        if let value = invoice.amountMsat {
                            Text(LightningPayment.format(value)).font(Ibis.font(22, .bold))
                        }
                        if let text = invoice.memo { Text(text) }
                        HStack { Hint("Expires in"); Text(invoice.expires, style: .timer) }
                        CopyText(text: invoice.encoded)
                        NFCWriteButton(content: .request(invoice.encoded))
                        ShareLink(item: invoice.encoded) { Label(tr("Share"), systemImage: "square.and.arrow.up") }
                    }
                }
            }
            Button(tr("New invoice")) {
                amount = ""
                validAmount = true
                memo = ""
                model.nodeInvoice = nil
            }.buttonStyle(ActionStyle(filled: false))
        }
        .task(id: invoice.hash) {
            while !Task.isCancelled, invoice.expires > Date(), model.nodeInvoice == invoice {
                if model.balance.history.contains(where: {
                    $0.id == invoice.hash.hex && !$0.failed && !$0.pending && $0.delta >= 0
                }) { return }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                if !Task.isCancelled { model.syncNode() }
            }
        }
    }

    private func generate() {
        guard let client = model.nodeClient, !working else { return }
        let epoch = model.networkID
        working = true
        Task {
            defer { working = false }
            do {
                if model.rail == .bitcoin { try await model.newNodeAddress() }
                else {
                    let value = amount.trimmed.isEmpty ? nil : try model.preferences.layerUnit.parse(amount)
                    let invoice = try await client.createInvoice(amount: value, memo: memo.trimmed)
                    guard model.networkID == epoch else { return }
                    model.nodeInvoice = invoice
                }
            } catch { if model.networkID == epoch { model.report(error) } }
        }
    }
}

struct ConnectNodeButton: View {
    @EnvironmentObject private var model: WalletModel

    var body: some View {
        Panel("Lightning node") {
            if model.status.working {
                HStack { ProgressView(); Hint(model.status.rawValue) }
            } else {
                Hint("Connect your node to continue.")
                Button(tr("Connect")) { model.connectNode() }.buttonStyle(ActionStyle())
            }
            Button(tr("Connection settings")) { model.navigate(.servers) }
        }
    }
}

struct NodeSendView: View {
    @EnvironmentObject private var model: WalletModel
    @Binding var form: LayerSendDraft
    @State private var working = false
    @State private var preview: LightningPayment?
    @State private var receipt: LightningReceipt?
    @State private var epoch = UUID()
    @State private var confirmed = false

    var body: some View {
        if model.rail == .bitcoin { NodeWithdrawalView(form: $model.bitcoinDraft) }
        else {
            ScrollView {
                VStack(spacing: 16) {
                    if let receipt {
                        Panel("Payment sent") {
                            Label(tr("Paid"), systemImage: "checkmark.circle.fill").foregroundStyle(Ibis.green)
                            CopyText(text: receipt.hash)
                            if let fee = receipt.feeMsat { LabeledContent(tr("Fee"), value: LightningPayment.format(fee)) }
                            DisclosureGroup(tr("Payment proof")) { CopyText(text: receipt.preimage.hex, sensitive: true) }
                        }
                        Button(tr("Done")) { model.home() }.buttonStyle(ActionStyle())
                    } else if let preview { review(preview) }
                    else {
                        if !model.status.active { ConnectNodeButton() }
                        Panel("Send Lightning") {
                            Field("Invoice, LNURL or Lightning address", $form.entries[0].address, multiline: true)
                            ScanButton(nfc: true) { data in form.entries[0].address = String(decoding: data, as: UTF8.self) }
                            RecipientAmountField(entry: $form.entries[0], unit: form.unit)
                            Hint("For a fixed invoice, leave this blank or enter its exact amount.")
                            let destination = form.entries[0].address
                            if destination.contains("@") || destination.lowercased().contains("lnurl1") {
                                Field("Comment", $form.comment)
                            }
                            Field("Label", $form.label)
                            if model.current?.node?.type != .nwc {
                                Field("Maximum fee (%)", $form.feePercent, keyboard: .decimalPad)
                            }
                        }
                        Button(tr("Review")) { prepare() }.buttonStyle(ActionStyle())
                            .disabled(!model.status.active || !form.entries[0].readyForReview)
                    }
                    if working || model.spending { ProgressView() }
                }.frame(maxWidth: 620).padding(16).frame(maxWidth: .infinity)
            }
            .disabled(working || model.spending)
            .scrollDismissesKeyboard(.interactively)
            .onAppear { form.use(model.preferences.layerUnit) }
            .onChange(of: model.preferences.layerUnit) { form.use(model.preferences.layerUnit) }
            .confirmationDialog(tr("Confirm payment"), isPresented: $confirmed, titleVisibility: .visible) {
                if let preview {
                    Button(tr("Pay") + " " + LightningPayment.format(preview.amountMsat), role: .destructive) {
                        model.authorize(spend: true) { pay(preview) }
                    }
                }
                Button(tr("Cancel"), role: .cancel) {}
            }
        }
    }

    private func review(_ payment: LightningPayment) -> some View {
        Group {
            Panel("Review payment") {
                Text(LightningPayment.format(payment.amountMsat)).font(Ibis.font(26, .bold))
                if let origin = payment.origin { CopyText(text: origin) }
                if !payment.memo.isEmpty { Text(payment.memo) }
                if !form.label.isEmpty { LabeledContent(tr("Label"), value: form.label) }
                if let kind = model.nodeClient?.kind {
                    if kind == .nwc {
                        Hint("Your NWC service sets the routing fee. It may ignore the requested limit.")
                    } else {
                        LabeledContent(tr("Maximum fee"), value: LightningPayment.format(payment.maxFeeMsat(for: kind)))
                    }
                }
                LabeledContent(tr("Expires"), value: model.preferences.displayDate(payment.expires, time: true))
                if !payment.payee.isEmpty { Hint("Recipient"); CopyText(text: payment.payee) }
                DisclosureGroup(tr("Payment hash")) { CopyText(text: payment.hash.hex) }
                DisclosureGroup(tr("Invoice")) { CopyText(text: payment.invoice) }
            }
            Button(tr("Pay")) { confirmed = true }.buttonStyle(ActionStyle())
                .disabled(epoch != model.networkID || !model.status.active)
            Button(tr("Edit")) { preview = nil }.buttonStyle(ActionStyle(filled: false))
        }
    }

    private func prepare() {
        guard let client = model.nodeClient else { return }
        let id = model.networkID
        working = true
        Task {
            defer { working = false }
            do {
                let entry = form.entries[0]
                let sats = entry.amount.trimmed.isEmpty ? nil : try form.unit.parse(entry.amount)
                let percent = client.kind == .nwc ? "5" : form.feePercent.replacingOccurrences(of: ",", with: ".")
                let units = try AmountUnit.bitcoin.parse(percent, allowZero: true)
                guard units <= 10_000_000_000, units.isMultiple(of: 1_000_000) else { throw WalletError.invalidAmount }
                var payment = try await client.review(entry.address, sats: sats, comment: form.comment)
                guard id == model.networkID else { return }
                payment.feeBasisPoints = units / 1_000_000
                epoch = id
                preview = payment
            } catch { if id == model.networkID { model.report(error) } }
        }
    }

    private func pay(_ payment: LightningPayment) {
        let id = epoch
        model.performNodeAction(epoch: id) { client in
            let proof = try await client.pay(payment)
            guard model.networkID == id else { return }
            if let label = form.label.trimmed.nonempty {
                model.updateWallet { $0.labels[.lightning].transactions[proof.hash] = label }
            }
            form = LayerSendDraft(unit: model.preferences.layerUnit)
            model.payment = nil
            receipt = proof
        }
    }
}
#endif
