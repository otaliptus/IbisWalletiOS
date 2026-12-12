#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

struct SwapReviewPanel: View {
    @EnvironmentObject private var model: WalletModel
    let plan: SwapReview
    let onEdit: () -> Void
    let onChange: (SwapReview) -> Void
    let onSent: (String) -> Void
    @State private var document: ExportDocument?
    @State private var importing = false
    @State private var sending = false
    @State private var working = false
    @State private var includeParents = true

    private var order: SideSwapOrder { plan.order }

    var body: some View {
        Group {
            Panel("Review swap") {
                Text(order.direction.title).font(Ibis.font(22, .bold))
                LabeledContent(tr("Deposit"), value: "\(order.quote.amount) sats")
                CopyText(text: order.depositAddress)
                if let fee = order.fundingFee {
                    LabeledContent(tr("Funding network fee"), value: "\(fee) sats")
                    LabeledContent(tr("Total"), value: "\(order.quote.amount + fee) sats")
                }
                DisclosureGroup(tr("Inputs")) {
                    ForEach(plan.funding.inputs, id: \.self) { CopyText(text: $0) }
                }
            }
            Panel("Payout") {
                CopyText(text: order.destination)
                SwapBreakdown(quote: order.quote)
                Hint("The payout is an estimate. SideSwap controls the deposit until it pays the destination.", color: Ibis.amber)
                if let label = order.label { LabeledContent(tr("Label"), value: label) }
            }
            if let full = plan.funding.file {
                let compact = plan.funding.compactPSBT
                let bytes = includeParents ? full : compact ?? full
                Panel {
                    DisclosureGroup(tr("External signer")) {
                        VStack(spacing: 12) {
                            if compact != nil {
                                Toggle(tr("Include previous transactions"), isOn: $includeParents)
                            }
                            if order.direction == .pegIn { NFCWriteButton(content: .psbt(bytes)) }
                            AnimatedTransfer(data: bytes, type: order.direction == .pegIn ? "crypto-psbt" : "bytes")
                            Button(tr("Export")) {
                                let name = order.direction == .pegIn ? "ibis-swap.psbt" : "ibis-swap.pset"
                                document = ExportDocument(bytes, name: name)
                            }
                            if plan.funding.signedID == nil {
                                Button(tr("Import signed transaction")) { importing = true }
                                ScanButton(nfc: true) { combine($0) }
                            }
                        }.padding(.top, 8)
                    }
                }
            }
            if model.status == .online {
                let ready = plan.funding.signedID != nil
                Button(tr(ready ? "Broadcast" : "Sign and broadcast")) { sending = true }
                    .buttonStyle(ActionStyle()).disabled(!ready && model.current?.source.canSign != true)
            } else { LayerConnectButton() }
            Button(tr("Back")) { onEdit() }.buttonStyle(ActionStyle(filled: false))
            if working { ProgressView() }
        }
        .disabled(working)
        .walletExport($document)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { selection in
            do { combine(try WalletFile.read(selection.get(), maximum: TransactionReview.maxBytes * 2)) }
            catch { model.report(WalletError.invalidFile) }
        }
        .alert(tr("Fund this swap?"), isPresented: $sending) {
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Broadcast"), role: .destructive) { model.authorize(spend: true) { submit() } }
        } message: { Text("\(order.quote.amount) sats\n\(order.depositAddress)") }
    }

    private func combine(_ file: Data) {
        working = true
        Task {
            defer { working = false }
            do { onChange(try await model.combineSwap(file, with: plan)) }
            catch { model.report(error) }
        }
    }

    private func submit() {
        working = true
        Task {
            defer { working = false }
            do { onSent(try await model.fundSwap(plan)) }
            catch {
                if model.swapHistory.first(where: { $0.id == order.id })?.fundingID != nil { onEdit() }
                model.report(error as? WalletError ?? WalletError.network)
            }
        }
    }
}

