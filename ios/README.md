# Building Ibis Wallet for iOS

Ibis is a SwiftUI Bitcoin wallet for iPhone and iPad. This directory contains the Xcode app and the local IbisKit package. Run the commands below from this directory. Keep the adjacent `app/` directory for Android resources and comparison tests.

[Using Ibis](Docs/Wallet-guide.md) · [Android migration](Docs/Android-migration.md) · [Networks](Docs/Networks.md) · [Architecture](Docs/Architecture.md) · [Verification record](PARITY.md)

> The app starts offline but uses real networks when connected. Use a disposable wallet. The `IBIS_REGTEST` option below applies to automated tests only.

## Build

| Goal | Requirements |
| --- | --- |
| Browse the [storyboard](Storyboard/index.html) | A local checkout and a browser. Open `Storyboard/index.html` directly. |
| Build and run the iOS app | Apple Silicon Mac, Xcode 26.2 or newer and an installed iOS 18+ simulator runtime. The app supports iPhone and iPad. |
| Run Swift package tests | Full Xcode selected as the developer directory. The macOS package target requires macOS 15.5 or later. |
| Run the core verification script | Python 3, Rust stable via rustup and the Xcode tools. The local test servers need loopback sockets. |
| Validate transactions independently | `bitcoind` and `bitcoin-cli` on PATH. The app itself has no Bitcoin Core dependency. |
| Update generated files | XcodeGen 2.46 for the Xcode project. Node.js 18+ for the storyboard validator. The [Payjoin build](PayjoinKit/README.md) lists the Rust targets for rebuilding the binary. |

### Simulator

```sh
xcodebuild -version
xcrun simctl list devices available
open IbisWallet.xcodeproj
```

1. Allow package resolution to finish. First use may download large SDK archives. The project already references the local package. There is no separate Android or Gradle build step.
2. Select the **IbisWallet** scheme and an installed simulator. Run with **⌘R**. The first screen asks for language and appearance.
3. Continue to **No Wallet → Options → Tools → Decoder**. Enter `user@example.org`. The result should identify a Lightning address and display `https://example.org/.well-known/lnurlp/user` without opening a network connection.

If you received a separate simulator handoff archive, extract it and drag `Simulator/IbisWallet.app` onto a running simulator. That bundle is built for the simulator. The repository contains the sources for building your own copy.

### Physical device

Select your team under **Signing & Capabilities** and a bundle identifier available to it. The standard target declares NFC Tag Reading. Use an appropriate profile, select the paired device and run the scheme. Keep personal team IDs and provisioning files out of commits.

An NFC-free development variant must omit the NFC entitlement and usage description, including localized descriptions, and define `IBIS_NO_NFC` when compiling **IbisKit**. In that variant the app disables NFC actions and still supports QR, Files and paste. See the [device checklist](PHONE-TEST.md) for what to exercise after installation.

## Verification

Start with the command that matches the change. Review skipped tests in the output. Live services are opt-in.

| Command | What it checks |
| --- | --- |
| `swift test --filter BackupTests` | Android backup compatibility, partial restores and labels |
| `swift test --filter EmbeddedTorTests` | Offline Tor startup and shared connection lifetime |
| `swift test` | Swift package tests. The Payjoin exchange needs the mailbox binary. Regtest and public providers require their own switches. |
| `bash Tools/Verify.sh` | Translation coverage, plist syntax, matching SwiftPM pins, Rust tests, local mailbox build and the Swift suite |
| `IBIS_REGTEST=1 bash Tools/Verify.sh` | Adds independent Bitcoin Core transaction validation, including Payjoin and offline signing |
| `node Tools/Storyboard/validate.mjs` | Chapter links, images, controls and mapping to SwiftUI and Android routes |

### Bitcoin Core regtest

The tests create fresh data under `.build/` with peer networking disabled. To follow one payment through a watch-only coordinator and separate signer, run the focused test.

```sh
IBIS_REGTEST=1 swift test --filter BitcoinCoreTests.testWatchOnlyRoundTripWithOfflineSigner
```

