#if os(iOS)
import SwiftUI

struct SparkReceiveView: View {
    @EnvironmentObject private var model: WalletModel
    @State private var kind = SparkReceiveKind.address
    @State private var form = ReceiveRequest()
    @State private var receipt: SparkReceipt?
    @State private var working = false

    private var kinds: [SparkReceiveKind] {
        model.sparkToken == nil ? SparkReceiveKind.allCases : [.address, .invoice]
    }

    private var requestKind: SparkReceiveKind {
        if kind == .address, model.sparkToken != nil,
           !form.amount.trimmed.isEmpty || !form.label.trimmed.isEmpty { return .invoice }
        return kind
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                SparkAssetPicker()
                Panel("Receive") {
                    LabeledPicker("Type", selection: $kind) {
                        ForEach(kinds, id: \.self) { Text(tr($0.rawValue)).tag($0) }
                    }
                    if let receipt { display(receipt) }
                    else {
                        if let token = model.sparkToken {
                            Field(tr("Amount") + " (\(token.ticker))", $form.amount, keyboard: .decimalPad)
                        } else {
                            BitcoinAmountField(amount: $form.amount, max: false, unit: model.preferences.layerUnit) {
                                form.validAmount = $0
                            }
                        }
                        ReceiveLabelField(form: $form, invoice: requestKind == .invoice || requestKind == .lightning)
                        if kind == .bitcoin { Hint("Bitcoin deposits can incur a Spark claim fee.", color: Ibis.amber) }
                        if model.status.active {
                            Button(tr("Generate")) { generate() }.buttonStyle(ActionStyle())
                                .disabled(!form.validAmount)
                        } else { LayerConnectButton() }
                    }
                    if working { ProgressView() }
                }
            }.frame(maxWidth: 620).padding(16).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .disabled(working)
        .onAppear {
            if model.sparkToken == nil, model.sparkState.lightning?.expiry ?? .distantPast > Date() { kind = .lightning }
        }
        .onChange(of: model.sparkAsset) { kind = .address; reset() }
        .onChange(of: model.preferences.layerUnit) {
            if model.sparkToken == nil, receipt == nil { form.clearAmount() }
        }
        .onChange(of: kind) {
            reset()
            if kind == .lightning, let prior = model.sparkState.lightning, prior.expiry ?? .distantPast > Date() {
                receipt = prior
            }
        }
    }

    @ViewBuilder private func display(_ item: SparkReceipt) -> some View {
        let paid = item.isPaid(in: model.sparkState.payments)
        if paid {
            Label(tr("Payment received"), systemImage: "checkmark.circle.fill")
                .foregroundStyle(Ibis.green)
                .task(id: item.request) {
                    guard kind == .lightning, receipt?.request == item.request else { return }
                    do { try await Task.sleep(for: .milliseconds(2_500)) } catch { return }
                    guard receipt?.request == item.request else { return }
                    clearRequest(item)
                }
        } else if let expiry = item.expiry {
            TimelineView(.explicit([Date(), expiry])) { context in
                if expiry <= context.date { Hint("Invoice expired", color: Ibis.amber) }
                else { paymentCode(item) }
            }
        } else { paymentCode(item) }
        Button(tr("New request")) { clearRequest(item) }.buttonStyle(ActionStyle(filled: false))
        .task(id: item.request) {
            guard requestKind == .invoice || requestKind == .lightning else { return }
            while model.spark != nil && !Task.isCancelled && !paid && (item.expiry ?? .distantFuture) > Date() {
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                if item.isPaid(in: model.sparkState.payments) { return }
                model.syncSpark(force: false)
            }
        }
    }

    @ViewBuilder private func paymentCode(_ item: SparkReceipt) -> some View {
        if model.preferences.hidden { Hint("Hidden") }
        else {
            QRCodeView(content: item.request, dimension: 256)
            CopyText(text: item.request)
            NFCWriteButton(content: .request(item.request))
            ShareLink(item: item.request) { Label(tr("Share"), systemImage: "square.and.arrow.up") }
        }
        if item.fee != "0" { LabeledContent(tr("Fee"), value: model.sparkAmount(item.fee, token: model.sparkToken)) }
        if let expiry = item.expiry { HStack { Hint("Expires in"); Text(expiry, style: .timer) } }
        if requestKind == .bitcoin || requestKind == .address {
            LabelEditor(reference: (try? PaymentRequest.parse(item.request).destination) ?? item.request, transaction: false)
        }
    }

    private func clearRequest(_ item: SparkReceipt) {
        guard receipt?.request == item.request else { return }
        if kind == .lightning, model.sparkState.lightning?.request == item.request {
            var state = model.sparkState
            state.lightning = nil
            model.saveSpark(state)
        }
        reset()
    }

    private func reset() { receipt = nil; form = ReceiveRequest() }

    private func generate() {
        guard let session = model.spark else { return }
        working = true
        Task {
            defer { working = false }
            do {
                let method = requestKind
                let token = model.sparkToken
                let unit = model.preferences.layerUnit
                let units = try model.sparkUnits(form.amount, token: token)
                var item = try await session.receive(kind: method, amount: units, token: token, memo: form.sharedLabel ?? "")
                guard model.spark === session, model.sparkToken?.id == token?.id, method == requestKind else { return }
                var state = model.sparkState
                let reference = item.request
                if method == .bitcoin, !state.addresses.contains(reference) { state.addresses.insert(reference, at: 0) }
                if method == .lightning { state.lightning = item }
                if token == nil, method == .address || method == .bitcoin {
                    let rail: PaymentRail = method == .address ? .spark : .bitcoin
                    let payload = try form.payload(address: reference, rail: rail, unit: unit)
                    item = SparkReceipt(request: payload, fee: item.fee, expiry: nil)
                }
                if let label = form.label.trimmed.nonempty {
                    model.updateWallet { $0.labels[.spark].addresses[reference] = label }
                }
                model.saveSpark(state)
                receipt = item
            } catch { if model.spark === session { model.report(error) } }
        }
    }
}

