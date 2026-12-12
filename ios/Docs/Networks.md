# Networks and services

[Wallet guide](Wallet-guide.md) · [Recovery checklist](Android-migration.md) · [Connection tests](../PHONE-TEST.md#bitcoin-server-checks-without-funds) · [Test evidence](../PARITY.md#network)

The selected wallet determines which tabs are available. For a BIP39 wallet, open **Layer 2 Options** to enable Liquid, Spark or Ark. **Networks for all wallets** controls visibility across the app. Hiding a network keeps its wallet settings and stored state. A remote Lightning node is a separate wallet.

[Servers](#bitcoin-and-liquid-servers) · [Payjoin](#payjoin) · [Silent payments](#silent-payments) · [Lightning nodes](#lightning-nodes) · [Ark](#ark) · [Spark](#spark) · [Liquid](#liquid-and-sideswap) · [Troubleshooting](#when-a-connection-fails)

<p>
  <img src="../Storyboard/images/test-node-home.png" width="29%" alt="Remote Lightning account and channel controls">
  <img src="../Storyboard/images/test-ark-home.png" width="29%" alt="Ark balance and recovery controls">
  <img src="../Storyboard/images/test-spark-home.png" width="29%" alt="Spark balance and Bitcoin deposit controls">
</p>

These are three separate accounts that can receive Lightning payments. Check the selected tab before creating an invoice. For example, the **Bitcoin** tab on a remote node shows the node’s on-chain wallet when the node supports that feature.

## Bitcoin and Liquid servers

1. Open **Server Settings** and select **Bitcoin** or **Liquid**. Use the pencil to inspect a saved endpoint.
2. **Test connection** contacts only that endpoint, with its selected Tor and TLS settings. A new certificate stops the test at review. With an approved certificate the test asks for the server version and chain tip. It never requests wallet history.
3. Tap the server row to connect and synchronize the selected wallet. For a new or changed certificate, compare the SHA-256 fingerprint with an independently obtained value from the operator. Cancel on a mismatch.
4. Check **Connected** and inspect the correct network before using a displayed balance. A previously cached balance may still be visible offline.

**Server Settings** keeps fee estimates, prices, and explorers optional. Choose a price provider and a supported currency to display approximate BTC values. Historical prices use a bulk download. Dates before the provider’s coverage use its earliest quote. Enabling automatic server switching may expose the wallet’s script history to additional saved servers. An attempt that requires Tor or TLS cannot fall back to a server without that protection.

The wallet and server tests share a Tor process. Closing a test leaves active wallet connections intact. The last disconnect disables Tor networking. Review each service separately. For example, an onion Esplora endpoint for Ark does not put the Ark service provider connection through Tor.

### What a service can see

| Action | Data involved | Control |
| --- | --- | --- |
| Test an Electrum server | The server sees a connection and potentially a version and chain-tip request. | Use the editor to test one endpoint without starting sync. |
| Sync a wallet | The server can associate requests for wallet scripts with the same connection. | Choose a server you trust. Check **Switch servers automatically** before enabling failover. |
| Open an explorer | The explorer receives the address or transaction identifier in the URL. | Inspect the URL in the confirmation dialog. **Copy link** and **Cancel** leave the page unopened. |
| Enable silent payment scanning | The chosen scanner receives the scan key and public spend key. | Read [the scanner disclosure](#silent-payments) before approving an endpoint. |
| Share a payment request | An embedded label is visible to the party receiving it. | Leave **Embed in QR** or **Embed in invoice** off for a local note. |

Tor changes how the app reaches a service. The service still sees the information needed to answer a request, such as a transaction ID in an explorer link.

## Payjoin

Payjoin lets a receiver contribute an input to a Bitcoin payment. Both participants review the transaction. Ibis implements the sender and receiver paths with the [BIP 77 adapter](../PayjoinKit/README.md).

Use a Bitcoin account that can sign locally with a seed, private key or private extended key. Unlock it, connect and turn on **Settings → Transactions → Enable Payjoin**. Set **Use Tor for Payjoin** before starting. An onion endpoint or the global Tor setting still requires Tor. Existing sessions keep their original route.

| Role | Actions | What you authorize |
| --- | --- | --- |
| Receiver | Choose **Receive → Payjoin → Create request**. Share the request, valid for 30 minutes. | You need an eligible coin to contribute. Review that input and the fee before choosing **Sign contribution**. |
| Sender | Open a Bitcoin request that advertises Payjoin. Review the recipient, amount and original fee. Select **Start Payjoin**. | **Sign and share** delivers a signed original transaction to the receiver, who can broadcast it. Review the negotiated proposal separately before approving it. |

**If interrupted**, reconnect and open **Settings → Transactions → Payjoin sessions**. Turning Payjoin off pauses polling. Reserved coins stay unavailable until their session is resolved. Cancelling cannot recall transaction data already shared.

**If negotiation fails**, check the original transaction and current broadcast state. Ibis disables the sender’s standard fallback when the request requires Payjoin. An optional request can offer a separate fallback confirmation.

The [local exchange test](../Tests/BitcoinWalletTests.swift) uses two Bitcoin wallets and a mailbox on the Mac. It exercises negotiation without contacting public directories. Live directory and relay interoperability is a separate check.

## Silent payments

For silent payments, choose **Receive → Silent Payments**. A seed wallet can generate an address and labels offline. Scanning sends the private scan key and public spend key to the approved Electrum server, which can identify incoming payments. Choose a trusted server supporting the [Frigate protocol](https://github.com/sparrowwallet/frigate#electrum-protocol). Restoring a wallet, changing the server certificate or switching between Tor and a direct route requires fresh approval. Use **Manage Wallets → Silent Payments start block** to choose an earlier start for an imported wallet. Select a height before your first payment. Ibis includes a 100-block overlap and keeps a requested rescan across interruptions. A scan of recent blocks can show payments while older history is still loading. Ibis fetches and checks the corresponding transactions before including previously reported outputs in the balance.

If a server rejects labels, Ibis continues scanning the default address and keeps the previous checkpoint for labeled addresses. Switch to a compatible server to catch up on labeled payments. Disabling scanning stops sending the scan key. The approved endpoint can still check confirmations and spends of known outputs. Disconnect to stop network checks.

The optional **Birthday height** is a Bitcoin block height. Zero and heights beyond the known Bitcoin tip are rejected. Clearing the field removes the override. An excessively late starting height can leave earlier payments outside the scan.

## Lightning nodes

Choose **Import Wallet → Lightning node** and select the connection type used by your existing account. Keep connection strings, credentials and pairing QR codes private.

| Account | What the setup screen expects |
| --- | --- |
| LND | The REST endpoint and a macaroon for the intended account. |
| Core Lightning | The CLN REST endpoint and a rune for the required operations. |
| Nostr Wallet Connect (NWC) | An authorized NWC URI. Ibis requires NIP-44 support and limits this connection to Lightning payments. |

For LND and Core Lightning, a blank certificate field uses system trust when TLS is enabled. The optional certificate field accepts PEM or base64 DER. Plain HTTP is restricted to loopback and onion services. Check the displayed account identity before using the connection.

The node’s permissions determine which balance, payment, channel and withdrawal controls work. For a first check, inspect the account identity and balance. A Lightning invoice made under **Ark** or **Spark** belongs to that service instead. It will appear in that service’s history.

## Ark

Choose **Open Ark → Connect**. The Ark balance represents virtual transaction outputs (VTXOs). Use **Receive → Lightning** here to request an invoice for the Ark account. Reconnect and verify the corresponding receipt under Ark. An invoice by itself does not establish settlement.

Under **Ark → Server settings**, choose an Esplora preset or enter a custom URL. Automatic fallback is enabled by default for the three public presets. Custom URLs default to a single server. A selected onion service always uses Tor through a loopback adapter and never tries a public alternative. The Ark service provider uses a separate direct connection. Fallback only selects an explorer when connecting, never when submitting a transaction.

**Auto-Board** is off by default. To enable it for one wallet, connect to Ark and review the fee warning in the Ark connection screen. While the app is in the foreground, a synced wallet can move confirmed deposits already in Bark’s on-chain balance to Ark. This does not select funds from the regular Bitcoin wallet. A spend PIN or biometric spending confirmation requires manual boarding. The approval is bound to the current provider and is cleared by an Ark database replacement.

Ark verifies receive addresses after connecting in each app session. **Recovery and backups → Rescan Mailbox** uses a temporary database and imports missing outputs into the active wallet. The recovery report preserves unresolved identifiers when you retry selected outputs. Check the report before spending.

Before rebuilding, restoring or planning an exit, read [Ark database recovery](Android-migration.md#ark-database-recovery).

## Spark

Use **Layer 2 Options** to supply a Breez API key. The app can also read a build-time `SPARK_API_KEY`. A value embedded in the app bundle is visible to anyone who can inspect the bundle. Keep private credentials out of source control.

In **Spark → Bitcoin deposits**, compare the early and standard claim offers. Each row has its own confirmation requirement, credit and fee. A deferred attempt may retry automatically. Once the deposit has enough confirmations, Spark can use the higher of the selected limit and its automatic fee limit. The review shows that automatic limit when the SDK provides it.

## Liquid and SideSwap

Liquid checks the network before scanning. When connected, it subscribes to the current receive address and coin scripts and periodically checks the wallet for other activity. A fresh Liquid address skips wallet outputs, labels and swap payouts. Navigating to a lower index retains coverage of previously displayed addresses.

Bitcoin and Liquid Send drafts stay in memory while switching tabs. Locking or switching wallets clears them. When a price is available, use the currency button on Bitcoin and L-BTC amount fields for fiat entry. Review the resulting Bitcoin amount. A price refresh alone will not change that amount. For unknown Liquid assets the app assumes eight decimals, matching Android. Verify the complete asset ID and the amount with the issuer before sending.

SideSwap exchanges BTC and L-BTC. Enable the connection explicitly in **Layer 2 Options**. Check the two networks, service and payout fees, deposit, receiving address and quote before funding. Use order history to investigate a pending swap before starting another one.

## Interrupted payments and transfers

**Tools → Decoder** inspects supported payment requests, transactions and addresses offline. Decoding a request does not verify its recipient. For a transfer between a Bitcoin wallet and its own Ark or Spark balance, open **Bitcoin transfers** on that layer. Check the destination, amount and network fee in the review. The app reserves inputs for signed deposits, swaps, Payjoin and exit plans while the corresponding operation is outstanding. After an interrupted submission, reconnect and check history before retrying. An outstanding signature may still be usable even after a local record is discarded.

Ark and Spark send multi-recipient payments in order. If Ark stops, **Retry remaining** opens the unfinished recipients for review. Check history first if the last payment's status is unknown. Spark saves the batch count before sending and records each receipt as it arrives. After interruption, check Spark history and choose **Reset send flow** before starting another batch. Resetting the form leaves completed payments in history.

## Notifications and background operation

Incoming payment alerts are optional local notifications. They hide amounts and wallet details and start after the first successful sync. The background setting requests time to finish one sync when the app leaves the foreground. iOS may suspend it, so reopen and reconnect to check for payments, expiring sessions and provider recovery deadlines.

**About → App updates** queries [the upstream release feed](https://github.com/aeonBTC/IbisWallet/releases) for iOS-tagged releases or releases containing an IPA. It skips drafts and prereleases. The [current implementation](../Core/Networking/AppRelease.swift) does not check the separate IbisWalletiOS repository or install updates. For this source build, check the repository and rebuild in Xcode.

## When a connection fails

| Symptom | Check first |
| --- | --- |
| Tor connects but a server times out | Test the individual endpoint. A running Tor client does not guarantee that the remote service is available. The [last provider checks](../PARITY.md#network) distinguish these outcomes. |
| The certificate changed | Stop and obtain the new fingerprint from the operator before considering approval. A backup deliberately omits previous approvals. |
| A network tab disappeared | Check both the current wallet type and **Networks for all wallets**. Unlock the wallet to edit its network choices. |
| An invoice was paid but Bitcoin still shows zero | Check which service created the invoice, then review that account’s history and reconnect. Do not send a second payment to diagnose the first. |
| Spark will not connect after a restore | Re-enter the API key locally and review the service status. The key is excluded from wallet backups. |
| Payjoin is missing from Receive | Check the selected Bitcoin account, local signing capability, Payjoin setting, connection and any open session. |
