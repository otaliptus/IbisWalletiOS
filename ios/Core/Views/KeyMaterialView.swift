#if os(iOS)
import SwiftUI

struct KeyMaterialView: View {
    let wallet: WalletRecord
    @EnvironmentObject private var model: WalletModel
    @Environment(\.scenePhase) private var scene
    @State private var revealed = false
    @State private var pair: DescriptorPair?
    @State private var multisig: MultisigExport?
    @State private var account: AccountKey?
    @State private var export: ExportDocument?

    var body: some View {
        Page("Key material") {
            if let account {
                Panel("Extended public key") {
                    if !account.fingerprint.isEmpty { CopyText(text: account.fingerprint) }
                    CopyText(text: account.path)
                    CopyText(text: account.xpub)
                    QRCodeView(content: account.xpub)
                }
            }
            if let multisig {
                Panel("Multisig") {
                    MultisigExportControls(material: multisig, name: wallet.name, document: $export)
                }
            } else if let pair {
                Panel("Descriptor") {
                    CopyText(text: pair.external.description)
                    if let change = pair.change { CopyText(text: change.description) }
                    let data = [pair.external.description, pair.change?.description].compactMap { $0 }.joined(separator: "\n")
                    Button(tr("Export")) { export = ExportDocument(Data(data.utf8), name: "descriptor.txt") }
                        .buttonStyle(ActionStyle(filled: false))
                }
            }
            if case .address(let address) = wallet.source {
                Panel("Bitcoin address") { CopyText(text: address); QRCodeView(content: address) }
            }
            if wallet.source.canSign || wallet.kind == "Liquid" {
                Panel {
                    Hint("Anyone with the recovery phrase or private keys may be able to spend your funds. Check your surroundings.", color: Ibis.amber)
                    Button(tr(revealed ? "Hide" : "Show")) { revealed.toggle() }
                        .buttonStyle(ActionStyle(filled: false))
                }
                if revealed { secrets.privacySensitive() }
            }
        }
        .walletExport($export)
        .onChange(of: scene) { _, value in if value != .active { revealed = false } }
        .task {
            do {
                switch wallet.source {
                case let .mnemonic(phrase, _, path):
                    var key = try phrase.account(path: path)
                    key.xprv = nil
                    account = key
                case let .extendedKey(text, _, fingerprint, path) where !wallet.source.canSign:
                    account = try .watch(text, fingerprint: fingerprint, path: path)
                case .liquid, .lightning, .address: return
                default: break
                }
                pair = try wallet.source.descriptors()
                if wallet.kind == "Multisig" {
                    multisig = try MultisigExport(MultisigImport(name: wallet.name, source: wallet.source))
                }
            } catch { model.report(error) }
        }
    }

    @ViewBuilder private var secrets: some View {
        switch wallet.source {
        case .mnemonic(let phrase, _, _):
            Panel("Seed phrase") {
                WordGrid(phrase: phrase.words)
                if !phrase.passphrase.isEmpty {
                    Text(tr("Passphrase")).foregroundStyle(Ibis.muted)
                    CopyText(text: phrase.passphrase, sensitive: true)
                }
                if phrase.format == .bip39, let qr = try? SeedPhrase.seedQR(phrase.words) {
                    DisclosureGroup("SeedQR") { QRCodeView(content: qr).padding(.top) }
                }
            }
        case .wif(let key, _), .extendedKey(let key, _, _, _):
            Panel("Private key") { CopyText(text: key, sensitive: true); QRCodeView(content: key) }
        case .descriptors(_, _, let local):
            if let local {
                Panel("Local cosigner") { CopyText(text: local, sensitive: true) }
            }
        case .liquid(let descriptor):
            Panel("Liquid descriptor") { CopyText(text: descriptor, sensitive: true); QRCodeView(content: descriptor) }
        default: EmptyView()
        }
    }
}
#endif
