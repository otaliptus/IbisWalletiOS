#if os(iOS)
import SwiftUI

struct HistoryNotes: View {
    @EnvironmentObject private var model: WalletModel
    let item: Activity
    let wallet: WalletRecord

    var body: some View {
        let metadata = wallet[history: item.rail]
        let origin = metadata.transactionSources[item.id]?.title
        let swap = metadata.swapDetails[item.id]
        let recipient = metadata.paymentRecipients[item.id]
        let deposit = item.counterparty.flatMap { metadata.depositAddresses[$0] }
        let board = item.rail == .bitcoin && wallet.arkFundingIDs?.contains(item.id) == true
        if origin != nil || swap != nil || recipient != nil || deposit != nil || board {
            Panel("Saved details") {
                if let origin { LabeledContent(tr("Source"), value: tr(origin)) }
                if board { Hint("Ark boarding") }
                if let recipient {
                    Hint("Recipient")
                    CopyText(text: recipient)
                }
                if let deposit {
                    Hint("Deposit address")
                    CopyText(text: deposit)
                }
                if let swap {
                    LabeledContent(tr("Direction"), value: swap.direction.title)
                    LabeledContent(tr("Transaction"), value: tr(swap.role == .funding ? "Funding" : "Settlement"))
                    if let sent = swap.sendAmountSats { LabeledContent(tr("Sent"), value: model.amount(sent)) }
                    if let expected = swap.expectedReceiveAmountSats {
                        LabeledContent(tr("Expected amount"), value: model.amount(expected))
                    }
                    Hint("Swap ID")
                    CopyText(text: swap.swapId)
                    if let status = swap.status { LabeledContent(tr("Status"), value: status) }
                    DisclosureGroup(tr("Addresses")) {
                        Hint("Deposit address")
                        CopyText(text: swap.depositAddress)
                        if let receive = swap.receiveAddress {
                            Hint("Receive address")
                            CopyText(text: receive)
                        }
                        if let refund = swap.refundAddress {
                            Hint("Refund address")
                            CopyText(text: refund)
                        }
                    }
                }
                Hint("These notes may come from a backup. Verify addresses before using them.")
            }
        }
    }
}
#endif
