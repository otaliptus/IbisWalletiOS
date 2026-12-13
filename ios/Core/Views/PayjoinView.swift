#if os(iOS)
import SwiftUI

extension PayjoinPhase {
    var title: String {
        switch self {
        case .postingOriginal: "Posting original transaction"
        case .awaitingProposal: "Waiting for proposal"
        case .reviewSender: "Review and send"
        case .awaitingOriginal: "Waiting for sender"
        case .checkingOriginal: "Checking original transaction"
        case .reviewReceiver: "Review contribution"
        case .postingProposal: "Sending proposal"
        case .postingError: "Declining proposal"
        case .monitoring: "Waiting for broadcast"
        case .completed: "Payjoin complete"
        case .fallback: "Fallback broadcast"
        case .cancelled: "Cancelled"
        case .expired: "Expired"
        case .failed: "Failed"
        case .conflicted: "Original inputs spent elsewhere"
        }
    }
}

/// A new session captures the route once. A global Tor setting or an
/// onion endpoint still requires Tor regardless of this preference.
private struct PayjoinRoutingToggle: View {
    @EnvironmentObject private var model: WalletModel

    var body: some View {
        Toggle(tr("Use Tor for Payjoin"), isOn: model.preference(\.payjoinTor))
            .tint(Ibis.orange)
            .accessibilityIdentifier("payjoin.tor")
    }
}

struct PayjoinOptions: View {
    @EnvironmentObject private var model: WalletModel
    @State private var directories = ""
    @State private var relays = ""
    @State private var advanced = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(tr("Enable Payjoin"), isOn: Binding(get: { model.preferences.payjoin }, set: model.setPayjoinEnabled))
                .accessibilityIdentifier("payjoin.enabled")
            if model.preferences.payjoin {
                PayjoinRoutingToggle()
                Hint("Payjoin lets a receiver add an input to a Bitcoin payment. Both participants review the transaction. Existing sessions keep their original network route.")
                DisclosureGroup(tr("Directories and relays"), isExpanded: $advanced) {
                    VStack(spacing: 12) {
                        Hint("Use separate relay and directory operators. Enter one URL per line.")
                        Field("Directories", $directories, multiline: true)
                        Field("OHTTP relays", $relays, multiline: true)
                        Button(tr("Save")) {
                            do {
                                let updated = PayjoinServers(directories: endpoints(directories), relays: endpoints(relays))
                                try updated.validate()
                                model.profile.preferences.payjoinServers = updated
                                model.save()
                                advanced = false
                            } catch { model.report(error) }
                        }.buttonStyle(ActionStyle(filled: false))
                        Button(tr("Restore defaults")) { load(PayjoinServers()) }
                    }.padding(.top, 12)
                }
                if model.bitcoin?.supportsPayjoin == true {
                    Button(tr("Payjoin sessions")) { model.navigate(.payjoin) }.accessibilityIdentifier("payjoin.sessions")
                }
            } else if model.payjoins.contains(where: \.active) {
                Hint("Open sessions are paused. Your reserved coins stay unavailable until the sessions are resolved.", color: Ibis.amber)
            }
        }.onAppear { load(model.payjoinServers) }
    }

    private func endpoints(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).compactMap { $0.trimmed.nonempty }
    }

    private func load(_ values: PayjoinServers) {
        directories = values.directories.joined(separator: "\n")
        relays = values.relays.joined(separator: "\n")
    }
}

struct PayjoinView: View {
    @EnvironmentObject private var model: WalletModel
    @State private var amount = ""
    @State private var label = ""
    @State private var working = false

