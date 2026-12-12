#if os(iOS)
import SwiftUI

struct RecipientHeader: View {
    let removable: Bool
    let remove: () -> Void
    let scan: (Data) -> Void

    var body: some View {
        AdaptiveRow(spacing: 8) { stacked in
            Text(tr("Recipient")).font(Ibis.font(16, .semibold)).accessibilityAddTraits(.isHeader)
            if !stacked { Spacer(minLength: 0) }
            HStack(spacing: 8) {
                ScanButton(nfc: true, receive: scan)
                if removable {
                    if stacked { Spacer() }
                    Button(role: .destructive, action: remove) {
                        Image(systemName: "trash").frame(minWidth: 40, minHeight: 44)
                    }.accessibilityLabel(tr("Remove"))
                }
            }
        }
    }
}

struct SendView: View {
    typealias Draft = BitcoinSendDraft.Entry
    @EnvironmentObject private var model: WalletModel
    @Binding var form: BitcoinSendDraft
    @State private var review: TransactionReview?
    @State private var payjoin: PaymentRequest?
    @State private var coinControl = false
    @State private var warning = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack {
                    Text(tr("Send")).font(Ibis.font(20, .bold))
                    Spacer()
                    Text(model.amount(model.balance.total)).font(Ibis.font(16, .medium)).foregroundStyle(Ibis.amber)
                }
                if model.payment != nil { Hint("Payment request from another app. Check the recipient and amount.", color: Ibis.amber) }
                ForEach($form.entries) { $draft in
                    Panel {
                        RecipientHeader(removable: form.entries.count > 1, remove: {
                            form.entries.removeAll { $0.id == draft.id }
                        }) { data in
                            guard let value = String(data: data, encoding: .utf8) else {
                                model.report(WalletError.invalidRequest)
                                return
                            }
                            apply(value, to: draft.id, scanned: true)
                        }
                        Field("Bitcoin address", $draft.address, multiline: true)
                            .onChange(of: draft.address) { _, value in
                                if value.trimmed.lowercased().hasPrefix("bitcoin:") { apply(value, to: draft.id) }
                                else if let payment = draft.payjoin, value.trimmed != payment.destination {
                                    draft.payjoin = nil
                                }
                            }
                        HStack(alignment: .bottom) {
                            BitcoinAmountField(amount: $draft.amount, max: draft.max, unit: form.unit)
                                .id(draft.address)
                            Button(tr("Max")) { draft.max.toggle() }
                                .foregroundStyle(draft.max ? Ibis.green : Ibis.amber).frame(height: 46)
                        }
                        if let invitation = draft.payjoin {
                            if invitation.payjoinRequired {
                                Hint("Payjoin required", color: Ibis.amber)
                            } else {
                                Toggle(tr("Use Payjoin"), isOn: $draft.usePayjoin).tint(Ibis.orange)
                                if !draft.usePayjoin {
                                    Hint("You will send a standard Bitcoin transaction.", color: Ibis.amber)
                                }
                            }
                            if draft.usePayjoin && !model.preferences.payjoin {
                                Button(tr("Enable Payjoin in Settings")) { model.openPayjoinSettings() }
                            }
                            if draft.usePayjoin && model.status == .offline {
                                Button(tr("Server Settings")) { model.navigate(.servers) }
                            }
                        }
                    }
                }
                Button { form.entries.append(Draft()) } label: { Label(tr("Add recipient"), systemImage: "plus.circle") }
                    .buttonStyle(ActionStyle(filled: false))
                    .id(form.entries.count)
                    .disabled(form.entries.count >= 250 || form.entries.contains { $0.payjoin != nil && $0.usePayjoin })
                Panel {
                    Field("Label", $form.label)
                    FeeSelector(value: $form.rate)
                    Button { coinControl = true } label: {
                        MenuRow(title: "Coin control", icon: "square.stack.3d.up",
                                detail: model.selectedCoins.isEmpty ? tr("Automatic") : "\(model.selectedCoins.count) \(tr("selected"))")
                    }
                    Toggle(tr("RBF"), isOn: model.preference(\.coinPolicy.replaceByFee)).tint(Ibis.orange)
                }
                Button(tr("Review")) { prepare() }.buttonStyle(ActionStyle())
                    .disabled(model.busy || form.entries.contains { $0.address.trimmed.isEmpty || (!$0.max && $0.amount.isEmpty) })
                if model.bitcoin?.canSign == true {
                    Button(tr("Sign PSBT")) { model.navigate(.signer) }
                        .buttonStyle(ActionStyle(filled: false))
                        .accessibilityIdentifier("send.signPSBT")
                }
                if model.current?.pendingPSBT != nil {
                    Button(tr("Resume signing")) {
                        do {
                            guard let engine = model.bitcoin, let current = model.current else { throw WalletError.stale }
                            let saved = try current.resumeSigning(in: engine)
                            payjoin = nil
                            review = saved
                        }
                        catch { model.report(error) }
                    }.buttonStyle(ActionStyle(filled: false))
                    Button(tr("Discard draft"), role: .destructive) {
                        model.updateWallet { $0.saveSigningDraft(nil) }
                    }
                }
            }.frame(maxWidth: 640).padding(16).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            if form.rate.isEmpty { form.rate = String(model.fees?.medium ?? 1) }
            form.use(model.preferences.unit)
        }
        .onChange(of: model.preferences.unit) { _, unit in form.use(unit) }
        .navigationDestination(isPresented: $coinControl) {
            CoinsView(selecting: true, excludeSilent: form.entries.contains { $0.payjoin != nil && $0.usePayjoin })
        }
        .navigationDestination(isPresented: Binding(get: { review != nil }, set: { if !$0 { review = nil } })) {
            if let review {
                if let payjoin { PayjoinSendReview(review: review, request: payjoin, label: form.label) }
                else { ReviewView(initial: review, label: form.label) }
            }
        }
        .confirmationDialog(tr("High fee"), isPresented: $warning) {
            Button(tr("Continue"), role: .destructive) { prepare(allowHighFee: true) }
        } message: { Text(tr("The fee exceeds 10% of the payment amount.")) }
    }

    private func apply(_ value: String, to id: UUID, scanned: Bool = false) {
        do {
            let payment = try PaymentRequest.parse(value)
            if scanned, form.entries.count == 1, let wallet = model.current,
               try payment.routes(in: wallet).contains(where: { $0.rail != .bitcoin }) {
                try model.previewPayment(value, origin: .scan)
                return
            }
            guard payment.rail == .bitcoin, let index = form.entries.firstIndex(where: { $0.id == id }) else {
                throw WalletError.invalidRequest
            }
            form.entries[index].apply(payment, unit: form.unit)
            if let memo = payment.label ?? payment.message { form.label = memo }
        } catch { model.report(error) }
    }

    private func prepare(allowHighFee: Bool = false) {
        do {
            guard let engine = model.bitcoin, let current = model.current else { throw WalletError.unavailable }
            guard let rate = Double(form.rate.replacingOccurrences(of: ",", with: ".")) else { throw WalletError.invalidAmount }
            let built: TransactionReview
            payjoin = nil
            if let draft = form.entries.first(where: { $0.payjoin != nil && $0.usePayjoin }), var request = draft.payjoin {
                guard form.entries.count == 1, draft.address.trimmed == request.destination else { throw WalletError.invalidRequest }
                _ = try model.requirePayjoin(sender: true)
                let amount = draft.max ? nil : try form.unit.parse(draft.amount)
                guard request.amount == nil || request.amount == amount else { throw WalletError.invalidAmount }
                request.amount = amount
                built = try engine.payjoinOriginal(request, rate: rate, selected: model.selectedCoins, record: current,
                                                   policy: model.preferences.coinPolicy)
                request.amount = built.outputs.first(where: { !$0.mine })?.amount
                payjoin = request
            } else {
                let recipients = try form.entries.map { draft in
                    guard draft.payjoin?.payjoinRequired != true else { throw WalletError.invalidRequest }
                    return Recipient(address: draft.address.trimmed,
                                     amount: draft.max ? nil : try form.unit.parse(draft.amount))
                }
                built = try engine.prepare(recipients, rate: rate, selected: model.selectedCoins, frozen: current.unavailableCoins,
                                           policy: model.preferences.coinPolicy)
            }
            let outgoing = built.outputs.filter { !$0.mine }.reduce(UInt64.zero) { $0 + $1.amount }
            if !allowHighFee && outgoing > 0 && (built.fee ?? 0) > outgoing / 10 {
                warning = true
                return
            }
            let snapshot = try engine.snapshot()
            model.updateWallet {
                $0.snapshot = snapshot
                // A Payjoin fallback is only persisted inside its negotiated session.
                guard payjoin == nil else { return }
                $0.saveSigningDraft(built)
            }
            review = built
        } catch { model.report(error) }
    }
}

struct FeeSelector: View {
    @EnvironmentObject private var model: WalletModel
    @Binding var value: String
    var estimates: FeeEstimates?
    var body: some View {
        Field("Fee rate (sat/vB)", $value, keyboard: .decimalPad)
        if let rates = estimates ?? model.fees {
            HStack {
                ForEach([("Low", rates.slow), ("Medium", rates.medium), ("High", rates.fast)], id: \.0) { title, fee in
                    Button { value = String(fee) } label: {
                        VStack {
                            Text(tr(title)).font(Ibis.font(13))
                            Text(fee.formatted(.number.precision(.fractionLength(0...2)).locale(model.preferences.locale))).font(.callout.monospacedDigit())
                        }.frame(maxWidth: .infinity, minHeight: 48)
                            .background(Ibis.field, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }
}
#endif
