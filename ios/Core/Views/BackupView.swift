#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

struct BackupView: View {
    @EnvironmentObject private var model: WalletModel
    @State private var restoring = false
    @State private var selected = Set<UUID>()
    @State private var labels = Set<UUID>()
    @State private var settings = true
    @State private var servers = true
    @State private var encrypted = true
    @State private var password = ""
    @State private var confirmation = ""
    @State private var preview: WalletBackup.Contents?
    @State private var file: Data?
    @State private var fileName = ""
    @State private var choosing = false
    @State private var confirm = false
    @State private var working = false
    @State private var document: ExportDocument?

    var body: some View {
        Page("Backup / Restore") {
            Picker(tr("Backup / Restore"), selection: $restoring) {
                Text(tr("Backup")).tag(false)
                Text(tr("Restore")).tag(true)
            }.pickerStyle(.segmented)
            if restoring { chooseFile }
            if !restoring || preview != nil {
                walletSelection
                if !restoring { encryption }
                Hint("PINs, biometric settings and the Ark database are excluded. Confirm you have any separate provider backups.")
                if let count = preview?.skipped, count > 0 {
                    Hint(tr("Unsupported or damaged wallet entries") + " · \(count)", color: Ibis.red)
                }
                Button(tr(restoring ? "Restore" : "Export backup")) { confirm = true }
                    .buttonStyle(ActionStyle()).disabled(!ready)
                    .accessibilityIdentifier("backup.confirm")
            }
            if working { ProgressView().frame(maxWidth: .infinity) }
        }
        .disabled(working)
        .onAppear { if !restoring { reset() } }
        .onChange(of: restoring) { _, _ in reset() }
        .tint(Ibis.orange)
        .walletExport($document)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): readBackup(at: url)
            case .failure(let error):
                if !error.isUserCancelled { model.report(WalletError.invalidFile) }
            }
        }
        .alert(tr(restoring ? "Restore backup?" : "Export backup?"), isPresented: $confirm) {
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Continue"), role: !restoring && !encrypted ? .destructive : nil) {
                model.authorize { restoring ? restore() : export() }
            }
        } message: { Text(verbatim: confirmationText) }
    }

    private var confirmationText: String {
        let details = [
            tr("Wallets") + " · \(selected.count)",
            tr("Labels") + " · \(includedLabels.count)",
            tr("App settings") + " · " + tr(settings ? "Included" : "Excluded"),
            tr("Server settings") + " · " + tr(servers ? "Included" : "Excluded"),
        ]
        return details.joined(separator: "\n") + "\n\n" + tr(warning)
    }

    private var includedLabels: Set<UUID> {
        var ids = labels.intersection(selected)
        if let preview {
            for item in preview.wallets where labels.contains(item.id) {
                if model.profile.wallets.contains(where: { $0.matchesBackup(item) }) { ids.insert(item.id) }
            }
        }
        return ids
    }

    private var ready: Bool {
        guard !selected.isEmpty || settings || servers || !includedLabels.isEmpty else { return false }
        if restoring { return preview != nil }
        return !encrypted || WalletBackup.validPassword(password, confirmation: confirmation)
    }

    private var warning: String {
        if restoring {
            return "Existing wallets are kept. Selected labels may replace matching labels. Verify imported servers before connecting."
        }
        return encrypted
            ? "Keep the backup and its password in separate safe places. A lost password cannot be recovered."
            : "This file will contain unencrypted wallet secrets. Anyone with access to it may be able to spend your funds."
    }

    private var chooseFile: some View {
        Panel("Restore") {
            Button(tr("Choose file")) { choosing = true }.buttonStyle(ActionStyle(filled: false))
            if !fileName.isEmpty { Text(verbatim: fileName).font(Ibis.font(14)) }
            if file != nil, preview == nil {
                Field("Backup password", $password, secret: true)
                Button(tr("Preview")) { load() }.buttonStyle(ActionStyle())
            }
        }
    }

    private var encryption: some View {
        Panel("Encryption") {
            Toggle(tr("Encrypt backup"), isOn: $encrypted)
            if encrypted {
                Field("Password", $password, secret: true)
                Field("Confirm password", $confirmation, secret: true)
                Hint("Use at least 8 characters.")
                if !confirmation.isEmpty && !password.utf8.elementsEqual(confirmation.utf8) {
                    Hint("Passwords do not match", color: Ibis.red)
                }
            } else { Hint(warning, color: Ibis.red) }
        }
    }

    private var walletSelection: some View {
        Panel("Wallets") {
            ForEach(preview?.wallets ?? model.profile.wallets) { wallet in
                if restoring, let existing = model.profile.wallets.first(where: { $0.matchesBackup(wallet) }) {
                    if !wallet.hasPortableLabels {
                        Text(existing.name)
                        Hint("No labels")
                    } else if model.isLocked(existing) {
                        Button {
                            model.withAccess(to: existing) { labels.insert(wallet.id) }
                        } label: { MenuRow(title: wallet.name, icon: "lock", detail: "Unlock to include") }
                    } else {
                        Toggle(isOn: membership($labels, wallet.id)) {
                            Text(existing.name)
                            Hint("Restore labels only")
                        }
                    }
                } else if !restoring && model.isLocked(wallet) {
                    Button {
                        model.withAccess(to: wallet) {
                            selected.insert(wallet.id)
                            if wallet.hasPortableLabels { labels.insert(wallet.id) }
                        }
                    } label: { MenuRow(title: wallet.name, icon: "lock", detail: "Unlock to include") }
                } else {
                    Toggle(wallet.name, isOn: membership($selected, wallet.id))
                    if selected.contains(wallet.id), wallet.hasPortableLabels {
                        Toggle(tr("Labels"), isOn: membership($labels, wallet.id))
                            .font(Ibis.font(14)).foregroundStyle(Ibis.muted).padding(.leading, 22)
                    }
                }
                Divider()
            }
            if !restoring || preview?.appSettings != nil { Toggle(tr("App settings"), isOn: $settings) }
            if !restoring || preview?.serverSettings != nil { Toggle(tr("Server settings"), isOn: $servers) }
        }
    }

    private func membership(_ set: Binding<Set<UUID>>, _ id: UUID) -> Binding<Bool> {
        Binding(get: { set.wrappedValue.contains(id) }, set: {
            if $0 { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) }
        })
    }

    private func reset() {
        selected = Set(model.profile.wallets.filter { !model.isLocked($0) }.map(\.id))
        labels = Set(model.profile.wallets.filter { selected.contains($0.id) && $0.hasPortableLabels }.map(\.id))
        password = ""
        confirmation = ""
        preview = nil
        file = nil
        fileName = ""
        encrypted = true
        settings = !restoring
        servers = !restoring
    }

    private func readBackup(at url: URL) {
        guard let id = model.session?.id else { return }
        // Settings and label choices belong to one file. Clear the previous
        // preview first, including when a new provider read fails.
        reset()
        working = true
        Task {
            defer { working = false }
            do {
                let (bytes, contents) = try await Task.detached {
                    let bytes = try WalletFile.read(url, maximum: WalletBackup.maxBytes)
                    return (bytes, try WalletBackup.preview(bytes))
                }.value
                guard model.session?.id == id else { return }
                fileName = url.lastPathComponent
                if let contents { showPreview(contents) }
                else { file = bytes }
            } catch {
                if model.session?.id == id && !error.isUserCancelled { model.report(WalletError.invalidFile) }
            }
        }
    }

    private func load() {
        guard let file, let id = model.session?.id else { return }
        working = true
        let key = password
        Task {
            defer { working = false }
            do {
                let contents = try await Task.detached {
                    try WalletBackup.decode(file, password: key)
                }.value
                guard model.session?.id == id else { return }
                showPreview(contents)
            } catch { if model.session?.id == id { model.report(error) } }
        }
    }

    private func showPreview(_ contents: WalletBackup.Contents) {
        password = ""
        file = nil
        selected = []
        labels = []
        for item in contents.wallets {
            if let existing = model.profile.wallets.first(where: { $0.matchesBackup(item) }) {
                if model.isLocked(existing) { continue }
            } else {
                selected.insert(item.id)
            }
            if item.hasPortableLabels { labels.insert(item.id) }
        }
        settings = contents.appSettings != nil
        servers = contents.serverSettings != nil
        preview = contents
    }

    private func export() {
        guard let id = model.session?.id, ready else { return }
        var copy = model.profile
        copy.wallets = copy.wallets.filter { selected.contains($0.id) && !model.isLocked($0) }
        guard copy.wallets.count == selected.count else { model.report(WalletError.locked); return }
        for i in copy.wallets.indices where !labels.contains(copy.wallets[i].id) {
            copy.wallets[i].clearPortableLabels()
        }
        let profile = copy
        let key = encrypted ? password : nil
        let options = (settings, servers)
        working = true
        Task {
            defer { working = false }
            do {
                let bytes = try await Task.detached {
                    try WalletBackup.encode(profile, password: key, includeSettings: options.0, includeServers: options.1)
                }.value
                guard model.session?.id == id else { return }
                password = ""
                confirmation = ""
                let stamp = Date().ISO8601Format().replacingOccurrences(of: ":", with: "-")
                document = ExportDocument(bytes, name: "Ibis-Backup-\(stamp).json")
            } catch { if model.session?.id == id { model.report(error) } }
        }
    }

    private func restore() {
        guard let contents = preview, ready else { return }
        let allowedLabels = includedLabels
        for item in contents.wallets where allowedLabels.contains(item.id) {
            if let existing = model.profile.wallets.first(where: { $0.matchesBackup(item) }), model.isLocked(existing) {
                model.report(WalletError.locked)
                return
            }
        }
        working = true
        Task {
            defer { working = false }
            do {
                let profile = try contents.merging(into: model.profile, selected: selected, labelIDs: allowedLabels,
                                                   settings: settings, includeServers: servers)
                try await model.commit(profile)
                try model.activate()
                model.home()
                model.message = tr("Backup restored")
            } catch { model.report(error) }
        }
    }
}
#endif
