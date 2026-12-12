chapter({
  id: "bitcoin",
  title: "Bitcoin",
  intro: "Follow a payment from a receive address through coin selection, signing and confirmation.",
  screens: [
    {
      id: "balance", title: "Balance",
      via: "Bitcoin → Balance",
      images: ["test-funded", "test-home", "test-large-balance"], views: ["BalanceView", "HistoryRow"],
      options: [
        ["Total", "Tap to switch between BTC and sats. Inspect confirmed and pending balances. A selected fiat source can add a conversion."],
        ["Connection status", "Open the current network’s connection settings. The dot and spinner show connection activity.", "servers"],
        ["Connect", "Use the selected Electrum server or choose one. Pull down to request a full sync.", "servers"],
        ["Payjoin session", "Open a visible send or receive session.", "payjoin"],
        ["Silent scan status", "Check scanning progress when it is enabled.", "silent"],
        ["Addresses", "Browse unused receive, change and used addresses.", "addresses"],
        ["UTXOs", "Inspect and manage individual unspent outputs.", "coins"],
        ["Swap", "Prepare a BTC to L-BTC exchange on an eligible wallet.", "swap"],
        ["Transactions", "Open an entry or narrow the history by type, text or date.", "history"]
      ]
    },
    {
      id: "receive", title: "Receive Bitcoin",
      via: "Bitcoin → Receive",
      images: ["test-request", "receive", "receive-2", "test-large-receive"], views: ["ReceiveView", "ReceiveLabelField"],
      options: [
        ["Previous or New address", "Use the indexed arrows on a ranged wallet. New skips already used, labeled or reserved addresses. Previous stops at index zero."],
        ["QR and copy", "Enlarge the code or copy the current address or request. An invalid amount suppresses the payment payload.", "qr"],
        ["Share", "Send the request text to the iOS share sheet.", "files"],
        ["Write NFC", "Write the request to a compatible tag when NFC is enabled.", "nfc"],
        ["Payment request", "Expand to add an amount and message.", "amount"],
        ["Label and Save", "Store a label locally against this address. Save an empty label to remove it."],
        ["Embed in QR", "Include the label in the request only when enabled. Changing addresses loads the next address’s label without carrying the earlier opt-in."],
        ["Payjoin", "Appears for an eligible wallet when the feature is enabled.", "payjoin"],
        ["Silent Payments", "Open the reusable address for a supported seed wallet.", "silent"],
        ["Addresses", "Choose an unused receive entry.", "addresses"]
      ]
    },
    {
      id: "amount", title: "Enter an amount",
      via: "Receive → Payment request, or a supported Send form",
      images: ["receive-2", "send"], views: ["BitcoinAmountField", "RecipientAmountField"],
      options: [
        ["BTC or sats", "Enter a Bitcoin value with up to eight decimal places, or whole satoshis. The selected display unit determines how the field is read."],
        ["Currency arrows", "With a current quote, switch between the selected fiat currency and Bitcoin. Switching display alone preserves the original satoshis."],
        ["Approximate conversion", "An invalid conversion is kept separate from a deliberately blank invoice. Privacy mode masks the converted value."],
        ["Message", "In a payment request, provide a message for the payer. The separate saved address label stays local unless embedded.", "receive"],
        ["Max", "In a send form, let the wallet calculate the remaining amount after fees. Max disables manual entry for that recipient.", "send"]
      ]
    },
    {
      id: "addresses", title: "Addresses",
      via: "Bitcoin → Balance or Receive → Addresses",
      images: ["addresses", "test-address-search", "test-used", "test-show-all"], views: ["AddressesView", "AddressRows"],
      options: [
        ["Receive", "Browse unused external addresses."],
        ["Change", "Browse the change branch when the descriptor has one."],
        ["Used", "Find previously used receive and change addresses, including addresses with spent outputs."],
        ["Search", "Find an address, label or exact index such as #72 across the full list. Type sp or silent to find silent payments."],
        ["Show more", "Reveal 20 more unused addresses. Switching groups resets the query and list size."],
        ["Show all", "The number in parentheses is how many used addresses remain. Reveal them all, including spent and silent-payment outputs. Funded addresses come first."],
        ["Address row", "Open its details. A single watched address offers copy and explorer controls instead.", "address-detail"]
      ]
    },
    {
      id: "address-detail", title: "Address details",
      via: "Addresses → Select an address",
      images: ["test-address-detail"], views: ["AddressesView", "LabelEditor"],
      options: [
        ["QR and copy", "View the address at full size or copy it.", "qr"],
        ["Balance and Transactions", "Check the balance and how many transactions used this address."],
        ["View in explorer", "Open the configured explorer if available.", "explorer"],
        ["Label and Save", "Set or clear the local label."],
        ["Receive", "Only an unused external entry can become the current receive address.", "receive"],
        ["Close", "Dismiss the detail sheet.", "addresses"]
      ]
    },
    {
      id: "coins", title: "UTXOs and coin control",
      via: "Balance → UTXOs, or Send → Coin control",
      images: ["test-chosen", "coins"], views: ["CoinsView", "CoinControlPanel"],
      note: "The list removes unavailable inputs from the selection when wallet state changes. A reserved output cannot be frozen or spent again here.",
      options: [
        ["Search", "Find an address, outpoint, asset, value, label or status. Use sp for silent payments."],
        ["Output row", "Check confirmed or pending, change or receive, derivation index, silent payment, dust, frozen and reservation indicators."],
        ["Select or deselect", "Tap the amount to include an eligible output. The selection count and per-asset totals update."],
        ["Select all or Clear selection", "Select eligible results matching the filter, or reset the complete selection."],
        ["Suspected dust", "Review the address-linking warning. Select explicitly to include the flagged outputs, or dismiss to leave them out."],
        ["Freeze or Unfreeze", "Change an available output’s spending status. Freezing removes it from the selection."],
        ["Outpoint details", "Expand the shortened outpoint to copy the full identifier and edit its address label."],
        ["Send or Confirm", "From Balance, open Send with the selection. From a picker, return to the existing draft.", "send"]
      ]
    },
    {
      id: "send", title: "Send Bitcoin",
      via: "Bitcoin → Send",
      images: ["send", "send-2", "test-batch", "test-landscape"], views: ["SendView", "RecipientHeader", "FeeSelector"],
      options: [
        ["Bitcoin address", "Paste a destination or bitcoin: request. Check any imported amount and label. Editing a Payjoin destination removes its invitation."],
        ["Scan QR or NFC", "Read a request. Cross-network requests may open a choice of compatible networks.", "payment-link"],
        ["Amount or Max", "Enter each recipient’s amount. At most one recipient can receive the remaining balance.", "amount"],
        ["Add recipient or Remove", "Add up to 250 recipients. Remove is available with multiple entries. An active Payjoin requires one recipient."],
        ["Use Payjoin", "An optional request may use standard Bitcoin instead. A required request cannot bypass negotiation.", "payjoin-send"],
        ["Label", "Attach a local note to the transaction."],
        ["Fee rate", "Enter 0.1 to 100,000 sat/vB or use Low, Medium or High when estimates are available.", "market"],
        ["Coin control", "Use automatic selection or choose specific inputs.", "coins"],
        ["RBF", "Set replace-by-fee signaling. The switch is shared with the transaction preference.", "transactions"],
        ["Review", "Build the proposal. A fee exceeding one tenth of the outgoing payment prompts a high-fee warning before continuing.", "review"],
        ["Sign PSBT", "On a signing wallet, review a separately prepared PSBT without broadcasting.", "signer"],
        ["Resume signing or Discard draft", "Reopen a saved proposal if it is still usable, or clear that signing draft.", "psbt"]
      ]
    },
    {
      id: "payment-link", title: "Opened from a link",
      via: "Open a supported payment link or scan a cross-network request",
      images: ["test-link"], views: ["IncomingPaymentView", "VerbatimText"],
      note: "Check the wallet, original request, recipient, amount, asset and label. Continuing only prepares a draft.",
      options: [
        ["Continue · Bitcoin", "Apply the Bitcoin request. Silent payments and required Payjoin stay on Bitcoin.", "send"],
        ["Continue · Liquid", "Check the asset identifier and precision before opening Send.", "liquid-send"],
        ["Continue · Lightning", "Use an eligible invoice or alternative included in the request.", "node-send"],
        ["Continue · Ark", "Use Ark for a supported payment or an eligible Bitcoin withdrawal.", "ark-send"],
        ["Continue · Spark", "Use Spark for a supported payment or an eligible Bitcoin withdrawal.", "spark-send"],
        ["Cancel", "Keep the original wallet, network and draft. A disabled or incompatible provider cannot be selected."]
      ]
    },
    {
      id: "review", title: "Review transaction",
      via: "Send → Review, or a pending payment → Speed up",
      images: ["test-review", "test-manual-review"], views: ["ReviewView"],
      options: [
        ["Summary", "Check signed status, fee, size, RBF and the original or replaced transaction when applicable. An unknown fee blocks local signing."],
        ["Your address and Recipient", "Inspect each output and amount, including change. A silent payment also shows the underlying one-time address on expansion."],
        ["Inputs", "Expand the section and copy each outpoint to verify what is being spent."],
        ["Sign Transaction", "Authorize signing on a compatible wallet. A multisig transaction may need additional signatures.", "psbt"],
        ["PSBT", "Exchange a proposal with an external signer or collect additional signatures.", "psbt"],
        ["Raw transaction", "For a finalized transaction, show or copy the hex, export transaction.txn or write a compatible NFC tag.", "files"],
        ["Connect", "If offline, open server settings before submission.", "servers"],
        ["Broadcast", "Confirm the finalized transaction in the separate prompt.", "confirm-broadcast"]
      ]
    },
    {
      id: "psbt", title: "Exchange a PSBT",
      via: "Review transaction → PSBT",
      images: ["signature-progress", "signature-progress-2", "test-manual-review", "test-animated"], views: ["ReviewView", "AnimatedTransfer"],
      note: "Include previous transactions is on by default so a fresh offline Ibis signer can verify the inputs. A compact export can be used with compatible signers.",
      options: [
        ["Include previous transactions", "When a compact form exists, turn the switch off to reduce the exported file or QR. The original proposal remains available for merging."],
        ["Export PSBT", "Write transaction.psbt in Files.", "files"],
        ["QR", "Show or hide the signing QR. Pick a format and step through multipart frames.", "animated"],
        ["Base64", "Expand and copy the encoded proposal."],
        ["NFC", "Exchange supported transaction data using a compatible tag.", "nfc"],
        ["Scan signed PSBT or Import file", "Check the returned proposal against the original before merging signatures. Repeat for a partial quorum.", "scan"],
        ["Paste Signed Transaction", "Add a signer’s response directly to this review.", "paste-signed"],
        ["Signatures", "The example shows 2 of 3 required signatures. The least-signed input sets the count. Repeated copies of a signature do not advance it."],
        ["Sign Transaction", "A local signer can add its signature when the fee is known. Offline signing has an additional review acknowledgment.", "signer"],
        ["Finalized", "Review the raw transaction. Standard Send can proceed to broadcast. The standalone signer offers export only.", "confirm-broadcast"]
      ]
    },
    {
      id: "paste-signed", title: "Paste Signed Transaction",
      via: "Review transaction → PSBT → Paste Signed Transaction",
      images: ["test-paste-signed", "signature-progress-2"], views: ["ReviewView", "Field"],
      note: "The original proposal stays open. Check the recipient, amount and fee again before you approve a transaction.",
      options: [
        ["Paste", "Paste a signed Base64 PSBT or a finalized transaction in hexadecimal. You can also enter the text manually."],
        ["Done", "Close the keyboard without submitting the text."],
        ["Combine", "Check the response against the proposal. A valid partial response updates Signatures. A duplicate or a mismatch leaves the proposal unchanged.", "psbt"],
        ["Cancel", "Clear the field and resume the original review.", "review"],
        ["Finalized transaction", "Export the result from the offline signer. In Send, broadcasting requires separate confirmation.", "confirm-broadcast"]
      ]
    },
    {
      id: "confirm-broadcast", title: "Broadcast confirmation",
      via: "Review a signed transaction → Broadcast",
      images: ["test-manual-confirm", "test-submitted"], views: ["ReviewView"],
      options: [
        ["Cancel", "Return to the reviewed transaction without submitting it.", "review"],
        ["Broadcast", "Authorize spending. Ibis rechecks the proposal, wallet and network before submitting the signed transaction."],
        ["Payment sent", "Copy the returned transaction ID. A local test server supplied the result shown here."],
        ["Done", "Return to the wallet balance and check history.", "history"]
      ]
    },
    {
      id: "history", title: "Transaction history",
      via: "Balance → Transactions",
      images: ["test-funded"], views: ["BalanceView", "HistoryRow"],
      options: [
        ["Search", "Search local records by ID, address, labels, memo, amount, asset, date, recipient or swap reference. Closing Search clears the text and date restriction."],
        ["Date range", "Choose From and To to include both calendar days. Entries without dates are omitted while this filter is on."],
        ["More → All, Received, Sent or Pending", "Combine an activity filter with the date and text search."],
        ["Transaction row", "Read details or edit the transaction’s label.", "activity"],
        ["Delete transaction history", "Confirm removal of the displayed asset’s local history and transaction labels. Chain tracking and recovery records remain."],
        ["Show previously hidden transactions", "When available, clear the wallet’s hidden transaction list. Removed labels are not recreated."]
      ]
    },
    {
      id: "activity", title: "Transaction details",
      via: "Transactions → Select an entry",
      images: ["replace", "child"], views: ["ActivityDetail", "HistoryNotes", "LabelEditor"],
      options: [
        ["Label → Save", "Add, replace or clear the transaction label."],
        ["ID and explorer", "Copy the reference or open the configured explorer.", "explorer"],
        ["Details", "Check the fee, block height, invoice, counterparty, token and failure reason when present."],
        ["Saved details", "Expand source, Ark boarding or swap notes, amounts, status and payout addresses. Restored notes may need independent verification."],
        ["Outputs", "Compare wallet-owned and recipient addresses, amounts and any one-time silent address."],
        ["Speed up", "Where eligible, prepare a replacement or fee-paying child.", "speed-up"],
        ["Delete from history", "Confirm Delete to remove this entry and its label locally, or Cancel to keep them."]
      ]
    },
    {
      id: "speed-up", title: "Speed up or cancel",
      via: "Transaction details → Speed up",
      images: ["replace-2", "child-2"], views: ["ActivityDetail", "FeeSelector", "NodeFeeBump"],
      note: "The original can still confirm before a replacement. Review any extra inputs and the exact destination before signing.",
      options: [
        ["Fee rate", "Enter a higher rate or choose an estimate. Eligibility depends on the current pending transaction and available coins."],
        ["RBF", "Prepare a higher-fee replacement for an eligible outgoing transaction.", "review"],
        ["Cancel transaction", "For a replaceable payment to another party, redirect the funds to your own wallet by default."],
        ["Custom destination", "Type or scan a Bitcoin address to redirect the funds elsewhere. Review the destination carefully.", "scan"],
        ["Review", "Inspect the proposed cancellation and higher fee before signing.", "review"],
        ["CPFP", "Spend an available unconfirmed incoming output in a child transaction. Unknown parent fees count as zero in the estimate.", "review"],
        ["LND Speed up", "For a compatible node output use a fee rate and a fee budget.", "node-outputs"]
      ]
    }
  ]
});
