#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

struct ArkCoinsView: View {
    private enum Mode: String, CaseIterable {
        case now = "Immediate", delegated = "Delegated", scheduled = "Scheduled"
    }

    @EnvironmentObject private var model: WalletModel
    @State private var selected = Set<String>()
    @State private var offboardForm = LayerSendDraft()
    @State private var mode = Mode.delegated
    @State private var preview: ArkRenewal?
    @State private var epoch = UUID()
    @State private var result: String?
    @State private var busy = false
    @State private var cancelling: UInt32?
    private var state: ArkSnapshot { model.arkState }
    private var choices: [ArkCoin] { state.coins.filter { $0.spendable && selected.contains($0.id) } }

    var body: some View {
        Page("VTXOs") {
            if !model.status.active { LayerConnectButton() }
            if let result {
                Panel("Refresh submitted") {
                    if !result.isEmpty { CopyText(text: result) }
                    Button(tr("Done")) { self.result = nil }
                }
            }
            if state.coins.isEmpty { Hint("No VTXOs") }
            else if let preview { review(preview) }
            else {
                actions
                ForEach(state.coins) { coin in row(coin) }
            }
            if !state.rounds.isEmpty {
                Panel("Pending rounds") {
                    ForEach(state.rounds) { round in
                        HStack {
                            Text("#\(round.id) · " + tr(round.state))
                            Spacer()
                            Button(tr("Cancel"), role: .destructive) { cancelling = round.id }
                                .disabled(model.status != .online)
                        }
                        if let height = round.height { Hint(tr("Block") + " \(height)") }
                    }
                }
            }
            if busy || model.spending { ProgressView() }
        }
        .disabled(model.spending || busy)
        .alert(tr("Cancel this round?"), isPresented: Binding(get: { cancelling != nil }, set: {
            if !$0 { cancelling = nil }
        }), presenting: cancelling) { id in
            Button(tr("Keep"), role: .cancel) {}
            Button(tr("Cancel round"), role: .destructive) {
                let stamp = model.networkID
                model.authorize(spend: true) {
                    model.performArkAction(epoch: stamp) { try await $0.cancelRound(id) }
                }
            }
        }
    }

    private var actions: some View {
        Panel("Refresh") {
            HStack {
                Button(tr("Select all")) { selected = Set(state.coins.filter(\.spendable).map(\.id)) }
                Spacer()
                Button(tr("Expiring soon")) { selected = Set(state.autoRefreshCoins.map(\.id)) }
                Spacer()
                Button(tr("Clear")) { selected = [] }
            }.font(Ibis.font(14))
            LabeledPicker("Type", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text(tr($0.rawValue)).tag($0) }
            }
            if mode == .scheduled {
                if let height = state.scheduledHeight(for: choices) {
                    LabeledContent(tr("Block"), value: String(height))
                } else { Hint("Select VTXOs with a future refresh window.") }
            }
            Button(tr("Review refresh")) { prepare() }.buttonStyle(ActionStyle())
                .disabled(model.status != .online || choices.isEmpty ||
                          (mode == .scheduled && state.scheduledHeight(for: choices) == nil))
            NavigationLink {
                ArkSendView(form: $offboardForm, offboardIDs: choices.map(\.id))
                    .navigationTitle(tr("Offboard"))
                    .onDisappear { offboardForm = LayerSendDraft() }
            } label: {
                Label(tr(choices.isEmpty ? "Offboard all" : "Offboard selected"), systemImage: "bitcoinsign.circle")
            }
            .disabled(!selected.isEmpty && choices.isEmpty)
        }
    }

    private func row(_ coin: ArkCoin) -> some View {
        Panel {
            HStack {
                Button {
                    if selected.contains(coin.id) { selected.remove(coin.id) } else { selected.insert(coin.id) }
                } label: {
                    Label(model.amount(coin.amount), systemImage: selected.contains(coin.id) ? "checkmark.square.fill" : "square")
                }.disabled(!coin.spendable)
                Spacer()
                if coin.spendable || coin.manuallyLocked {
                    Button(tr(coin.manuallyLocked ? "Unfreeze" : "Freeze")) {
                        model.performArkAction(epoch: model.networkID) { wallet in
                            try await wallet.setFrozen(coin, frozen: !coin.manuallyLocked)
                            selected.remove(coin.id)
                        }
                    }.disabled(model.status != .online)
                }
            }
            Text(tr(coin.state) + " · " + coin.kind)
            LabeledContent(tr("Expiry block"), value: String(coin.expiry))
            LabeledContent(tr("Exit depth"), value: String(coin.depth))
            if !coin.registered { Hint("Unregistered", color: Ibis.amber) }
            CopyText(text: coin.id)
            ExplorerLink(reference: coin.id, rail: .ark)
            LabelEditor(reference: coin.id, transaction: false)
        }
    }

    private func prepare() {
        guard let wallet = model.ark, !choices.isEmpty else { return }
        busy = true
        epoch = model.networkID
        Task {
            defer { busy = false }
            do {
                let height = mode == .scheduled ? state.scheduledHeight(for: choices) : nil
                guard mode != .scheduled || height != nil else { throw WalletError.stale }
                let quote = try await wallet.quoteRefresh(choices, height: height, delegated: mode != .now)
                if wallet === model.ark { preview = quote }
            } catch { if wallet === model.ark { model.report(error) } }
        }
    }

    private func review(_ quote: ArkRenewal) -> some View {
        Panel("Review refresh") {
            LabeledContent(tr("Type"), value: tr(mode.rawValue))
            LabeledContent(tr("VTXOs"), value: String(quote.coins.count))
            if let height = quote.scheduled { LabeledContent(tr("Block"), value: String(height)) }
            LabeledContent(tr("Fee"), value: model.amount(quote.fee, privateDisplay: false))
            ForEach(quote.coins) { coin in
                Text(model.amount(coin.amount, privateDisplay: false))
                CopyText(text: coin.id)
            }
            Button(tr("Refresh")) {
                model.authorize(spend: true) {
                    model.performArkAction(epoch: epoch) { wallet in
                        defer { preview = nil }
                        result = try await wallet.renew(quote)
                        selected = []
                    }
                }
            }.buttonStyle(ActionStyle()).disabled(model.status != .online || epoch != model.networkID)
            Button(tr("Edit")) { preview = nil }
        }
    }
}

