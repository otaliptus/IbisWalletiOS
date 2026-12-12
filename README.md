# Ibis Wallet for iOS

Ibis is a self-custodial Bitcoin wallet for iPhone and iPad. You can keep keys on the phone, use it as a watch-only coordinator for a separate signer, or sign transactions offline. A single installation can hold several wallets, each with its own accounts, labels and network choices.

This repository contains the SwiftUI port of [Ibis Wallet for Android](https://github.com/aeonBTC/IbisWallet). The two apps share backup formats, signing workflows and terminology. The iOS app uses Swift, native Apple APIs and a small Rust library for Payjoin.

> [!IMPORTANT]
> **Development build · iOS 18 or later.** The app starts offline. Its normal Bitcoin connections use mainnet. Use disposable wallets for evaluation and keep your original backups. Independent review and several hardware and live-service checks are still open.

<p align="center">
  <img src="ios/Storyboard/images/test-funded.png" width="23%" alt="Bitcoin wallet showing a synthetic incoming payment">
  <img src="ios/Storyboard/images/test-chosen.png" width="23%" alt="Selecting a specific Bitcoin output to spend">
  <img src="ios/Storyboard/images/test-review.png" width="23%" alt="Reviewing the recipient, change, fee and PSBT before signing">
  <img src="ios/Storyboard/images/test-ark-home.png" width="23%" alt="Ark wallet with transfers, recovery and exit controls">
</p>

These simulator captures use test data. Follow the [screen guide](#explore-the-interface) to see the rest of the app.

[Run the app](#run-the-app) · [Move from Android](ios/Docs/Android-migration.md) · [Use the wallet](ios/Docs/Wallet-guide.md) · [Connect services](ios/Docs/Networks.md) · [Privacy](ios/Docs/Networks.md#what-a-service-can-see) · [Build and test](ios/README.md) · [Verification record](ios/PARITY.md)

## Run the app

Use an Apple Silicon Mac with Xcode 26.2 or newer and an installed iOS 18+ simulator runtime. The Xcode project, package pins and compiled Payjoin library are checked in.

```sh
git clone https://github.com/otaliptus/IbisWalletiOS.git
cd IbisWalletiOS
open ios/IbisWallet.xcodeproj
```

1. Let Xcode resolve the Swift packages. Select the **IbisWallet** scheme and an iPhone or iPad simulator, then press **⌘R**.
2. Choose a language and continue to **No Wallet**. Open **Options → Tools → Decoder** and enter `user@example.org`. You should see a Lightning address and its LNURL endpoint. This exercise runs offline.
3. To explore wallet screens, choose **Generate Wallet** with disposable data, or import a public test descriptor under **Import Wallet**. Inspect **Receive** before connecting to a server. Screenshots, sample addresses and test keys in this repository are public examples.

For device signing, NFC, package resolution and troubleshooting, see the [build guide](ios/README.md#build). The app’s update checker follows the upstream project. [Update this source build](ios/README.md#updating-a-source-build) through Git and Xcode.

## Explore the interface

To explore without Xcode, open the interactive storyboard in a browser after cloning. The HTML, images and search index are local. GitHub displays the HTML source when you browse it online.

```sh
open ios/Storyboard/index.html
```

The guide covers **149 screens and states in 13 chapters**. Press **/** to search for a screen, action, Android route or SwiftUI type. Try `Paste Signed Transaction` or `Screen.SignTransaction`. Each entry explains how to reach the screen and what its controls do. **Find in source** connects the screen to the implementation. [Rebuild the guide or export a PDF](ios/Tools/Storyboard/README.md).

## What you can do

The interface supports English, Spanish, Brazilian Portuguese, Russian, French, German, Japanese, Simplified Chinese and Indonesian.

| Task | Where to start | How it works |
| --- | --- | --- |
| Manage keys and accounts | **Generate Wallet**, **Import Wallet** | Create a BIP39 wallet, import an Electrum seed or private key, or follow a public key, descriptor or single address. Inspect fingerprints and derivation paths before saving. |
| Spend Bitcoin | **UTXOs → Send** | Choose or freeze unspent outputs, pay multiple recipients, review fees and change, and [manage pending payments](ios/Docs/Wallet-guide.md#a-payment-is-still-pending). |
| Sign on another device | **Send → Review** | Export a partially signed Bitcoin transaction (PSBT). Return it by QR, Files, paste or compatible NFC tags. Multisig progress reflects the input with the fewest signatures. |
| Negotiate a Payjoin | **Settings → Transactions → Enable Payjoin** | [Send or receive a BIP 77 payment](ios/Docs/Networks.md#payjoin). Review the receiver’s proposed changes. A required Payjoin disables the sender’s standard-payment fallback. |
| Use silent payments | **Receive → Silent Payments** | Generate a reusable BIP 352 address. Read the [scanning privacy trade-off](ios/Docs/Networks.md#silent-payments) before approving a scanner. |
| Preserve wallet context | **Manage Wallets**, **Backup / Restore** | Search address history, export BIP 329 labels, preview Android backups and restore selected wallets or labels. |
| Control access | **Security** | Configure app and wallet locks, biometric access, spending confirmation and a separate duress profile. [Review erase and recovery behavior](ios/Docs/Wallet-guide.md#locks-and-local-data) first. |

### Which balance will a payment use?

**Lightning** describes a payment method in several parts of Ibis. The selected wallet and tab determine which service handles the payment and where the balance appears.

| Selected account | What it connects to | What to expect |
| --- | --- | --- |
| Bitcoin | An Electrum server you choose | On-chain addresses, spendable outputs and transaction history. A watch-only account needs a signer. |
| Lightning node | LND REST, Core Lightning REST or Nostr Wallet Connect | Ibis uses the connected account. Available actions depend on its permissions. |
| Ark | An Ark server through Bark, plus an Esplora chain source | Ark outputs, Lightning invoices, Bitcoin transfers and exit controls. Keep the Ark database backup separately. |
| Spark | The Breez Spark SDK with an API key | Lightning, Bitcoin deposits, tokens, recovery and exit workflows. |
| Liquid | Liquid Wallet Kit and a Liquid Electrum server | Confidential addresses, L-BTC, issued assets and PSET signing. SideSwap is optional for BTC ↔ L-BTC exchanges. |

For example, a Lightning invoice created under **Ark → Receive → Lightning** pays into Ark. Look for its receipt in Ark history. It will not create a Bitcoin UTXO in the regular Bitcoin account. Enable compatible networks for a BIP39 wallet in **Layer 2 Options**. [Connection and recovery details](ios/Docs/Networks.md).

## Moving from Android

Start with an encrypted full backup and keep the original device available. On iOS, use **Options → Backup / Restore → Restore**. Preview the file, check skipped entries, and compare wallet identities and receive addresses before using the restored accounts.

**A full backup has limits.** Device authentication, certificate approvals, live Payjoin sessions, the Spark API key and the active Ark database require separate handling. The [migration checklist](ios/Docs/Android-migration.md) explains what transfers, how to check the result, and when to stop.

## What has been verified

The [verification record](ios/PARITY.md) separates local tests, simulator coverage, device observations and outstanding provider checks. The December 2026 run included **283 Swift tests and two Rust tests**. Two additional live Electrum checks run only by explicit opt-in.

- **Android interoperability** — an encrypted backup round trip, an Android-signed PSBT accepted by Bitcoin Core, matching silent payment addresses and a matching message signature.
- **Private Bitcoin chain** — watch-only funding and offline signing, fee replacements, cancellations, multisig, and Payjoin proposals and fallback transactions. These checks use a separate Bitcoin Core process with peer connections disabled.
- **On-device testing** — a development-signed build launched on an iPhone 13. The local profile omitted NFC. Hardware signing, live provider recovery and background behavior need further device testing.
- **Bitcoin servers** — Bull Bitcoin reached certificate review directly and over Tor. SethForPrivacy timed out in the last live checks. See [network results](ios/PARITY.md#network) before interpreting a connection failure.

Two [platform differences](ios/PARITY.md#platform-differences) matter when comparing the apps. The standard iOS build uses Core NFC for compatible tags and lacks Android’s phone-to-phone card emulation. iOS can also suspend the app between sessions. Reopen it to check pending payments and time-sensitive recovery operations.

## Working on the port

The app starts in [IbisWalletApp.swift](ios/Launcher/IbisWalletApp.swift). The local [IbisKit package](ios/Package.swift) contains the views, wallet model, storage, network clients and transaction logic. The small [app/](app/) tree holds Android resources, navigation definitions and test vectors used for comparison. Keep it alongside `ios/` when building and testing. [Implementation map](ios/Docs/Architecture.md) · [Contributing](CONTRIBUTING.md)

For a first verification run, use Rust stable through rustup alongside Xcode and Python 3. Run these commands from the repository root.

```sh
cd ios
bash Tools/Verify.sh
```

The script checks translations, property lists and package pins, builds the local Payjoin test mailbox and runs the Rust and Swift suites. [Additional test options](ios/README.md#verification) cover Bitcoin Core, the simulator and opt-in network checks.

## Credits and license

Based on [aeon’s Ibis Wallet](https://github.com/aeonBTC/IbisWallet). Distributed under the [MIT License](LICENSE). The linked wallet SDKs and other dependencies retain their respective licenses.
