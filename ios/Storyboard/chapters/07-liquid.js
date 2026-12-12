chapter({
  id: "liquid-guide",
  title: "Liquid & swaps",
  intro: "Enable additional networks, manage confidential assets and follow a swap from quote to payout.",
  screens: [
    {
      id: "layers", title: "Layer 2 Options",
      via: "Options → Layer 2 Options",
      images: ["layers", "networks", "networks-2", "networks-3"],
      views: ["LayerOptions", "NetworkTabs"],
      note: "Turning a network off hides it. It does not withdraw funds or delete recovery data.",
      options: [
        ["Unlock wallet", "Unlock a protected wallet before changing its networks.", "wallet-locked"],
        ["Liquid", "Enable the Liquid account for a BIP39 wallet. Disable asks for confirmation.", "liquid-settings"],
        ["Spark", "Enable the Spark account for a BIP39 wallet. Configure its provider and deposit handling.", "spark-server"],
        ["Ark", "Enable the Ark account for a BIP39 wallet. Review its server and backup settings.", "ark-server"],
        ["Networks for all wallets", "Allow or hide Liquid, Spark, Ark and Lightning individually across wallets. A disabled provider also disables its wallet switch.", "disabled"],
        ["API connection", "Choose Disabled, Direct or Tor for SideSwap requests. Bitcoin and Liquid use their own connection settings.", "swap"],
        ["Import Liquid watch-only", "Import a confidential descriptor separately from a seed wallet.", "import-liquid"],
        ["Network tabs", "Return home and tap a network. Scroll sideways to find another tab on compact screens.", "home"]
      ]
    },
    {
      id: "liquid-settings", title: "Liquid wallet settings",
      via: "Layer 2 Options → Liquid",
      images: ["networks", "networks-2"], views: ["LayerOptions"],
      note: "The confidential descriptor includes a blinding key. The guide omits the revealed value.",
      options: [
        ["Gap limit", "Enter a gap from 1 to 5,000. Save updates this wallet’s Liquid discovery window."],
        ["Show descriptor", "Authorize the request before revealing a copyable descriptor and QR.", "challenge"],
        ["Hide", "Close the descriptor and QR."],
        ["Open Liquid", "Switch to the Liquid tab.", "liquid"],
        ["Server Settings", "Choose the Liquid Electrum connection separately.", "servers"]
      ]
    },
    {
      id: "liquid", title: "Liquid balance & assets",
      via: "Wallet home → Liquid → Balance",
      images: ["test-liquid-home", "liquid-balance", "liquid-balance-2"],
      views: ["BalanceView", "LiquidAssetPicker", "LiquidPrecisionNote"],
      options: [
        ["Asset", "Choose L-BTC, USDt or another asset held by the wallet. The balance and activity use the selection."],
        ["Asset ID", "Copy the full identifier for a token. Unknown assets show a warning because Ibis assumes eight decimal places."],
        ["Available for fees", "Check the separate L-BTC balance when a token is selected."],
        ["Addresses", "Browse receiving, change or used addresses for this account.", "liquid-addresses"],
        ["UTXOs", "Inspect or select unspent outputs for the transaction.", "coins"],
        ["Swap", "Start a Liquid to Bitcoin swap or revisit an existing order.", "swap"],
        ["Transactions", "Filter the history and open a payment for details.", "history"],
        ["Receive", "Build an asset-specific request.", "liquid-receive"],
        ["Send", "Choose one or more recipients or load a PSET.", "liquid-send"]
      ]
    },
    {
      id: "liquid-receive", title: "Receive a Liquid asset",
      via: "Liquid → Receive",
      images: ["test-liquid-request", "liquid-receive", "liquid-receive-2"],
      views: ["ReceiveView", "ReceiveLabelField", "LiquidAssetPicker"],
      options: [
        ["Previous or New address", "Move through address indices. The previous arrow stops at zero."],
        ["Asset", "Pick the asset to request. Changing it clears the old amount."],
        ["Payment request", "Enter the amount and optional message. An invalid amount hides the shareable code until corrected."],
        ["Label and Save", "Store a label locally. Embed in QR adds the label to the request only when enabled."],
        ["QR, Copy, Share or NFC", "Transfer the address or request to the payer.", "qr"],
        ["Addresses", "Browse this account’s keychains.", "liquid-addresses"]
      ]
    },
    {
      id: "liquid-addresses", title: "Liquid addresses",
      via: "Liquid → Balance or Receive → Addresses",
      images: ["liquid-addresses", "test-liquid-change"], views: ["LiquidAddresses", "AddressRows"],
      options: [
        ["Receive, Change or Used", "Switch address lists. Each starts with the first 20 addresses."],
        ["Search", "Find an address by label, address text or exact #index across the full list, including later pages."],
        ["Show more", "Reveal 20 more unused receive or change addresses."],
        ["Show all", "In Used, reveal every remaining receive and change address with activity. Funded rows appear first."],
        ["Receive", "Open the selected receiving address. Change and Used rows omit this action.", "liquid-receive"],
        ["Details", "View the QR and edit the address label. Used rows include transaction count and selected asset balance."],
        ["Copy or explorer", "Copy the address or view it with the configured Liquid explorer.", "explorer"]
      ]
    },
    {
      id: "liquid-send", title: "Send a Liquid asset",
      via: "Liquid → Send",
      images: ["liquid-send", "liquid-send-2", "liquid-send-3"], views: ["LiquidSendView", "RecipientHeader"],
      options: [
        ["Asset", "Pick each recipient’s asset. Changing it clears that amount and Max."],
        ["Liquid address", "Paste a mainnet address or request, scan it or read a supported tag.", "scan"],
        ["Amount or Max", "Enter an amount in the selected asset. Max applies to a single recipient."],
        ["Add recipient or remove", "Add up to 250 recipients. Remove a row when there is more than one."],
        ["Label and fee rate", "Enter a local note and a fee rate from 0.1 to 25 sat/vB. Fees use L-BTC."],
        ["Coin control", "Select outputs or use automatic selection when allowed.", "coins"],
        ["Review", "Build the transaction and inspect it before signing.", "liquid-review"],
        ["PSET", "Scan, import a file or paste Base64 and choose Review PSET.", "liquid-review"],
        ["Resume signing or Discard draft", "Reopen a pending PSET or remove that draft from the wallet."]
      ]
    },
    {
      id: "liquid-review", title: "Review & sign a PSET",
      via: "Liquid → Send → Review or Review PSET",
      images: ["liquid-review", "liquid-review-2"], views: ["LiquidReviewView"],
      note: "An unconfidential recipient triggers a warning that the amount and asset may be public.",
      options: [
        ["Status, fee and inputs", "Check whether signatures are still needed and inspect the funding details."],
        ["Recipient", "Check every destination, amount and asset ID. A transaction returning entirely to the wallet says so."],
        ["Base64, Export or QR", "Copy the PSET, save transaction.pset or show an animated bytes QR.", "animated"],
        ["Sign Transaction", "Authorize local signing when a recovery key is available.", "challenge"],
        ["Import signed PSET", "Scan a response, import a file or paste Base64 and select Combine."],
        ["Export signed transaction", "Save the finalized raw transaction as liquid.txn.", "files"],
        ["Connect or Broadcast", "Connect to Liquid if offline. Confirm Broadcast and authorize sending the reviewed transaction.", "servers"],
        ["Payment sent", "Copy the transaction ID. Done returns to the wallet.", "liquid"]
      ]
    },
    {
      id: "swap", title: "SideSwap quote",
      via: "Bitcoin or Liquid → Balance → Swap",
      images: ["test-swap-offline", "swap"], views: ["SwapView", "SideSwapSettings", "SwapBreakdown", "LayerConnectButton"],
      note: "SideSwap receives the payout address when you request a deposit. Funding requires another review.",
      options: [
        ["Direction", "Open from Bitcoin to receive L-BTC, or from Liquid to receive Bitcoin."],
        ["API connection", "Enable Direct or Tor and connect the funding network. Changing the route clears stale terms."],
        ["Get rates and limits", "Fetch the minimum, service fee and available hot wallet balance when supplied. Update rates refreshes the quote."],
        ["You send", "Select Max or enter an amount and funding fee rate. Check the estimated credit, fees and confirmation time."],
        ["Coin control", "Select funding outputs. A required selection blocks Review until at least one is selected.", "coins"],
        ["You receive", "Use the destination wallet or choose Use a different address. Enter or scan a payout address if automatic routing is unavailable."],
        ["Label", "Add a local note for the funding transaction."],
        ["Review", "Confirm the deposit-address request, or Cancel before disclosing the payout address.", "swap-review"],
        ["Swap history", "Open existing orders for this wallet.", "swap-history"]
      ]
    },
    {
      id: "swap-review", title: "Fund a swap",
      via: "Swap → Review → Request a deposit address → Review",
      images: ["swap-review", "swap-review-2"], views: ["SwapReviewPanel", "SwapBreakdown"],
      note: "The payout is an estimate. SideSwap controls the deposit until it pays the destination.",
      options: [
        ["Deposit and inputs", "Check the deposit address, funding fee, total and selected inputs."],
        ["Payout", "Check the expected credit, service fee, payout network fee, destination and label."],
        ["External signer", "Use the QR or Export to transfer the Bitcoin PSBT or Liquid PSET. Bitcoin exports can include previous transactions.", "animated"],
        ["Import signed transaction", "Load the signer’s response and return to the review."],
        ["Back", "Return to the editable quote.", "swap"],
        ["Sign and broadcast or Broadcast", "Review Fund this swap, then Cancel or confirm funding and complete authorization.", "challenge"],
        ["Funding submitted", "Copy the transaction ID, select Done or follow the order through Swap history.", "swap-history"]
      ]
    },
    {
      id: "swap-history", title: "Swap history & retry",
      via: "Swap → Swap history",
      images: ["swap-history"], views: ["SwapHistoryCard"],
      options: [
        ["Order details", "Copy the order ID, deposit address, payout address and available funding transaction ID."],
        ["Check status", "Refresh confirmations, required depth and payout. Retry after a connection error."],
        ["Order state", "Distinguish awaiting funding, uncertain funding, awaiting confirmation, processing, insufficient amount, completed and dismissed orders."],
        ["Review or Review retry", "Return to the funding review only when the order offers that action.", "swap-review"],
        ["Dismiss order", "Choose Keep or Dismiss. Dismissal hides funding controls and cannot cancel a sent payment."],
        ["New swap", "Return to the quote form.", "swap"]
      ]
    }
  ]
});
