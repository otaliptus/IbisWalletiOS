#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

private extension View {
    /// Keep a dismissal control within reach even if long text fills the
    /// space above the keyboard on a compact phone.
    func transactionKeyboard(_ focus: FocusState<Bool>.Binding) -> some View {
        toolbar {
            if focus.wrappedValue {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(tr("Done")) { focus.wrappedValue = false }
                        .accessibilityIdentifier("transaction.done")
                }
            }
        }
    }
}

struct TransactionInput: View {
    enum Mode: String { case sign = "Sign Transaction", broadcast = "Broadcast Transaction", decode = "Decoder" }
    @EnvironmentObject private var model: WalletModel
    let mode: Mode
    @State private var input = ""
    @FocusState private var editing: Bool
    @State private var importing = false
    @State private var review: TransactionReview?
    @State private var signer: OfflineSigner?
    @State private var decoded: PaymentInspection?

    var body: some View {
        Page(mode.rawValue) {
            Panel {
                if mode == .sign { Hint("Offline signing only. Signed transactions are exported without broadcasting.") }
                Field(mode == .decode ? "Address, invoice, PSBT or transaction" :
                      mode == .broadcast ? "Paste raw transaction hex or complete signed PSBT" : "PSBT", $input, multiline: true)
                    .focused($editing)
                    .onChange(of: input) { _, _ in decoded = nil }
                HStack {
                    ScanButton(nfc: true) { parse($0) }
                    Spacer()
                    Button { importing = true } label: { Label(tr("Import file"), systemImage: "doc") }
                }
            }
            Button(tr(mode == .decode ? "Decode" : "Review")) { parse(Data(input.trimmed.utf8)) }
                .buttonStyle(ActionStyle()).disabled(input.isEmpty).accessibilityIdentifier("transaction.inspect")
            if let decoded { PaymentDetails(inspection: decoded) }
        }
        .transactionKeyboard($editing)
        .onAppear {
            if let file = model.importedFile { model.importedFile = nil; parse(file) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            do { parse(try WalletFile.read(result.get(), maximum: TransactionReview.maxBytes * 2)) }
            catch { model.report(WalletError.invalidFile) }
        }
        .navigationDestination(isPresented: Binding(get: { review != nil }, set: { if !$0 { review = nil } })) {
            if let review { ReviewView(initial: review, mode: mode, signer: signer) }
        }
    }

    private func parse(_ bytes: Data) {
        editing = false
        decoded = nil
        do {
            if mode == .decode, let text = String(data: bytes, encoding: .utf8),
               let details = try? PaymentInspection(text) { decoded = details; return }
            if mode == .sign {
                guard let wallet = model.current, let engine = model.bitcoin, engine.canSign,
                      !model.lockedWallet else { throw WalletError.signing }
                let candidate = try OfflineSigner.review(bytes, wallet: engine.wallet)
                signer = OfflineSigner(walletID: wallet.id)
                review = candidate
                return
            }
            let parsed = try TransactionReview.decode(bytes, wallet: model.bitcoin?.wallet)
            if mode == .broadcast && !parsed.finalized { throw WalletError.invalidTransaction }
            review = parsed
        } catch {
            if mode == .decode { model.report(WalletError.invalidRequest) }
            else { model.report(error as? WalletError ?? .invalidTransaction) }
        }
    }
}

struct ReviewView: View {
    @EnvironmentObject private var model: WalletModel
    @State private var review: TransactionReview
    private let mode: TransactionInput.Mode?
    private let signer: OfflineSigner?
    @State private var reviewed = false
    private let label: String
    @State private var importing = false
    @State private var file: ExportDocument?
    @State private var showQR = false
    @State private var includeParents = true
    @State private var confirmingBroadcast = false
    @State private var pasting = false
    @State private var signedText = ""
    @FocusState private var editingReturn: Bool
    @State private var complete: String?

    init(initial: TransactionReview, mode: TransactionInput.Mode? = nil, label: String = "",
         signer: OfflineSigner? = nil) {
        _review = State(initialValue: initial)
        self.signer = signer
        self.mode = mode
        self.label = label
    }