struct SwapHistoryCard: View {
    @EnvironmentObject private var model: WalletModel
    let order: SideSwapOrder
    let onResume: () -> Void
    @State private var working = false
    @State private var discard = false
    @State private var expanded = false
    @State private var error = false
    private var enabled: Bool { model.sideSwapRoute != .disabled && model.status == .online }
    private var title: String {
        if order.discarded { return "Dismissed" }
        if order.deposits.contains(where: { $0.state == "InsufficientAmount" }) { return "Insufficient amount" }
        if order.completed { return "Completed" }
        if !order.deposits.isEmpty { return "Processing" }
        if order.broadcastAt != nil { return "Awaiting confirmation" }
        if order.fundingID != nil { return "Check funding status" }
        return "Awaiting funding"
    }

    var body: some View {
        Panel(order.direction.title) {
            LabeledContent(tr(title), value: model.preferences.hidden ? "••••••" : "\(order.quote.amount) sats")
            Text(model.preferences.displayDate(order.created)).font(Ibis.font(14)).foregroundStyle(Ibis.muted)
            if let label = order.label { Text(label) }
            DisclosureGroup(tr("Order details"), isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 10) {
                    Hint("Order ID")
                    CopyText(text: order.id)
                    Hint("Deposit address")
                    CopyText(text: order.depositAddress)
                    Hint("Payout address")
                    CopyText(text: order.destination)
                    if let id = order.fundingID { Hint("Funding transaction"); CopyText(text: id) }
                    ForEach(order.deposits) { payment in
                        Divider()
                        Text(tr(payment.state)).font(Ibis.font(16, .semibold))
                        CopyText(text: payment.id)
                        if let count = payment.confirmations, let required = payment.required {
                            LabeledContent(tr("Confirmations"), value: "\(count) / \(required)")
                        }
                        if let value = payment.payout {
                            LabeledContent(tr("Payout"), value: model.preferences.hidden ? "••••••" : "\(value) sats")
                        }
                        if let id = payment.payoutID { CopyText(text: id) }
                    }
                    if let date = order.lastChecked { Text(model.preferences.displayDate(date, time: true)).font(Ibis.font(13)) }
                    if order.canFund { Button(tr("Dismiss order"), role: .destructive) { discard = true } }
                }.padding(.top, 10)
            }
            if error { Hint("Could not update this order. Check your connection and retry.", color: Ibis.amber) }
            HStack {
                Button(tr("Check status")) { refresh() }.disabled(!enabled || working)
                Spacer()
                if working { ProgressView() }
                if order.canFund || order.signedProposal != nil && order.deposits.isEmpty {
                    if order.direction.funding == model.rail {
                        Button(tr(order.canFund ? "Review" : "Review retry")) { onResume() }.disabled(!enabled || working)
                    } else {
                        Button(tr("Open") + " " + order.direction.funding.rawValue) { model.switchRail(order.direction.funding) }
                    }
                }
            }
        }
        .alert(tr("Dismiss order?"), isPresented: $discard) {
            Button(tr("Keep"), role: .cancel) {}
            Button(tr("Dismiss"), role: .destructive) {
                Task {
                    do { try await model.dismissSwap(order) } catch { model.report(error) }
                }
            }
        } message: { Text(tr("This hides funding controls. It cannot cancel payments already sent.")) }
        .task(id: enabled && !order.discarded && !order.completed && order.fundingID != nil) {
            guard enabled, !order.discarded, !order.completed, order.fundingID != nil else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
                guard let live = model.swapHistory.first(where: { $0.id == order.id }), !live.completed else { return }
                await check(live)
            }
        }
    }

    private func refresh() { Task { await check(order) } }

    private func check(_ item: SideSwapOrder) async {
        guard !working, !model.spending else { return }
        working = true
        defer { working = false }
        do { try await model.refreshSwap(item); error = false }
        catch { if !Task.isCancelled { self.error = true } }
    }
}
#endif
