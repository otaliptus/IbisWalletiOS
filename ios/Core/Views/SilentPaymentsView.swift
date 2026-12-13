#if os(iOS)
import SwiftUI

struct SilentScanStatus: View {
    @EnvironmentObject private var model: WalletModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(tr("Silent Payments"), systemImage: "waveform.slash")
                Spacer()
                if let progress = model.scanProgress {
                    if !model.silentLabelsSupported { Text(tr("Default")).foregroundStyle(Ibis.amber) }
                    else if progress == 1 {
                        Label(tr("Synced"), systemImage: "checkmark.circle").foregroundStyle(Ibis.green)
                    } else { Text(progress, format: .percent).monospacedDigit() }
                } else { Text(tr("Paused")).foregroundStyle(Ibis.amber) }
            }.font(Ibis.font(14, .medium))
            if let progress = model.scanProgress, progress < 1 { ProgressView(value: progress) }
            if let error = model.scanError { Hint(error.rawValue, color: Ibis.amber) }
            if !model.silentLabelsSupported {
                Hint("This server only scans the default address. Switch servers to scan labeled addresses.", color: Ibis.amber)
            }
            if let ledger = model.bitcoin?.silentLedger, !ledger.pending.isEmpty {
                Hint(tr("Pending transactions") + " · \(ledger.pending.count)", color: Ibis.amber)
            }
        }
    }
}

struct SilentPaymentsView: View {
    @EnvironmentObject private var model: WalletModel
    @State private var address = ""
    @State private var selection: UInt32 = 0
    @State private var amount = ""
    @State private var name = ""
    @State private var editing: SilentLabel?
    @State private var removing: SilentLabel?
    @State private var approval: String?
    @State private var saving = false
    @State private var start = SilentStartDraft()
    @State private var showAmount = false

    private var ledger: SilentLedger { model.bitcoin?.silentLedger ?? SilentLedger() }
    private var tip: UInt32? { model.balance.height >= SilentLedger.activation ? model.balance.height : nil }
    private var selected: SilentLabel? {
        model.silentLabelsSupported ? ledger.labels.first { $0.id == selection } : nil
    }

    private var payload: String? {
        let destination = selected?.address ?? address
        guard !destination.isEmpty else { return nil }
        let normalized = amount.trimmed.replacingOccurrences(of: ",", with: ".")
        if normalized.isEmpty { return destination }
        guard let sats = try? model.preferences.unit.parse(normalized) else { return nil }
        return PaymentRequest(rail: .bitcoin, destination: destination, amount: sats).uri
    }

