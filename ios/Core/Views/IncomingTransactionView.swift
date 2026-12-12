#if os(iOS)
import SwiftUI

struct IncomingTransactionView: View {
    @EnvironmentObject private var model: WalletModel
    let preview: IncomingTransaction

    var body: some View {
        NavigationStack {
            Page("Review transaction") {
                Panel(preview.document.kind.rawValue) {
                    if let name = model.current?.name { LabeledContent(tr("Wallet"), value: name) }
                    LabeledContent(tr("Network"), value: preview.document.kind == .pset ? "Liquid" : "Bitcoin")
                    Hint("SHA-256")
                    CopyText(text: Cryptography.sha256(preview.document.bytes).hex)
                    Hint("Review the inputs, recipients and fee before signing or broadcasting.", color: Ibis.amber)
                }
                ForEach(preview.actions, id: \.self) { action in
                    if action != .decode, model.rail != (action == .liquid ? .liquid : .bitcoin) {
                        Hint("Switching networks clears the current send draft.", color: Ibis.amber)
                    }
                    Button(tr(action.rawValue)) { model.acceptTransaction(action, from: preview) }
                        .buttonStyle(ActionStyle(filled: action == preview.actions.first))
                        .accessibilityIdentifier("transaction.open.\(action.rawValue)")
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("Cancel")) { model.incomingTransaction = nil }
                }
            }
        }
    }
}
#endif
