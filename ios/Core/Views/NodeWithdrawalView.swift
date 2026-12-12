#if os(iOS)
import SwiftUI

struct NodeWithdrawalView: View {
    @EnvironmentObject private var model: WalletModel
    @Binding var form: BitcoinSendDraft
    @State private var plan: NodeWithdrawal?
    @State private var epoch = UUID()
    @State private var sent: String?
    @State private var confirm = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let sent {
                    Panel("Payment sent") { CopyText(text: sent) }
                    Button(tr("Done")) { model.home() }.buttonStyle(ActionStyle())
                } else if let plan {
                    review(plan)
                } else {
                    if !model.status.active { ConnectNodeButton() }
                    ForEach($form.entries) { $draft in
                        Panel("Recipient") {
                            Field("Bitcoin address", $draft.address, multiline: true)
                            HStack {
                                ScanButton { apply(String(decoding: $0, as: UTF8.self), id: draft.id) }
                                Spacer()
                                if form.entries.count > 1 {
                                    Button(tr("Remove"), role: .destructive) { form.entries.removeAll { $0.id == draft.id } }
                                } else { Toggle(tr("Max"), isOn: $draft.max).fixedSize() }
                            }
                            if !draft.max {
                                RecipientAmountField(entry: $draft, unit: form.unit)
                            }
                        }
                    }
                    if form.entries.count < 250 && form.entries.first?.max != true {
                        Button(tr("Add recipient")) { form.entries.append(SendView.Draft()) }
                            .buttonStyle(ActionStyle(filled: false))
                    }
                    Panel("Node wallet") {
                        Field("Fee rate (sat/vB)", $form.rate, keyboard: .decimalPad)
                        Hint("Leave blank to use the node estimate.")
                        if let chain = model.current?.nodeChain {
                            LabeledContent(tr("Spendable"), value: model.amount(chain.spendable))
                            if let minimumRate = chain.minimumRate { Hint("\(minimumRate) sat/vB minimum") }
                        }
                        Field("Label", $form.label)
                        Toggle(tr("Spend unconfirmed"), isOn: $form.allowUnconfirmed)
                    }
                    Button(tr("Review")) { prepare() }.buttonStyle(ActionStyle())
                        .disabled(!model.status.active || !form.entries.allSatisfy(\.readyForReview))
                }
                if model.spending { ProgressView() }
            }.frame(maxWidth: 620).padding(16).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .disabled(model.spending)
        .onAppear { form.use(model.preferences.unit) }
        .onChange(of: model.preferences.unit) { form.use(model.preferences.unit) }
        .confirmationDialog(tr("Send payment?"), isPresented: $confirm, titleVisibility: .visible) {
            if let plan { Button(tr("Send"), role: .destructive) { model.authorize(spend: true) { send(plan) } } }
        }
    }

    private func review(_ plan: NodeWithdrawal) -> some View {
        Group {
            Panel("Review payment") {
                ForEach(Array(plan.recipients.enumerated()), id: \.offset) { _, recipient in
                    Text(recipient.amount.map { model.amount($0, privateDisplay: false) } ?? tr("All spendable funds"))
                        .font(Ibis.font(22, .bold))
                    CopyText(text: recipient.address)
                }
                if let rate = plan.rate { LabeledContent(tr("Fee rate"), value: "\(rate) sat/vB") }
                else { Hint("Automatic fee rate") }
                Hint("Your node selects the inputs and final fee. Confirming sends the transaction immediately.", color: Ibis.amber)
                if !plan.label.isEmpty { Text(plan.label) }
                if plan.unconfirmed { Hint("Unconfirmed coins allowed") }
            }
            Button(tr("Send")) { confirm = true }.buttonStyle(ActionStyle()).disabled(epoch != model.networkID)
            Button(tr("Edit")) { self.plan = nil }.buttonStyle(ActionStyle(filled: false))
        }
    }

    private func apply(_ value: String, id: UUID) {
        do {
            let item = try PaymentRequest.parse(value)
            guard item.rail == .bitcoin, item.payjoin == nil,
                  let index = form.entries.firstIndex(where: { $0.id == id }) else { throw WalletError.invalidRequest }
            form.entries[index].address = item.destination
            form.entries[index].amount = item.amount.map(model.preferences.unit.format) ?? ""
            form.entries[index].max = false
            if let text = item.label { form.label = text }
        } catch { model.report(error) }
    }

    private func prepare() {
        do {
            let recipients = try form.entries.map { draft -> Recipient in
                let request = try PaymentRequest.parse(draft.address)
                guard request.rail == .bitcoin, request.payjoin == nil else { throw WalletError.invalidRequest }
                let entered = draft.amount.trimmed.isEmpty || draft.max ? nil : try model.preferences.unit.parse(draft.amount)
                guard !draft.max || request.amount == nil,
                      request.amount == nil || entered == nil || request.amount == entered,
                      draft.max || entered != nil || request.amount != nil else { throw WalletError.invalidAmount }
                return Recipient(address: request.destination, amount: request.amount ?? entered)
            }
            let fee = try form.rate.optionalFeeRate()
            if let fee, let minimum = model.current?.nodeChain?.minimumRate, fee < minimum {
                throw WalletError.invalidAmount
            }
            let request = NodeWithdrawal(recipients: recipients, rate: fee, label: form.label, unconfirmed: form.allowUnconfirmed)
            try request.validate()
            if model.nodeClient?.kind == .lnd, request.drain, let fee, fee != fee.rounded() {
                model.message = tr("For a maximum LND withdrawal, enter a whole sat/vB fee rate or leave the fee blank.")
                return
            }
            epoch = model.networkID
            plan = request
        } catch { model.report(error) }
    }

    private func send(_ plan: NodeWithdrawal) {
        let id = epoch
        model.performNodeAction(epoch: id) { client in
            let txid = try await client.withdraw(plan)
            guard id == model.networkID else { return }
            if !plan.label.trimmed.isEmpty { model.updateWallet { $0.labels[.bitcoin].transactions[txid] = plan.label.trimmed } }
            form = BitcoinSendDraft(unit: model.preferences.unit)
            sent = txid
            model.payment = nil
        }
    }
}