    var body: some View {
        Page("Silent Payments") {
            if model.bitcoin?.source.recovery != nil {
                if model.silentSupported == false {
                    Panel {
                        Hint("Current Electrum server does not support SP scanning, received funds won't be detected.", color: Ibis.red)
                        Button(tr("Server Settings")) { model.navigate(.servers) }.buttonStyle(ActionStyle(filled: false))
                    }
                } else {
                    payment
                }
                labels
                scanning
            } else { Hint(WalletError.unavailable.rawValue) }
        }
        .disabled(saving)
        .onChange(of: model.silentLabelsSupported) { _, supported in
            if !supported { selection = 0 }
        }
        .onAppear {
            guard let phrase = model.bitcoin?.source.recovery else { return }
            if tip != nil, !ledger.enabled, ledger.requestedStart == nil, ledger.scanHeight == nil,
               ledger.pending.isEmpty, ledger.coins.isEmpty, model.current?.birthday == nil {
                start.mode = .tip
            }
            do { address = try SilentReceiver(phrase: phrase).address.value }
            catch { model.report(WalletError.invalidKey) }
        }
        .confirmationDialog(tr("Share private scan key?"), isPresented: Binding(
            get: { approval != nil }, set: { if !$0 { approval = nil } }
        ), titleVisibility: .visible, presenting: approval) { endpoint in
            Button(tr("Enable scanning")) {
                let walletID = model.current?.id
                let choice = start.selection
                let reviewedTip = tip
                let epoch = model.networkID
                model.authorize {
                    guard walletID == model.current?.id, epoch == model.networkID, endpoint == model.silentEndpoint else {
                        model.report(WalletError.stale)
                        return
                    }
                    save {
                        try $0.chooseStart(choice, tip: reviewedTip)
                        $0.enabled = true
                        $0.approvedServer = endpoint
                    }
                }
            }
        } message: { endpoint in
            Text(tr("Ibis will send your private scan key and public spend key to this server each time you connect. It can identify incoming payments, including older ones. Your private spend key stays on this device. Only approve a server you trust.") + "\n\n" + endpoint)
        }
        .confirmationDialog(tr("Delete label?"), isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { label in
            Button(tr("Delete"), role: .destructive) {
                save({ try $0.delete(label.id) }) {
                    if selection == label.id { selection = 0 }
                    if editing?.id == label.id { resetEditor() }
                }
            }
        } message: { _ in
            Text(tr("Scanning will stop for this labeled address. A new label may reuse the same address."))
        }
    }

    private var payment: some View {
        Panel {
            LabeledPicker("Address", selection: $selection) {
                Text(tr("Default")).tag(UInt32(0))
                if model.silentLabelsSupported {
                    ForEach(ledger.labels) { label in Text(label.name).tag(label.id) }
                }
            }
            if let payload {
                QRCodeView(content: payload, dimension: 256)
                CopyText(text: payload)
                NFCWriteButton(content: .request(payload))
                ShareLink(item: payload) { Label(tr("Share"), systemImage: "square.and.arrow.up") }
                    .frame(maxWidth: .infinity, minHeight: 40)
            } else if !amount.isEmpty { Hint("Enter a valid amount.", color: Ibis.red) }
            DisclosureGroup(tr("Payment request"), isExpanded: $showAmount) {
                Field(tr("Amount") + " (\(model.preferences.unit.rawValue))", $amount, keyboard: .decimalPad)
            }
            if model.scanProgress == nil {
                Hint("You can share this address offline. To see incoming payments, enable scanning on a compatible server below.", color: Ibis.amber)
            }
        }
    }

    private var labels: some View {
        Panel("Labeled addresses") {
            ForEach(ledger.labels) { label in
                HStack {
                    Button { selection = label.id } label: {
                        Label(label.name, systemImage: selection == label.id ? "checkmark.circle.fill" : "circle")
                    }
                    .disabled(!model.silentLabelsSupported || model.silentSupported == false)
                    .accessibilityIdentifier("silent.label.\(label.id)")
                    Spacer()
                    Button { editing = label; name = label.name } label: {
                        Image(systemName: "pencil").frame(width: 40, height: 44)
                    }.accessibilityLabel(tr("Rename"))
                    Button(role: .destructive) { removing = label } label: {
                        Image(systemName: "trash").frame(width: 40, height: 44)
                    }.accessibilityLabel(tr("Delete"))
                }
            }
            if editing != nil || (model.silentLabelsSupported && ledger.labels.count < SilentLedger.maxLabels) {
                Field("Label name", $name)
                HStack {
                    if editing != nil {
                        Button(tr("Cancel")) { resetEditor() }.buttonStyle(ActionStyle(filled: false))
                    }
                    Button(tr(editing == nil ? "Add label" : "Save")) {
                        guard let phrase = model.bitcoin?.source.recovery else { return }
                        let id = editing?.id
                        let text = name
                        save({ state in
                            if let id { try state.rename(id, to: text) }
                            else { try state.addLabel(text, receiver: SilentReceiver(phrase: phrase)) }
                        }) {
                            selection = model.silentLabelsSupported ? id ?? ledger.labels.last?.id ?? 0 : 0
                            resetEditor()
                        }
                    }.buttonStyle(ActionStyle()).disabled(name.trimmed.isEmpty)
                        .accessibilityIdentifier("silent.saveLabel")
                }
            } else if ledger.labels.count >= SilentLedger.maxLabels { Hint(WalletError.labelLimit.rawValue) }
            Hint("Keep a backup of your labels. The label name is private and is omitted from the payment request.")
        }
    }

    private var scanning: some View {
        Panel("Scanning") {
            if ledger.enabled { SilentScanStatus() }
            if let height = ledger.scanHeight {
                LabeledContent(tr("Last scanned block"), value: String(height))
            }
            if model.silentSupported != false, let endpoint = model.silentEndpoint {
                Hint(endpoint)
                if !ledger.enabled || ledger.approvedServer != endpoint {
                    SilentStartField(draft: $start, tip: tip,
                                     resume: ledger.startHeight(birthday: model.current?.birthday, tip: tip))
                    Button(tr("Enable scanning")) { approval = endpoint }.buttonStyle(ActionStyle())
                        .disabled(!start.valid(tip: tip))
                } else {
                    if model.scanError != nil {
                        Button(tr("Retry")) { model.restartSilentScan() }.buttonStyle(ActionStyle())
                    }
                    if let wallet = model.current {
                        NavigationLink { SilentScanSettings(wallet: wallet) } label: { Text(tr("Rescan")) }
                            .buttonStyle(ActionStyle(filled: false))
                    }
                }
            } else if model.silentSupported != false {
                Hint("Connect to a trusted Electrum server that supports Silent Payments over TLS or a Tor onion service.")
                Button(tr("Server Settings")) { model.navigate(.servers) }.buttonStyle(ActionStyle(filled: false))
            }
            if ledger.enabled {
                if let approved = ledger.approvedServer, approved != model.silentEndpoint {
                    Hint(tr("Approved server") + " · " + approved)
                }
                Button(tr("Disable scanning")) {
                    save { $0.enabled = false }
                }.buttonStyle(ActionStyle(filled: false, destructive: true))
                Hint("Disabling scanning stops sharing the scan key. The approved server still checks known outputs and may retain the key.")
            }
        }
    }

    private func resetEditor() {
        name = ""
        editing = nil
    }

    private func save(_ change: @escaping (inout SilentLedger) throws -> Void, then done: @escaping () -> Void = {}) {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await model.updateSilentLedger(change)
                done()
            } catch { model.report(error) }
        }
    }
}
#endif
