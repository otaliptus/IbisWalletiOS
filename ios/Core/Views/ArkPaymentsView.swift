#if os(iOS)
import SwiftUI

struct ArkReceiveView: View {
    private enum Kind: String, CaseIterable {
        case ark = "Ark", lightning = "Lightning", bitcoin = "Bitcoin"
    }

    @EnvironmentObject private var model: WalletModel
    @State private var kind = Kind.ark
    @State private var form = ReceiveRequest()
    @State private var cancel = false
    private var state: ArkSnapshot { model.arkState }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Panel("Receive") {
                    Picker(tr("Network"), selection: $kind) {
                        ForEach(Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    switch kind {
                    case .ark: receiveAddress(model.hasVerifiedArk ? state.address : "")
                    case .bitcoin:
                        if model.current?.source.recovery?.passphrase.isEmpty == true {
                            Hint("Bitcoin deposited here must be boarded before it can be spent on Ark.", color: Ibis.amber)
                            receiveAddress(model.hasVerifiedArk ? state.bitcoinAddress : "")
                            NavigationLink(tr("Bitcoin deposits")) { ArkBoardView() }
                        } else {
                            Hint("For a passphrase wallet, deposit directly from your Bitcoin balance.")
                            NavigationLink(tr("Board Bitcoin")) { ArkBoardView() }
                        }
                    case .lightning: receiveLightning
                    }
                }
                if !model.hasVerifiedArk, kind != .lightning {
                    Hint("Connect to verify the receive address.")
                }
                if !model.status.active { LayerConnectButton() }
                if kind == .ark {
                    NavigationLink { ArkAddressList() } label: { Label(tr("Addresses"), systemImage: "list.bullet") }
                }
                if model.spending { ProgressView() }
            }.frame(maxWidth: 620).padding(16).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .disabled(model.spending)
        .onAppear {
            if let invoice = state.invoice, !invoice.settled, invoice.expiry > Date() { kind = .lightning }
        }
        .onChange(of: kind) {
            form = ReceiveRequest()
            if kind != .lightning {
                let address = kind == .bitcoin ? state.bitcoinAddress : state.address
                form.setAddressLabel(model.current?.labels[.ark].addresses[address])
            }
        }
        .onChange(of: model.preferences.layerUnit) { form.clearAmount() }
        .alert(tr("Cancel invoice?"), isPresented: $cancel) {
            Button(tr("Keep"), role: .cancel) {}
            Button(tr("Cancel invoice"), role: .destructive) {
                guard let invoice = state.invoice else { return }
                model.performArkAction(epoch: model.networkID) { wallet in
                    try await wallet.cancelInvoice(invoice.id)
                    if wallet === model.ark { clearInvoice() }
                }
            }
        }
    }

    @ViewBuilder private func receiveAddress(_ value: String) -> some View {
        if !value.isEmpty {
            let rail: PaymentRail = kind == .bitcoin ? .bitcoin : .ark
            let unit = model.preferences.layerUnit
            if model.preferences.hidden { Hint("Hidden") }
            else if let payload = try? form.payload(address: value, rail: rail, unit: unit) {
                QRCodeView(content: payload, dimension: 256)
                CopyText(text: payload)
                NFCWriteButton(content: .request(payload))
                ShareLink(item: payload) { Label(tr("Share"), systemImage: "square.and.arrow.up") }
            } else { Hint("Enter a valid amount.", color: Ibis.red) }
            BitcoinAmountField(amount: $form.amount, max: false, unit: unit) { form.validAmount = $0 }
            ReceiveLabelField(form: $form, address: value)
                .onChange(of: value, initial: true) {
                    form.setAddressLabel(model.current?.labels[.ark].addresses[value])
                }
        }
        if model.status.active && model.hasVerifiedArk {
            Button(tr(value.isEmpty ? "Generate" : "New address")) {
                let deposit = kind == .bitcoin
                model.performArkAction(epoch: model.networkID) { wallet in
                    var next = state
                    if deposit { next.bitcoinAddress = try await wallet.depositAddress() }
                    else {
                        let address = try await wallet.address()
                        next.address = address.address
                        next.index = address.index
                        if !next.addresses.contains(address.address) { next.addresses.insert(address.address, at: 0) }
                    }
                    if wallet === model.ark { model.saveArk(next) }
                }
            }.buttonStyle(ActionStyle(filled: false)).disabled(model.status.working)
        }
    }

