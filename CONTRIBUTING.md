# Working on Ibis Wallet for iOS

Start with the [build guide](ios/README.md) and [implementation map](ios/Docs/Architecture.md). The [Android app](https://github.com/aeonBTC/IbisWallet) is the reference for terminology, backup formats and signing behavior. The local `app/` tree is a comparison fixture. It contains only the Android inputs this repo needs.

## Before changing a flow

1. Open `ios/Storyboard/index.html` locally and search for the feature or Android route. **Find in source** gives you the SwiftUI names. Check [known differences](ios/PARITY.md#platform-differences) before assuming a missing control is a regression.
2. Reproduce the behavior with a disposable wallet. Record which account, network and connection state were active. Separate an unavailable provider from a local parsing, signing or UI failure.
3. Add a focused test for the expected result and the most relevant failure path. For example, a mismatched signed PSBT should leave the original review usable. A cancelled connection test should preserve the wallet’s connection.
4. Keep generated files and their sources together. If a change affects a screen, update its storyboard entry and check the guide at phone width.

## Choose a test

Run commands from `ios/`.

| Change | Useful check |
| --- | --- |
| Parsing, derivation, backup or transaction logic | `swift test --filter BackupTests` or the corresponding class under [Tests](ios/Tests/) |
| BDK transaction construction or signing | `IBIS_REGTEST=1 bash Tools/Verify.sh` with Bitcoin Core tools available |
| Payjoin Rust code | [Rebuild the XCFramework](ios/PayjoinKit/README.md), then run the Swift mailbox exchange |
| SDK integration or screen behavior | `IBIS_SIMULATOR="iPhone 17" bash Tools/Verify.sh` with a locally installed simulator name |
| Translations | Update [source tables](ios/Tools/Translations/), run `python3 -B Tools/ImportResources.py --translations` and `python3 -B Tools/Localization.py --check` |
| Xcode targets or build settings | Change [project.yml](ios/project.yml), run `bash Tools/GenerateProject.sh` and inspect the generated project diff |
| Screens or navigation | `node Tools/Storyboard/validate.mjs` and [capture instructions](ios/Tools/Storyboard/README.md) |

## What to include in a change

Explain the behavior before and after, how it compares with Android, the tests actually run and any checks still requiring hardware or a service account. Label simulator captures and synthetic balances clearly. For a network regression include the connection mode, whether certificate review appeared and whether cancellation worked.

Use public examples or generated test fixtures. Keep recovery words from real wallets, seed QR codes, pairing links, credentials, signing files, event logs, private backups, crash reports and personal recordings out of commits and issue reports. Check staged changes with `git diff --cached --stat` and `git diff --cached --check` before committing.
