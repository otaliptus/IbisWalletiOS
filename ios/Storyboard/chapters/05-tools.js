chapter({
  id: "tools",
  title: "Signing & tools",
  intro: "Read a transaction, exchange signatures or verify a message without making a payment.",
  screens: [
    {
      id: "tools", title: "Tools",
      via: "Options → Tools",
      images: ["tools"], views: ["ToolsView"],
      options: [
        ["Sign Transaction", "Review an external PSBT and return a signature.", "signer"],
        ["Broadcast Transaction", "Inspect a complete transaction before submission.", "broadcast"],
        ["Sign Message", "Prove control of a Bitcoin address.", "sign-message"],
        ["Verify Message", "Check an address, message and signature.", "verify-message"],
        ["Sweep Private Key", "Check the addresses belonging to a WIF key and move spendable outputs.", "sweep"],
        ["Decoder", "Inspect payment data or a transaction without signing.", "decoder"],
        ["Checksum Helper", "Find valid final words for a partially prepared seed.", "checksum"]
      ]
    },
    {
      id: "open-file", title: "Open a transaction file",
      via: "Files → Open a .psbt, .txn, .rawtx or .pset document in Ibis",
      images: ["open-file"], views: ["IncomingTransactionView"],
      note: "The wallet checks the file contents and displays the detected type, wallet, network and SHA-256 digest. Switching networks clears the current send draft.",
      options: [
        ["Sign Transaction", "Available for an incomplete PSBT with an eligible signing wallet.", "signer"],
        ["Broadcast Transaction", "Review a final Bitcoin PSBT or raw transaction.", "broadcast"],
        ["Decoder", "Inspect Bitcoin transaction data without submitting it.", "decoder"],
        ["Review PSET", "Switch to an available Liquid wallet and inspect its proposal.", "liquid-review"],
        ["Cancel", "Close the document preview without changing the network or draft."]
      ]
    },
    {
      id: "signer", title: "Sign Transaction",
      via: "Send → Sign PSBT, or Tools → Sign Transaction",
      images: ["signer", "test-offline-review", "test-signed"], views: ["TransactionInput", "ReviewView"],
      note: "The standalone signer never broadcasts. The coordinator receives the signed data for the next step.",
      options: [
        ["PSBT", "Paste the proposal, scan a code, read an eligible tag or use Import file.", "scan"],
        ["Done", "Close the keyboard to reach Review below the PSBT."],
        ["Review", "Check the outputs, change, fees, fee rate and how many inputs belong to this wallet. Investigate unknown inputs."],
        ["I have reviewed the decoded outputs", "Enable the signing action after verification. An unknown fee still prevents signing."],
        ["Sign Transaction", "Approve with the configured spending method. If previous transactions are missing, request a full export from the coordinator."],
        ["Scan signed PSBT, Import file or Paste Signed Transaction", "Combine matching signatures while the proposal remains incomplete. The signer exports the result without broadcasting.", "psbt"],
        ["Export PSBT", "Return the result with Files, QR, a supported NFC tag or Base64. A finished transaction can also expose the raw bytes.", "animated"]
      ]
    },
    {
      id: "broadcast", title: "Broadcast Transaction",
      via: "Tools → Broadcast Transaction",
      images: ["broadcast", "test-manual-review", "test-manual-confirm"], views: ["TransactionInput", "ReviewView"],
      options: [
        ["Paste raw transaction hex or complete signed PSBT", "Use the text field, QR, compatible NFC or Import file. An incomplete transaction cannot proceed."],
        ["Done", "Close the keyboard and keep the transaction text."],
        ["Review", "Check the decoded amounts, all destinations and inputs. Watch for unrelated inputs, destinations outside your wallet or an unknown fee."],
        ["I have reviewed the decoded outputs", "Acknowledge the review before Broadcast becomes available."],
        ["Connect", "Select a Bitcoin server if offline.", "servers"],
        ["Broadcast", "Confirm in the second dialog and authorize. Cancel sends nothing.", "confirm-broadcast"]
      ]
    },
    {
      id: "sign-message", title: "Sign Message",
      via: "Tools or an eligible wallet’s settings → Sign Message",
      images: ["sign-message", "sign-message-2"], views: ["MessageView"],
      note: "A signature can link an address to you. The wallet requires a compatible single-signature source with private keys.",
      options: [
        ["Wallet", "Select the signing wallet. Unlock it first if required.", "wallet-locked"],
        ["Index and Change", "Choose a receive or change entry and tap Use wallet address. A WIF wallet uses its own address."],
        ["Bitcoin address", "Check the derived address or enter or scan the intended address."],
        ["Message", "Enter the exact text to sign. Editing the address or text clears the previous result."],
        ["Sign Message → Sign", "Check the address and complete message again, then authorize. Cancel leaves it unsigned."],
        ["Signature", "Copy the proof, display its QR or use Share.", "verify-message"]
      ]
    },
    {
      id: "verify-message", title: "Verify Message",
      via: "Tools → Verify Message",
      images: ["verify-message"], views: ["MessageView"],
      options: [
        ["Bitcoin address", "Enter the claimed address or scan it."],
        ["Message", "Reproduce the exact signed text, including line breaks."],
        ["Signature", "Paste the proof or scan its QR."],
        ["Verify Message", "Read Valid signature and the detected variant, or Invalid signature. Supported formats include BIP 322 Simple, BIP 322 Full and legacy BIP 137."],
        ["Edit an input", "Changing an input invalidates the displayed verification result."]
      ]
    },
    {
      id: "sweep", title: "Sweep Private Key",
      via: "Tools → Sweep Private Key",
      images: ["sweep"], views: ["SweepView", "FeeSelector"],
      note: "The key stays in memory during the sweep. The selected server can see the addresses being checked.",
      options: [
        ["Private key (WIF)", "Type the key in the private field or scan a compatible code."],
        ["Destination", "Use My address when available, or enter or scan another Bitcoin address."],
        ["Fee rate", "Enter sat/vB or use an available estimate."],
        ["Connect or Check balance", "Connect to the selected Bitcoin server, then check supported address types for spendable outputs.", "servers"],
        ["Review", "Compare each source address, amount and fee with the destination. No UTXOs means there is nothing to sweep."],
        ["Sweep", "Confirm the reviewed transactions and authorize. Each accepted submission displays its transaction ID. A retry in the same review skips recorded submissions."],
        ["Back or Done", "Before submission, return to editing. After submission, refresh and return to Balance.", "balance"]
      ]
    },
    {
      id: "decoder", title: "Decoder",
      via: "Tools → Decoder, including when there is no wallet",
      images: ["decoder", "test-decoded"], views: ["TransactionInput", "PaymentDetails"],
      options: [
        ["Address, invoice, PSBT or transaction", "Paste the text, scan, read supported NFC data or import a file."],
        ["Done", "Close the keyboard without decoding the input."],
        ["Decode", "Recognize supported Bitcoin, Liquid, Lightning, Spark and Ark requests. Editing the input clears earlier results."],
        ["Payment request", "Inspect network, type, amount, label, message, destination and any asset ID, identity key, URL, Lightning alternative or Payjoin restrictions."],
        ["BOLT 11 invoice", "Inspect amount or No fixed amount, description, creation, expiry, payment hash, payee and optional description hash."],
        ["BOLT 12 offer", "Check Bitcoin support, amount and currency, issuer, issuer key, quantity limit and expiry."],
        ["Transaction", "View decoded inputs, outputs, fees and available export data. Decoder has no sign or broadcast action."]
      ]
    },
    {
      id: "checksum", title: "Checksum Helper",
      via: "Tools → Checksum Helper",
      images: ["checksum"], views: ["ChecksumView"],
      options: [
        ["First 11 or 23 words", "Enter the beginning of a 12 or 24 word phrase. The helper uses the local BIP39 list."],
        ["Calculate", "List 128 possible final words for 11 supplied words, or 8 for 23. Invalid input is rejected."],
        ["Dice rolls", "Enter at least five rolls with digits from 1 to 6."],
        ["Select", "Highlight a candidate using the rolls. Changing the first words clears the candidates and selection."]
      ]
    }
  ]
});