    @ViewBuilder private var receiveLightning: some View {
        if let invoice = state.invoice {
            LabeledContent(tr("Amount"), value: model.amount(invoice.amount))
            LabeledContent(tr("Fee"), value: model.amount(invoice.fee))
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if invoice.settled {
                    Label(tr("Payment received"), systemImage: "checkmark.circle.fill").foregroundStyle(Ibis.green)
                    Button(tr("New request")) { clearInvoice() }
                } else if invoice.expiry <= context.date {
                    Hint("Invoice expired", color: Ibis.amber)
                    Button(tr("New request")) { clearInvoice() }
                } else {
                    if model.preferences.hidden { Hint("Hidden") }
                    else {
                        QRCodeView(content: invoice.invoice.uppercased(), dimension: 256)
                        CopyText(text: invoice.invoice)
                        NFCWriteButton(content: .request(invoice.invoice))
                        ShareLink(item: invoice.invoice) { Label(tr("Share"), systemImage: "square.and.arrow.up") }
                    }
                    HStack { Hint("Expires in"); Text(invoice.expiry, style: .timer) }
                    Button(tr("Cancel invoice"), role: .destructive) { cancel = true }.disabled(model.status != .online)
                }
            }
            .task(id: invoice.settled ? invoice.id : nil) {
                guard invoice.settled else { return }
                do { try await Task.sleep(for: .milliseconds(2_500)) } catch { return }
                if state.invoice?.id == invoice.id, state.invoice?.settled == true { clearInvoice() }
            }
            .task(id: invoice.id) {
                while !Task.isCancelled, invoice.expiry > Date(), state.invoice?.settled == false {
                    do { try await Task.sleep(for: .seconds(8)) } catch { return }
                    if model.status == .online { model.syncArk() }
                }
            }
        } else {
            BitcoinAmountField(amount: $form.amount, max: false, unit: model.preferences.layerUnit) {
                form.validAmount = $0
            }
            ReceiveLabelField(form: $form, invoice: true)
            Button(tr("Create invoice")) {
                guard let index = state.index else { model.report(WalletError.stale); return }
                model.performArkAction(epoch: model.networkID) { wallet in
                    let sats = try model.preferences.layerUnit.parse(form.amount)
                    let invoice = try await wallet.invoice(amount: sats, memo: form.sharedLabel ?? "",
                                                           index: index, address: state.address)
                    guard model.ark === wallet else { return }
                    if let label = form.label.trimmed.nonempty {
                        model.updateWallet { $0.labels[.ark].addresses[invoice.invoice] = label }
                    }
                    var next = state
                    next.invoice = invoice
                    model.saveArk(next)
                }
            }.buttonStyle(ActionStyle()).disabled(model.status != .online || form.amount.isEmpty || !form.validAmount)
        }
    }

    private func clearInvoice() {
        var next = state
        next.invoice = nil
        model.saveArk(next)
        form = ReceiveRequest()
    }
}