    var body: some View {
        Page("Payjoin") {
            if !model.preferences.payjoin {
                Hint("Payjoin is disabled. Enable it to resume polling or start a new session.")
                Button(tr("Settings")) { model.openPayjoinSettings() }.buttonStyle(ActionStyle(filled: false))
            }
            if model.status != .online {
                Button { model.navigate(.servers) } label: {
                    Label(tr(model.status.working ? "Syncing" : "Connect"), systemImage: "network")
                }.buttonStyle(ActionStyle(filled: false)).accessibilityIdentifier("payjoin.connect")
            }
            ForEach(model.payjoins.filter { !$0.dismissed }) { session in
                PayjoinSessionCard(session: session)
            }
            if model.preferences.payjoin, model.bitcoin?.supportsPayjoin == true,
               !model.payjoins.contains(where: { !$0.sender && $0.active }) {
                Panel("Receive with Payjoin") {
                    Hint("Create a request valid for 30 minutes. Receiving requires an available coin. You’ll review the input and fee before signing.")
                    Field(tr("Amount") + " (\(model.preferences.unit.rawValue))", $amount, keyboard: .decimalPad)
                    Field("Label", $label)
                    PayjoinRoutingToggle().disabled(working)
                    if working { ProgressView() }
                    Button(tr("Create request")) { create() }
                        .buttonStyle(ActionStyle()).disabled(working || model.status != .online || model.spending)
                        .accessibilityIdentifier("payjoin.create")
                }
            }
        }
        .onAppear { model.resumePayjoins() }
    }

    private func create() {
        working = true
        Task {
            defer { working = false }
            do {
                let normalized = amount.trimmed.replacingOccurrences(of: ",", with: ".")
                let value = normalized.isEmpty ? nil : try model.preferences.unit.parse(normalized)
                try await model.startPayjoinReceive(amount: value, label: label)
                amount = ""
                label = ""
            } catch { model.report(error) }
        }
    }
}

struct PayjoinSendReview: View {
    @EnvironmentObject private var model: WalletModel
    let review: TransactionReview
    let request: PaymentRequest
    let label: String
    @State private var confirm = false
    @State private var working = false

    var body: some View {
        Page("Review Payjoin") {
            Panel("Recipient") {
                CopyText(text: request.destination)
                LabeledContent(tr("Amount"), value: model.amount(request.amount ?? 0, privateDisplay: false))
                LabeledContent(tr("Original fee"), value: model.amount(review.fee ?? 0, privateDisplay: false))
                if !label.isEmpty { Hint(label) }
                PayjoinRoutingToggle().disabled(working)
            }
            Panel("Original transaction") {
                Hint("The recipient receives a signed Bitcoin transaction and can broadcast it. You’ll review the proposed Payjoin separately before it is sent.", color: Ibis.amber)
                if request.payjoinRequired { Hint("Payjoin required. You cannot send the original transaction as a fallback.") }
                if request.disableOutputSubstitution { Hint("The recipient requested that the original output address be kept.") }
                DisclosureGroup(tr("Inputs")) {
                    ForEach(review.inputs, id: \.self) { CopyText(text: $0) }
                }
                ForEach(review.outputs.filter(\.mine), id: \.destination) { output in
                    LabeledContent(tr("Change"), value: model.amount(output.amount, privateDisplay: false))
                    CopyText(text: output.destination)
                }
            }
            if working { ProgressView() }
            Button(tr("Start Payjoin")) { confirm = true }
                .buttonStyle(ActionStyle()).disabled(working || model.spending || model.status != .online)
        }
        .confirmationDialog(tr("Sign and share original transaction?"), isPresented: $confirm, titleVisibility: .visible) {
            Button(tr("Sign and share")) {
                let epoch = model.networkID
                model.authorize(spend: true) {
                    guard epoch == model.networkID, !model.spending else { model.report(WalletError.stale); return }
                    working = true
                    model.spending = true
                    Task {
                        defer { working = false; model.spending = false }
                        do {
                            try await model.startPayjoinSend(request, review: review, label: label)
                            model.home()
                            model.navigate(.payjoin)
                        } catch { model.report(error) }
                    }
                }
            }
        }
    }
}
#endif
