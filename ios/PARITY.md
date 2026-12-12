# iOS verification record

[Reproduce the tests](README.md#verification) · [Android comparisons](#android-comparisons) · [Platform differences](#platform-differences) · [Outstanding checks](#what-still-needs-a-device-or-a-provider)

This record distinguishes tests of wallet logic from activity on a physical device or a public service. The automated transaction tests use public examples, synthetic balances, local services and a private Bitcoin chain. The optional live server checks stop at certificate review.

## Local results

Results from December 12, 2026. A check in one environment does not establish that the same behavior has been verified on a live provider.

| Environment | Observed result | Scope |
| --- | --- | --- |
| [Swift and Bitcoin Core](README.md#bitcoin-core-regtest) | 283 passed, no failures | Includes the watch-only round trip on a private chain. Two opt-in live tests were excluded from this run. |
| [Rust Payjoin adapter](PayjoinKit/README.md) | 2 passed | Local protocol checks. The Swift suite separately exercises the cross-language exchange. |
| [Simulator](README.md#ios-model-and-interface-tests) | 28 model and SDK tests and 40 distinct UI tests passed across runs | Includes targeted reruns on iPhone 17 and iPhone SE. |
| [iPhone 13](PHONE-TEST.md) | Installed and launched, including an in-place update | A local signing profile omitted NFC. |
| [Public Electrum endpoints](#network) | Bull Bitcoin reached review. SethForPrivacy timed out. | Certificate probes on macOS, with no wallet history queries. |

### Device observations

An iPhone 13 installed and launched development-signed Release build 25 over USB. Xcode later confirmed an in-place update to version 1.0, build 26 and verified that the updated process was running. Both local builds used the same separate development identifier and a provisioning profile without NFC. The standard project still includes NFC.

On that phone, the recorded walkthrough went from Welcome to No Wallet, then **Options → Tools → Decoder**. The keyboard dismissed with **Done**. Decoding `user@example.org` displayed Lightning, the original address and `https://example.org/.well-known/lnurlp/user`. No wallet or live payment was needed for this check. Recordings stay local and outside source control.

The [5,000-sat watch-only round trip](PHONE-TEST.md#on-chain-watch-only-round-trip) passed on a private Bitcoin chain. Live Lightning settlement and physical NFC remain unverified.

### Simulator observations

The original iPhone 17 run passed 37 of 38 UI tests. The keyboard obscured **Combine** when pasting a signed transaction. The console log captured all results. Xcode could not write the full result bundle for that run. Adding **Done** to both transaction fields fixed the paste flow on both phones.

The corrected iPhone 17 build passed all 28 model and SDK tests and nine focused UI tests. Those UI tests covered deletion and cancellation, generation, donation, decoding, offline signing, pasting into an open review, manual broadcast to a local server and expanding 20 used addresses to 25. The same nine UI cases passed on iPhone SE across separate runs. An independent Core Image check decoded the donation QR from a simulator screenshot and matched the full payment URI against Android’s `AboutScreen.kt`.

* The payment test reads the full Base64 export, changes the switch and compares the result with the compact PSBT. It then signs, broadcasts locally, relaunches and verifies the spent and change addresses.
* The simulator checks that cancelling both a derivation change and wallet deletion leaves the receiving address intact after relaunch. Multisig import still offers image import without a camera.
* The Release app from the simulator archive passed signature verification after extraction and launched on iPhone SE. The iPhone and iPad Release target also built from the extracted source in fresh Xcode build storage using the cached package dependencies. The unsigned bundle passed manifest, font, localization and version checks.

The [storyboard](Storyboard/index.html) covers 35 Android navigation routes, 24 iOS destinations and 149 named SwiftUI types. Its 149 screens and states include 938 control entries and 227 captures. All pages opened at widths of 320, 390, 768 and 1,440 CSS pixels with no horizontal overflow or external requests. The 201-page PDF was checked against each control description and all 1,179 internal links. Provider previews use synthetic state. The recovery phrase screen uses a diagram to keep words and SeedQR private.

## Eight Android flows checked on iOS

The first column opens the relevant storyboard page. The last column links to the executable checks.

| Flow | Behaviour checked | Tests |
| --- | --- | --- |
| [Paste into a PSBT review](Storyboard/index.html#screen/paste-signed) | Accept a matching Base64 PSBT or signed transaction in hex. Keep the existing proposal on mismatch. The standalone signer cannot broadcast. | [Returns](Tests/TransactionFileTests.swift), [offline review](UITests/LocalSpendingTests.swift) |
| [Multisig progress](Storyboard/index.html#screen/psbt) | A two-input proposal moves from zero signatures to two of three, then completes with a separate signer. Repeated keys and extra Taproot leaves do not increase the count. | [Signer progress](Tests/SignatureProgressTests.swift), [duplicate return](Tests/BitcoinWalletTests.swift) |
| [Wallet generation](Storyboard/index.html#screen/record-seed) | Before saving, the fingerprint includes the passphrase and SeedQR encodes only the words. Both word counts round-trip. Regenerate clears the backup check and offers the new phrase for copying. | [Backup data](Tests/SeedPhraseTests.swift), [setup](UITests/LocalSpendingTests.swift) |
| [Wallet deletion](Storyboard/index.html#screen/delete-wallet) | Delete stays disabled until the box is checked. Cancelling clears the check and preserves the account. Confirmed removal of a disposable watch-only wallet persists after relaunch. Unfinished Ark exits still prevent deletion. | [Cancellation and removal](UITests/WalletUITests.swift), [exit guard](DeviceTests/ConnectionTests.swift) |
| [Birthday height](Storyboard/index.html#screen/edit) | Blank clears the override. Zero, invalid numbers and heights above a known Bitcoin tip are rejected. The exact tip is accepted. A Liquid height cannot replace the Bitcoin tip. | [Bounds](Tests/SilentScanStartTests.swift), [network changes](DeviceTests/ConnectionTests.swift) |
| [Address history](Storyboard/index.html#screen/addresses) | The simulator expands 20 used rows to 25 and opens the oldest entry. The 51-row fixture covers spent outputs and silent payments. Search finds an address, label or index beyond the first page. | [Bitcoin](Tests/BitcoinWalletTests.swift), [Liquid](DeviceTests/LiquidTests.swift), [search and expansion](UITests/LocalSpendingTests.swift) |
| [Biometric-only owner and duress PIN](Storyboard/index.html#screen/duress) | The owner and separate profile reopen independently with simulated key storage. Press C to request owner biometrics when duress is enabled. Removing the last owner unlock method is blocked. | [Vault](Tests/VaultTests.swift), [relaunch](DeviceTests/ConnectionTests.swift) |
| [Donate](Storyboard/index.html#screen/donate) | The QR uses the Android address with no amount. Opening the request leads to editable payment details. The test stops before signing or sending. | [Payment request](Tests/PaymentRequestTests.swift), [QR and send form](UITests/LocalSpendingTests.swift) |

## What still needs a device or a provider

| Test environment | What to check | Expected result |
| --- | --- | --- |
| Provisioned iPhone | Face ID, device lock, app switcher, alternate icon, notification permissions and return from background | Unlock and spend confirmation follow the configured policy. Private views stay covered in the app switcher. |
| Camera and hardware signer | Scan and export an animated PSBT, sign on a separate device, then load the result through QR, paste, Files or supported NFC tags | Inputs, recipient amounts, change and fees match the original review. An offline signing session never submits a transaction. |
| Isolated wallet and servers | Verify Bitcoin and Liquid sync, disconnect and reconnect, private routing, server changes and reorgs | Balances reconcile and each request stays on the selected route. |
| Isolated service accounts | Exercise Lightning, Ark, Spark, Liquid, SideSwap, Payjoin and silent payment flows with interrupted connections | A retry cannot duplicate a completed payment. Recovery restores access and retains the correct transaction state. |
| Device and language review | Test VoiceOver, large text, long translated labels, permission prompts and camera denial | The destination, amount, fee and confirmation actions remain readable and accessible. |

## Platform differences

* Core NFC handles compatible tags. Android phone-to-phone card emulation is absent from this build. Apple has a separate [HCE entitlement and eligibility process](https://developer.apple.com/support/hce-transactions-in-apps/).
* iOS can suspend the app between foreground sessions. Local notifications and refreshes depend on execution time granted by the system. The app switcher has a privacy cover. A user can still capture the foreground screen.
* PSBT exports include previous transactions by default so a fresh Ibis signer can sign without synchronizing. Turn off **Include previous transactions** for a compact export when the receiving signer supports it.
* The arm64 Release build targets iPhone and iPad on iOS 18 or later. The checked-in project specifies version 1.0, build 25. Build 26 was a separate local signing override. It includes the primary and calculator icons, six fonts, nine localizations and the application privacy manifest. The generic device build from the verification script is unsigned. A physical install requires an Apple development team and provisioning. No provider credentials are bundled in this checkout.

## Android comparisons

* The Android emulator restored an encrypted backup from Swift and exported it again. The Swift tests read [the Android backup](TestVectors/AndroidFullBackup.json) and compare wallet identities, labels, address positions, gap and dust settings.
* Android signed [the unsigned PSBT](TestVectors/AndroidSigner/unsigned.psbt) and returned [the signed file](TestVectors/AndroidSigner/signed.psbt) through Files. Swift combined them and Bitcoin Core accepted the transaction on regtest.
* The same public recovery phrase produced the same silent payment address on both platforms. Swift reproduced the Android BIP 322 message signature byte for byte.

## Test coverage

Browse the evidence for [wallet management](#app-and-wallet-management), [Bitcoin](#bitcoin), [payment requests and networking](#requests-and-connectivity) or [other networks](#other-networks-and-services). Each section lists the remaining checks.

## App and wallet management

### App, appearance and navigation

Signed simulator launch, welcome, drawer and dashboard. Android fonts, colors, images and translations. Nine welcome languages checked on iPhone, Spanish relaunch and import on iPad including landscape send. On iPhone SE, the welcome, decoder, import and reopen, PIN retry and Liquid tabs pass.

The iPhone SE also checks large Dynamic Type during secure entry, dashboard navigation, address display and adding a second recipient. Static label and permission catalog checks.

**Still to check**

Review native translations, VoiceOver on hardware, long labels and the largest accessibility sizes.

### Wallet administration

Selection, editing, order, individual PINs, key material, labels, freeze, addresses and coin controls implemented. The Bitcoin address list separates unused receive, change and used entries, including spent outputs. Fresh addresses skip labels, Payjoin requests and swap payouts. Withdrawal tests reject new reservations made after a review.

Payment link tests cover a Bitcoin withdrawal from an enabled Ark or Spark wallet, required Payjoin, silent requests, disabled providers, draft cancellation and Spark asset changes. Simulator tests cover wallet settings, relaunch with an individual wallet PIN, incorrect PIN retry and a 2-of-2 wallet with one local signer.

**Still to check**

Exercise complex signing policies and address reuse across devices.

### Authentication

Core tests for isolated vaults, failed Keychain writes, PIN failure counter, stale sessions, wipe and missing keys. Simulator sets an app PIN, tests retry, prepares a separate Bitcoin wallet for duress, verifies its restricted settings and reopens the primary wallet after relaunch.

Calculator tests cover arithmetic, leading zeros, unlock, relaunch and removal. The shuffled keypad test checks the placement of ten digits, deletion, clearing and unlock after relaunch. Vault tests cover all five clipboard modes and both legacy switch values.

iOS can terminate a suspended process without a close notification. The app clears its copies on the chosen events when those events are delivered and sets a separate expiration at copy time. Isolated vault tests distinguish confirmation and calculator failures from lock-screen erasure and verify both wipe triggers.

**Still to check**

Device biometrics, alternate icon, capture behavior, background timing.

### Portability

Java AES-GCM fixture, encrypted backup round-trip, independent settings and server selection, Android multisig configurations for four scripts, frozen outpoints, rail-specific history, BIP 329 and CSV tests. Full backups enforce Android’s 16 MiB file limit.

Label import normalizes control characters and skips malformed values one at a time. Kotlin-generated BBQr fixtures cover compressed PSBTs, raw transactions and Unicode labels. Base32 label export matches Android byte for byte.

An iPad simulator test previews a CSV label, saves it, displays the QR in full screen, scans that screenshot with the image importer and verifies the transaction reference and label. The iPhone SE test steps and resumes an enlarged two-part PSBT before local signing.

Simulator exports an encrypted backup through Files and restores the original address in an isolated vault. Label-only imports match the Android node identity and preserve existing credentials. Newly restored nodes require a separate connection review. The Android 35 emulator also recognized the corrected legacy watch-only metadata.

**Still to check**

Test provider state on isolated live accounts.

### Alerts and releases

First-sync baseline, duplicate suppression, private local notifications and opt-in iOS GitHub release checks.

**Still to check**

Provisioned device permissions, delivery and background time limits.

## Bitcoin

### Bitcoin keys

BIP39, passphrase, Electrum, dice, checksum, SeedQR and BDK address fixtures. Simulator tests cover local word completion in secure and visible fields, importing a public test phrase and checking its first BIP84 address after reopening the wallet.

Tests cover custom derivation with repeated branch suffixes against independent BDK derivation, per-account receive positions across backup, file import, Coldcard and Specter metadata, UR public accounts and outputs, and binary CompactSeedQR recovery from an image.

Mixed v1 and v2 signer bundles skip unrelated scripts, reject an invalid key in the selected script and retain distinct origins in a full multisig policy. All four single-signature types restore public or private origin-prefixed accounts.

Tests check script conflicts, the missing-fingerprint placeholder, legacy private keys and the receive/change addresses of both multipath orders at two indices. Signed account exports retain signing capability. Multisig import tests cover reversed branches, duplicate multipath lines, sorted and unsorted policies and mismatched change.

Public BSMS, multipath, descriptor pairs and eligible Caravan wallets round-trip with mixed cosigner paths. All four multisig scripts sign offline using separate cosigners and again with both origin-prefixed local account keys. A mismatched signer rejects the batch. The BIP 380 checksum matches Android’s vector and BDK.

**Still to check**

More hardware-wallet formats and physical signer flows.

### Offline transactions

BDK synthetic funding, change-first and fallback coin selection, signed spends, multi-party signatures, RBF, CPFP, cancellation, PSBT and multipart QR fixtures. Tests cover small CPFP outputs, unknown parent fees, frozen coins, silent receives, offline signing and confirmation between signing and submission.

Replacement tests check both custom and wallet destinations, silent key derivation after changing the input set, and restoration from Android’s address and amount records. Android’s four-input signer fixture exports as 655 bytes from a full 7,020-byte PSBT.

Document tests check binary, Base64 and hex decoding, partial magic bytes and invalid payloads. Full and compact exports keep the same transaction, and reassembly after signing passes for all four address types. Simulator switches export sizes, adds a second recipient and checks that switching tabs preserves it.

Draft unit conversion and fiat rounding fixtures passed. Amount fields on the Ark, node and Spark send screens distinguish incomplete fiat input from an amountless invoice.

Address labels stay local until explicitly embedded. iPhone SE tests switch addresses after embedding a label, and request fixtures check Android form encoding, token limits and asset precision.

An isolated wallet syncs with a local Electrum fixture, checks frozen outputs, rejects an incorrect broadcast response, distinguishes known transactions from spent inputs and syncs again without losing the draft.

The iPhone UI test receives 100,000 synthetic sats from a local server. It freezes, unfreezes and selects the output, signs a 25,000-sat payment and submits it locally. After relaunch it checks the change amount and the spent receiving address in the Used list.

On a private chain, Bitcoin Core 30 accepted payments, RBF replacements, CPFP children and cancellations for four single-signature and four multisig policies. It also accepted all eight transactions assembled from signatures returned by a fresh wallet without a chain history. On the iPhone SE simulator, signing requires a review and offers export only.

A separate manual broadcast test cancels the confirmation and verifies zero submissions before confirming once. The local server receives one transaction.

**Still to check**

Physical signing hardware, QR, NFC and a controlled independent Electrum server.

### Coin control and history

Date and label combinations, address and outpoint search, silent payments, confirmation state, dust, reserves, selection reconciliation and separate totals by asset.

**Still to check**

Check large wallet performance, uncommon date locales and hardware signing after a balance change.

### Signing tools

BIP 322 and legacy message verification, BDK sweep, script and signature fixtures. The iOS code verified and reproduced a SegWit signature made with the Android app’s Sign Message screen using the same public vector.

**Still to check**

Physical device and external signer interoperability.

### Silent payments

BIP 352 send and scan vectors, signed mixed-input and single-input spends, loopback Frigate subscription and backup validation. Tests cover start block validation, the 100-block overlap, interrupted rescans and deduplication between a recent scan and the full history.

Server capability tests cover numeric and text version lists, explicit label rejection and missing labels. The default-address retry keeps the label checkpoint intact. With scanning off, a loopback test confirms a known output, removes it on disappearance and restores it if it returns without another scan key subscription.

The iPhone simulator matches the Android app’s entire default address for the same public seed, then creates and reopens a labeled address. Scanning is approved per endpoint. Bitcoin Core accepted sends from legacy, native SegWit and Taproot inputs and a fee-bumping child of a silent payment.

It also accepted a recovered one-time output on its own and combined with an ordinary input. The sender rejects nested SegWit inputs for silent payments, matching Android.

**Still to check**

Live subscription, reorgs, offline retry behavior and cross-platform payment settlement.

### Payjoin

Payjoin Dev Kit 1.3.0 sender and receiver, OHTTP, relay tunneling, encrypted checkpoints, input reservations, proposal review and optional fallback, offline expiry and interrupted broadcast recovery. Bitcoin Core accepted both the negotiated transaction and the original fallback in all six local BDK signing combinations.

The cases include a changed recipient script and cross-type payments. A simulator test changes the Payjoin Tor preference on the receive screen and confirms it survives relaunch.

**Still to check**

Provider interoperability, TLS relay and Tor testing, interruptions on-device.

## Requests and connectivity

### Decoder

Offline BOLT 11 signatures, BOLT 12 offer vectors, LNURL, merchant QR, Bitcoin, Spark, Liquid and Ark requests. Simulator decodes a Lightning address without a wallet and clears the result on edit.

**Still to check**

Test physical QR sources and a range of providers.

### Payment links

BIP 21 fallback and offer selection, conflicting amounts, required Payjoin, and consent before replacing a draft. Simulator tests cover cold launch, cancellation and applying the amount, address and label.

**Still to check**

Verify links delivered from third-party apps and payment providers.

### NFC

Core NFC tag reader and writer, NDEF record format, PSBT checksums, signed transaction return and payment request controls.

**Still to check**

Physical iPhone and signer exchange. Phone-to-phone HCE needs separate Apple entitlement and eligibility.

### Network

Three build 25 crash reports traced to Tor reading startup arguments. Build 26 keeps the argument buffer alive through native cleanup and shares one Tor instance across wallet connections and editor tests. The last disconnect disables networking. Ten optimized Mac launches and 40 offline pauses completed successfully. A loopback test checks that the onion hostname reaches the SOCKS proxy.

The optional live checks stop at certificate review and do not load a wallet. Bull Bitcoin reached review directly and over Tor in both macOS runs. The [SethForPrivacy onion endpoint](https://sethforprivacy.com/about/) timed out on three attempts without crashing the app. An independent TLS client also failed to complete that handshake through Tor. These results cover connection setup only. See [iPhone checks](PHONE-TEST.md#bitcoin-server-checks-without-funds) for the device retest.

The bundled Tor 0.4.8.21 client bootstrapped successfully but logged a warning about newer recommended relay protocols. Check support for them when updating the pinned Tor package.

Electrum connection, single-address sync, Tor/HTTP clients, loopback subscription and server plan tests. Android and iOS use batches of 50 over Tor and 500 on a direct full scan. Quick sync tests cover the 60-second limit, reduced batch sizes on timeout, a minimum of 25 and one retry for temporary read errors.

The Swift adapter checks elapsed time when the synchronous BDK call returns. Individual socket timeouts still govern a blocked call. A local self-signed TLS fixture checks the certificate probe, BDK and fee requests, direct RPC and rejection of an unexpected certificate. The editor test sends only version and tip requests.

Fixtures exercise string and array replies, omitted heights, bounded error messages and certificate changes. Server backups omit local trust decisions. Temporary Bitcoin sync tests keep Ark and Spark selected, persist certificate replacements and cancel approvals on dismissal or provider changes.

Spark exit sends require separate confirmation after server approval. Simulator tests switch to a working loopback server and reopen cached balances offline.

Tests cover merging Bitcoin and Liquid endpoints by host and port, duplicate or missing IDs, Android’s active server flag, preservation of local certificate choices, rejection of plaintext direct Bitcoin entries and partial app settings. Older Lightning configurations require confirmation.

Android Ark endpoint pairs are checked for network mismatches. Layer visibility honors both Android’s provider name and legacy per-wallet flags. Global switches preserve wallet choices, and watch-only descriptor settings cannot replace a seed.

**Still to check**

Live service sync, Tor routing and suspended-app behavior.

### Market data

Provider-specific currency menus, spot and historical fixtures, optional fees and Bitcoin, Liquid and Ark explorer links.

**Still to check**

Verify provider schema changes on controlled live connections and exercise explorer routing.

## Other networks and services

### Liquid

Simulator confidential output fixtures with LWK, two seed variants, watch-only coordination, PSET sign, reopen, combine, freeze checks and network tabs. Tests cover refusal of Bitcoin peers, Liquid script notifications, used addresses, labels, swap reservations, sparse gaps and retaining the highest revealed address through restore.

The address book uses receive, change and used sections. Native tests compare 40 derived receive and change pairs and check confidential P2PKH, P2SH, P2WPKH, P2WSH and Taproot scripts. A [rust-elements address vector](https://github.com/ElementsProject/rust-elements/blob/master/src/address.rs) checks the encoder independently.

Payment requests check asset ID and range, with Android's eight-decimal default for unknown assets.

**Still to check**

Live sync, broadcast, reorgs and asset registry.

### Lightning

BOLT 11 and NIP-44 vectors, Nostr response verification, QR formats, LNURL metadata, LND, CLN and NWC invoice/payment tests with synthetic transports. Channel policy, batch withdrawals, locked outputs and CLN change tests. Simulator imports a node, switches tabs and reopens offline.

Loopback HTTP tests exercise LND and Core Lightning including streamed replies. The Router fallback is tested for missing classic methods, with no second submission after an outage or timeout.

Unit tests cover provider-specific fee rounding and caps, pending and failed replies, and rejection of open BOLT 11 invoices in the node flow while retaining Ark and Spark support. A local WebSocket server receives an encrypted NWC request and returns a signed response.

**Still to check**

Verify with isolated nodes and relays. LND send-all needs a whole sat/vB rate or the node estimate. Plain HTTP is limited to loopback and onion services.

### Spark

Spark batches check the full debit including each fee. Tests cover partial progress on reopen, duplicate or out-of-order receipts and recipient labels. Local error fixtures distinguish unavailable providers, rejected self-payments and insufficient funds from lost payment responses without displaying raw transport data.

Breez SDK configuration, payment events, paged history, settled invoices, output-specific deposit crediting, early and standard fee choices, single-use claim approval, stale deposit checks before claims and refunds, exact token units, transfers, recovery files and offline simulator network switching.

Tests cover two-second network debounce, a shared five-second reconnect throttle, heartbeat retries and observer teardown on an explicit disconnect. Exit tests cover per-branch and single-input funding, fee allocation, individual leaf and destination checks, unchanged signed transactions across status updates and offline controls.

**Still to check**

Live provider sync and exit testing with an isolated account. Supply an API key to connect.

### Ark

Ark batches only accept Ark addresses, and retry lists omit completed recipients. Tests distinguish local validation failures from transport and post-cosign uncertainty.

Bark credentials, session-specific address verification, interrupted mailbox scan, bounded recovery retry, partial report merge, server validation, maximum payment and refresh budgeting tests. A local Esplora test recovers a delayed funding broadcast with three lookups and one submission.

Automatic boarding tests cover the provider key, confirmation minimum, spending protection, repeat attempts, pending and unknown exits and clearing approvals after restore. Synthetic BDK boarding and claim checks, Android presigned file and UTC budget tests. Offline simulator navigates VTXOs, exits, send and receive, then relaunches.

Esplora preset routing, response handling and isolation of onion endpoints tested with loopback fixtures, including native Bark through the relay.

**Still to check**

Live provider sync, Tor bootstrap, billing, boarding, offboarding, recovery and emergency exits.

### Ark database

Java-compatible encrypted envelope, SQLite snapshot with WAL, ZIP validation, folder rotation, staged restore and rollback. Bark opened and restored real wallet databases with and without a passphrase on macOS and the iPhone simulator using local Esplora responses.

Tests preserve on-chain files and history across a rebuild, roll back to the original database and block removal with pending, claimable or unknown exit state. The simulator verifies removal after settlement. Simulator navigates recovery and backup controls.

**Still to check**

Restore an Android snapshot with live Bark state on an isolated wallet, exercise Files providers and verify exits.

### Bitcoin transfers

Simulator opens Ark and Spark transfer screens and reverses direction. Signed BDK deposit retries, withdrawal address reservation and metadata persistence. Pending Ark, Spark, Payjoin and SideSwap input exclusions tested, including own-retry exceptions.

**Still to check**

Exercise recovery on live SDKs and cross-provider history after an interruption.

### SideSwap

Disabled by default. Direct and Tor transport, minimums, service and payout fees, BTC and L-BTC funding, order persistence, confirmation monitoring and external signing. Tests use synthetic provider replies, a loopback WebSocket fixture with interleaved updates and a local LWK fixture.

**Still to check**

Confirm exchange behavior with a provider test environment and exercise recovery after connectivity loss.