    var body: some View {
        Page(mode == .decode ? "Decoder" : "Review transaction") {
            if let complete {
                Panel("Payment sent") {
                    Image(systemName: "checkmark.circle.fill").font(.largeTitle).foregroundStyle(Ibis.green)
                    CopyText(text: complete)
                }
                Button(tr("Done")) { model.home() }.buttonStyle(ActionStyle())
            } else {
                summary
                if mode == .sign && !review.finalized { signerDetails }
                if mode == .broadcast { broadcastDetails }
                ForEach(Array(review.outputs.enumerated()), id: \.offset) { index, output in
                    Panel {
                        HStack {
                            Hint("\(index + 1) · \(tr(output.mine ? "Your address" : "Recipient"))")
                            Spacer()
                            Text(model.amount(output.amount, privateDisplay: false)).font(Ibis.font(16, .semibold))
                        }
                        if let silent = review.silentRecipients[output.destination] {
                            Hint("Silent payment")
                            CopyText(text: silent)
                            DisclosureGroup(tr("One-time address")) { CopyText(text: output.destination) }
                        } else { CopyText(text: output.destination) }
                    }
                }
                Panel {
                    DisclosureGroup("\(tr("Inputs")) (\(review.inputs.count))") {
                        ForEach(review.inputs, id: \.self) { CopyText(text: $0) }
                    }
                }
                if let psbt = review.psbt, let data = Data(base64Encoded: psbt) {
                    psbtPanel(full: data)
                }
                if let raw = review.raw {
                    Panel("Raw transaction") {
                        DisclosureGroup(tr("Show")) { CopyText(text: raw.hex) }
                        Button(tr("Export")) { file = ExportDocument(raw, name: "transaction.txn") }
                        NFCWriteButton(content: .transaction(raw))
                    }
                }
                if mode != .decode && mode != .sign && review.finalized {
                    if mode == .broadcast {
                        Toggle(tr("I have reviewed the decoded outputs"), isOn: $reviewed)
                            .accessibilityIdentifier("broadcast.reviewed")
                    }
                    if model.status == .online {
                        Button(tr("Broadcast")) { confirmingBroadcast = true }
                            .accessibilityIdentifier("review.broadcast")
                            .buttonStyle(ActionStyle()).disabled(model.spending || (mode == .broadcast && !reviewed))
                    } else {
                        Button(tr("Connect")) { model.navigate(.servers) }.buttonStyle(ActionStyle(filled: false))
                    }
                }
            }
        }
        .walletExport($file)
        .transactionKeyboard($editingReturn)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            do { combine(try WalletFile.read(result.get(), maximum: TransactionReview.maxBytes * 2)) }
            catch { model.report(WalletError.invalidFile) }
        }
        .confirmationDialog(tr("Broadcast transaction?"), isPresented: $confirmingBroadcast, titleVisibility: .visible) {
            Button(tr("Broadcast"), role: .destructive) {
                let presented = review
                let walletID = model.current?.id
                let network = model.networkID
                model.authorize(spend: true) {
                    Task {
                        guard review.id == presented.id, walletID == model.current?.id, network == model.networkID,
                              mode != .broadcast || reviewed else { model.report(WalletError.stale); return }
                        do {
                            let txid = try await model.broadcast(review, manual: mode == .broadcast)
                            if !label.trimmed.isEmpty { model.updateWallet { $0.labels[.bitcoin].transactions[txid] = label.trimmed } }
                            complete = txid
                        } catch { model.report(error) }
                    }
                }
            }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { Text(tr("This sends the reviewed transaction to the Bitcoin network.")) }
    }

    private var summary: some View {
        Panel {
            LabeledContent(tr("Status"), value: tr(review.finalized ? "Signed" : "Awaiting signatures"))
            if let progress = review.signatures {
                LabeledContent(tr("Signatures"), value: "\(progress.present) / \(progress.required)")
                    .accessibilityIdentifier("review.signatures")
            }
            LabeledContent(tr("Fee"), value: review.fee.map { model.amount($0, privateDisplay: false) } ?? tr("Unknown"))
            LabeledContent("RBF", value: tr(review.replaceable ? "Yes" : "No"))
            if let package = review.feePackage {
                Hint("Original transaction")
                CopyText(text: package.parent)
            }
            if let parent = review.replacing { Hint("Replaces"); CopyText(text: parent) }
            if review.fee == nil { Hint("Fee unknown. Verify the input amounts independently.", color: Ibis.amber) }
            if review.finalized {
                LabeledContent(tr("Size"), value: "\(review.vsize) vB")
                CopyText(text: review.txid)
            }
            if !label.isEmpty { Hint(label) }
        }
    }

    @ViewBuilder private var broadcastDetails: some View {
        if review.knownInputs != review.inputs.count {
            Hint("Inputs are not from the loaded wallet.", color: Ibis.amber)
        }
        if review.outputs.contains(where: { !$0.mine }) {
            Hint("At least one output is not owned by the loaded wallet - double-check the destination(s) before broadcasting.", color: Ibis.amber)
        }
    }

