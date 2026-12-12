#if os(iOS)
import SwiftUI

struct ArkExitView: View {
    private enum Action: Identifiable {
        case start(ArkExitQuote)
        case advance(UInt64)
        case cancel(String)
        case release(String)
        case claim(ArkClaim?)
        case sign([String], UInt64)
        case discard

        var id: String { title }
        var title: String {
            switch self {
            case .start: "Start unilateral exit?"
            case .advance: "Advance pending exits?"
            case .cancel: "Cancel exit?"
            case .release: "Allow failed payment to exit?"
            case .claim: "Broadcast claim?"
            case .sign: "Sign emergency exit plan?"
            case .discard: "Discard signed claim?"
            }
        }

        @MainActor var detail: String {
            switch self {
            case .start(let quote):
                tr("Estimated fee") + " · \(quote.estimate.totalFeeSats) sats\n" + tr("An exit cannot be cancelled after broadcast.")
            case .advance(let rate): tr("This may broadcast transactions and spend Bitcoin for fees.") + "\n\(rate) sat/vB"
            case .cancel(let id), .release(let id): id
            case .claim(let claim):
                if let claim { "\(claim.amount) sats\n\(claim.destination)\n" + tr("Fee") + " · \(claim.fee) sats" }
                else { tr("Resubmit the exact signed transaction.") }
            case .sign(let ids, let rate): "\(ids.count) VTXOs · \(rate) sat/vB\n" + tr("This signs transactions without broadcasting.")
            case .discard: tr("This does not cancel a broadcast. Check the transaction status first.")
            }
        }
    }

    @EnvironmentObject private var model: WalletModel
    @State private var rate = ""
    @State private var selected = Set<String>()
    @State private var destination = ""
    @State private var preview: ArkExitQuote?
    @State private var claim: ArkClaim?
    @State private var action: Action?
    @State private var epoch = UUID()
    @State private var document: ExportDocument?
    @State private var result: String?
    @State private var busy = false
    private var state: ArkSnapshot { model.arkState }
    private var online: Bool { model.status == .online }
    private var claimable: [String] { state.exits.filter(\.claimable).map(\.id) }
    private var ids: [String] {
        state.coins.filter { $0.spendable && (selected.isEmpty || selected.contains($0.id)) }.map(\.id)
    }

    var body: some View {
        Page("Unilateral exit") {
            if !model.status.active { LayerConnectButton() }
            if let result {
                Panel("Result") {
                    Text(tr(result)).textSelection(.enabled)
                    Button(tr("Done")) { self.result = nil }
                }
            }
            Panel {
                Hint("Use an emergency exit when cooperative withdrawal is unavailable. You need Bitcoin for fees and must wait for timelocks.", color: Ibis.amber)
                LabeledContent(tr("Exiting"), value: model.amount(state.exiting))
                Field("Fee rate (sat/vB)", $rate, keyboard: .numberPad)
            }
            ArkBackupLink()
            if model.current?.arkBackupFolder == nil {
                Hint("Choose a backup folder before starting or advancing an exit.", color: Ibis.amber)
            }
            if let preview { quote(preview) }
            else if let claim { claimReview(claim) }
            else {
                if let raw = model.current?.arkSignedClaim { signedClaim(raw) }
                if !state.exits.isEmpty { pending }
                if !claimable.isEmpty && model.current?.arkSignedClaim == nil { claimForm }
                if !state.coins.isEmpty { selection }
                if let plan = model.current?.arkExitBackup {
                    Panel("Presigned plan") {
                        Hint("Sign a fresh plan after any wallet activity. The saved plan may be outdated.")
                        Button(tr("Export plan")) {
                            model.authorize { document = ExportDocument(plan, name: "ibis-ark-presigned-exit.json") }
                        }
                    }
                }
                if !state.forfeitSends.isEmpty {
                    Panel("Failed Lightning payments") {
                        ForEach(state.forfeitSends, id: \.self) { hash in
                            CopyText(text: hash)
                            Button(tr("Allow exit")) { ask(.release(hash)) }.disabled(!online)
                        }
                    }
                }
            }
            if model.spending || busy { ProgressView() }
        }
        .onChange(of: rate) { preview = nil; claim = nil }
        .disabled(model.spending || busy)
        .walletExport($document)
        .alert(tr(action?.title ?? ""), isPresented: Binding(get: { action != nil }, set: {
            if !$0 { action = nil }
        }), presenting: action) { item in
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Confirm"), role: .destructive) { execute(item) }
        } message: { item in Text(item.detail) }
    }

    private var selection: some View {
        Panel("Start exit") {
            Hint("With no selection, all spendable VTXOs are included.")
            ForEach(state.coins.filter(\.spendable)) { coin in
                Button {
                    if selected.contains(coin.id) { selected.remove(coin.id) } else { selected.insert(coin.id) }
                } label: {
                    Label(model.amount(coin.amount) + " · …" + coin.id.suffix(10),
                          systemImage: selected.contains(coin.id) ? "checkmark.square.fill" : "square")
                }
            }
            Button(tr("Estimate exit fee")) {
                prepare { wallet, fee in
                    let quote = try await wallet.quoteExit(ids: ids, rate: fee)
                    if wallet === model.ark { preview = quote }
                }
            }.buttonStyle(ActionStyle()).disabled(!online || ids.isEmpty)
            Button(tr("Sign emergency exit plan")) {
                guard let fee = validRate() else { return }
                ask(.sign(ids, fee))
            }.disabled(!online || ids.isEmpty)
        }
    }

