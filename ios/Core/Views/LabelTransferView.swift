#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

struct LabelTransferView: View {
    let walletID: UUID
    @EnvironmentObject private var model: WalletModel
    @State private var rail: PaymentRail?
    @State private var choosing = false
    @State private var pasted = ""
    @FocusState private var editing: Bool
    @State private var pending: Data?
    @State private var summary: WalletLabels.ImportResult?
    @State private var export: ExportDocument?
    @State private var frames = [String]()
    @State private var spendable = false

    private var wallet: WalletRecord? {
        model.profile.wallets.first { $0.id == walletID && !model.isLocked($0) }
    }

    var body: some View {
        Page("Labels") {
            if let wallet {
                Panel("BIP 329") {
                    LabeledPicker("Scope", selection: $rail) {
                        Text(tr("All")).tag(nil as PaymentRail?)
                        ForEach(PaymentRail.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                    }
                    ForEach(PaymentRail.allCases.filter { rail == nil || rail == $0 }, id: \.self) { key in
                        let section = wallet.labels[key]
                        LabeledContent(key.rawValue, value: "\(section.addresses.count + section.transactions.count)")
                    }
                    Hint("Labels may reveal private information about your wallet and transactions.")
                    Button(tr("Export")) { prepareExport(wallet, asQR: false) }
                        .buttonStyle(ActionStyle(filled: false))
                    Button(tr(frames.isEmpty ? "Show QR" : "Hide QR")) {
                        if frames.isEmpty { prepareExport(wallet, asQR: true) }
                        else { frames = [] }
                    }
                    .buttonStyle(ActionStyle(filled: false))
                    .accessibilityIdentifier("labels.qr")
                    if !frames.isEmpty {
                        QRCodeView(frames: frames, delay: 250, brightness: model.preferences.qrBrightness)
                    }
                }
                Panel("Import") {
                    Button(tr("Choose file")) { choosing = true }.buttonStyle(ActionStyle(filled: false))
                    ScanButton { data in
                        pasted = ""
                        preview(data)
                    }
                    Field("BIP 329 or CSV", Binding(get: { pasted }, set: {
                        pasted = $0
                        clear()
                    }), multiline: true)
                    .focused($editing)
                    Button(tr("Preview")) {
                        editing = false
                        preview(Data(pasted.utf8))
                    }.disabled(pasted.isEmpty)
                    if let summary {
                        LabeledContent(tr("Labels and outputs"), value: "\(summary.imported)")
                        LabeledContent(tr("Skipped"), value: "\(summary.skipped)")
                        if !summary.spendable.isEmpty && (rail == nil || rail == .bitcoin) {
                            Toggle(tr("Apply freeze and unfreeze changes"), isOn: $spendable)
                        }
                        Hint("Existing matching labels will be replaced.")
                        Button(tr("Import")) { apply() }.buttonStyle(ActionStyle()).disabled(summary.imported == 0)
                            .accessibilityIdentifier("labels.apply")
                    }
                }
            }
        }
        .toolbar {
            if editing {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(tr("Done")) { editing = false }.accessibilityIdentifier("labels.done")
                }
            }
        }
        .onChange(of: rail) { clear() }
        .walletExport($export)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.data]) { result in
            do {
                let data = try WalletFile.read(result.get(), maximum: 16_777_216)
                pasted = ""
                preview(data)
            }
            catch { model.report(WalletError.invalidFile) }
        }
    }

    private func prepareExport(_ wallet: WalletRecord, asQR: Bool) {
        do {
            let data = try wallet.exportLabels(scope: rail)
            guard !data.isEmpty else { model.message = tr("No labels"); return }
            if asQR {
                let density = model.preferences.density.fragmentLength(count: data.count, liquid: false)
                guard let codes = try? QRTransfer.labelFrames(data, density: density) else {
                    model.message = tr("Data too large for this format")
                    return
                }
                frames = codes
            } else {
                export = ExportDocument(data, name: "Ibis-labels.jsonl")
            }
        } catch { model.report(error) }
    }

    private func clear() {
        frames = []
        pending = nil
        summary = nil
        spendable = false
    }

    private func preview(_ data: Data) {
        clear()
        do {
            var labels = WalletLabels()
            summary = try labels.merge(data, defaultRail: rail ?? .bitcoin, scope: rail)
            pending = data
        } catch { model.report(error) }
    }

    private func apply() {
        guard let pending, wallet != nil else { return }
        Task {
            do {
                var next = model.profile
                guard let i = next.wallets.firstIndex(where: { $0.id == walletID }) else { throw WalletError.stale }
                var labels = next.wallets[i].labels
                let results = try labels.merge(pending, defaultRail: rail ?? .bitcoin, scope: rail)
                next.wallets[i].labels = labels
                if spendable && (rail == nil || rail == .bitcoin) {
                    for (id, allowed) in results.spendable {
                        if allowed { next.wallets[i].frozen.remove(id) }
                        else { next.wallets[i].frozen.insert(id) }
                    }
                }
                try await model.commit(next)
                clear()
                pasted = ""
                model.message = tr("Labels imported")
            } catch { model.report(error) }
        }
    }
}
#endif