    private var signerDetails: some View {
        Panel {
            Hint("Verify every output before signing. This device does not broadcast.")
            CopyText(text: review.txid)
            if let fee = review.fee, review.weight > 0 {
                let rate = Double(fee) * 4 / Double(review.weight)
                let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2)).locale(model.preferences.locale)
                LabeledContent(tr("Fee rate"), value: rate.formatted(format) + " sat/vB")
            }
            LabeledContent(tr("Inputs from this wallet"), value: "\(review.knownInputs) / \(review.inputs.count)")
            if review.outputs.contains(where: { !$0.mine }) {
                Hint("At least one output is not owned by the loaded wallet - double-check before signing.", color: Ibis.amber)
            }
            if review.knownInputs != review.inputs.count {
                Hint("Some inputs are unknown to the loaded wallet - only sign PSBTs built by your own watch-only wallet.", color: Ibis.amber)
            }
        }
    }

    @ViewBuilder private func psbtPanel(full: Data) -> some View {
        let compact = mode == .decode ? nil : review.compactPSBT
        let data = includeParents ? full : compact ?? full
        Panel("PSBT") {
            if !review.finalized && mode != .decode {
                if let engine = model.bitcoin, engine.canSign {
                    if mode == .sign {
                        Toggle(tr("I have reviewed the decoded outputs"), isOn: $reviewed)
                            .accessibilityIdentifier("signer.reviewed")
                    }
                    Button(tr("Sign Transaction")) { sign(with: engine) }
                        .accessibilityIdentifier("review.sign")
                        .buttonStyle(ActionStyle())
                        .disabled(review.fee == nil || (mode == .sign && !reviewed))
                }
                HStack {
                    ScanButton(title: "Scan signed PSBT", nfc: true, receive: combine)
                    Spacer()
                    Button(tr("Import file")) { importing = true }
                }.frame(minHeight: 44)
                if pasting {
                    Field("Paste signed PSBT base64 or raw transaction hex", $signedText, keyboard: .asciiCapable, multiline: true)
                        .focused($editingReturn)
                        .privacySensitive()
                    AdaptiveRow { stacked in
                        PasteButton(payloadType: String.self) { values in
                            signedText = values.first ?? ""
                            editingReturn = false
                        }
                        if !stacked { Spacer() }
                        Button(tr("Cancel")) { clearPaste() }
                        Button(tr("Combine")) { combine(Data(signedText.utf8)) }
                            .disabled(signedText.trimmed.isEmpty)
                            .accessibilityIdentifier("review.combine")
                    }
                } else {
                    Button { pasting = true } label: { Label(tr("Paste Signed Transaction"), systemImage: "doc.on.clipboard") }
                        .accessibilityIdentifier("review.paste")
                }
            }
            if compact != nil {
                Toggle(tr("Include previous transactions"), isOn: $includeParents)
                    .accessibilityIdentifier("psbt.parents")
            }
            HStack {
                Button(tr("Export PSBT")) { file = ExportDocument(data, name: "transaction.psbt") }
                Spacer()
                Button { showQR.toggle() } label: { Label("QR", systemImage: "qrcode") }
            }.frame(minHeight: 44)
            NFCWriteButton(content: .psbt(data))
            if showQR { AnimatedTransfer(data: data) }
            DisclosureGroup("Base64") { CopyText(text: data.base64EncodedString(), sensitive: true) }
        }
    }

    private func sign(with engine: BitcoinWallet) {
        let presented = review
        model.authorize(spend: true) {
            do {
                guard model.bitcoin === engine, !model.lockedWallet, let current = model.current,
                      presented.id == review.id else { throw WalletError.stale }
                if mode == .sign {
                    guard reviewed, let signer else { throw WalletError.invalidTransaction }
                    accept(try signer.sign(presented, using: engine, current: current))
                } else {
                    try engine.validateSpend(presented, frozen: current.unavailableCoins)
                    accept(try engine.sign(presented))
                }
            } catch { model.report(error as? WalletError ?? WalletError.signing) }
        }
    }

    private func accept(_ next: TransactionReview) {
        clearPaste()
        review = next
        reviewed = false
        // A raw return has no PSBT. Keep the last resumable proposal until
        // broadcast succeeds or the user explicitly discards the draft.
        if mode == nil, next.psbt != nil {
            model.updateWallet { $0.saveSigningDraft(next) }
        }
        showQR = false
    }

    private func clearPaste() {
        editingReturn = false
        signedText = ""
        pasting = false
    }

    private func combine(_ bytes: Data) {
        do { accept(try review.importingSignature(bytes, wallet: model.bitcoin?.wallet)) }
        catch { model.report(error as? WalletError ?? .invalidTransaction) }
    }
}
#endif