    private func quote(_ plan: ArkExitQuote) -> some View {
        Panel("Exit estimate") {
            LabeledContent(tr("VTXOs"), value: String(plan.inputs.count))
            LabeledContent(tr("Transactions"), value: String(plan.estimate.txsToBroadcast))
            LabeledContent(tr("Exit fee"), value: model.amount(plan.estimate.exitBroadcastFeeSats, privateDisplay: false))
            LabeledContent(tr("Claim fee"), value: model.amount(plan.estimate.claimFeeSats, privateDisplay: false))
            LabeledContent(tr("Total"), value: model.amount(plan.estimate.totalFeeSats, privateDisplay: false))
            if !plan.estimate.fundable { Hint("Insufficient Bitcoin to cover exit fees.", color: Ibis.amber) }
            Button(tr("Start exit"), role: .destructive) { action = .start(plan) }
                .disabled(!plan.estimate.fundable || !online || epoch != model.networkID)
            Button(tr("Edit")) { preview = nil }
        }
    }

    private var pending: some View {
        Panel("Exits") {
            ForEach(state.exits) { exit in
                Text(tr(exit.status)).font(Ibis.font(16, .semibold))
                CopyText(text: exit.id)
                if let height = exit.height { LabeledContent(tr("Claim height"), value: String(height)) }
                if let txid = exit.txid { CopyText(text: txid) }
                if !exit.packages.isEmpty {
                    DisclosureGroup(tr("Transactions")) { ForEach(exit.packages, id: \.self) { CopyText(text: $0) } }
                }
                if !exit.complete && !exit.claimable {
                    Button(tr("Cancel exit"), role: .destructive) { ask(.cancel(exit.id)) }.disabled(!online)
                }
            }
            if state.exits.contains(where: { !$0.complete && !$0.claimable }) {
                Button(tr("Advance exits")) {
                    if let rate = validRate() { ask(.advance(rate)) }
                }.buttonStyle(ActionStyle()).disabled(!online)
            }
        }
    }

    private var claimForm: some View {
        Panel("Claimable") {
            LabeledContent(tr("VTXOs"), value: String(claimable.count))
            Field("Bitcoin address", $destination, multiline: true)
            ScanButton(nfc: true) { destination = String(decoding: $0, as: UTF8.self) }
            Button(tr("Review claim")) {
                prepare { wallet, rate in
                    let value = try await wallet.quoteClaim(ids: claimable, destination: destination, rate: rate)
                    if wallet === model.ark { claim = value }
                }
            }.buttonStyle(ActionStyle()).disabled(!online || destination.isEmpty)
        }
    }

    private func claimReview(_ plan: ArkClaim) -> some View {
        Panel("Review claim") {
            CopyText(text: plan.destination)
            LabeledContent(tr("You receive"), value: model.amount(plan.amount, privateDisplay: false))
            LabeledContent(tr("Fee"), value: model.amount(plan.fee, privateDisplay: false))
            Button(tr("Sign and broadcast")) { action = .claim(plan) }.buttonStyle(ActionStyle())
                .disabled(!online || epoch != model.networkID)
            Button(tr("Edit")) { claim = nil }
        }
    }

    private func signedClaim(_ raw: Data) -> some View {
        Panel("Signed claim") {
            if let transaction = try? TransactionReview.decode(raw), let payment = transaction.outputs.first {
                CopyText(text: transaction.txid)
                CopyText(text: payment.destination)
                Text(model.amount(payment.amount, privateDisplay: false))
                Button(tr("Retry broadcast")) { ask(.claim(nil)) }.disabled(!online)
            }
            Button(tr("Discard local retry"), role: .destructive) { ask(.discard) }
        }
    }

    private func validRate() -> UInt64? {
        guard let fee = UInt64(rate), (1...100_000).contains(fee) else {
            model.report(WalletError.invalidAmount)
            return nil
        }
        return fee
    }

    private func ask(_ item: Action) { epoch = model.networkID; action = item }

    private func prepare(_ work: @escaping (ArkWallet, UInt64) async throws -> Void) {
        guard let wallet = model.ark, let rate = validRate() else { return }
        busy = true
        epoch = model.networkID
        Task {
            defer { busy = false }
            do { try await work(wallet, rate) }
            catch { if wallet === model.ark { model.report(error) } }
        }
    }

    private func execute(_ item: Action) {
        model.authorize(spend: true) {
            if case .discard = item { model.updateWallet { $0.arkSignedClaim = nil }; return }
            model.performArkAction(epoch: epoch) { wallet in
                defer { preview = nil; claim = nil }
                switch item {
                case .start(let plan):
                    try await model.startArkExit(plan, wallet: wallet)
                    selected = []
                    result = "Exit started"
                case .advance(let fee):
                    try await model.advanceArkExits(rate: fee, wallet: wallet)
                    result = "Exit progress updated"
                case .cancel(let id):
                    try await wallet.cancelExit(id)
                    result = "Exit cancelled"
                case .release(let hash):
                    try await wallet.allowFailedSendExit(hash)
                    result = "Exit allowed"
                case .claim(let plan):
                    result = try await model.sendClaim(plan, wallet: wallet)
                case .sign(let ids, let fee):
                    let plan = try await wallet.presign(ids: ids, rate: fee, tip: state.tip > 0 ? state.tip : nil)
                    try await model.commitArk(wallet) { $0.arkExitBackup = plan }
                    document = ExportDocument(plan, name: "ibis-ark-presigned-exit.json")
                case .discard: break
                }
            }
        }
    }
}
#endif
