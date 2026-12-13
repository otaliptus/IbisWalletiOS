#if os(iOS)
import SwiftUI

struct ManageView: View {
    @EnvironmentObject private var model: WalletModel
    @State private var editing: UUID?
    @State private var reorder = false

    var body: some View {
        Page("Manage Wallets") {
            ForEach(Array(model.profile.wallets.enumerated()), id: \.element.id) { index, wallet in
                Panel {
                    HStack {
                        Button { model.choose(wallet.id) } label: {
                            MenuRow(title: wallet.name,
                                    icon: wallet.id == model.profile.currentID ? "checkmark.circle.fill" : "wallet.bifold",
                                    detail: wallet.kind, trailing: false)
                        }.accessibilityIdentifier("wallet.select.\(index)")
                        if reorder {
                            Button { move(index, by: -1) } label: { Image(systemName: "arrow.up").frame(width: 38, height: 44) }
                                .disabled(index == 0).accessibilityLabel(tr("Move up"))
                            Button { move(index, by: 1) } label: { Image(systemName: "arrow.down").frame(width: 38, height: 44) }
                                .disabled(index + 1 == model.profile.wallets.count).accessibilityLabel(tr("Move down"))
                        } else {
                            Button { model.withAccess(to: wallet) { editing = wallet.id } } label: {
                                Image(systemName: model.isLocked(wallet) ? "lock" : "slider.horizontal.3")
                                    .frame(width: 44, height: 44)
                            }.accessibilityIdentifier("wallet.edit.\(index)").accessibilityLabel(tr("Wallet settings"))
                        }
                    }
                }
            }
            Button { model.navigate(.generate) } label: { Label(tr("Generate Wallet"), systemImage: "plus") }
                .buttonStyle(ActionStyle())
            NodeImportButton()
            Button { model.navigate(.multisig) } label: { Label(tr("Multisig"), systemImage: "person.2") }
                .buttonStyle(ActionStyle(filled: false))
            Button { model.navigate(.restore) } label: { Label(tr("Import Wallet"), systemImage: "square.and.arrow.down") }
                .buttonStyle(ActionStyle(filled: false))
        }
        .toolbar {
            if model.profile.wallets.count > 1 {
                Button(tr(reorder ? "Done" : "Reorder")) { reorder.toggle() }
            }
        }
        .navigationDestination(item: $editing) { id in
            if let wallet = model.profile.wallets.first(where: { $0.id == id }), !model.isLocked(wallet) {
                WalletSettingsView(wallet: wallet)
            }
        }
    }

    private func move(_ from: Int, by offset: Int) {
        guard model.profile.wallets.indices.contains(from + offset) else { return }
        model.profile.wallets.swapAt(from, from + offset)
        model.save()
    }
}

struct WalletSettingsView: View {
    let wallet: WalletRecord
    @EnvironmentObject private var model: WalletModel
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var gap: String
    @State private var birthday: String
    @State private var type: AddressType = .segwit
    @State private var path = ""
    @State private var fingerprint = ""
    @State private var pinEditor = false
    @State private var keyInfo = false
    @State private var confirmDelete = false
    @State private var acknowledged = false
    @State private var deleteRequested = false
    @State private var confirmPath = false

    init(wallet: WalletRecord) {
        self.wallet = wallet
        _name = State(initialValue: wallet.name)
        _gap = State(initialValue: String(wallet.gap))
        _birthday = State(initialValue: wallet.birthday.map { String($0) } ?? "")
        switch wallet.source {
        case .mnemonic(_, let type, let path):
            _type = State(initialValue: type)
            _path = State(initialValue: AccountKey.androidPath(for: path))
        case .extendedKey(_, let type, let fingerprint, let path):
            _fingerprint = State(initialValue: fingerprint)
            _path = State(initialValue: path)
            _type = State(initialValue: type)
        default: break
        }
    }