struct ArkSendView: View {
    @EnvironmentObject private var model: WalletModel
    @Binding var form: LayerSendDraft
    @State private var plans = [ArkTransfer]()
    @State private var completed = [ArkPaymentResult]()
    @State private var preparedFor = UUID()
    @State private var busy = false
    @State private var confirm = false
    @State private var interruption: ArkBatchInterruption?
    @State private var reviewRemainder = false
    var offboardIDs: [String]? = nil

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if !completed.isEmpty || interruption != nil { results }
                else if !plans.isEmpty { review }
                else { fields }
                if model.spending && plans.count > 1 {
                    ProgressView("\(completed.count) / \(plans.count)", value: Double(completed.count), total: Double(plans.count))
                } else if busy || model.spending { ProgressView() }
            }.frame(maxWidth: 620).padding(16).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .disabled(model.spending || busy)
        .onChange(of: model.networkID) {
            if completed.isEmpty && interruption == nil { plans = [] }
            confirm = false
        }
        .confirmationDialog(tr("Payment result unknown. Sync before retrying."), isPresented: $reviewRemainder,
                            titleVisibility: .visible) {
            Button(tr("Review")) { editRemaining() }
            Button(tr("Cancel"), role: .cancel) {}
        }
        .onAppear { form.use(model.preferences.layerUnit) }
        .onChange(of: model.preferences.layerUnit) { form.use(model.preferences.layerUnit) }
        .confirmationDialog(tr("Confirm payment"), isPresented: $confirm, titleVisibility: .visible) {
            Button(tr("Send"), role: .destructive) { model.authorize(spend: true) { send() } }
        }
    }

    @ViewBuilder private var fields: some View {
        if model.status == .offline || model.status == .failed { LayerConnectButton() }
        if let ids = offboardIDs {
            Hint(ids.isEmpty ? "Withdraw all spendable VTXOs to Bitcoin." : "Withdraw the selected VTXOs to Bitcoin.")
        } else {
            Hint("Send to an Ark or Bitcoin address, a Lightning address, an invoice, an offer or LNURL.")
        }
        ForEach($form.entries) { $draft in
            Panel("Recipient") {
                Field(offboardIDs == nil ? "Address or invoice" : "Bitcoin address", $draft.address, multiline: true)
                HStack {
                    ScanButton(nfc: true) { draft.address = String(decoding: $0, as: UTF8.self) }
                    Spacer()
                    if form.entries.count > 1 {
                        Button(tr("Remove"), role: .destructive) { form.entries.removeAll { $0.id == draft.id } }
                    } else if offboardIDs == nil { Toggle(tr("Max"), isOn: $draft.max).fixedSize() }
                }
                if !draft.max && offboardIDs == nil {
                    RecipientAmountField(entry: $draft, unit: form.unit)
                }
            }
        }
        if offboardIDs == nil && form.entries.count < 250 && form.entries.first?.max != true {
            Button(tr("Add recipient")) { form.entries.append(SendView.Draft()) }.buttonStyle(ActionStyle(filled: false))
        }
        if form.entries.count > 1 {
            Hint("Multiple mode supports Ark addresses only")
            Hint("Each payment is sent separately. The batch stops at the first uncertain result.")
        }
        Panel {
            Field("Label", $form.label)
            if form.entries.count == 1 && offboardIDs == nil {
                Field("Comment for LNURL or Lightning address", $form.comment)
            }
        }
        Button(tr("Review")) { prepare() }.buttonStyle(ActionStyle())
            .disabled(model.status != .online || !form.entries.allSatisfy(\.readyForReview))
    }

    @ViewBuilder private var review: some View {
        ForEach(plans) { plan in
            Panel("Review payment") {
                LabeledContent(tr("Method"), value: plan.method.rawValue)
                CopyText(text: plan.destination)
                if !plan.memo.isEmpty { Text(plan.memo) }
                if let expiry = plan.expires { LabeledContent(tr("Expires"), value: model.preferences.displayDate(expiry, time: true)) }
                LabeledContent(tr("Amount"), value: model.amount(plan.amount, privateDisplay: false))
                LabeledContent(tr("Fee"), value: model.amount(plan.fee, privateDisplay: false))
            }
        }
        Panel {
            if !form.label.isEmpty { LabeledContent(tr("Label"), value: form.label) }
            LabeledContent(tr("Total"), value: model.amount(plans.reduce(0) { $0 + $1.debit }, privateDisplay: false))
        }
        Button(tr("Send")) { confirm = true }.buttonStyle(ActionStyle())
            .disabled(model.status != .online || preparedFor != model.networkID)
        Button(tr("Edit")) { plans = [] }.buttonStyle(ActionStyle(filled: false))
    }

    @ViewBuilder private var results: some View {
        ForEach(Array(completed.enumerated()), id: \.offset) { index, result in
            Panel(result.status) {
                if plans.indices.contains(index) { CopyText(text: plans[index].destination) }
                CopyText(text: result.id)
            }
        }
        if let interruption {
            Panel("Payment interrupted") {
                Text("\(completed.count) / \(plans.count)")
                if interruption.uncertain {
                    Hint("Check the transaction history before retrying. Later recipients were skipped.", color: Ibis.amber)
                }
                if completed.count < plans.count { CopyText(text: plans[completed.count].destination) }
                if interruption.skipped > 0 { LabeledContent(tr("Skipped"), value: String(interruption.skipped)) }
                if plans.count > 1 {
                    Button(tr("Retry remaining")) {
                        if interruption.uncertain { reviewRemainder = true } else { editRemaining() }
                    }.buttonStyle(ActionStyle(filled: false))
                }
            }
        }
        Button(tr("Done")) { model.home() }.buttonStyle(ActionStyle())
    }

    private func editRemaining() {
        guard let interruption else { return }
        do {
            form.entries = try interruption.remaining(plans).map {
                SendView.Draft(address: $0.destination, amount: model.preferences.layerUnit.format($0.amount))
            }
            completed = []
            plans = []
            self.interruption = nil
        } catch { model.report(error) }
    }

    private func prepare() {
        guard let wallet = model.ark else { return }
        busy = true
        preparedFor = model.networkID
        Task {
            defer { busy = false }
            do {
                var reviewed = [ArkTransfer]()
                var available = model.arkState.available
                for draft in form.entries {
                    let quote: ArkTransfer
                    if let ids = offboardIDs { quote = try await wallet.offboard(destination: draft.address, ids: ids) }
                    else {
                        let amount = draft.max || draft.amount.trimmed.isEmpty ? nil : try model.preferences.layerUnit.parse(draft.amount)
                        let input = Recipient(address: draft.address, amount: amount)
                        let recipient = form.entries.count > 1 ? try ArkTransfer.batchRecipient(input) : input
                        quote = try await wallet.prepare(recipient, maximum: draft.max, comment: form.entries.count == 1 ? form.comment : "")
                    }
                    guard wallet === model.ark else { return }
                    guard available >= quote.debit else { throw WalletError.insufficientFunds }
                    available -= quote.debit
                    reviewed.append(quote)
                }
                plans = reviewed
            } catch { if wallet === model.ark { model.report(error) } }
        }
    }

    private func send() {
        model.performArkAction(epoch: preparedFor) { wallet in
            let label = form.label.trimmed.nonempty
            form = LayerSendDraft(unit: model.preferences.layerUnit)
            if offboardIDs == nil { model.payment = nil }
            for plan in plans {
                do {
                    let result = try await wallet.submit(plan)
                    guard wallet === model.ark else { return }
                    completed.append(result)
                    if let value = label {
                        model.updateWallet { $0.labels[.ark].transactions[result.id] = value }
                    }
                } catch {
                    guard wallet === model.ark else { return }
                    form.label = label ?? ""
                    interruption = ArkBatchInterruption(completed: completed.count, total: plans.count, error: error)
                    throw error
                }
            }
        }
    }
}
#endif
