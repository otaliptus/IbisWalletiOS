#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

struct LiquidReviewView: View {
    @EnvironmentObject private var model: WalletModel
    @State private var review: LiquidReview
    private let label: String
    @State private var file: ExportDocument?
    @State private var importing = false
    @State private var pasted = ""
    @State private var qr = false
    @State private var working = false
    @State private var confirming = false
    @State private var result: String?

    init(initial: LiquidReview, label: String) {
        _review = State(initialValue: initial)
        self.label = label
    }

    var body: some View {
        Page("Review PSET") {
            if let result {
                Panel("Payment sent") {
                    Image(systemName: "checkmark.circle.fill").font(.largeTitle).foregroundStyle(Ibis.green)
                    CopyText(text: result)
                }
                Button(tr("Done")) { model.home() }.buttonStyle(ActionStyle())
            } else {
                Panel("Liquid") {
                    LabeledContent(tr("Status"), value: tr(review.raw == nil ? "Awaiting signatures" : "Signed"))
                    LabeledContent(tr("Fee"), value: model.assetAmount(review.fee, asset: LiquidAsset.bitcoin, hidden: false))
                    if !label.isEmpty { Hint(label) }
                    if let id = review.txid { CopyText(text: id) }
                    DisclosureGroup("\(tr("Inputs")) (\(review.inputs.count))") {
                        ForEach(review.inputs, id: \.self) { CopyText(text: $0) }
                    }
                }
                if review.recipients.isEmpty { Hint("All outputs return to this wallet.", color: Ibis.amber) }
                ForEach(Array(review.recipients.enumerated()), id: \.offset) { _, recipient in
                    Panel("Recipient") {
                        if let amount = recipient.amount {
                            Text(model.assetAmount(amount, asset: recipient.asset, hidden: false)).font(Ibis.font(22, .bold))
                        }
                        CopyText(text: recipient.address)
                        if !recipient.address.lowercased().hasPrefix("lq1") && !recipient.address.hasPrefix("V") {
                            Hint("Unconfidential address. The amount and asset may be public.", color: Ibis.amber)
                        }
                        if recipient.asset != LiquidAsset.bitcoin { CopyText(text: recipient.asset) }
                        LiquidPrecisionNote(asset: recipient.asset)
                    }
                }
                Panel("PSET") {
                    DisclosureGroup("Base64") { CopyText(text: review.pset, sensitive: true) }
                    if let data = Data(base64Encoded: review.pset) {
                        HStack {
                            Button(tr("Export")) { file = ExportDocument(data, name: "transaction.pset") }
                            Spacer()
                            Button { qr.toggle() } label: { Label("QR", systemImage: "qrcode") }
                        }.frame(height: 44)
                        if qr { AnimatedTransfer(data: data, type: "bytes").id(review.id) }
                    }
                }
                if review.raw == nil { signing } else { broadcast }
            }
            if working { ProgressView() }
        }
        .walletExport($file)
        .disabled(working)
        .onChange(of: model.networkID) { confirming = false }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            do { combine(try WalletFile.read(result.get(), maximum: TransactionReview.maxBytes * 2)) }
            catch { model.report(error) }
        }
        .confirmationDialog(tr("Broadcast transaction?"), isPresented: $confirming, titleVisibility: .visible) {
            Button(tr("Broadcast"), role: .destructive) {
                let epoch = model.networkID
                let walletID = model.current?.id
                let expected = review
                let session = model.liquid
                model.authorize(spend: true) {
                    send(epoch: epoch, walletID: walletID, expected: expected, session: session)
                }
            }
        } message: { Text(tr("This sends the reviewed transaction to the Liquid network.")) }
    }

    @ViewBuilder private var signing: some View {
        if model.current?.source.recovery != nil {
            Button(tr("Sign Transaction")) {
                let epoch = model.networkID
                let walletID = model.current?.id
                let expected = review
                let session = model.liquid
                model.authorize(spend: true) {
                    guard epoch == model.networkID, walletID == model.current?.id,
                          !model.lockedWallet, model.liquid === session, review.id == expected.id else {
                        model.report(WalletError.stale)
                        return
                    }
                    combine(nil)
                }
            }.buttonStyle(ActionStyle())
        }
        Panel("Import signed PSET") {
            HStack {
                ScanButton { combine($0) }
                Spacer()
                Button(tr("Import file")) { importing = true }
            }
            Field("Base64", $pasted, multiline: true)
            Button(tr("Combine")) { combine(Data(pasted.utf8)) }.disabled(pasted.isEmpty)
        }
    }

    @ViewBuilder private var broadcast: some View {
        if let raw = review.raw {
            Button(tr("Export signed transaction")) {
                file = ExportDocument(raw, name: "liquid.txn")
            }.buttonStyle(ActionStyle(filled: false))
        }
        if model.status == .online {
            Button(tr("Broadcast")) { confirming = true }
                .buttonStyle(ActionStyle()).disabled(model.spending)
        } else {
            Button(tr("Connect")) { model.navigate(.servers) }.buttonStyle(ActionStyle())
        }
    }

    private func combine(_ file: Data?) {
        guard let session = model.liquid else { return }
        working = true
        Task {
            defer { working = false }
            do {
                let next: LiquidReview
                if let file { next = try await session.combine(file, with: review) }
                else { next = try await session.sign(review, frozen: model.current?.unavailableCoins ?? []) }
                guard model.liquid === session else { return }
                qr = false
                review = next
                model.updateWallet { $0.pendingPSET = next.pset }
            } catch { if model.liquid === session { model.report(error as? WalletError ?? WalletError.signing) } }
        }
    }

    private func send(epoch: UUID, walletID: UUID?, expected: LiquidReview, session: LiquidWallet?) {
        guard let session, model.liquid === session, epoch == model.networkID, walletID == model.current?.id,
              !model.lockedWallet, review.id == expected.id, !model.spending, model.status == .online else {
            model.report(WalletError.stale)
            return
        }
        model.spending = true
        working = true
        Task {
            do {
                let id = try await session.broadcast(expected, frozen: model.current?.unavailableCoins ?? [])
                model.spending = false
                working = false
                guard epoch == model.networkID, model.liquid === session, walletID == model.current?.id else { return }
                result = id
                model.updateWallet {
                    $0.pendingPSET = nil
                    if !label.trimmed.isEmpty { $0.labels[.liquid].transactions[id] = label.trimmed }
                }
                model.resetDrafts()
                model.syncLiquid()
            } catch {
                model.spending = false
                working = false
                if epoch == model.networkID { model.report(error as? WalletError ?? WalletError.network) }
            }
        }
    }
}
#endif
