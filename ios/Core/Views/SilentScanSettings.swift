#if os(iOS)
import SwiftUI

struct SilentStartDraft {
    enum Mode: Hashable { case resume, tip, custom, activation }
    var mode: Mode = .resume
    var text = ""

    var selection: SilentScanStart {
        switch mode {
        case .resume: return .resume
        case .tip: return .tip
        case .custom: return .custom(text)
        case .activation: return .activation
        }
    }

    func valid(tip: UInt32?) -> Bool {
        do { _ = try selection.resolve(tip: tip); return true }
        catch { return false }
    }
}

struct SilentStartField: View {
    @Binding var draft: SilentStartDraft
    let tip: UInt32?
    let resume: UInt32

    var body: some View {
        LabeledPicker("Silent Payments start block", selection: $draft.mode) {
            Text(tr("Default") + " · \(resume)").tag(SilentStartDraft.Mode.resume)
            if let tip { Text(tr("Chain tip") + " · \(tip)").tag(SilentStartDraft.Mode.tip) }
            Text(tr("Custom height")).tag(SilentStartDraft.Mode.custom)
            Text(String(SilentLedger.activation)).tag(SilentStartDraft.Mode.activation)
        }
        if draft.mode == .custom {
            Field("Block height", $draft.text, keyboard: .numberPad)
            if !draft.valid(tip: tip) {
                Hint(tr("Block height") + " · \(SilentLedger.activation)" + (tip.map { " – \($0)" } ?? "+"), color: Ibis.amber)
            }
        }
        if draft.mode == .activation {
            Hint("Scan from Taproot activation. This may take a long time. Existing coins will be checked against the server again.")
        } else if draft.mode != .resume {
            Hint("Start before your first payment to include older transactions. Ibis also checks the previous 100 blocks.")
        }
    }
}

struct SilentScanSettings: View {
    @EnvironmentObject private var model: WalletModel
    @Environment(\.dismiss) private var dismiss
    let wallet: WalletRecord
    @State private var draft = SilentStartDraft()
    @State private var saving = false
    @State private var confirm = false

    private var tip: UInt32? {
        guard model.current?.id == wallet.id, model.rail == .bitcoin,
              model.balance.height >= SilentLedger.activation else { return nil }
        return model.balance.height
    }

    var body: some View {
        Page("Silent Payments start block") {
            if let record = model.profile.wallets.first(where: { $0.id == wallet.id }), !model.isLocked(record) {
                let ledger = record.silentLedger ?? SilentLedger()
                Panel(record.name) {
                    if let height = ledger.scanHeight {
                        LabeledContent(tr("Last scanned block"), value: String(height))
                    }
                    SilentStartField(draft: $draft, tip: tip, resume: ledger.startHeight(birthday: record.birthday, tip: tip))
                    Button(tr("Save")) { confirm = true }
                        .buttonStyle(ActionStyle())
                        .disabled(saving || draft.mode == .resume || !draft.valid(tip: tip))
                        .accessibilityIdentifier("silent.saveHeight")
                }
            }
        }
        .confirmationDialog(tr("Rescan silent payments?"), isPresented: $confirm, titleVisibility: .visible) {
            Button(tr("Save")) { save() }
        }
    }

    private func save() {
        let selection = draft.selection
        saving = true
        Task {
            defer { saving = false }
            do {
                try await model.setSilentStart(selection, for: wallet.id, tip: tip)
                dismiss()
            } catch { model.report(error) }
        }
    }
}
#endif