extension String {
    func optionalFeeRate() throws -> Double? {
        if trimmed.isEmpty { return nil }
        guard let value = Double(trimmed.replacingOccurrences(of: ",", with: ".")), (0.1...10_000).contains(value)
        else { throw WalletError.invalidAmount }
        return value
    }
}

struct NodeOutputs: View {
    @EnvironmentObject private var model: WalletModel
    let addressBook: Bool
    @State private var query = ""

    var body: some View {
        Page(addressBook ? "Addresses" : "UTXOs") {
            if !model.status.active { ConnectNodeButton() }
            if let chain = model.current?.nodeChain {
                Field("Search", $query)
                let labels = model.current?.labels[.bitcoin]
                if addressBook {
                    let term = query.trimmed
                    let addresses = chain.addresses.filter {
                        term.isEmpty || $0.localizedCaseInsensitiveContains(term)
                            || labels?.addresses[$0]?.localizedCaseInsensitiveContains(term) == true
                    }
                    ForEach(addresses, id: \.self) { address in
                        Panel {
                            CopyText(text: address)
                            LabelEditor(reference: address, transaction: false)
                        }
                    }
                } else {
                    Panel {
                        LabeledContent(tr("Spendable"), value: model.amount(chain.spendable))
                        LabeledContent(tr("Reserved"), value: model.amount(chain.total - min(chain.total, chain.spendable)))
                    }
                    let search = CoinSearch(query, labels: labels, translate: tr)
                    let matches = chain.coins.filter {
                        search.matches($0, frozen: false, reserved: chain.reserved.contains($0.id))
                    }
                    ForEach(matches) { coin in
                        Panel {
                            Text(model.amount(coin.value)).font(Ibis.font(21, .bold))
                            Hint(coin.confirmed ? "Confirmed" : "Pending")
                            if chain.reserved.contains(coin.id) { Hint("Reserved", color: Ibis.amber) }
                            CopyText(text: coin.id)
                            if !coin.address.isEmpty { CopyText(text: coin.address) }
                            if !coin.confirmed, model.nodeClient?.kind == .lnd, !chain.reserved.contains(coin.id) {
                                NodeFeeBump(coin: coin)
                            }
                        }
                    }
                }
            } else if model.status == .online { Hint("The node did not return on-chain wallet details.") }
        }
    }
}

struct NodeFeeBump: View {
    @EnvironmentObject private var model: WalletModel
    let coin: Coin
    @State private var rate = ""
    @State private var budget = ""
    @State private var confirm = false
    @State private var sent = false

    var body: some View {
        DisclosureGroup(tr("Speed up")) {
            VStack(spacing: 12) {
                Field("Fee rate (sat/vB)", $rate, keyboard: .numberPad)
                Field("Fee budget (sats)", $budget, keyboard: .numberPad)
                if sent { Hint("Fee bump requested", color: Ibis.green) }
                else {
                    Button(tr("Speed up")) { confirm = true }.buttonStyle(ActionStyle(filled: false))
                        .disabled(!model.status.active || model.spending)
                }
            }.padding(.top, 12)
        }
        .confirmationDialog(tr("Confirm fee bump"), isPresented: $confirm, titleVisibility: .visible) {
            Button(tr("Confirm"), role: .destructive) {
                guard let requested = UInt64(rate), budget.isEmpty || UInt64(budget) != nil else {
                    model.report(WalletError.invalidAmount)
                    return
                }
                let id = model.networkID
                let limit = UInt64(budget)
                model.authorize(spend: true) {
                    model.performNodeAction(epoch: id) { client in
                        try await client.bump(coin, rate: requested, budget: limit, immediate: true)
                    } completed: { sent = true }
                }
            }
        } message: { Text("\(rate) sat/vB · \(budget.isEmpty ? tr("Node default") : budget + " sats")") }
    }
}
#endif