    var body: some View {
        Page(wallet.name) {
            Panel("Wallet settings") {
                Field("Wallet name", $name)
                if wallet.source != .lightning {
                    Field("Gap limit", $gap, keyboard: .numberPad)
                    if wallet.source.isBitcoin { BirthdayField(text: $birthday, tip: model.bitcoinTip) }
                }
                if wallet.source.recovery?.format == .bip39 {
                    LabeledPicker("Address type", selection: $type) {
                        ForEach(AddressType.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.onChange(of: type) { _, value in path = value.path }
                    Field("Derivation path", $path)
                } else if case .extendedKey = wallet.source {
                    Field("Master fingerprint", $fingerprint)
                    Hint(path)
                }
                Button(tr("Save")) { save() }.buttonStyle(ActionStyle())
                    .disabled(wallet.source.isBitcoin && WalletBirthday(birthday, tip: model.bitcoinTip) == nil)
            }
            actions
            Button(tr("Delete wallet"), role: .destructive) {
                do {
                    try wallet.requireSettledExits()
                    acknowledged = false
                    deleteRequested = false
                    confirmDelete = true
                } catch { model.report(error) }
            }
                .buttonStyle(ActionStyle(filled: false, destructive: true))
        }
        .navigationDestination(isPresented: $keyInfo) { KeyMaterialView(wallet: wallet) }
        .navigationDestination(isPresented: $pinEditor) {
            PINEditor(title: "Wallet PIN", detail: "Require a PIN to open this wallet.") { value in
                do { let verifier = try PINEnvelope.verifier(value); setPIN(verifier) }
                catch { model.report(error) }
            }
        }
        .sheet(isPresented: $confirmDelete, onDismiss: finishDeletionPrompt) { deletionPrompt }
        .alert(tr("Change derivation path?"), isPresented: $confirmPath) {
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Continue")) { model.authorize { save(confirmed: true) } }
        } message: { Text(tr("The wallet will display different addresses. Save the original path before continuing. A full sync will be required.")) }
    }

    private var actions: some View {
        Panel {
            if wallet.source != .lightning {
                Button { model.authorize { keyInfo = true } } label: {
                    MenuRow(title: "Key material", icon: "key")
                }
            }
            if wallet.source.supportsMessages {
                NavigationLink { MessageView(signing: true, initialID: wallet.id) } label: {
                    MenuRow(title: "Sign Message", icon: "signature")
                }
            }
            NavigationLink { LabelTransferView(walletID: wallet.id) } label: {
                MenuRow(title: "Labels", icon: "tag", detail: "BIP 329 · CSV")
            }.accessibilityIdentifier("wallet.labels")
            if wallet.source.recovery != nil {
                NavigationLink { SilentScanSettings(wallet: wallet) } label: {
                    MenuRow(title: "Silent Payments start block", icon: "waveform.slash")
                }.accessibilityIdentifier("wallet.silentStart")
            }
            if wallet.id == model.profile.currentID, wallet.source.isBitcoin {
                Button {
                    if model.status == .online { model.sync(full: true) }
                    else { model.navigate(.servers) }
                } label: { MenuRow(title: "Full sync", icon: "arrow.clockwise", detail: wallet.lastSync.map { model.preferences.displayDate($0, time: true) }) }
                    .disabled(model.status.working)
            }
            if wallet.lock == nil {
                Button { model.authorize { pinEditor = true } } label: {
                    MenuRow(title: "Wallet PIN", icon: "lock")
                }.accessibilityIdentifier("wallet.setPIN")
            } else {
                Button { model.forgetAccess(wallet.id); dismiss() } label: {
                    MenuRow(title: "Lock wallet", icon: "lock")
                }
                Button { confirmWalletPIN() } label: { MenuRow(title: "Remove wallet PIN", icon: "lock.open") }
            }
        }
    }

    private func confirmWalletPIN() {
        guard wallet.lock != nil else { return }
        model.challenge = WalletModel.Challenge(title: "Wallet PIN", verify: { pin in
            try await model.verifyWalletPIN(pin, for: wallet)
        }) {
            setPIN(nil)
        }
    }

    private func setPIN(_ pin: PINEnvelope?) {
        Task {
            do {
                var next = model.profile
                guard let i = next.wallets.firstIndex(where: { $0.id == wallet.id }) else { throw WalletError.stale }
                next.wallets[i].lock = pin
                try await model.commit(next)
                model.forgetAccess(wallet.id)
                dismiss()
            } catch { model.report(error) }
        }
    }

    private func save(confirmed: Bool = false) {
        do {
            var next = model.profile
            guard let index = next.wallets.firstIndex(where: { $0.id == wallet.id }) else { throw WalletError.stale }
            guard !model.spending, !model.committing, next.wallets[index].source == wallet.source,
                  !model.isLocked(next.wallets[index]) else { throw WalletError.stale }
            var record = next.wallets[index]
            record.name = name.trimmed
            guard let gap = UInt32(gap), (1...5000).contains(gap) else {
                throw WalletError.invalidRequest
            }
            record.gap = gap
            if case .liquid = record.source { record.liquidGap = gap }
            if record.source.isBitcoin {
                guard let birthday = WalletBirthday(birthday, tip: model.bitcoinTip) else { throw WalletError.invalidBirthday }
                record.birthday = birthday.height
            }
            var candidate = record.source
            switch record.source {
            case .mnemonic(let phrase, _, _) where phrase.format == .bip39:
                candidate = try .fromWords(phrase, type: type, customPath: path)
            case .extendedKey(let key, _, _, _):
                candidate = .extendedKey(key, type, fingerprint: fingerprint.trimmed.lowercased(), path: path)
            default: break
            }
            let changed = candidate != wallet.source
            if changed {
                try record.changeAccount(to: candidate)
                if !confirmed { confirmPath = true; return }
            }
            try record.validate()
            guard !next.wallets.contains(where: {
                $0.id != record.id && ($0.name.caseInsensitiveCompare(record.name) == .orderedSame ||
                    ($0.source == record.source && $0.node == record.node))
            }) else { throw WalletError.duplicate }
            next.wallets[index] = record
            Task {
                do {
                    try await model.commit(next)
                    if model.profile.currentID == record.id && (changed || gap != wallet.gap) { try model.activate() }
                    dismiss()
                } catch { model.report(error) }
            }
        } catch { model.report(error) }
    }

    private var deletionPrompt: some View {
        NavigationStack {
            Page("Delete wallet?") {
                Panel(wallet.name) {
                    Text(deletionWarning)
                    Button { acknowledged.toggle() } label: {
                        Label(tr(watchOnly ? "Confirm removal" : "I understand this cannot be undone"),
                              systemImage: acknowledged ? "checkmark.square.fill" : "square")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(acknowledged ? .isSelected : [])
                    .accessibilityIdentifier("wallet.delete.acknowledge")
                }
                Button(tr("Delete"), role: .destructive) {
                    guard acknowledged else { return }
                    deleteRequested = true
                    confirmDelete = false
                }
                .buttonStyle(ActionStyle(destructive: true)).disabled(!acknowledged)
                .accessibilityIdentifier("wallet.delete.confirm")
                Button(tr("Cancel"), role: .cancel) { confirmDelete = false }
                    .buttonStyle(ActionStyle(filled: false))
                    .accessibilityIdentifier("wallet.delete.cancel")
            }
        }
        .presentationDetents([.height(460), .large])
    }

    private func finishDeletionPrompt() {
        let confirmed = acknowledged && deleteRequested
        acknowledged = false
        deleteRequested = false
        if confirmed { model.authorize { remove() } }
    }

    private var watchOnly: Bool { !wallet.source.canSign && wallet.source != .lightning }

    private var deletionWarning: String {
        let warning = watchOnly
            ? tr("Removing this watch-only wallet deletes local labels and history. You can import the wallet again.")
            : tr("Verify your recovery backup. Local keys, labels and wallet history will be deleted.")
        var lines = [warning]
        if wallet.hasArkActivity {
            lines.append(tr("Keep a current database backup throughout the exit. The seed phrase alone cannot restore an in-progress exit."))
            if wallet.arkSnapshot?.onchain == nil {
                lines.append(tr("Ark on-chain wallet is unavailable - boarding and unilateral exit need it. Deleting now removes the local database while exit is impossible."))
            }
        }
        return lines.joined(separator: "\n\n")
    }

    private func remove() {
        Task {
            do {
                try await model.removeWallet(wallet.id)
                dismiss()
            } catch { model.report(error) }
        }
    }
}
#endif
