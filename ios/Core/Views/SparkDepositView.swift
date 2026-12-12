#if os(iOS)
import SwiftUI

struct SparkDepositView: View {
    @EnvironmentObject private var model: WalletModel
    let depositID: String
    @State private var quote: SparkClaimQuote?
    @State private var choice: SparkClaimQuote.Choice = .standard
    @State private var epoch = UUID()
    @State private var address = ""
    @State private var rate = ""
    @State private var busy = false
    @State private var claiming = false
    @State private var refund: SparkDeposit?
    @State private var result: SparkClaimResult?
    @State private var refundTxID: String?

    private var item: SparkDeposit? { model.sparkState.deposits.first { $0.id == depositID } }
    private var selected: SparkClaimQuote.Terms? { quote?.options.first { $0.id == choice } }

    var body: some View {
        Page("Bitcoin deposit") {
            if let item { summary(item) }
            if let result { outcome(result) }
            else if let refundTxID { Panel("Refund") { CopyText(text: refundTxID) } }
            else if model.status != .online { LayerConnectButton() }
            else if let item {
                if item.canClaim {
                    Button(tr("Get claim quote")) { fetch(item) }.buttonStyle(ActionStyle(filled: false))
                    if let quote, quote.deposit == item, let selected {
                        offers(quote, selected: selected)
                    }
                }
                if item.canRefund { refundForm(item) }
            } else {
                Hint("Deposit unavailable")
            }
            if busy || model.spending { ProgressView() }
        }
        .disabled(busy || model.spending)
        .onChange(of: model.networkID) { resetReview() }
        .onChange(of: item) { resetReview() }
        .alert(tr("Claim deposit?"), isPresented: $claiming) {
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Claim")) { submitClaim() }
        } message: {
            if let selected {
                Text(tr("You receive") + " · \(selected.credit) sats\n" + tr("Maximum fee") + " · \(selected.fee) sats")
            }
        }
        .alert(tr("Refund deposit?"), isPresented: Binding(
            get: { refund != nil }, set: { if !$0 { refund = nil } }
        ), presenting: refund) { reviewed in
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Refund"), role: .destructive) { submitRefund(reviewed) }
        } message: { _ in Text("\(address)\n\(rate) sat/vB") }
    }

    private func summary(_ item: SparkDeposit) -> some View {
        Panel {
            Text(model.amount(item.amount)).font(Ibis.font(22, .bold))
            Hint(item.status.rawValue)
            CopyText(text: item.id)
            if let fee = item.maximumFee { LabeledContent(tr("Maximum fee"), value: model.amount(fee)) }
            if let fee = item.requiredFee { LabeledContent(tr("Required fee"), value: model.amount(fee)) }
            if let refund = item.refund { CopyText(text: refund) }
        }
    }

    private func offers(_ review: SparkClaimQuote, selected: SparkClaimQuote.Terms) -> some View {
        Panel("Review claim") {
            ForEach(review.options) { terms in
                Button { choice = terms.id } label: {
                    HStack {
                        Image(systemName: choice == terms.id ? "largecircle.fill.circle" : "circle")
                        VStack(alignment: .leading) {
                            Text(tr(terms.id == .early ? "Early claim" : "Standard claim"))
                            if terms.remaining == 0 { Hint("Available now") }
                            else { Hint(tr("Confirmations") + " · \(review.confirmations)/\(terms.required)") }
                        }
                        Spacer()
                        Text(model.amount(terms.fee)).monospacedDigit()
                    }
                }
                .accessibilityAddTraits(choice == terms.id ? .isSelected : [])
            }
            Divider()
            LabeledContent(tr("You receive"), value: model.amount(selected.credit))
            LabeledContent(tr("Maximum fee"), value: model.amount(selected.fee))
            if selected.estimate { Hint("Estimated fee") }
            Hint("The fee is deducted from the deposit by the claim transaction.")
            if let limit = review.automaticFeeLimit {
                LabeledContent(tr("Current automatic fee limit"), value: model.amount(limit))
            }
            Hint("Spark saves your limit for retries. After enough confirmations, the higher of your limit and Spark’s automatic limit applies.")
            Button(tr("Claim")) { claiming = true }.buttonStyle(ActionStyle())
        }
    }

    private func refundForm(_ item: SparkDeposit) -> some View {
        Panel("Refund") {
            Field("Bitcoin address", $address, multiline: true)
            ScanButton { address = String(decoding: $0, as: UTF8.self) }
            Field("Fee rate (sat/vB)", $rate, keyboard: .numberPad)
            Button(tr("Refund"), role: .destructive) {
                epoch = model.networkID
                refund = item
            }
        }
    }

    @ViewBuilder private func outcome(_ result: SparkClaimResult) -> some View {
        Panel {
            switch result {
            case .credited: Hint("Deposit claimed")
            case .submitted: Hint("Claim submitted, settling")
            case .higherFee(let fee):
                Hint("Claim deferred, retrying automatically")
                LabeledContent(tr("Required fee"), value: model.amount(fee))
            case .waiting:
                Hint("Claim deferred, retrying automatically")
                Hint("Waiting for confirmations")
            case .declined:
                Hint("Claim declined")
                Hint("Claim deferred, retrying automatically")
            }
        }
    }

    private func resetReview() {
        claiming = false
        refund = nil
        quote = nil
    }

    private func fetch(_ deposit: SparkDeposit) {
        guard let session = model.spark else { return }
        busy = true
        resetReview()
        epoch = model.networkID
        Task {
            defer { busy = false }
            do {
                let fresh = try await session.quote(deposit)
                guard model.spark === session, model.networkID == epoch, deposit == item else { return }
                choice = fresh.preferred
                quote = fresh
            } catch { if model.spark === session { model.report(error) } }
        }
    }

    private func submitClaim() {
        guard let review = quote, review.deposit == item, selected != nil else { return }
        let approved = choice
        let connection = epoch
        model.authorize(spend: true) {
            model.performSparkAction(epoch: connection) { session in
                quote = nil
                result = try await session.claim(review, choice: approved)
            }
        }
    }

    private func submitRefund(_ reviewed: SparkDeposit) {
        guard reviewed == item else { model.report(WalletError.stale); return }
        guard let fee = UInt64(rate) else { model.report(WalletError.invalidAmount); return }
        let destination = address.trimmed
        let connection = epoch
        model.authorize(spend: true) {
            model.performSparkAction(epoch: connection) { session in
                quote = nil
                refundTxID = try await session.refund(reviewed, address: destination, rate: fee)
            }
        }
    }
}
#endif