struct SparkSendView: View {
    @EnvironmentObject private var model: WalletModel
    @Binding var form: LayerSendDraft
    @State private var quote: SparkReview?
    @State private var results = [Activity]()
    @State private var resetting: SparkBatchProgress?
    @State private var busy = false
    @State private var epoch = UUID()
    @State private var confirm = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let batch = model.current?.sparkBatch {
                    if model.spending {
                        ProgressView("\(batch.receipts.count) / \(batch.total)", value: Double(batch.receipts.count),
                                     total: Double(batch.total))
                    } else {
                        Panel("Payment interrupted") {
                            Text("\(batch.receipts.count) / \(batch.total)")
                            Hint(WalletError.sparkBatchInterrupted.rawValue, color: Ibis.amber)
                            Button(tr("Reset send flow")) { resetting = batch }
                                .buttonStyle(ActionStyle(filled: false))
                        }
                    }
                }
                if !results.isEmpty {
                    ForEach(results) { item in
                        Panel(item.failed ? "Failed" : item.pending ? "Pending" : "Payment sent") {
                            HistoryRow(item: item)
                            CopyText(text: item.id)
                        }
                    }
                    Button(tr("Done")) { model.home() }.buttonStyle(ActionStyle())
                } else if let quote { review(quote) }
                else { fields }
                if model.spending || busy { ProgressView() }
            }.frame(maxWidth: 620).padding(16).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .disabled(model.spending || busy)
        .onAppear { form.use(model.preferences.layerUnit, tokenID: model.sparkAsset) }
        .onChange(of: model.preferences.layerUnit) { form.use(model.preferences.layerUnit, tokenID: model.sparkAsset) }
        .onChange(of: model.networkID) {
            quote = nil
            confirm = false
        }
        .onChange(of: model.sparkAsset) {
            quote = nil
            confirm = false
        }
        .confirmationDialog(tr("Reset send flow"), isPresented: Binding(
            get: { resetting != nil }, set: { if !$0 { resetting = nil } }
        ), titleVisibility: .visible, presenting: resetting) { batch in
            Button(tr("Reset send flow"), role: .destructive) {
                Task {
                    do {
                        try await model.resetSparkBatch(batch)
                        form = LayerSendDraft(unit: model.preferences.layerUnit, tokenID: model.sparkAsset)
                        quote = nil
                        results = []
                    } catch { model.report(error) }
                }
            }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { _ in Text(tr(WalletError.sparkBatchInterrupted.rawValue)) }
        .confirmationDialog(tr("Confirm payment"), isPresented: $confirm, titleVisibility: .visible) {
            if let quote {
                Button(tr("Send"), role: .destructive) { model.authorize(spend: true) { send(quote) } }
            }
        }
    }

    @ViewBuilder private var fields: some View {
        if !model.status.active { LayerConnectButton() }
        SparkAssetPicker()
        ForEach($form.entries) { $draft in
            Panel("Recipient") {
                Field("Address or invoice", $draft.address, multiline: true)
                HStack {
                    ScanButton(nfc: true) { draft.address = String(decoding: $0, as: UTF8.self) }
                    Spacer()
                    if form.entries.count > 1 {
                        Button(tr("Remove"), role: .destructive) { form.entries.removeAll { $0.id == draft.id } }
                    } else { Toggle(tr("Max"), isOn: $draft.max).fixedSize() }
                }
                if !draft.max {
                    if let token = model.sparkToken {
                        Field(tr("Amount") + " (\(token.ticker))", $draft.amount, keyboard: .decimalPad)
                    } else { RecipientAmountField(entry: $draft, unit: form.unit) }
                }
            }
        }
        if form.entries.count < 250 && form.entries.first?.max != true && model.current?.sparkBatch == nil {
            Button(tr("Add recipient")) { form.entries.append(SendView.Draft()) }.buttonStyle(ActionStyle(filled: false))
        }
        if form.entries.count > 1 { Hint("Use Spark addresses or Spark invoices for batch payments.") }
        Panel {
            Field("Label", $form.label)
            if form.entries.count == 1, model.sparkToken == nil {
                LabeledPicker("Bitcoin withdrawal speed", selection: $form.speed) {
                    ForEach(SparkSpeed.allCases, id: \.self) { Text(tr($0.rawValue)).tag($0) }
                }
            }
        }
        Button(tr("Review")) { prepare() }.buttonStyle(ActionStyle())
            .disabled(model.status != .online || !form.entries.allSatisfy(\.readyForReview)
                      || (form.entries.count > 1 && model.current?.sparkBatch != nil))
    }

    @ViewBuilder private func review(_ plan: SparkReview) -> some View {
        Panel("Review payment") {
            LabeledContent(tr("Method"), value: plan.method)
            if !plan.memo.isEmpty { Text(plan.memo) }
            if let token = plan.token { CopyText(text: token.id) }
            ForEach(plan.recipients) { recipient in
                Text(model.sparkAmount(recipient.amount ?? "", token: plan.token, hidden: false))
                    .font(Ibis.font(22, .bold))
                CopyText(text: recipient.destination)
            }
            if !plan.speeds.isEmpty {
                ForEach(SparkSpeed.allCases, id: \.self) { item in
                    if let fee = plan.speeds[item] {
                        LabeledContent(tr(item.rawValue), value: model.amount(fee, privateDisplay: false))
                            .foregroundStyle(form.speed == item ? Ibis.amber : Ibis.muted)
                    }
                }
            }
            LabeledContent(tr("Fee"), value: model.sparkAmount(plan.fee, token: plan.token, hidden: false))
            if let total = plan.totalDebit {
                LabeledContent(tr("Total"), value: model.sparkAmount(total, token: plan.token, hidden: false))
            }
            if let expiry = plan.expires { LabeledContent(tr("Expires"), value: model.preferences.displayDate(expiry, time: true)) }
            if !form.label.isEmpty { LabeledContent(tr("Label"), value: form.label) }
        }
        Button(tr("Send")) { confirm = true }.buttonStyle(ActionStyle())
            .disabled(epoch != model.networkID || model.status != .online)
        Button(tr("Edit")) { quote = nil }.buttonStyle(ActionStyle(filled: false))
    }

    private func prepare() {
        guard let session = model.spark else { return }
        busy = true
        epoch = model.networkID
        Task {
            defer { busy = false }
            do {
                let recipients = try form.entries.map { draft in
                    let units = draft.max ? nil : try model.sparkUnits(draft.amount, token: model.sparkToken)
                    return SparkRecipient(destination: draft.address.trimmed, amount: units, drain: draft.max)
                }
                let preview = try await session.prepare(recipients, token: model.sparkToken, speed: form.speed)
                if session === model.spark { quote = preview }
            } catch { if session === model.spark { model.report(error) } }
        }
    }

    private func send(_ plan: SparkReview) {
        model.performSparkAction(epoch: epoch) { session in
            defer { quote = nil }
            try await model.sendSpark(plan, label: form.label, using: session) { results.append($0) }
        }
    }
}
#endif
