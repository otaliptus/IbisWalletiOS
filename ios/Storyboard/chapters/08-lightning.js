chapter({
  id: "lightning",
  title: "Lightning nodes",
  intro: "Connect a remote wallet, work with invoices and manage channels, peers and the node’s Bitcoin funds.",
  screens: [
    {
      id: "node-setup", title: "Add or edit a Lightning node",
      via: "Manage Wallets → Lightning node, or Lightning node → Edit connection",
      images: ["node-setup", "node-setup-2", "node-cln", "node-cln-2", "node-nwc", "node-nwc-2"],
      views: ["NodeSettings", "NodeImportButton"],
      options: [
        ["Wallet name and Connection", "Name the wallet and choose LND, Core Lightning or Nostr Wallet Connect."],
        ["Connection URL", "Paste and select Import, or scan a supported connection string to fill the fields.", "scan"],
        ["LND", "Supply the host, port and macaroon for the REST connection."],
        ["Core Lightning", "Supply the REST host, port and rune."],
        ["NWC URI", "Provide a Nostr Wallet Connect URI. The service must support NIP-44. Only Lightning payments are available."],
        ["Use TLS", "Use system trust or supply a server certificate in PEM or Base64 DER. Plain HTTP is restricted to loopback and onion services."],
        ["Show credentials", "Reveal or mask the connection’s sensitive fields."],
        ["Use Tor", "Route requests through Tor. Onion addresses always require it."],
        ["Test connection", "Check the alias, identity and version. Changing connection fields clears the result. Restored nodes need approval first.", "node-restore"],
        ["Save", "Validate the settings and save them in the encrypted wallet.", "node"]
      ]
    },
    {
      id: "node", title: "Lightning balance",
      via: "Select a Lightning node → Lightning → Balance",
      images: ["test-node-home"], views: ["BalanceView", "ConnectNodeButton"],
      options: [
        ["Connect or Connection settings", "Connect the saved node or inspect the current configuration.", "node-server"],
        ["Channels and peers", "Manage LND or Core Lightning routing and peers.", "channels"],
        ["Transactions", "Search payments and invoices, or open a payment for details.", "history"],
        ["Receive", "Ask the connected service for a Lightning invoice.", "node-receive"],
        ["Send", "Pay an invoice, LNURL or Lightning address.", "node-send"],
        ["Bitcoin", "Open the node’s on-chain wallet when supported.", "node-bitcoin"]
      ]
    },
    {
      id: "node-server", title: "Node connection & status",
      via: "Lightning node → Connection settings",
      images: ["node-server"], views: ["NodeConnectionView", "ConnectNodeButton"],
      options: [
        ["Connection", "Check the endpoint, connection state and available identity, version, block height, sync warning or supported methods."],
        ["Approve and connect", "Review the connection restored from a backup before using it.", "node-restore"],
        ["Connect or Disconnect", "Start or end the node session. Disconnect can also stop a pending connection."],
        ["Channels and peers", "Inspect the node’s channels and peers when supported.", "channels"],
        ["Edit connection", "Authorize before modifying saved details.", "node-setup"],
        ["Block explorer", "Choose an explorer for on-chain references on LND or Core Lightning.", "explorer"],
        ["Market settings", "Configure optional price and fee services.", "market"]
      ]
    },
    {
      id: "node-restore", title: "Approve a restored node",
      via: "Restore backup → Select node → Connection settings",
      images: ["node-restore", "node-restore-2"], views: ["RestoredNodeReview"],
      note: "The restored connection waits for approval before sending credentials to its endpoint.",
      options: [
        ["LND or Core Lightning", "Check the host, port, TLS state and any saved certificate’s SHA-256 fingerprint."],
        ["Nostr Wallet Connect", "Verify the service public key and each relay host."],
        ["Tor", "Check whether the connection will use Tor."],
        ["Edit connection", "Correct the destination before approving it.", "node-setup"],
        ["Approve and connect", "Authorize the saved connection and connect the selected node.", "node-server"]
      ]
    },
    {
      id: "node-receive", title: "Create a Lightning invoice",
      via: "Lightning → Receive",
      images: ["node-receive"], views: ["NodeReceiveView"],
      options: [
        ["Connect", "Connect the remote node before requesting a new invoice.", "node-server"],
        ["Amount", "Use the layer unit or leave blank for the payer to choose."],
        ["Description", "Include an optional memo on the invoice."],
        ["Create invoice", "Request the invoice and open its QR and expiry timer.", "node-invoice"]
      ]
    },
    {
      id: "node-invoice", title: "Invoice status",
      via: "Receive → Create invoice",
      images: ["node-invoice", "node-invoice-2"], views: ["NodeReceiveView"],
      options: [
        ["QR, Copy, Share or NFC", "Present the invoice with its amount, memo and remaining lifetime.", "qr"],
        ["Hidden", "Unmask the wallet to show a valid unpaid invoice.", "privacy"],
        ["Payment received", "A settled incoming payment replaces the QR with a receipt indicator."],
        ["Invoice expired", "An expired invoice stops displaying a payable code."],
        ["New invoice", "Clear the previous memo and amount and start again.", "node-receive"]
      ]
    },
    {
      id: "node-send", title: "Send Lightning",
      via: "Lightning → Send",
      images: ["test-node-send"], views: ["NodeSendView", "RecipientAmountField"],
      options: [
        ["Invoice, LNURL or Lightning address", "Paste the request, scan it or read an NFC tag.", "scan"],
        ["Amount", "Enter the amount for an LNURL or Lightning address. A node requires a fixed BOLT11 invoice. Leave the field blank for that invoice or enter its exact amount."],
        ["BOLT12", "Core Lightning also accepts compatible offers and invoices. Other node types cannot pay them."],
        ["Comment", "Enter a comment when an LNURL or Lightning address accepts one."],
        ["Label", "Add a local note to identify the payment."],
        ["Maximum fee (%)", "Set a routing limit for LND or Core Lightning. NWC leaves fee control with the service."],
        ["Review", "Resolve the request with the connected node and open the final payment details.", "node-pay"]
      ]
    },
    {
      id: "node-pay", title: "Review & pay an invoice",
      via: "Send Lightning → Review",
      views: ["NodeSendView"],
      options: [
        ["Review payment", "Check the amount, origin, memo, label, expiry, recipient and fee limit or NWC fee warning."],
        ["Payment hash and Invoice", "Expand either field to copy its full value."],
        ["Edit", "Return to the draft.", "node-send"],
        ["Pay", "Choose Cancel or confirm the displayed amount and authorize. A disconnected or replaced node invalidates the review.", "challenge"],
        ["Payment sent", "Inspect the paid amount and fee. Expand Payment proof when the node returned a preimage."],
        ["Done", "Return to the Lightning wallet.", "node"]
      ]
    },
    {
      id: "channels", title: "Channels & peers",
      via: "LND or Core Lightning → Channels and peers",
      images: ["node-channels"], views: ["NodeManagement"],
      options: [
        ["Channels", "See status, private-channel indicator, capacity, local and remote balances and the channel ID."],
        ["Open channel", "Fund a channel with a new or listed peer.", "open-channel"],
        ["Manage channel", "Change routing fees or close a channel. Pending entries omit this action.", "channel-editor"],
        ["Peers", "Check public key, address, connection state, channel count and available traffic totals."],
        ["Connect peer", "Add a new peer or reconnect an existing one.", "connect-peer"],
        ["Disconnect peer", "Review the peer and disconnect it.", "disconnect-peer"],
        ["Refresh", "Fetch the selected list again. A permissions warning is distinct from an empty list."]
      ]
    },
    {
      id: "connect-peer", title: "Connect a peer",
      via: "Channels and peers → Peers → Connect peer",
      views: ["PeerEditor"],
      options: [
        ["Public key", "Enter the peer’s compressed public key or use the selected peer’s details."],
        ["Host and port", "Specify the peer endpoint."],
        ["Scan", "Read a public key or a key followed by @host:port.", "scan"],
        ["Connect peer", "Request the connection and reload the peers list.", "channels"]
      ]
    },
    {
      id: "disconnect-peer", title: "Disconnect a peer",
      via: "Channels and peers → Peers → Connected peer → Disconnect peer",
      views: ["DisconnectPeer"],
      options: [
        ["Peer", "Check the selected public key and address."],
        ["Force disconnect", "Core Lightning offers this additional switch."],
        ["Disconnect", "Confirm the action and authorize, or dismiss to leave the connection unchanged.", "channels"]
      ]
    },
    {
      id: "open-channel", title: "Open a channel",
      via: "Channels and peers → Open channel",
      views: ["PeerEditor"],
      note: "Any amount pushed to the peer belongs to that peer.",
      options: [
        ["Public key, Host and port", "Enter a peer, scan it or start with a selected peer.", "connect-peer"],
        ["Capacity (sats)", "Set the amount of the funding transaction."],
        ["Push to peer (sats)", "Set the peer’s initial share. The editor displays a warning when a value is entered."],
        ["Fee rate", "Choose the funding rate in sat/vB."],
        ["Closing address", "Optionally provide the future close destination."],
        ["Private channel", "Request a private channel."],
        ["Review", "Check peer, capacity, push amount and fee. Cancel or confirm Open channel and complete spending authorization.", "channels"]
      ]
    },
    {
      id: "channel-editor", title: "Manage a channel",
      via: "Channels and peers → Channels → Manage channel",
      views: ["ChannelEditor"],
      options: [
        ["Channel", "Verify channel and peer IDs and both sides of the balance."],
        ["Routing fees", "Enter the base fee in millisatoshis and proportional rate in parts per million. LND also exposes CLTV delta."],
        ["Update fees", "Confirm the new routing policy."],
        ["Closing address and fee rate", "For a cooperative close, optionally choose the destination and fee rate."],
        ["Force close", "Replace the cooperative options with a warning about delayed funds and higher fees."],
        ["Close channel", "Confirm the chosen closure or Cancel to keep the channel open.", "channels"]
      ]
    },
    {
      id: "node-bitcoin", title: "Node Bitcoin wallet",
      via: "LND or Core Lightning → Bitcoin",
      images: ["node-bitcoin-balance", "node-bitcoin-receive"], views: ["NodeReceiveView", "BalanceView"],
      options: [
        ["Balance and Transactions", "Check on-chain funds and the activity reported by the node.", "history"],
        ["Addresses or UTXOs", "Browse node-reported addresses, reservations and outputs.", "node-outputs"],
        ["Receive and New address", "Request a fresh Bitcoin address while connected and use the standard payment request controls.", "receive"],
        ["Send", "Ask the connected node to make a withdrawal.", "node-withdraw"]
      ]
    },
    {
      id: "node-outputs", title: "Node addresses & UTXOs",
      via: "Node Bitcoin → Addresses or UTXOs",
      images: ["node-addresses", "node-coins"], views: ["NodeOutputs", "NodeFeeBump"],
      options: [
        ["Search addresses", "Filter by address or label, copy the address and save or clear its label."],
        ["Search UTXOs", "Search outputs and compare spendable and reserved totals. Copy the outpoint or address."],
        ["Confirmed, Pending or Reserved", "Check each output’s status. Missing node details produce a separate notice."],
        ["Speed up", "For an unreserved pending LND output, enter a fee rate and optional fee budget in sats."],
        ["Confirm fee bump", "Review the rate and budget, then submit the request. Fee bump requested acknowledges the node response."]
      ]
    },
    {
      id: "node-withdraw", title: "Withdraw node Bitcoin",
      via: "Node Bitcoin → Send",
      images: ["node-bitcoin-send", "node-bitcoin-send-2"], views: ["NodeWithdrawalView"],
      note: "The node chooses the final inputs and fee. The final confirmation sends the transaction immediately.",
      options: [
        ["Recipient", "Enter or scan a Bitcoin address and amount. A fixed request must match the entered amount."],
        ["Max", "Use all spendable funds for one recipient. An LND maximum withdrawal needs a whole sat/vB rate or automatic fees."],
        ["Add recipient or Remove", "Create a batch of up to 250 recipients when Max is off."],
        ["Fee rate", "Leave blank for the node estimate or specify a rate meeting the node minimum."],
        ["Label", "Enter a local note."],
        ["Spend unconfirmed", "Allow the node to use unconfirmed funds."],
        ["Review and Edit", "Recheck recipients, amounts, automatic or manual fee and unconfirmed spending before continuing."],
        ["Send", "Confirm the withdrawal and authorize. Copy the transaction ID and select Done.", "node-bitcoin"]
      ]
    }
  ]
});