It creates a test output, restores the coordinator, builds a Max payment, returns the signed PSBT and checks the confirmed result. See the [device walkthrough](PHONE-TEST.md#on-chain-watch-only-round-trip) for the corresponding screens.

### iOS model and interface tests

Choose a simulator name from `xcrun simctl list devices available`. Replace `iPhone 17` if your installation uses a different name. The verification script also accepts a simulator UUID.

```sh
IBIS_SIMULATOR="iPhone 17" bash Tools/Verify.sh
```

This runs the core checks, iOS tests and an unsigned Release build for a generic iOS device. To run only the Xcode tests, use the scheme directly.

```sh
xcodebuild -project IbisWallet.xcodeproj -scheme IbisWallet \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -parallel-testing-enabled NO test
```

The simulator suite creates an isolated storage directory and Keychain service for each test. It uses public test vectors, never a personal wallet. Avoid publishing test screenshots or logs from runs using private data.

### Live provider probes

The regular suite checks Tor startup offline and uses a loopback proxy to verify onion routing. To check the live providers from macOS, run either of the following optional tests. They stop at certificate review without sending wallet addresses or accepting certificates. The Bull Bitcoin test connects directly first, which exposes the Mac’s public IP address to Bull Bitcoin, then connects through Tor. The SethForPrivacy test always uses Tor. Provider outages can cause a timeout.

```sh
IBIS_TEST_ELECTRUM_PROVIDERS=1 swift test --filter testLiveBullBitcoinDirectAndOverTor
IBIS_TEST_ELECTRUM_PROVIDERS=1 swift test --filter testLiveSethForPrivacyOverTor
```

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| SwiftPM cannot resolve an SDK | Open the checked-in Xcode project with network access for the initial download. Compare `Package.resolved` with the workspace’s SwiftPM lockfile. Both are tracked. |
| A test cannot find the Android vectors | Check that `../app/src/test` is present next to the iOS checkout. The PSBT and BIP 352 tests use those exact paths. |
| Payjoin exchange is skipped | Run `bash Tools/Verify.sh` to build the test mailbox or follow the [standalone command](PayjoinKit/README.md). |
| Scheme or simulator is missing | Check `xcode-select -p`, the project path and the installed runtimes. Choose an available destination by UUID if names collide. |
| A device build fails at signing | Verify the team, bundle ID and NFC permissions. A successful unsigned Release build cannot be installed by itself. |
| A connection returns certificate review | The probe reached a TLS peer. Verify its identity separately. See [network troubleshooting](Docs/Networks.md#when-a-connection-fails). |

## Source map

[Follow a payment through the code](Docs/Architecture.md) for the main call paths and persistence rules.

### Updating a source build

The in-app [release checker](Core/Networking/AppRelease.swift) reads the upstream `aeonBTC/IbisWallet` release feed. A commit or release published only in `IbisWalletiOS` will not trigger its update notice. To update a clone, check `git status`, keep any local changes safe, pull the intended branch with `git pull --ff-only` and rebuild in Xcode. For an in-place device update, retain the same signing identity and bundle identifier. Keep independent recovery backups.

### Directory layout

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

### Storyboard

Open [Storyboard/index.html](Storyboard/index.html) in a browser. The guide runs offline and includes the path to each screen, its options, the outcomes of each action and links to related screens. Use **/** to search, the arrow keys to step between screens and **Esc** to return. Tap an image to enlarge it.

To compare implementations, search the guide for an Android route like `Screen.SignTransaction` or `sign_transaction`, or a SwiftUI type like `WalletTabs`. Expand **Find in source** at the bottom of a screen for the corresponding names.

The [Android comparison table](PARITY.md#eight-android-flows-checked-on-ios) links directly to the updated screens and their tests. The guide distinguishes simulator tests, synthetic SwiftUI previews and diagrams of private or conditional steps. The donation QR contains the project’s real Bitcoin address. Never pay an address or QR code shown in the guide. See [Storyboard tools](Tools/Storyboard/README.md) to check coverage or regenerate the linked PDF.
