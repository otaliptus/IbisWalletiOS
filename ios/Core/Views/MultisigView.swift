#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

struct MultisigView: View {
    private struct Cosigner: Identifiable {
        let key: AccountKey
        var id: String { key.xpub }
    }

    private struct Preview {
        let source: WalletSource
        let material: MultisigExport
        let threshold: Int
        let total: Int
        let local: Int
    }

    @EnvironmentObject private var model: WalletModel
    @State private var name = ""
    @State private var importing = false
    @State private var document = ""
    @State private var export: ExportDocument?
    @State private var choosing = false
    @State private var script = MultisigScript.native
    @State private var accountPath = MultisigScript.native.path()
    @State private var sorted = true
    @State private var threshold = 2
    @State private var cosigners = [Cosigner]()
    @State private var entry = ""
    @State private var local = false
    @State private var passphrase = ""
    @State private var generated = ""
    @State private var backedUp = false
    @State private var preview: Preview?
    @State private var confirmed = false
    @State private var saving = false

    var body: some View {
        Page("Multisig") {
            if let preview { review(preview) }
            else {
                Panel {
                    Field("Wallet name", $name)
                    Picker(tr("Multisig"), selection: $importing) {
                        Text(tr("Create")).tag(false)
                        Text(tr("Import")).tag(true)
                    }.pickerStyle(.segmented).disabled(!cosigners.isEmpty || !generated.isEmpty)
                }
                if importing { fileSelection } else { policy }
                if !cosigners.isEmpty { roster }
                if cosigners.count < 15 { addKey }
                Button(tr("Review")) { prepare() }.buttonStyle(ActionStyle())
                    .disabled(importing ? document.trimmed.isEmpty : cosigners.count < max(2, threshold))
            }
        }
        .tint(Ibis.orange)
        .walletExport($export)
        .onChange(of: importing) { _, value in local = value; entry = ""; passphrase = "" }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.data]) { result in
            do { document = try read(WalletFile.read(result.get(), maximum: 512_000)) }
            catch { model.report(WalletError.invalidFile) }
        }
    }

    private var policy: some View {
        Panel("Policy") {
            LabeledPicker("Script type", selection: $script) {
                ForEach(MultisigScript.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.disabled(!cosigners.isEmpty)
                .onChange(of: script) { _, value in accountPath = value.path() }
            Stepper("\(tr("Required signatures")) · \(threshold)", value: $threshold, in: 1...15)
            if script != .taproot {
                Toggle(tr("Sort public keys"), isOn: $sorted)
            } else { Hint("Taproot uses multi_a in the order shown. Keep the same order on every signer.") }
            Field("Cosigner derivation path", $accountPath)
        }
    }

    private var fileSelection: some View {
        Panel("Wallet configuration") {
            Hint("Descriptor · BSMS · Coldcard · Caravan · JSON")
            Field("Configuration", $document, multiline: true)
            HStack {
                Button(tr("Choose file")) { choosing = true }
                Spacer()
                ScanButton(account: .configuration) { data in
                    do { document = try read(data) } catch { model.report(error) }
                }
            }
            Hint("You can import watch-only or add matching local cosigners below.")
        }
    }

    private var roster: some View {
        Panel("Cosigners") {
            ForEach(cosigners) { signer in
                DisclosureGroup {
                    CopyText(text: signer.key.origin + signer.key.xpub)
                    QRCodeView(content: signer.key.origin + signer.key.xpub)
                    Button(tr("Remove"), role: .destructive) { cosigners.removeAll { $0.id == signer.id } }
                } label: {
                    Label(signer.key.fingerprint, systemImage: signer.key.xprv == nil ? "eye" : "key.fill")
                }
            }
        }
    }

    private var addKey: some View {
        Panel("Add cosigner") {
            if !importing && generated.isEmpty {
                Picker(tr("Cosigner"), selection: $local) {
                    Text(tr("Public key")).tag(false)
                    Text(tr("Local signer")).tag(true)
                }.pickerStyle(.segmented).onChange(of: local) { _, _ in entry = ""; passphrase = "" }
            }
            if local { localKey }
            else {
                Field("Fingerprint and xpub", $entry, multiline: true)
                    .accessibilityIdentifier("multisig.publicKey")
                Hint("[fingerprint/48'/0'/0'/2']xpub…")
                ScanButton(account: .cosigner(script)) { data in
                    do { entry = try read(data) } catch { model.report(error) }
                }
            }
            Button(tr("Add cosigner")) { add() }.buttonStyle(ActionStyle(filled: false))
                .disabled(generated.isEmpty ? entry.trimmed.isEmpty : !backedUp)
        }
    }

    @ViewBuilder private var localKey: some View {
        if generated.isEmpty {
            let existing = model.profile.wallets.filter { $0.source.recovery != nil }
            if !existing.isEmpty {
                Menu(tr("Use existing wallet")) {
                    ForEach(existing) { wallet in
                        Button(wallet.name) {
                            model.withAccess(to: wallet) {
                                model.authorize {
                                    guard let phrase = wallet.source.recovery else { return }
                                    do { try addLocal(phrase) } catch { model.report(error) }
                                }
                            }
                        }
                    }
                }
            }
            Field("Seed phrase", $entry, secret: true, seedWords: !entry.hasPrefix("["))
            if importing {
                Hint("Enter a seed phrase or [fingerprint/path]xprv. Paste one signer per line.")
                PasteButton(payloadType: String.self) { values in
                    entry = values.joined(separator: "\n")
                }
                .tint(Ibis.orange)
            } else {
                Button(tr("Generate 24 words")) {
                    do { generated = try SeedPhrase.generate(count: 24); entry = "" }
                    catch { model.report(error) }
                }
            }
        } else {
            WordGrid(phrase: generated)
            Hint("Back up these words now. Only the derived cosigner key will be saved here.", color: Ibis.amber)
            Toggle(tr("I saved the recovery phrase"), isOn: $backedUp)
            Button(tr("Discard"), role: .destructive) { generated = ""; backedUp = false }
        }
        Field("Passphrase (optional)", $passphrase, secret: true)
    }

    private func read(_ data: Data) throws -> String {
        guard let value = String(data: data, encoding: .utf8), value.utf8.count <= 512_000 else { throw WalletError.invalidFile }
        return value
    }

    private func addLocal(_ phrase: RecoveryPhrase) throws {
        let key: AccountKey
        if importing { key = try MultisigImport.parse(document).matchingKey(for: phrase) }
        else { key = try phrase.account(path: accountPath) }
        try append([key])
    }

    private func append(_ keys: [AccountKey]) throws {
        let all = cosigners.map(\.id) + keys.map(\.xpub)
        guard !keys.isEmpty, all.count <= 15 else { throw WalletError.invalidPolicy }
        guard Set(all).count == all.count else { throw WalletError.duplicate }
        cosigners += keys.map { Cosigner(key: $0) }
        generated = ""
        backedUp = false
        entry = ""
        passphrase = ""
    }

    private func add() {
        do {
            if importing {
                let policy = try MultisigImport.parse(document)
                try append(policy.localSigners(entry, passphrase: passphrase))
            } else if local {
                let words = generated.isEmpty ? entry : generated
                let decoded = words.isASCIIDigits ? try SeedPhrase.fromQR(words) : words
                try addLocal(RecoveryPhrase(decoded, passphrase: passphrase))
            } else {
                let keys: [AccountKey]
                if let parsed = try? MultisigImport.parse(entry) { keys = parsed.accounts }
                else {
                    keys = try entry.split(whereSeparator: \.isNewline).map {
                        try MultisigImport.account(String($0), fallbackPath: accountPath)
                    }
                }
                try append(keys)
            }
        } catch { model.report(error) }
    }

    private func prepare() {
        do {
            let policy: MultisigImport
            if importing {
                policy = try MultisigImport.parse(document)
                if name.trimmed.isEmpty { name = policy.name ?? "" }
            } else {
                let source = try script.source(threshold: threshold, accounts: cosigners.map(\.key),
                                               sorted: sorted, signers: [])
                policy = try MultisigImport(name: name, source: source)
            }
            let signers = cosigners.map(\.key).filter { $0.xprv != nil }
            let source = try policy.attaching(signers)
            preview = try Preview(source: source, material: MultisigExport(policy), threshold: policy.threshold,
                                  total: policy.accounts.count, local: signers.count)
            confirmed = false
        } catch { model.report(error) }
    }

    @ViewBuilder private func review(_ value: Preview) -> some View {
        Panel("Policy") {
            Field("Wallet name", $name)
            LabeledContent(tr("Required signatures"), value: "\(value.threshold) / \(value.total)")
            LabeledContent(tr("Local signers"), value: String(value.local))
            if value.local >= value.threshold {
                Hint("This device can spend by itself. Keep additional independent backups.", color: Ibis.amber)
            } else if value.local == 0 { Hint("Watch-only") }
            Hint("Check the first receive address on every signing device. Save the wallet configuration with your backups.")
            if value.material.duplicateFingerprints { Hint("Two cosigners share a fingerprint.", color: Ibis.amber) }
            if value.material.unusualPaths { Hint("A cosigner path does not match this script type.", color: Ibis.amber) }
            CopyText(text: value.material.receive[0])
            QRCodeView(content: value.material.receive[0])
            MultisigExportControls(material: value.material, name: name, document: $export)
            Toggle(tr("I verified the configuration"), isOn: $confirmed)
        }
        Button(tr("Save")) {
            saving = true
            Task {
                defer { saving = false }
                do { try await model.add(WalletRecord(name: name.trimmed, source: value.source)) }
                catch { model.report(error) }
            }
        }.buttonStyle(ActionStyle()).disabled(!confirmed || name.trimmed.isEmpty || saving)
        Button(tr("Back")) { preview = nil }.buttonStyle(ActionStyle(filled: false))
    }
}
#endif
