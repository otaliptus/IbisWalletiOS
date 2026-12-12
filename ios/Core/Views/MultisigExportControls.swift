#if os(iOS)
import SwiftUI

struct MultisigExportControls: View {
    @EnvironmentObject private var model: WalletModel
    let material: MultisigExport
    let name: String
    @Binding var document: ExportDocument?

    var body: some View {
        DisclosureGroup(tr("Addresses")) {
            ForEach(Array(material.receive.enumerated()), id: \.offset) { index, address in
                Hint(tr("Receive address") + " · \(index)")
                CopyText(text: address)
            }
            Hint(tr("Change address") + " · 0")
            CopyText(text: material.change)
        }
        DisclosureGroup(tr("Wallet configuration")) {
            DisclosureGroup(tr("Descriptor")) {
                CopyText(text: material.descriptor)
                Button(tr("Export")) { save(material.descriptor, as: "descriptors.txt") }
            }
            DisclosureGroup("BIP 389") {
                CopyText(text: material.multipath)
                QRCodeView(content: material.multipath)
                Button(tr("Export")) { save(material.multipath, as: "multipath.txt") }
            }
            DisclosureGroup("BSMS") {
                CopyText(text: material.bsms)
                QRCodeView(content: material.bsms)
                Button(tr("Save BSMS")) { save(material.bsms, as: "wallet.bsms") }
                    .accessibilityIdentifier("multisig.saveBSMS")
            }
            if material.supportsCaravan {
                Button(tr("Save Caravan")) {
                    do { document = try ExportDocument(material.caravan(name: name), name: "caravan.json") }
                    catch { model.report(error) }
                }
                .buttonStyle(ActionStyle(filled: false))
                .accessibilityIdentifier("multisig.saveCaravan")
            } else if material.script == .taproot {
                Hint("Caravan does not support Taproot descriptors.")
            } else {
                Hint("Caravan cannot represent an unsorted multi() quorum.")
            }
        }
        .accessibilityIdentifier("multisig.configuration")
    }

    private func save(_ value: String, as filename: String) {
        document = ExportDocument(Data(value.utf8), name: filename)
    }
}
#endif