struct ArkRecoveryView: View {
    @EnvironmentObject private var model: WalletModel
    @State private var identifiers = ""
    @State private var document: ExportDocument?
    @State private var importing = false
    @State private var imported: [String]?

    var body: some View {
        Page("Recovery and backups") {
            ArkBackupLink()
            if !model.status.active { LayerConnectButton() }
            if let report = model.arkState.recovery {
                ArkRecoveryReportView(report: report)
            }
            Panel("Rescan Mailbox") {
                Hint("Checks the ASP mailbox for missing funds.")
                Button(tr("Rescan Mailbox")) {
                    let epoch = model.networkID
                    model.authorize { model.rescanArkMailbox(epoch: epoch) }
                }
                .buttonStyle(ActionStyle(filled: false))
                .disabled(model.status != .online)
                .accessibilityIdentifier("ark.mailbox")
            }
            Panel("Recover VTXOs") {
                Field("VTXO identifiers", $identifiers, multiline: true)
                Hint("Enter one identifier per line, or leave empty to retry pending recovery.")
                Button(tr("Recover")) {
                    let ids = identifiers.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init)
                    model.performArkAction(epoch: model.networkID) { session in
                        let report = try await session.recover(ids)
                        guard session === model.ark else { return }
                        var next = model.arkState
                        next.recovery = report
                        model.saveArk(next)
                        identifiers = ""
                    }
                }.buttonStyle(ActionStyle()).disabled(model.status != .online)
            }
            Panel("VTXO backup") {
                Hint("The file contains unencrypted transaction data. Store it privately and keep your seed backup.")
                Button(tr("Export VTXOs")) {
                    let ids = model.arkState.coins.map(\.id)
                    let epoch = model.networkID
                    model.authorize {
                        model.performArkAction(epoch: epoch) { session in
                            let bytes = try await session.exportCoins(ids)
                            if session === model.ark { document = ExportDocument(bytes, name: "ibis-ark-vtxos.json") }
                        }
                    }
                }.disabled(model.status != .online || model.arkState.coins.isEmpty)
                Button(tr("Import VTXOs")) { importing = true }.disabled(model.status != .online)
                if let imported { LabeledContent(tr("Imported"), value: String(imported.count)) }
            }
            if model.spending { ProgressView() }
        }
        .disabled(model.spending)
        .walletExport($document)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { selection in
            do {
                let bytes = try WalletFile.read(selection.get(), maximum: WalletBackup.maxBytes)
                let epoch = model.networkID
                model.authorize {
                    model.performArkAction(epoch: epoch) { session in imported = try await session.importCoins(bytes) }
                }
            } catch { model.report(error) }
        }
    }
}
#endif
