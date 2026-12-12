chapter({
  id: "spark-guide",
  title: "Spark",
  intro: "Choose an asset, receive or send a payment and follow deposits, refunds and recovery.",
  screens: [
    {
      id: "spark-server", title: "Spark connection",
      via: "Layer 2 Options → Spark, or Spark → Connection settings",
      images: ["spark-server"], views: ["SparkSettings", "SparkConnection", "LayerConnectButton"],
      note: "The Breez SDK connects directly to Spark services. The Bitcoin Electrum Tor switch does not route this traffic.",
      options: [
        ["API key", "Check whether a key is configured. The saved value stays masked."],
        ["Save API key", "Enter a Breez API key and authorize the change. Saving disconnects an active Spark session."],
        ["Remove saved key", "Confirm Remove and authorize deletion of the saved override."],
        ["Open Spark", "Switch from the current wallet network to Spark.", "spark"],
        ["Connect or Disconnect", "Start a session with a configured key or stop the active connection."],
        ["Identity public key", "Copy the connected wallet’s public identity when available."]
      ]
    },
    {
      id: "spark", title: "Spark balance & tokens",
      via: "Wallet home → Spark → Balance",
      images: ["test-spark-home", "spark-balance", "spark-balance-2"], views: ["SparkDashboard", "SparkAssetPicker"],
      options: [
        ["Asset", "Choose BTC or select a token by ticker, name and ID suffix. A token can show an issuer freeze warning."],
        ["Add token", "While connected, enter or scan a token identifier and select Add. An existing token is selected without duplicating it.", "scan"],
        ["Pull to refresh", "Retry a refresh when only some account data loaded."],
        ["Bitcoin transfers", "Fund Spark from the Bitcoin wallet or withdraw to Bitcoin.", "spark-transfer"],
        ["Bitcoin deposits", "Check pending claims, refunds and deposit addresses.", "spark-deposits"],
        ["Unilateral exit", "Manage a separate Spark recovery file and plan.", "spark-exit"],
        ["Transactions", "Open a payment or filter the account history.", "history"],
        ["Receive or Send", "Request the selected asset or prepare a payment.", "spark-receive"]
      ]
    },
    {
      id: "spark-receive", title: "Request a Spark payment",
      via: "Spark → Receive",
      images: ["spark-receive", "spark-receive-2"], views: ["SparkReceiveView", "SparkAssetPicker"],
      options: [
        ["Asset", "Choose BTC or a token. Changing asset clears the previous request."],
        ["Type", "For BTC, choose Spark address, Spark invoice, Lightning invoice or Bitcoin address. Tokens support Spark address and Spark invoice."],
        ["Amount", "Use the layer unit for BTC or the selected token’s precision. An amount or label on a token address switches the request to an invoice."],
        ["Label and Embed", "Control whether a label appears in the QR or invoice."],
        ["Generate", "Connect to create the request. A Bitcoin deposit may incur a separate claim fee.", "spark-deposits"],
        ["QR, Copy, Share or NFC", "Present a valid request with any applicable fee and expiry. Privacy mode suppresses the code.", "qr"],
        ["New request", "Start again after payment, expiry or a change of plans. A still-valid Lightning invoice can reappear when reopening Receive."],
        ["Send", "Switch to the payment form.", "spark-send"]
      ]
    },
    {
      id: "spark-send", title: "Send with Spark",
      via: "Spark → Send",
      images: ["spark-send", "spark-send-2"], views: ["SparkSendView"],
      options: [
        ["Asset", "Choose BTC or a supported token."],
        ["Address or invoice", "Paste, scan or read a Spark destination. BTC also supports a Bitcoin address, BOLT11 invoice, LNURL-pay or Lightning address.", "scan"],
        ["Amount or Max", "Enter the amount for this asset or use Max for one destination."],
        ["Add recipient or Remove", "Use Spark addresses or Spark invoices for a batch of up to 250 recipients. Max and pending batch recovery restrict this control."],
        ["Label", "Add a local note for the payment."],
        ["Bitcoin withdrawal speed", "For one BTC recipient, choose Slow, Medium or Fast."],
        ["Review", "Connect to request the payment method and fee quote.", "spark-pay"]
      ]
    },
    {
      id: "spark-pay", title: "Spark review & batch status",
      via: "Spark → Send → Review",
      views: ["SparkSendView"],
      options: [
        ["Review payment", "Check the method, memo, token ID, every recipient and amount, available speed quotes, total, fee, expiry and label."],
        ["Edit", "Return to the form to correct a payment.", "spark-send"],
        ["Send", "Confirm the payment and complete authorization. The current network session must still be online.", "challenge"],
        ["Payment sent, Pending or Failed", "Inspect each result separately and copy its identifier. Done returns to the wallet.", "spark"],
        ["Payment interrupted", "Check how many receipts were saved and reconcile activity before retrying.", "history"],
        ["Reset send flow", "Confirm to clear local batch progress. This cannot reverse payments already sent."]
      ]
    },
    {
      id: "spark-transfer", title: "Fund Spark from Bitcoin",
      via: "Spark → Bitcoin transfers → Bitcoin → Spark",
      images: ["test-spark-funding", "spark-transfer", "spark-transfer-2"],
      views: ["SparkTransferView", "TransferDirectionPicker", "TransferBitcoinConnection", "TransferCoinControl"],
      options: [
        ["Direction", "Choose Bitcoin to Spark or switch to a withdrawal.", "spark-withdraw"],
        ["Electrum Servers", "Select the Bitcoin connection used for funding.", "servers"],
        ["Sync Bitcoin or Refresh", "Load the spendable Bitcoin outputs independently of the Spark connection."],
        ["Max or amount", "Use the available balance or enter an amount in the selected layer unit."],
        ["Custom destination", "Request a fresh Spark deposit address or enter, scan or read another Bitcoin address. A custom destination can belong to another wallet."],
        ["Fee rate and Coin control", "Choose a rate and funding outputs using the Bitcoin wallet’s policy.", "coins"],
        ["Label and Review", "Inspect the destination, deposit, Bitcoin fee, any high-fee warning and selected inputs. The claim fee is separate."],
        ["Edit or Confirm transfer", "Return to the form or authorize the funding transaction. After submission, wait for the Bitcoin confirmations.", "spark-deposits"],
        ["Signed deposit", "If submission was interrupted, check the saved transaction before taking further action.", "spark-retry"]
      ]
    },
    {
      id: "spark-retry", title: "Retry a signed deposit",
      via: "Bitcoin transfers → Signed deposit",
      images: ["spark-retry-2", "spark-retry"], views: ["SparkTransferView"],
      options: [
        ["Signed deposit", "Copy the transaction ID and destination. Verify the amount and fee."],
        ["Sync Bitcoin", "Check the transaction against the selected Bitcoin server.", "servers"],
        ["Retry broadcast", "Reconnect and authorize rebroadcast of the same signed transaction."],
        ["Discard local retry", "Choose Keep or Discard. Check both Bitcoin and Spark first because discarding cannot cancel a transaction."]
      ]
    },
    {
      id: "spark-withdraw", title: "Withdraw Spark to Bitcoin",
      via: "Spark → Bitcoin transfers → Spark → Bitcoin",
      images: ["spark-withdraw", "spark-withdraw-2"], views: ["LayerWithdrawalView", "TransferDirectionPicker"],
      options: [
        ["Available, Max or amount", "Check the available balance and enter an amount or select Max."],
        ["Custom destination", "Use an unused local Bitcoin address or enter, scan or read a different address.", "scan"],
        ["Confirmation speed", "Choose Slow, Medium or Fast."],
        ["Label and Review", "Check both sides of the transfer, destination, amount received, fee and expiry. Expand the speed comparison to see other quotes."],
        ["Edit or Confirm transfer", "Change the request or authorize it. A changed network session invalidates this review."],
        ["Submitted", "Copy the identifier and select Done. Connect the Bitcoin wallet to check settlement.", "balance"]
      ]
    },
    {
      id: "spark-deposits", title: "Bitcoin deposits",
      via: "Spark → Bitcoin deposits",
      images: ["test-spark-deposit", "spark-deposits"], views: ["SparkDepositsView"],
      options: [
        ["Connect", "Refresh deposits with the configured provider.", "spark-server"],
        ["Pending deposits", "Open a row by amount, status and ID. An empty list says No pending deposits.", "spark-claim"],
        ["Addresses", "Copy a deposit address and set or clear its local label."]
      ]
    },
    {
      id: "spark-claim", title: "Claim or refund a deposit",
      via: "Bitcoin deposits → Select a deposit",
      images: ["spark-claim"], views: ["SparkDepositView"],
      note: "Eligibility changes with the deposit state. A changed deposit or network clears the previous review.",
      options: [
        ["Deposit summary", "Check status, amount, ID, fee limits and any refund transaction."],
        ["Get claim quote", "Request the available Early claim and Standard claim terms."],
        ["Review claim", "Compare required confirmations, credited amount, estimated or maximum fee and the current automatic fee limit."],
        ["Claim", "Confirm the amount and maximum fee or Cancel. After enough confirmations the higher of the saved and automatic limits applies to retries."],
        ["Claim status", "Check whether the claim completed, is settling, was deferred for automatic retry, requires confirmations or was declined."],
        ["Refund", "When eligible, paste or scan a Bitcoin address and enter a fee rate. Confirm the destination and rate or Cancel. The result shows a refund ID."]
      ]
    },
    {
      id: "spark-exit", title: "Spark unilateral exit",
      via: "Spark → Unilateral exit",
      images: ["test-spark-recovery", "spark-exit"], views: ["SparkRecoveryView"],
      note: "The recovery screen warns about miner fees, timelocks and the need for up-to-date exit data. It offers normal withdrawals separately.",
      options: [
        ["Export exit state", "Authorize and save the private spark-exit-state.hex file while connected.", "files"],
        ["Import exit state", "Authorize file selection and check the number of imported and skipped leaves."],
        ["Prepare exit", "Open the Bitcoin destination and funding editor.", "spark-prepare"],
        ["Recovery plan", "Inspect a saved plan, its transactions and current status.", "spark-plan"],
        ["Rebuild exit", "Replace an incomplete plan when the on-chain state has changed.", "spark-prepare"],
        ["Discard local plan", "Keep a backup first. Cancel or confirm Discard and authorize. Broadcast transactions remain on-chain."]
      ]
    },
    {
      id: "spark-prepare", title: "Prepare a Spark exit",
      via: "Unilateral exit → Prepare exit or Rebuild exit",
      views: ["SparkExitEditor"],
      options: [
        ["Bitcoin destination", "Enter or scan a Bitcoin address and specify the fee rate."],
        ["Recoverable only", "Restrict the proposed exit when no individual leaves are selected."],
        ["Bitcoin funding", "Choose confirmed native SegWit outputs from this wallet. Sync Bitcoin first to refresh the list.", "coins"],
        ["Get quote", "Check recoverable value, amount received, cooperative, refund, sweep, CPFP, fan-out and total fees."],
        ["Funding needed", "Check any required input count and pick funding UTXOs. The screen also reports skipped amounts and unknown or confirmed steps."],
        ["Leaves", "Choose individual cooperative or unilateral leaves and request a new quote, or leave all unchecked to use the whole quote."],
        ["Build and sign", "A funded, economic quote is required. Check the destination and total fee, then Cancel or Sign.", "spark-plan"]
      ]
    },
    {
      id: "spark-plan", title: "Spark recovery plan",
      via: "Spark → Unilateral exit → Recovery plan",
      images: ["spark-plan-2", "spark-plan-3", "spark-plan"], views: ["SparkRecoveryView"],
      options: [
        ["Check exit", "Refresh the status, recovered value, fees, omitted leaves and rebuilding or completion notice."],
        ["Export signed transactions", "Authorize export of the private spark-recovery.json plan.", "files"],
        ["Transaction status", "Inspect the ID, block height and any timelock for each step."],
        ["Raw transaction", "Expand to inspect the signed transaction and paired CPFP child when present. The screen explains which pairs require package relay."],
        ["Broadcast", "Available for a ready step in a valid plan. Choose a Bitcoin server first, then review the transaction ID and server and authorize broadcast.", "servers"],
        ["Recovery complete", "Verify the final transaction on-chain.", "explorer"]
      ]
    }
  ]
});
