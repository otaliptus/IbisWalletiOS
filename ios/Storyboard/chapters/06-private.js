chapter({
  id: "private",
  title: "Private payments",
  intro: "Choose how to receive silent payments and review each side of a Payjoin.",
  screens: [
    {
      id: "silent", title: "Silent Payments",
      via: "Bitcoin → Receive → Silent Payments",
      images: ["test-silent-receive", "silent", "silent-2"], views: ["SilentPaymentsView"],
      tags: "BIP 352 reusable address",
      note: "A supported seed wallet can share the address offline. Discovering incoming payments requires separately approved scanning.",
      options: [
        ["Address", "Choose Default or a labeled address. A server limited to the default address disables labeled selections."],
        ["QR, Copy, Share or NFC", "Share the selected address or payment request. A private label name is omitted.", "qr"],
        ["Payment request", "Enter an optional amount in the current Bitcoin unit. Correct an invalid amount before sharing."],
        ["Add label", "Enter a label name to create another address. Keep a backup of your labels. The wallet supports up to ten."],
        ["Rename", "Edit a label and select Save, or Cancel the change."],
        ["Delete", "Confirm to stop scanning that label. A new label may reuse its address."],
        ["Scanning", "Approve a compatible server or inspect the current scan.", "silent-scan"],
        ["Server Settings", "Choose another endpoint if this server cannot discover silent payments.", "servers"]
      ]
    },
    {
      id: "silent-scan", title: "Approve a scan server",
      via: "Silent Payments → Scanning",
      images: ["silent-2"], views: ["SilentScanStatus", "SilentPaymentsView"],
      note: "Ibis explains that a permitted server receives the private scan key and public spend key each time it connects. The server can identify incoming payments. The private spend key stays on the device.",
      options: [
        ["Server Settings", "Connect to a compatible Electrum service over TLS or a Tor onion endpoint.", "servers"],
        ["Start block", "Choose how far back the first scan should look.", "silent-start"],
        ["Enable scanning", "Review the named endpoint in Share private scan key, then explicitly approve it. A changed wallet or endpoint requires a new review."],
        ["Status", "Check sync progress, Synced or Paused, the last scanned block, pending transactions and default-address-only warnings."],
        ["Retry", "Restart a failed scan on the approved connection."],
        ["Rescan", "Choose a new starting point for the active wallet.", "silent-start"],
        ["Disable scanning", "Stop sending the scan key. The approved server may retain it. Existing known outputs can still be checked."]
      ]
    },
    {
      id: "silent-start", title: "Silent Payments start block",
      via: "Wallet settings → Silent Payments start block, or Scanning → Rescan",
      images: ["test-silent-height", "silent-start"], views: ["SilentScanSettings", "SilentStartField"],
      options: [
        ["Default", "Use the displayed resume point calculated from the wallet’s saved state. No change is saved for this selection."],
        ["Chain tip", "When available, choose the current block. A new wallet with no earlier activity can start here."],
        ["Custom height", "Choose a block from 709,632 through the known tip. Offline, the form can save a valid starting height without contacting a server."],
        ["709,632", "Start at Taproot activation. A full historical scan can take considerable time."],
        ["Save", "Confirm the rescan. A new start can include a 100-block overlap. Saving the height does not approve any server.", "silent-scan"]
      ]
    },
    {
      id: "payjoin-settings", title: "Payjoin options",
      via: "Settings → Transactions → Enable Payjoin",
      images: ["test-payjoin-settings"], views: ["PayjoinOptions", "PayjoinRoutingToggle"],
      tags: "BIP 77 OHTTP",
      options: [
        ["Enable Payjoin", "Allow an eligible signing wallet to negotiate payments. Turning it off pauses open sessions. Reserved inputs stay unavailable until resolved."],
        ["Use Tor for Payjoin", "Choose the route for new sessions. Existing sessions keep the route they started with."],
        ["Directories and relays", "Enter one URL per line for Directories and OHTTP relays. Each list accepts 1 to 24 entries. Use distinct operators."],
        ["Restore defaults", "Load payjo.in and lets.payjo.in with the Ben Allen and Bob Space relays into the editor."],
        ["Save", "Validate the lists and persist the configuration."],
        ["Payjoin sessions", "Open the session list for a supported Bitcoin wallet.", "payjoin"]
      ]
    },
    {
      id: "payjoin", title: "Receive with Payjoin",
      via: "Receive → Payjoin, or Settings → Transactions → Payjoin sessions",
      images: ["test-payjoin-receive", "payjoin"], views: ["PayjoinView", "PayjoinSessionCard"],
      note: "A connected, compatible signing wallet needs an available coin to contribute. Only one active session in each direction is allowed.",
      options: [
        ["Settings", "Enable the feature again if sessions have been paused.", "payjoin-settings"],
        ["Connect", "Open the provider settings when offline. Wait for sync to finish.", "servers"],
        ["Amount and Label", "Set an optional amount in the Bitcoin unit and add a local label."],
        ["Use Tor for Payjoin", "Choose the connection route before the request is created."],
        ["Create request", "Create a request valid for 30 minutes. Copy it, enlarge its QR or share it with the sender."],
        ["Payjoin receive", "Wait for the original transaction and review the contribution before signing.", "payjoin-session"]
      ]
    },
    {
      id: "payjoin-send", title: "Review Payjoin",
      via: "Bitcoin → Send → Payjoin request → Review",
      images: ["payjoin-send", "payjoin-send-2"], views: ["PayjoinSendReview", "PayjoinRoutingToggle"],
      note: "The receiver gets an original signed Bitcoin transaction and can broadcast it. The negotiated proposal has its own later review.",
      options: [
        ["Use Payjoin", "Choose whether to participate when optional. A required request prevents a standard fallback. A fixed amount must match exactly."],
        ["Recipient", "Check the destination, amount, original fee and label. The request must be the only recipient."],
        ["Use Tor for Payjoin", "Confirm how this negotiation should connect."],
        ["Original transaction", "Expand Inputs and check every change address. Observe any restriction on output substitution."],
        ["Start Payjoin → Sign and share", "Approve signing and sharing the original, then wait for the proposed transaction.", "payjoin-session"]
      ]
    },
    {
      id: "payjoin-session", title: "Session and proposal",
      via: "Balance → Payjoin send or Payjoin receive → Session",
      images: ["payjoin-wait"], views: ["PayjoinSessionCard"],
      note: "An interrupted broadcast may already have succeeded. Check the transaction history before retrying or choosing a fallback.",
      options: [
        ["Session status", "Follow posting, waiting, checking, reviewing and monitoring. Check amount, label, expiry, original address, route and reserved inputs."],
        ["Retry", "Resume a failed exchange while Payjoin is enabled and online."],
        ["Transaction outputs", "Inspect your input, amount received, your share of fees, total fee, original fee when present and both parties’ outputs."],
        ["Sign contribution", "As receiver, confirm the input and fee. The sender can broadcast after adding a signature."],
        ["Sign and broadcast Payjoin", "As sender, confirm the negotiated proposal and authorize the payment."],
        ["Broadcast original transaction", "For eligible optional sessions only, verify the original ID and confirm the fallback."],
        ["Retry exact broadcast", "If the result is unknown, resubmit only the previously approved transaction."],
        ["Cancel session", "Confirm to release reserved inputs. Already shared signatures can still be used by the other party."],
        ["Dismiss", "Close a finished card after checking its ID or status, including complete, fallback, cancelled, expired, failed or conflicting inputs."]
      ]
    }
  ]
});
