#if os(iOS)
import SwiftUI

struct PayjoinSessionCard: View {
    @EnvironmentObject private var model: WalletModel
    let session: PayjoinSession
    @State private var action: Action?
    @State private var busy = false
    @State private var review: PayjoinReview?
    @State private var failure: WalletError?

    private enum Action: String {
        case sign = "Sign contribution"
        case pay = "Sign and broadcast Payjoin"
        case fallback = "Broadcast original transaction"
        case retry = "Retry exact broadcast"
        case discard = "Discard local retry"
        case cancel = "Cancel session"

        var explanation: String {
            switch self {
            case .sign: "The sender can broadcast the transaction once they add their signature."
            case .pay: "This sends the reviewed amount and your share of the fee."
            case .fallback: "This sends the original Bitcoin transaction. The Payjoin may already be in progress."
            case .retry: "Check the transaction history first. Only the previously approved transaction will be sent again."
            case .discard: "Check the transaction history first. A transaction already shared with the other participant may still be broadcast."
            case .cancel: "This releases the reserved inputs. A transaction already shared with the other participant may still be broadcast."
            }
        }
    }

    private var waitingForUser: Bool { [.reviewReceiver, .reviewSender].contains(session.phase) }

    var body: some View {
        Panel(session.sender ? "Payjoin send" : "Payjoin receive") {
            if session.finalTransaction != nil {
                Hint(WalletError.paymentUnknown.rawValue, color: Ibis.amber)
            } else {
                Text(tr(session.phase.title)).font(Ibis.font(18, .semibold))
            }
            if let amount = session.amount {
                LabeledContent(tr("Amount"), value: model.amount(amount, privateDisplay: false))
            }
            if let label = session.label { Hint(label) }
            if session.active {
                if session.phase == .awaitingOriginal { invoice }
                else if let address = session.request?.destination {
                    DisclosureGroup(tr("Original address")) { CopyText(text: address) }
                }
                LabeledContent(tr("Expires")) { Text(session.expires, style: .time) }
                if session.tor { Label(tr("Tor"), systemImage: "network").font(Ibis.font(13)) }
                if !session.reserved.isEmpty {
                    DisclosureGroup(tr("Reserved inputs")) {
                        ForEach(session.reserved.sorted(), id: \.self) { CopyText(text: $0) }
                    }
                }
                if let error = model.payjoinErrors[session.id] {
                    Hint(error.rawValue, color: Ibis.amber)
                    Button(tr("Retry")) {
                        model.stopPayjoin(session.id)
                        model.resumePayjoins()
                    }.disabled(!model.preferences.payjoin || model.status != .online)
                }
                if let failure { Hint(failure.rawValue, color: Ibis.red) }
                if busy { ProgressView() }
                controls
            } else {
                if let id = session.finalID { CopyText(text: id) }
                Button(tr("Dismiss")) { model.dismissPayjoin(session.id) }.buttonStyle(ActionStyle(filled: false))
            }
        }
        .disabled(busy || model.spending)
        .onAppear { refresh() }
        .onChange(of: session.phase) { refresh() }
        .onChange(of: model.current?.frozen) { refresh() }
        .confirmationDialog(tr(action?.rawValue ?? "Confirm"), isPresented: Binding(
            get: { action != nil }, set: { if !$0 { action = nil } }
        ), titleVisibility: .visible, presenting: action) { choice in
            Button(tr(choice.rawValue), role: choice == .cancel || choice == .discard ? .destructive : nil) { authorize(choice) }
        } message: { choice in Text(tr(choice.explanation)) }
    }

    private var invoice: some View {
        Group {
            QRCodeView(content: session.uri, dimension: 256)
            CopyText(text: session.uri)
            NFCWriteButton(content: .request(session.uri))
            ShareLink(item: session.uri) { Label(tr("Share"), systemImage: "square.and.arrow.up") }
                .frame(maxWidth: .infinity, minHeight: 40)
        }
    }

    @ViewBuilder private var controls: some View {
        if session.finalTransaction != nil {
            Button(tr("Retry exact broadcast")) { action = .retry }
                .buttonStyle(ActionStyle()).disabled(model.status != .online)
            Button(tr("Discard local retry"), role: .destructive) { action = .discard }
                .buttonStyle(ActionStyle(filled: false, destructive: true))
        } else {
            if let review, waitingForUser {
                Divider()
                LabeledContent(tr("Your fee"), value: model.amount(review.walletFee, privateDisplay: false))
                LabeledContent(tr("Total fee"), value: model.amount(review.totalFee, privateDisplay: false))
                if let fee = review.originalFee, review.sender {
                    LabeledContent(tr("Original fee"), value: model.amount(fee, privateDisplay: false))
                }
                if !review.sender {
                    LabeledContent(tr("Your input"), value: model.amount(review.contributed, privateDisplay: false))
                    LabeledContent(tr("You receive"), value: model.amount(review.returned - review.contributed, privateDisplay: false))
                }
                DisclosureGroup(tr("Transaction outputs")) {
                    ForEach(Array(review.transaction.outputs.enumerated()), id: \.offset) { _, output in
                        LabeledContent(tr(output.mine ? "Your address" : "Other participant"),
                                       value: model.amount(output.amount, privateDisplay: false))
                        CopyText(text: output.destination)
                    }
                }
                Button(tr(session.sender ? "Sign and broadcast Payjoin" : "Sign contribution")) {
                    action = session.sender ? .pay : .sign
                }.buttonStyle(ActionStyle()).disabled(!model.preferences.payjoin || model.status != .online)
            }
            if session.canFallback {
                if let id = session.fallbackID {
                    DisclosureGroup(tr("Original transaction ID")) { CopyText(text: id) }
                }
                Button(tr("Broadcast original transaction")) { action = .fallback }
                    .buttonStyle(ActionStyle(filled: false)).disabled(model.status != .online)
            }
            if session.required { Hint("Payjoin required. Standard fallback is disabled.") }
            Button(tr("Cancel session"), role: .destructive) { action = .cancel }
                .buttonStyle(ActionStyle(filled: false, destructive: true))
        }
    }

    private func refresh() {
        review = nil
        failure = nil
        guard waitingForUser, let engine = model.bitcoin, let current = model.current else { return }
        do { review = try PayjoinReview(session: session, engine: engine, record: current) }
        catch { failure = error as? WalletError ?? .payjoinProposal }
    }

    private func authorize(_ choice: Action) {
        let epoch = model.networkID
        let expected = session
        model.authorize(spend: choice != .cancel) {
            guard epoch == model.networkID, let live = model.payjoin(expected.id),
                  live.phase == expected.phase, live.events == expected.events,
                  live.finalTransaction == expected.finalTransaction else { model.report(WalletError.stale); return }
            busy = true
            Task {
                defer { busy = false }
                do {
                    switch choice {
                    case .sign, .pay: try await model.approvePayjoin(expected.id)
                    case .fallback: try await model.submitPayjoinFallback(expected.id)
                    case .retry: try await model.retryPayjoinBroadcast(expected.id)
                    case .discard: try await model.discardPayjoinBroadcast(expected)
                    case .cancel: try await model.cancelPayjoin(expected)
                    }
                } catch { model.report(error) }
            }
        }
    }
}
#endif
