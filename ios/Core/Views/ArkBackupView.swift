#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

struct ArkBackupView: View {
    private struct Preview {
        let bytes: Data
        let manifest: ArkArchive.Manifest
        let encrypted: Bool
    }

    @EnvironmentObject private var model: WalletModel
    @State private var document: ExportDocument?
    @State private var selectingFolder = false
    @State private var choosing = false
    @State private var preview: Preview?
    @State private var restoring = false
    @State private var rollback = false
    @State private var rebuild = false
    @State private var busy = false
    private var hasFolder: Bool { model.current?.arkBackupFolder != nil }

    var body: some View {
        Page("Ark database") {
            if let preview { review(preview) }
            else {
                Panel("Database backup") {
                    Hint("Save Ark history and exit state separately from your full wallet backup. Restore with the same seed and passphrase.")
                    Button(tr("Export encrypted database")) { model.authorize { export() } }
                        .buttonStyle(ActionStyle()).accessibilityIdentifier("ark.backup.export")
                    Button(tr("Restore database")) { choose(folder: false) }
                        .buttonStyle(ActionStyle(filled: false)).accessibilityIdentifier("ark.backup.import")
                    if model.current?.arkRollback != nil {
                        Button(tr("Switch back to previous database")) { rollback = true }
                            .buttonStyle(ActionStyle(filled: false))
                    }
                }
                externalBackups
                if model.current?.hasArkActivity == true {
                    Panel("Rebuild session") {
                        Hint("Recreate the off-chain database from the seed mailbox. On-chain data and history are kept.")
                        Button(tr("Rebuild session")) { rebuild = true }
                            .buttonStyle(ActionStyle(filled: false, destructive: true))
                            .accessibilityIdentifier("ark.rebuild")
                    }
                }
            }
            if busy || model.writingArkBackup { ProgressView() }
        }
        .disabled(busy || model.spending || model.writingArkBackup || model.status.working)
        .walletExport($document)
        .fileImporter(isPresented: $choosing, allowedContentTypes: selectingFolder ? [.folder] : [.data]) { result in
            do {
                let url = try result.get()
                if selectingFolder {
                    let bookmark = try ArkBackupFolder.bookmark(for: url)
                    model.updateWallet {
                        $0.arkBackupFolder = bookmark
                        $0.arkBackupState = nil
                        $0.autoBackupArk = false
                    }
                    model.arkBackupFailed = false
                } else { read(url) }
            } catch { model.report(selectingFolder ? WalletError.arkArchiveFolder : .invalidFile) }
        }
        .alert(tr("Restore Ark database?"), isPresented: $restoring) {
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Restore"), role: .destructive) {
                if let preview { changeDatabase(.restore(preview.bytes)) }
            }
        } message: { Text(tr("This disconnects Ark, switches to the selected snapshot and turns off automatic refresh and backups. You can switch back to the prior database.")) }
        .alert(tr("Switch databases?"), isPresented: $rollback) {
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Switch"), role: .destructive) { changeDatabase(.rollback) }
        } message: { Text(tr("Disconnect Ark and switch to the prior database. Reconnect to verify the current state before spending.")) }
        .alert(tr("Rebuild Ark session?"), isPresented: $rebuild) {
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Rebuild session"), role: .destructive) { changeDatabase(.rebuild) }
        } message: {
            Text(tr("The current session is backed up first. Any in-progress exit must be settled before rebuilding. Recovery can take a minute."))
        }
    }

    private var externalBackups: some View {
        Panel("Backup folder") {
            Hint("Choose a folder in Files for encrypted snapshots. A fresh copy is required before advancing unilateral exits.")
            Button(tr(hasFolder ? "Change folder" : "Choose folder")) { choose(folder: true) }
                .buttonStyle(ActionStyle(filled: false)).accessibilityIdentifier("ark.backup.folder")
            if hasFolder {
                Toggle(tr("Automatic database backups"), isOn: Binding(get: { model.current?.autoBackupArk == true }, set: { enabled in
                    model.updateWallet { $0.autoBackupArk = enabled }
                })).tint(PaymentRail.ark.tint)
                Hint("Save changes while connected. The wallet keeps the latest and previous snapshots in a wallet-specific subfolder.")
                if let state = model.current?.arkBackupState {
                    LabeledContent(tr("Last backup"), value: model.preferences.displayDate(state.written, time: true))
                    LabeledContent(tr("Size"), value: ByteCountFormatter.string(fromByteCount: Int64(state.size), countStyle: .file))
                }
                Button(tr("Back up now")) {
                    model.authorize {
                        run { try await model.writeArkSnapshot(force: true) }
                    }
                }.buttonStyle(ActionStyle())
                Button(tr("Forget folder"), role: .destructive) {
                    model.updateWallet {
                        $0.arkBackupFolder = nil
                        $0.arkBackupState = nil
                        $0.autoBackupArk = false
                    }
                    model.arkBackupFailed = false
                }
            }
            if model.arkBackupFailed { Hint("Backup failed. Check folder access and available storage.", color: Ibis.amber) }
        }
    }

    private func review(_ backup: Preview) -> some View {
        Panel("Restore database") {
            let info = backup.manifest
            LabeledContent(tr("Created"), value: model.preferences.displayDate(info.date, time: true))
            LabeledContent(tr("Block height"), value: String(info.chainTipHeight))
            LabeledContent(tr("Transactions"), value: String(info.movementCount))
            LabeledContent(tr("Available at backup"), value: model.amount(info.spendableSats))
            if !backup.encrypted {
                Hint("This legacy ZIP is unencrypted. Its wallet fingerprint matches, but the file’s authenticity cannot be verified.", color: Ibis.red)
            }
            Hint("Only restore a backup you created. A stale snapshot may omit recent transactions or exits.")
            Button(tr("Restore")) { restoring = true }.buttonStyle(ActionStyle())
            Button(tr("Cancel")) { preview = nil }.buttonStyle(ActionStyle(filled: false))
        }
    }

    private func choose(folder: Bool) {
        selectingFolder = folder
        choosing = true
    }

    private func export() {
        guard let session = model.session, let record = model.current else { return }
        run {
            let data = try await model.vault.exportArk(record, session: session)
            guard model.session?.id == session.id, model.current?.id == record.id else { return }
            document = ExportDocument(data, name: "ibis-ark-db-\(Date().ISO8601Format().prefix(10)).zip")
        }
    }

    private func read(_ url: URL) {
        guard let wallet = model.current, let phrase = wallet.source.recovery else { return }
        run {
            let backup = try await Task.detached {
                let data = try WalletFile.read(url, maximum: ArkArchive.maxBytes)
                let contents = try ArkArchive(phrase: phrase).decode(data)
                return Preview(bytes: data, manifest: contents.manifest, encrypted: contents.encrypted)
            }.value
            guard model.current?.id == wallet.id, !model.lockedWallet else { return }
            preview = backup
        }
    }

    private func changeDatabase(_ action: WalletModel.ArkDatabaseAction) {
        let walletID = model.current?.id
        model.authorize {
            run {
                guard walletID == model.current?.id else { throw WalletError.stale }
                try await model.changeArkDatabase(action)
            }
        }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        guard !busy else { return }
        let session = model.session?.id
        busy = true
        Task {
            defer { busy = false }
            do { try await action() }
            catch { if session == model.session?.id { model.report(error) } }
        }
    }
}

struct ArkBackupLink: View {
    @EnvironmentObject private var model: WalletModel
    var body: some View {
        NavigationLink { ArkBackupView() } label: {
            MenuRow(title: "Ark database", icon: "externaldrive", detail: model.arkBackupFailed ? "Backup failed" : nil)
        }.accessibilityIdentifier("ark.database")
    }
}
#endif
