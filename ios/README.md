# Ibis Wallet for iOS

Native SwiftUI application and a testable Swift package. The Android app remains the reference for behavior, file formats, derivation paths, and terminology. This port is under development. Use only disposable test wallets until the remaining work and independent review are complete. The [verification record](PARITY.md) covers the Android comparisons, local test results and checks that still need hardware or service accounts.

## Try the packaged build

If you have the handoff archive, extract it first. On an Apple Silicon Mac with Xcode, start a fresh iPhone or iPad simulator running iOS 18 or later. Drag `Simulator/IbisWallet.app` from the archive onto the simulator and open Ibis Wallet. The simulator app is signed locally and works without a development team.

Choose a language and continue. Open **Options → Tools → Decoder** to explore the interface without creating a wallet. For a first wallet, use **Generate Wallet** with disposable data. Keep the adjacent `app` folder for the Android test vectors, navigation references and resource importer.

## Screen guide

Open [Storyboard/index.html](Storyboard/index.html) in a browser. The guide runs offline and includes the path to each screen, its options, the outcomes of each action and links to related screens. Use **/** to search, the arrow keys to step between screens and **Esc** to return. Tap an image to enlarge it.

To compare implementations, search the guide for an Android route like `Screen.SignTransaction` or `sign_transaction`, or a SwiftUI type like `WalletTabs`. Expand **Find in source** at the bottom of a screen for the corresponding names.

The [Android comparison table](PARITY.md#eight-android-flows-checked-on-ios) links directly to the updated screens and their tests. The guide distinguishes simulator tests, synthetic SwiftUI previews and diagrams of private or conditional steps. The donation QR contains the project’s real Bitcoin address. Never pay an address or QR code shown in the guide. See [Storyboard tools](Tools/Storyboard/README.md) to check coverage or regenerate the linked PDF.

## Build

Open `IbisWallet.xcodeproj` in Xcode 26.2 or newer. Select the IbisWallet scheme and an iOS 18 or newer simulator. The project includes a local Swift package. Allow the initial Swift Package Manager downloads to finish. Both dependency resolution files belong in source control.

For a physical iPhone, select your development team, use a bundle identifier available to that team and enable NFC Tag Reading in the provisioning profile. Simulator tests use local signing for access to Keychain.

See the [iPhone test checklist](PHONE-TEST.md) for an offline check, a small Lightning receipt and a watch-only Bitcoin round trip. A local development build signed with a profile that lacks NFC can omit the NFC entitlement and usage description and define `IBIS_NO_NFC` in the active Swift compilation conditions for IbisKit. The app then disables NFC actions and still supports QR, Files and paste. The standard project keeps NFC enabled.

[PrivacyInfo.xcprivacy](App/Resources/PrivacyInfo.xcprivacy) declares elapsed-time checks for PIN retries and file metadata access for app storage and folders selected in Files. When changing these uses, review [Apple’s required reason API list](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype) and check the built app’s privacy report before distribution.

Run from this directory on macOS with the Xcode command line tools selected.

```sh
swift test
xcodebuild -project IbisWallet.xcodeproj -scheme IbisWallet \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -parallel-testing-enabled NO test
```

To run the offline Payjoin cross-language tests as well, use `bash Tools/Verify.sh` on an Apple Silicon Mac with Rust stable installed. Set `IBIS_SIMULATOR` to an iOS Simulator name or UUID for the simulator suite and the unsigned device build, for example `IBIS_SIMULATOR="iPhone 17" bash Tools/Verify.sh`. Loopback tests require the ability to bind an ephemeral port on 127.0.0.1. Keep the Android BIP 352 vectors and the oversized PSBT fixture in their original locations under the sibling `app/src/test` directory. Only the comparison tests need those files.

For an independent transaction check, put `bitcoind` and `bitcoin-cli` on your PATH. The app itself has no Bitcoin Core dependency. Each test uses fresh data and configuration files under `.build`, with peer networking disabled.

```sh
# Check sends, offline signing, fee replacements, cancellations and child transactions.
IBIS_REGTEST=1 swift test --filter BitcoinCoreTests

# Also check Payjoin proposals and fallbacks, silent payments and recovered outputs.
IBIS_REGTEST=1 IBIS_SIMULATOR="iPhone 17" bash Tools/Verify.sh
```

The simulator suite creates an isolated storage directory and Keychain service for each test. It uses public test vectors, never a personal wallet. Avoid publishing test screenshots or logs from runs using private data.

The regular suite checks Tor startup offline and uses a loopback proxy to verify onion routing. To check the live providers from macOS, run either of the following optional tests. They stop at certificate review without sending wallet addresses or accepting certificates. The Bull Bitcoin test connects directly first, which exposes the Mac’s public IP address to Bull Bitcoin, then connects through Tor. The SethForPrivacy test always uses Tor. Provider outages can cause a timeout.

```sh
IBIS_TEST_ELECTRUM_PROVIDERS=1 swift test --filter testLiveBullBitcoinDirectAndOverTor
IBIS_TEST_ELECTRUM_PROVIDERS=1 swift test --filter testLiveSethForPrivacyOverTor
```

## Source map

* `Core/Bitcoin` contains seed and descriptor handling, BDK wallet state, coin selection, payment requests, signing, fee replacement, and QR transport.
* `Core/Payjoin` contains BIP 77 session handling, input selection and local checks on both sides of the transaction. [PayjoinKit](PayjoinKit/README.md) contains the Rust adapter and instructions for rebuilding the XCFramework and running the offline mailbox test.
* `Core/Lightning` contains invoice validation, Nostr Wallet Connect, Core Lightning and LND clients.
* `Core/Layers` contains the Liquid, Ark and Spark SDK adapters and their payment and recovery logic.
* `Core/Swaps` contains SideSwap pricing, order validation, network transport and transaction review.
* `Core/Storage` contains the authenticated vault, device Keychain policy, portable Android backup codec, and BIP 329 labels.
* `Core/Networking` contains explicit connection handling, Tor routing, HTTP and Electrum services.
* `Core/Services` coordinates wallet selection, unlock sessions, connection state, and document access.
* `Core/Views` and `Core/Design` contain the iPhone and iPad interface.
* `Launcher` owns the application lifecycle. `App` contains the signed target's metadata, fonts, icons and images.
* `Tests` holds the package tests. `DeviceTests` exercises SDKs on iOS and `UITests` runs the application on a simulator.

The Xcode project is generated from `project.yml` using XcodeGen 2.46. Run `bash Tools/GenerateProject.sh` after adding launcher files, simulator test files, or changing project settings. The script preserves Xcode's dependency pins. Swift Package Manager discovers files inside `Core` and `Tests` automatically.

### Languages

The app and permission descriptions support English, Spanish, Brazilian Portuguese, Russian, French, German, Japanese, Simplified Chinese and Indonesian. Android resources supply shared translations. Additional iOS copy lives in tab-separated files under `Tools/Translations`. Edit the source tables, then run `python3 -B Tools/ImportResources.py --translations` and `python3 -B Tools/Localization.py --check`. The latter checks static labels, quantities and units. Review composed text, translation quality, accessibility and line wrapping in each language separately. Running the resource importer without `--translations` also rebuilds artwork and font resources.

## Import and payment links

**Import Wallet** accepts typed input, a file in Files, a QR scan or a photo. When importing a hardware wallet, select the intended script type first. Some exports contain multiple accounts. Check the master fingerprint, account path and first receive address on the signer. For a multisig wallet also check every cosigner and the signing threshold. Keep seed and private key material out of cloud folders and photo libraries.

**Multisig → Review** and **Key material → Multisig** show three receive addresses and the first change address. Compare them on a separate signer. Under **Wallet configuration**, export the public descriptor pair, a single BIP 389 descriptor, or a BSMS file. Caravan JSON is available for sorted legacy and SegWit wallets. Imported multisig descriptors are rebuilt from their keys and policy, including recalculating the checksum. These public files reveal wallet activity and cannot replace private key backups.

When importing a configuration, you can attach a matching local signer from an existing seed wallet, a recovery phrase, or an account private key with its origin. Pasting several signers accepts one per line. All must match the configured keys. Check the local signer count before saving. Only the derived private account keys are stored in the multisig wallet.

When an external payment link opens Ibis, review the destination and network before applying it to Send. A request can offer both Bitcoin and Lightning. When Ark or Spark is enabled, you can also use its balance to pay a regular Bitcoin address. Payjoin and silent payments require the Bitcoin wallet. Cancelling leaves the current draft unchanged. Confirm the final amount and fee separately before signing.

The Send form keeps recipients and amounts in memory across tab changes. Changing between BTC and sats converts complete entries. Changing the Spark asset clears the amount and Max for every recipient. Locking Ibis or opening another wallet clears the forms. Leaving a review discards its quote.

To transfer labels, open **Manage Wallets → Wallet settings → Labels**. Select the network or all networks, then export a file or choose **Show QR**. Import by scanning the animated BBQr, loading a file or pasting BIP 329 or CSV text. Check the preview and choose whether to apply output freeze changes. Use a file if the transfer exceeds 500 frames.

Tap a QR to enlarge it. The back and forward controls pause on one frame. Resume to continue cycling. If the camera is unavailable, you can import a QR image from Photos. Keep private key material out of your photo library.

On **Receive**, leave **Embed in QR** off to keep an address label local. Use **Save** for the address book. Turning embedding on adds the label to the QR, copy, share and NFC payloads. Ark and Spark also offer **Embed in invoice**. Labels in a shared request are visible to its recipients.

## Wallet setup and address history

Before saving a generated wallet, check the **Master fingerprint** and record the recovery words. **SeedQR** encodes the words alone. **Copy seed phrase** expires after one minute. **Regenerate** clears the backup checkmark. The same dice rolls reproduce the same words, so return to the previous step to enter new rolls. If you set a passphrase, record it separately.

The optional **Birthday height** accepts a positive Bitcoin block height up to the known Bitcoin tip. Clear it to remove the override. Wallet removal requires checking the box for the named wallet and confirming **Delete**. Unresolved Ark exits still prevent deletion.

In **Addresses**, search the entire selected group by address, label or exact index such as **#42**. **Used → Show all** expands the remaining history, including spent receive and change addresses. On Bitcoin, search for **sp** or **silent** to locate silent-payment outputs.

**Options → About → Donate** shows the same address as the Android app. Tap the QR to enlarge, hold it or tap the address to copy, or choose **Donate** to review the request. The amount is left blank.

## Locking and signing

In **Security**, enable **Randomize PIN pad** to shuffle the digits on unlock and confirmation screens. Positions stay fixed while you enter a PIN. The calculator keeps its usual layout.

**Clear Clipboard** affects only the last item copied by Ibis. The choices cover locking, closing, both, minimizing or disabling event-based clearing. New installs default to **On app close**. iOS [can terminate a suspended app without a callback](https://developer.apple.com/documentation/uikit/uiapplicationdelegate/applicationwillterminate(_:)). Use **When minimized** to clear earlier. Copies stay on this device and expire after one minute for sensitive items or five minutes for other items.

**Security → Duress PIN** prepares a separate Bitcoin wallet when a primary wallet exists and either an app PIN or biometrics is enabled. Generate or import the separate wallet and back it up independently. With duress and biometrics enabled, press **C** on the lock screen PIN pad to request biometric unlock. Removing the duress PIN deletes the separate profile. Keep at least one owner unlock method while the duress PIN is active.

The optional wipe PIN requires an app PIN and erases local profiles when entered on the lock screen or followed by **=** in calculator mode. This also applies to the last operand in a calculation. Calculator guesses do not count toward automatic erasure.

Files can open Bitcoin `.psbt`, `.txn` and `.rawtx` documents and Liquid `.pset` documents in Ibis. The app checks the bytes, including text encoded as hex or Base64, and asks which review to open. Cancel to leave the current network and draft unchanged. Opening the broadcast review still requires a separate broadcast confirmation.

For offline signing, open **Send → Sign PSBT** on the signing wallet. Check the inputs, outputs and fee, confirm that you reviewed them and export the result to the coordinator. This screen never broadcasts. **Tools → Broadcast Transaction** accepts a signed PSBT or raw transaction and requires a separate review and confirmation.

Keep **Include previous transactions** on when moving a PSBT between Ibis devices. A fresh offline signer can need the original transaction even for SegWit inputs. If a hardware signer supports a compact payload, turn the switch off to reduce the file or QR size. Ibis keeps the original proposal for combining signatures.

In an open review, choose **Paste Signed Transaction**, enter the signed PSBT in Base64 or the raw transaction in hexadecimal and tap **Combine**. Scan and Files returns use the same checks. **Signatures** shows progress for the least-signed input on a multisig proposal. A duplicate or mismatched return leaves the current proposal intact. Broadcasting is a separate confirmation.

Open a pending Bitcoin payment to **Speed up** confirmation. RBF prepares a replacement with a higher fee. **Cancel transaction** offers a return to your wallet or a custom destination. The original can still confirm before the replacement. For an incoming payment, CPFP uses the parent’s fee and size when pricing the child. If the parent fee is unknown, the estimate credits it with zero. Review any extra inputs required to cover the fee.

## Optional services

The app starts offline. A Lightning node needs its connection details. Spark accepts a Breez API key from the encrypted app settings or the Xcode build setting `SPARK_API_KEY`. A key provided at build time is visible in the app bundle. Keep private credentials out of source control. The provider SDKs have their own storage in the app container, separate from the encrypted profile and excluded from iCloud backup.

Ark and Spark send multi-recipient payments in order. If Ark stops, **Retry remaining** opens the unfinished recipients for review. Check history first if the last payment's status is unknown. Spark saves the batch count before sending and records each receipt as it arrives. After interruption, check Spark history and choose **Reset send flow** before starting another batch. Resetting the form leaves completed payments in history.

In **Spark → Bitcoin deposits**, compare the early and standard claim offers. Each row has its own confirmation requirement, credit and fee. A deferred attempt may retry automatically. Once the deposit has enough confirmations, Spark can use the higher of the selected limit and its automatic fee limit. The review shows that automatic limit when the SDK provides it.

**Server Settings** keeps fee estimates, prices, and explorers optional. Choose a price provider and a supported currency to display approximate BTC values. Historical prices use a bulk download. Dates before the provider’s coverage use its earliest quote. Enabling automatic server switching may expose the wallet’s script history to additional saved servers. An attempt that requires Tor or TLS cannot fall back to a server without that protection.

Use **Test connection** in either Electrum server editor to check a host before saving it. The test contacts only the edited endpoint, using the selected Tor and TLS settings. It asks for the server version and current block height without starting a wallet sync. A new or changed certificate needs review when connecting.

When connecting to a Bitcoin or Liquid Electrum server with TLS, compare the SHA-256 fingerprint with one obtained from the server operator through a trusted channel. Ibis pauses before sending wallet requests to a new certificate. A replacement needs a separate confirmation. The approval is for one host and port in the local profile. Portable backups omit it, so check the fingerprint again after restoring.

**Settings** includes QR density and brightness, swipe actions, and a change-first spending preference. The wallet applies manual coin control before automatic input selection. For automatic spending, change-first selection falls back to the full set of eligible inputs if change cannot cover a payment. Review all inputs before signing.

**Tools → Decoder** inspects supported payment requests, transactions and addresses offline. Decoding a request does not verify its recipient. For a transfer between a Bitcoin wallet and its own Ark or Spark balance, open **Bitcoin transfers** on that layer. Check the destination, amount and network fee in the review. The app reserves inputs for signed deposits, swaps, Payjoin and exit plans while the corresponding operation is outstanding. After an interrupted submission, reconnect and check history before retrying. An outstanding signature may still be usable even after a local record is discarded.

Bitcoin and Liquid Send drafts stay in memory while switching tabs. Locking or switching wallets clears them. When a price is available, use the currency button on Bitcoin and L-BTC amount fields for fiat entry. Review the resulting Bitcoin amount. A price refresh alone will not change that amount. For unknown Liquid assets the app assumes eight decimals, matching Android. Verify the complete asset ID and the amount with the issuer before sending.

Liquid checks the network before scanning. When connected, it subscribes to the current receive address and coin scripts and periodically checks the wallet for other activity. A fresh Liquid address skips wallet outputs, labels and swap payouts. Navigating to a lower index retains coverage of previously displayed addresses.

Search history with terms from the date, transaction ID, address or label, for example `April 14 26 coffee`. In the coin picker, search by outpoint, label, amount or status. **Select all** adds the visible eligible outputs. Selected totals are shown separately for each asset. Freezing an output prevents a new transaction from using it. A transaction already signed elsewhere can still spend it.

Incoming payment alerts are optional local notifications. They hide amounts and wallet details and start after the first successful sync. The background setting requests time to finish one sync when the app leaves the foreground. iOS may suspend it, so open and reconnect periodically to check for payments, expiring sessions and provider recovery deadlines. **About → App updates** can check GitHub for iOS releases. It does not install updates.

Payjoin starts disabled. Turn it on in **Settings → Transactions → Payjoin**. To receive, connect the Bitcoin wallet and choose **Receive → Payjoin**. An open session reserves inputs. Reconnect after relaunch to resume the session. A sender shares a signed original transaction with the receiver and approves the proposed Payjoin separately. Cancelling a session cannot recall transaction data already shared with a counterparty. The portable backup excludes active session material.

For silent payments, choose **Receive → Silent Payments**. A seed wallet can generate an address and labels offline. Scanning sends the private scan key and public spend key to the approved Electrum server, which can identify incoming payments. Choose a trusted server supporting the [Frigate protocol](https://github.com/sparrowwallet/frigate#electrum-protocol). Restoring a wallet, changing the server certificate or switching between Tor and a direct route requires fresh approval. Use **Manage Wallets → Silent Payments start block** to choose an earlier start for an imported wallet. Select a height before your first payment. Ibis includes a 100-block overlap and keeps a requested rescan across interruptions. A scan of recent blocks can show payments while older history is still loading. Ibis fetches and checks the corresponding transactions before including previously reported outputs in the balance.

If a server rejects labels, Ibis continues scanning the default address and keeps the previous checkpoint for labeled addresses. Switch to a compatible server to catch up on labeled payments. Disabling scanning stops sending the scan key. The approved endpoint can still check confirmations and spends of known outputs. Disconnect to stop network checks.

## Recovery

Create an encrypted full backup in Android, transfer it privately and use **Options → Backup / Restore → Restore**. Review the wallet count, skipped entries and the selected settings. Check the first receive addresses and the complete signer policy against your original wallet. Authentication settings stay on the original device. Retain the original installation and independent recovery backups. A wallet backup excludes live Ark database state and the locally configured Spark API key. It also excludes live payment sessions, retry transactions and local input reservations. Finish or resolve pending transfers on the original device before switching devices. Keep provider recovery exports separately. A presigned exit plan may become stale after wallet activity.

The restore screen previews unencrypted files directly. For encrypted files, enter the backup password and choose **Preview**. The app preselects available wallets, labels, app settings and server settings. Review those choices and turn off anything you want to keep unchanged. When restoring an existing wallet, select **Restore labels only** to update labels without replacing the wallet or its credentials. A restored Lightning node starts offline. Check its host, public key or certificate fingerprint and connection settings before approving the first connection. **Layer 2 Options → Networks for all wallets** hides a provider without erasing its local state.

For Ark, open **Recovery and backups → Ark database** and export an encrypted snapshot separately. The same seed and passphrase are required to restore it. Choose a folder in Files to keep the two most recent automatic snapshots. A fresh copy is required before advancing unilateral exits. Restoring disconnects Ark, disables automatic snapshots and refresh, and preserves the previous database for rollback. Reconnect and verify the wallet before using it. Never rely on a stale database as your only recovery method.

Under **Ark → Server settings**, choose an Esplora preset or enter a custom URL. Automatic fallback is enabled by default for the three public presets. Custom URLs default to a single server. A selected onion service always uses Tor through a loopback adapter and never tries a public alternative. The Ark service provider uses a separate direct connection. Fallback only selects an explorer when connecting, never when submitting a transaction.

**Auto-Board** is off by default. To enable it for one wallet, connect to Ark and review the fee warning in the Ark connection screen. While the app is in the foreground, a synced wallet can move confirmed deposits already in Bark’s on-chain balance to Ark. This does not select funds from the regular Bitcoin wallet. A spend PIN or biometric spending confirmation requires manual boarding. The approval is bound to the current provider and is cleared by an Ark database replacement.

Ark verifies receive addresses after connecting in each app session. **Recovery and backups → Rescan Mailbox** uses a temporary database and imports missing outputs into the active wallet. The recovery report preserves unresolved identifiers when you retry selected outputs. Check the report before spending.

Use **Ark database → Rebuild session** to start a fresh off-chain database after saving a local checkpoint. Reconnect for mailbox recovery. The previous database remains accessible through **Switch back to previous database**. Keep an independent backup in Files. A pending or unverified unilateral exit blocks a rebuild and individual wallet deletion.

See [PARITY.md](PARITY.md) for what has been exercised and what remains.
