chapter({
  id: "ark-guide",
  title: "Ark",
  intro: "Follow the Ark account from its first connection through deposits, VTXO refresh, recovery and emergency exits.",
  screens: [
    {
      id: "ark-server", title: "Ark connection & automation",
      via: "Layer 2 Options → Ark, or Ark → Connection settings",
      images: ["ark-server", "networks-3"], views: ["ArkConnection", "ArkSettings", "ArkAutoBoardToggle"],
      note: "The service provider connects directly even when Esplora uses Tor. Server settings apply to all Ark wallets.",
      options: [
        ["Ark server", "Edit the service provider address. Existing wallets check the provider public key."],
        ["Esplora", "Choose mempool.second.tech, mempool.space, rbitcoin.space, either available Tor mirror, or Custom and an Esplora URL."],
        ["Switch servers automatically", "On a direct connection, allow fallback to another built-in Esplora server. A changed active endpoint appears on this screen."],
        ["Reset to defaults or Save", "Restore the default fields or apply edited settings. Save pending changes before connecting."],
        ["Automatic refresh", "Confirm delegated refresh expenses up to 5,000 sats per refresh and 25,000 sats per UTC day across wallets. Spending protection still requires approval."],
        ["Auto-Board", "Confirm to move eligible confirmed deposits into Ark while connected. Provider and network fees apply. A verified connection and no spending protection are required."],
        ["Open Ark, Connect or Disconnect", "Switch networks, open a provider session or end it.", "ark"],
        ["Server details", "Check public key, block height, VTXO lifetime, minimum deposit and required confirmations."]
      ]
    },
    {
      id: "ark", title: "Ark balance",
      via: "Wallet home → Ark → Balance",
      images: ["test-ark-home", "ark-balance", "ark-balance-2"], views: ["ArkDashboard"],
      options: [
        ["Pull to refresh", "Reload a partially refreshed account. Check a deferred boarding notice before retrying."],
        ["VTXOs", "Inspect virtual transaction outputs and the next refresh block. Review expiring VTXOs jumps to the same list.", "ark-coins"],
        ["Bitcoin transfers", "Fund Ark or withdraw to Bitcoin.", "ark-transfer"],
        ["Recovery and backups", "Inspect the recovery report, rescan or manage snapshots. Check incomplete recovery before spending.", "ark-recovery"],
        ["Unilateral exit", "Inspect exiting funds or start an emergency plan.", "ark-exit"],
        ["Transactions", "Review the account’s payment history.", "history"],
        ["Receive", "Request an Ark, Lightning or Bitcoin payment.", "ark-receive"],
        ["Send", "Choose a destination or create an Ark batch.", "ark-send"]
      ]
    },
    {
      id: "ark-receive", title: "Receive with Ark",
      via: "Ark → Receive",
      images: ["ark-receive"], views: ["ArkReceiveView"],
      options: [
        ["Network", "Choose Ark, Lightning or Bitcoin. Connect to verify the receiving address before sharing it."],
        ["Generate or New address", "Request another verified Ark address or supported Bitcoin deposit address."],
        ["Amount, Label and Save", "Create a request in the selected layer unit. Save an address label locally or use Embed in QR to include it."],
        ["QR, Copy, Share or NFC", "Transfer the verified request. A hidden wallet or invalid amount suppresses the code.", "qr"],
        ["Addresses", "Browse verified Ark receiving addresses.", "ark-addresses"],
        ["Lightning", "Create a timed invoice and monitor payment.", "ark-invoice"],
        ["Bitcoin deposits", "A Bitcoin deposit needs boarding. Passphrase wallets instead offer Board Bitcoin directly from the Bitcoin wallet.", "ark-transfer"]
      ]
    },
    {
      id: "ark-addresses", title: "Ark addresses",
      via: "Ark → Receive → Ark → Addresses",
      images: ["ark-addresses"], views: ["ArkAddressList"],
      options: [
        ["Connect", "Verify this session’s addresses before browsing. A verified empty list says No addresses yet.", "ark-server"],
        ["Copy", "Copy one of the recorded receiving addresses."],
        ["Label", "Save, revise or clear the local label for an address."]
      ]
    },
    {
      id: "ark-invoice", title: "Ark Lightning invoice",
      via: "Ark → Receive → Lightning",
      views: ["ArkReceiveView"],
      options: [
        ["Create invoice", "Enter an amount and optional label. Choose Embed in invoice before creating it to share the memo."],
        ["Amount and Fee", "Check the invoice terms and remaining lifetime."],
        ["QR, Copy, Share or NFC", "Show the unexpired request while the wallet is visible.", "qr"],
        ["Cancel invoice", "Choose Keep or confirm cancellation while online."],
        ["Payment received or Invoice expired", "Choose New request after settlement or expiry.", "ark-receive"]
      ]
    },
    {
      id: "ark-send", title: "Send with Ark",
      via: "Ark → Send, or VTXOs → Offboard",
      images: ["ark-send", "ark-send-2"], views: ["ArkSendView"],
      options: [
        ["Address or invoice", "Enter, scan or read an Ark or Bitcoin address, Lightning address, invoice, BOLT12 offer or LNURL.", "scan"],
        ["Amount or Max", "Enter a compatible amount or use Max for a single payment."],
        ["Add recipient or Remove", "Create a batch of up to 250 Ark addresses. Each payment is sent separately and the batch stops at the first uncertain result."],
        ["Offboard", "From the VTXO list, enter a Bitcoin address to withdraw the selected outputs or all spendable outputs.", "ark-coins"],
        ["Label", "Add a local note."],
        ["Comment for LNURL or Lightning address", "Include an optional payment comment on a supported single payment."],
        ["Review", "Connect and obtain a quote for the entered recipients.", "ark-pay"]
      ]
    },
    {
      id: "ark-pay", title: "Ark payment review & retry",
      via: "Ark → Send or Offboard → Review",
      views: ["ArkSendView"],
      options: [
        ["Review payment", "Check each method, recipient, expiry, amount, fee, label and total."],
        ["Edit or Send", "Return to the form or confirm and authorize the displayed requests.", "challenge"],
        ["Progress and results", "Inspect completed payments and their identifiers individually."],
        ["Payment interrupted", "Check the affected destination, number completed and skipped recipients. Sync before retrying an unknown result.", "history"],
        ["Retry remaining", "For a batch, reopen the remaining entries. An uncertain payment triggers a further review or Cancel prompt."],
        ["Done", "Return to the wallet.", "ark"]
      ]
    },
    {
      id: "ark-transfer", title: "Board Bitcoin",
      via: "Ark → Bitcoin transfers → Bitcoin → Ark",
      images: ["test-ark-board", "ark-transfer", "ark-transfer-2"],
      views: ["ArkBoardView", "TransferDirectionPicker", "TransferBitcoinConnection", "TransferCoinControl"],
      options: [
        ["Direction", "Choose Bitcoin to Ark or withdraw spendable Ark funds.", "ark-withdraw"],
        ["Ark deposit balance", "Check total and confirmed deposits. Unboarded confirmed deposits can also be withdrawn directly.", "ark-deposit-withdraw"],
        ["From", "Use the Bitcoin wallet or select the Ark deposit balance when available."],
        ["Sync Bitcoin or Refresh", "Refresh the Bitcoin inputs for wallet funding. Electrum Servers opens the Bitcoin connection picker.", "servers"],
        ["Minimum deposit, Max or amount", "Check the current provider minimum before entering a value or selecting Max."],
        ["Fee rate, Coin control and Label", "For Bitcoin wallet funding, choose a rate and inputs and add an optional note.", "coins"],
        ["Review deposit", "Verify funding source, inputs, amount, Bitcoin and Ark fees, estimated credit and confirmations. Bark determines the deposit-balance network fee on submission."],
        ["Edit or Board Bitcoin", "Change the draft or authorize the deposit. Submitted shows the transaction identifier."],
        ["Pending deposits", "Check transaction IDs and VTXOs while waiting for Bitcoin confirmations.", "ark-board-retry"]
      ]
    },
    {
      id: "ark-board-retry", title: "Registered Ark deposit",
      via: "Bitcoin transfers → Registered deposit",
      images: ["ark-registered"], views: ["ArkBoardView"],
      options: [
        ["Registered deposit", "Check the amount, transaction ID and expiry block. Verify status before retrying."],
        ["Retry broadcast", "Review the registered deposit, then Cancel or confirm Broadcast."],
        ["Discard local retry", "Choose Keep or Discard. Check Bitcoin and Ark first. This cannot cancel a sent transaction."]
      ]
    },
    {
      id: "ark-withdraw", title: "Withdraw Ark to Bitcoin",
      via: "Bitcoin transfers → Ark → Bitcoin",
      images: ["ark-withdraw"], views: ["LayerWithdrawalView"],
      options: [
        ["Available, Max or amount", "Check spendable funds and enter the amount or choose Max."],
        ["Custom destination", "Use an unused local Bitcoin address or enter, scan or read a different address.", "scan"],
        ["Label and Review", "Inspect the funding account, destination, amount received, fee and label."],
        ["Edit or Confirm transfer", "Change the request or authorize it in the active session."],
        ["Submitted", "Copy the identifier, select Done and check the Bitcoin wallet for settlement.", "balance"]
      ]
    },
    {
      id: "ark-deposit-withdraw", title: "Withdraw an unboarded deposit",
      via: "Bitcoin transfers → Ark deposit balance → Withdraw to Bitcoin",
      views: ["ArkDepositWithdrawal"],
      options: [
        ["Confirmed", "Check how much of the deposit balance is confirmed."],
        ["Bitcoin address", "Enter, scan or read the destination.", "scan"],
        ["Amount and Fee rate", "Enter a value and rate in sat/vB. Bark selects the inputs and calculates the final network fee at submission."],
        ["Withdraw", "Check the address, amount and fee rate. Cancel or confirm the withdrawal. Submitted shows a copyable ID."]
      ]
    },
    {
      id: "ark-coins", title: "VTXOs & refresh rounds",
      via: "Ark → VTXOs",
      images: ["ark-coins"], views: ["ArkCoinsView"],
      options: [
        ["Output details", "Check the amount, ID, state, expiry block, exit depth and any unregistered warning."],
        ["Freeze or Unfreeze", "Change whether an eligible output can be selected to spend."],
        ["Select all, Expiring soon or Clear", "Select spendable outputs, use the refresh candidates or clear the selection. Individual rows also toggle selection."],
        ["Type", "Choose Immediate, Delegated or Scheduled. Scheduled needs a future refresh window and displays the block."],
        ["Review refresh", "Check the mode, VTXOs, block and fee. Edit or authorize Refresh. The result can include the submitted identifier."],
        ["Offboard all or Offboard selected", "Enter a Bitcoin destination to withdraw eligible VTXOs.", "ark-send"],
        ["Pending rounds", "Inspect each round’s ID, state and scheduled block. Cancel opens Keep or Cancel round with authorization."]
      ]
    },
    {
      id: "ark-recovery", title: "Ark recovery & backups",
      via: "Ark → Recovery and backups",
      images: ["ark-recovery", "ark-recovery-2"], views: ["ArkRecoveryView", "ArkRecoveryReportView", "ArkBackupLink"],
      options: [
        ["Ark database", "Manage the separate encrypted database and backup folder.", "ark-backup"],
        ["Recovery report", "Check completion, pending work, last scan, recovered, failed, unmatched, abandoned, missing, skipped and exited IDs. Expand a group for the individual entries."],
        ["Full Sync", "Pull down on the balance screen to retry a full sync if recovered mailbox funds did not appear.", "ark"],
        ["Rescan Mailbox", "Authorize a connected scan of the provider mailbox for missing funds."],
        ["Recover VTXOs", "Enter identifiers one per line or leave blank to retry pending recovery. Recover updates the report."],
        ["Export VTXOs", "Authorize export of ibis-ark-vtxos.json. The file contains unencrypted transaction data.", "files"],
        ["Import VTXOs", "Choose an existing file while online and check the imported count."]
      ]
    },
    {
      id: "ark-backup", title: "Ark database & snapshots",
      via: "Recovery and backups or Unilateral exit → Ark database",
      images: ["test-ark-database", "ark-backup"], views: ["ArkBackupView", "ArkBackupLink"],
      note: "Ark history and exit state use a separate backup. Restore it with the matching seed and passphrase.",
      options: [
        ["Export encrypted database", "Authorize export of a dated database ZIP.", "files"],
        ["Restore database", "Choose a snapshot and inspect it before switching.", "ark-restore"],
        ["Switch back to previous database", "Cancel or confirm Switch. Reconnect and verify the prior database before spending."],
        ["Choose folder or Change folder", "Use Files to select the location for encrypted database snapshots."],
        ["Automatic database backups", "Save changes while connected. A wallet-specific folder retains the latest and previous snapshots."],
        ["Back up now", "Save immediately. Check last backup, size and any folder or storage warning."],
        ["Forget folder", "Remove the wallet’s saved access to this backup location."],
        ["Rebuild session", "Confirm a backup and recreation of the off-chain session from the seed mailbox. On-chain history stays available. In-progress exits must settle first."]
      ]
    },
    {
      id: "ark-restore", title: "Restore the Ark database",
      via: "Ark database → Restore database → Choose a ZIP",
      views: ["ArkBackupView"],
      note: "A stale snapshot can omit transactions or exits. A matching fingerprint on a legacy unencrypted ZIP cannot establish its authenticity.",
      options: [
        ["Snapshot details", "Review creation date, block height, transaction count and available balance at backup."],
        ["Cancel", "Leave the active database unchanged.", "ark-backup"],
        ["Restore", "Confirm the switch. Ark disconnects and turns off automatic refresh and backups."],
        ["Reconnect", "Verify the restored state before spending. Switch back remains available when the prior database was retained.", "ark-server"]
      ]
    },
    {
      id: "ark-exit", title: "Start an Ark unilateral exit",
      via: "Ark → Unilateral exit",
      images: ["ark-exit", "ark-exit-2"], views: ["ArkExitView"],
      note: "Emergency exits require Bitcoin for fees, a fresh database backup and time for timelocks. A broadcast exit cannot be cancelled.",
      options: [
        ["Exiting and Fee rate", "Check the current amount exiting and enter a fee rate in sat/vB."],
        ["Ark database", "Choose a folder for a fresh backup before starting or advancing an exit.", "ark-backup"],
        ["Start exit", "Choose VTXOs individually or leave the selection empty for all spendable VTXOs."],
        ["Estimate exit fee", "Review the number of outputs and transactions, exit fee, claim fee, total and any insufficient funding warning."],
        ["Edit or Start exit", "Adjust the selection or review the fee and confirm the emergency exit."],
        ["Sign emergency exit plan", "Sign without broadcasting. Export plan saves ibis-ark-presigned-exit.json. A saved plan can become stale after wallet activity."],
        ["Failed Lightning payments", "Inspect the payment hash. Allow exit asks for confirmation before releasing the failed payment for exit."],
        ["Exits", "Check pending transactions and claimable outputs.", "ark-claim"]
      ]
    },
    {
      id: "ark-claim", title: "Advance exits & claim funds",
      via: "Unilateral exit → Exits or Claimable",
      images: ["ark-exit-ready"], views: ["ArkExitView"],
      options: [
        ["Exits and Transactions", "Check state, claim height, IDs and transaction packages."],
        ["Cancel exit", "Request cancellation for an eligible unfinished exit. A transaction already broadcast cannot be undone."],
        ["Advance exits", "Confirm the fee rate. Advancing may broadcast transactions and spend Bitcoin for fees."],
        ["Claimable", "Check the VTXO count and enter, scan or read the destination Bitcoin address.", "scan"],
        ["Review claim", "Verify the destination, net amount and fee. Edit or choose Sign and broadcast and confirm."],
        ["Signed claim", "Retry broadcast resubmits the same signed transaction. Check its status before Discard local retry."],
        ["Result", "Inspect the outcome and select Done to return to the exit controls."]
      ]
    }
  ]
});
