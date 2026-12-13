#if os(iOS)
import SwiftUI

struct LabelEditor: View {
    @EnvironmentObject private var model: WalletModel
    let reference: String
    let transaction: Bool
    @State private var label = ""
    var body: some View {
        HStack(alignment: .bottom) {
            Field("Label", $label)
            Button(tr("Save")) {
                let rail = model.rail
                model.updateWallet {
                    if transaction { $0.labels[rail].transactions[reference] = label.trimmed.nonempty }
                    else { $0.labels[rail].addresses[reference] = label.trimmed.nonempty }
                }
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }.frame(height: 46)
        }.onAppear {
            let section = model.current?.labels[model.rail]
            label = (transaction ? section?.transactions[reference] : section?.addresses[reference]) ?? ""
        }
    }
}

struct ActivityDetail: View {
    @EnvironmentObject private var model: WalletModel
    @Environment(\.dismiss) private var dismiss
    private let initial: Activity
    @State private var rate = ""
    @State private var customDestination = false
    @State private var destination = ""
    @State private var review: TransactionReview?
    @State private var deleting = false

    init(item: Activity) { initial = item }

    private var item: Activity {
        model.balance.history.first { $0.id == initial.id && $0.rail == initial.rail } ?? initial
    }

    private var feeActions: [FeeAction] {
        guard let engine = model.bitcoin, initial.rail == .bitcoin,
              let live = model.balance.history.first(where: { $0.id == initial.id }), live.pending else { return [] }
        let canSpend = model.balance.coins.contains { $0.txid == live.id && !$0.confirmed }
        if live.sent {
            if engine.spendsSilentInput(live.id) { return canSpend ? [.child] : [] }
            let canCancel = live.replaceable && live.outputs.contains { !$0.mine }
            return canCancel ? [.replace, .cancel] : [.replace]
        }
        return canSpend ? [.child] : []
    }

    private func prepare(_ action: FeeAction) {
        do {
            guard let engine = model.bitcoin, let current = model.current, feeActions.contains(action) else {
                throw WalletError.stale
            }
            guard let value = Double(rate.trimmed.replacingOccurrences(of: ",", with: ".")) else {
                throw WalletError.invalidAmount
            }
            let redirect = action == .cancel && customDestination ? destination : nil
            let recipients = action == .replace ? try current.destinationsForBump(item.id, in: engine) : nil
            let result = try engine.bump(item.id, action: action, rate: value, frozen: current.unavailableCoins,
                                         policy: model.preferences.coinPolicy, redirect: redirect, silentRecipients: recipients)
            let snapshot = try engine.snapshot()
            model.updateWallet {
                $0.snapshot = snapshot
                $0.saveSigningDraft(result)
            }
            review = result
        } catch { model.report(error) }
    }

    var body: some View {
        Page("Transaction details") {
            Panel {
                HistoryRow(item: item)
                LabelEditor(reference: item.id, transaction: true)
                CopyText(text: item.id)
                ExplorerLink(reference: item.id, rail: item.rail)
                if let fee = item.fee {
                    LabeledContent(tr("Fee"), value: item.rail == .liquid
                        ? model.assetAmount(fee, asset: LiquidAsset.bitcoin) : model.amount(fee))
                }
                if let token = item.token, let fee = item.tokenFee {
                    LabeledContent(tr("Fee"), value: model.sparkAmount(fee, token: token))
                    CopyText(text: token.id)
                }
                if item.failed { Hint(item.failureReason ?? "Failed", color: Ibis.amber) }
                if let invoice = item.invoice { DisclosureGroup(tr("Invoice")) { CopyText(text: invoice) } }
                if let peer = item.counterparty { CopyText(text: peer) }
                if let height = item.height { LabeledContent(tr("Block height"), value: String(height)) }
            }
            if let wallet = model.current { HistoryNotes(item: item, wallet: wallet) }
            ForEach(Array(item.outputs.enumerated()), id: \.offset) { _, output in
                Panel {
                    LabeledContent(tr(output.mine ? "Your address" : "Recipient"), value: model.amount(output.amount))
                    if item.rail == .bitcoin, let address = model.current?.silentRecipients?[item.id]?[output.destination] {
                        Hint("Silent payment")
                        CopyText(text: address)
                        DisclosureGroup(tr("One-time address")) { CopyText(text: output.destination) }
                    } else { CopyText(text: output.destination) }
                }
            }
            if item.pending, item.rail == .bitcoin, model.current?.node?.type == .lnd,
               let coin = model.balance.coins.first(where: { $0.txid == item.id && !$0.confirmed }) {
                NodeFeeBump(coin: coin)
            }
            if !feeActions.isEmpty {
                Panel("Speed up") {
                    FeeSelector(value: $rate)
                    ForEach(feeActions, id: \.self) { action in
                        if action == .cancel {
                            DisclosureGroup(tr("Cancel transaction")) {
                                Hint("Redirect all funds back to your wallet or a custom address. Requires a higher fee than the original.")
                                Toggle(tr("Custom destination"), isOn: $customDestination)
                                if customDestination {
                                    Field("Bitcoin address", $destination, multiline: true)
                                    ScanButton(nfc: true) { data in destination = String(decoding: data, as: UTF8.self) }
                                    Hint("Funds will be redirected to this Bitcoin address.", color: Ibis.amber)
                                }
                                Button(tr("Review")) { prepare(.cancel) }
                                    .buttonStyle(ActionStyle(filled: false, destructive: true))
                                    .disabled(customDestination && destination.trimmed.isEmpty)
                            }
                        } else {
                            Button(tr(action.rawValue)) { prepare(action) }
                                .buttonStyle(ActionStyle(filled: false))
                        }
                    }
                }
            }
            Button(tr("Delete from history"), role: .destructive) { deleting = true }
                .buttonStyle(ActionStyle(filled: false, destructive: true))
                .confirmationDialog(tr("Delete from history?"), isPresented: $deleting, titleVisibility: .visible) {
                    Button(tr("Delete"), role: .destructive) {
                        model.updateWallet { $0.removeFromHistory([item.id], rail: item.rail) }
                        dismiss()
                    }
                    Button(tr("Cancel"), role: .cancel) {}
                } message: {
                    Text(tr("Remove this transaction and its label from this device’s history. Chain and recovery data are kept to track funds."))
                }
        }
        .navigationDestination(isPresented: Binding(get: { review != nil }, set: { if !$0 { review = nil } })) {
            if let review { ReviewView(initial: review) }
        }
    }
}
#endif
