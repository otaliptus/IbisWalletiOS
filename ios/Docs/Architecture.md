# How the iOS app works

[Build and test](../README.md) · [Wallet behavior](Wallet-guide.md) · [Network choices](Networks.md) · [Evidence and open checks](../PARITY.md)

The Xcode application is a thin launcher. Most code belongs to the local [IbisKit Swift package](../Package.swift). The package also runs on macOS so transaction logic, file formats and local network fixtures can be tested independently of a simulator. iOS-only views and SDK integrations need the Xcode targets.

## Follow an action from the screen to the wallet

| Step | Start reading here | Responsibility |
| --- | --- | --- |
| App startup | [IbisWalletApp](../Launcher/IbisWalletApp.swift) → [IbisRootView](../Core/Views/IbisRootView.swift) | Create the root view, handle lifecycle and show setup, lock or wallet UI. |
| Navigation and state | [WalletModel](../Core/Services/WalletModel.swift) → [WalletTabs](../Core/Views/WalletTabs.swift) | Select the current profile, wallet, network, tab and review. Services extend the model by feature. |
| Local state | [Profile](../Core/Storage/Profile.swift) → [Vault](../Core/Storage/Vault.swift) | Persist the wallet records and preferences belonging to the unlocked session. |
| Connections | [ServerConnection](../Core/Services/ServerConnection.swift) → [ServerPlan](../Core/Networking/ServerPlan.swift) → [BitcoinServer](../Core/Networking/BitcoinServer.swift) | Choose eligible servers, establish a route, review TLS identity and run wallet sync. |
| Transaction work | [BitcoinWallet](../Core/Bitcoin/BitcoinWallet.swift) → [TransactionReview](../Core/Bitcoin/TransactionReview.swift) | Build and inspect transactions, integrate returned signatures and check that reviewed outputs still match. |
| Other services | [Layers](../Core/Layers/) · [Lightning](../Core/Lightning/) · [Swaps](../Core/Swaps/) | Adapt Liquid Wallet Kit, Bark, Breez Spark, remote nodes and SideSwap to the corresponding screens. |

### Why a wallet switch resets the screen

`WalletModel.activate` disconnects the previous network, clears transient drafts and selects an available network for the new wallet. A remote node’s Bitcoin tab belongs to the node. [LayerAvailability](../Core/Storage/LayerAvailability.swift) prevents a hidden node from falling through to a local Bitcoin account.

[Connection](../Core/Services/Connection.swift) rotates the connection identifier when disconnecting. Results that come back after a wallet switch must still belong to the current connection before updating the screen. This matters when an SDK finishes a request after cancellation.

### Why there are two save paths

`WalletModel.save()` queues a snapshot behind earlier writes. `commit(_:)` waits for outstanding writes and checks the session and profile revision before accepting an operation. It can reject a stale revision if synchronization updated the wallet while the write was in progress. For actions that promise persistence before returning success, trace the commit path and its failure handling.

## Example 1 · A Bitcoin payment with an external signer

1. [WalletLinks](../Core/Services/WalletLinks.swift) previews an incoming request. [PaymentRequest](../Core/Bitcoin/PaymentRequest.swift) parses its fields. [PaymentRoute](../Core/Bitcoin/PaymentRoute.swift) identifies available ways to pay.
2. [SendView](../Core/Views/SendView.swift) collects recipients. [CoinPolicy](../Core/Bitcoin/CoinPolicy.swift) and [CoinReservations](../Core/Storage/CoinReservations.swift) help determine which outputs can be selected.
3. [ReviewView](../Core/Views/ReviewView.swift) presents inputs, outputs, fees and signature progress. [PSBTEncoding](../Core/Bitcoin/PSBTEncoding.swift) controls the exported payload. A compact export can omit previous transactions while the coordinator keeps its full proposal.
4. The signer uses [OfflineSigner](../Core/Bitcoin/OfflineSigner.swift). A returned file goes through [TransactionFile](../Core/Bitcoin/TransactionFile.swift) and the transaction review. Adding signatures is distinct from broadcasting.
5. [BitcoinCoreTests](../Tests/BitcoinCoreTests.swift) exercises the path from an imported public account to a confirmed return transaction on a private chain. [LocalSpendingTests](../UITests/LocalSpendingTests.swift) covers the UI with a local server.

## Example 2 · Why an Electrum probe differs from a sync

[ElectrumConnectionTest](../Core/Networking/ElectrumConnectionTest.swift) tests one edited endpoint. A new TLS certificate returns a review state before any wallet query. An approved connection can request a version and header tip. Regular sync goes through the wallet’s server plan and can query wallet history.

[Route](../Core/Networking/Route.swift) configures direct or SOCKS routing. [EmbeddedTor](../Core/Networking/EmbeddedTor.swift) keeps the native argument vector alive through `tor_run_main` and shares one process. A temporary probe releases its own lease. Only the last release disables networking. When updating Tor, check [startup and lease tests](../Tests/EmbeddedTorTests.swift) and [hostname forwarding](../Tests/ElectrumProviderTests.swift).

## Example 3 · Payjoin across an app restart

[PayjoinService](../Core/Services/PayjoinService.swift) creates and resumes sessions. [PayjoinWorker](../Core/Services/PayjoinWorker.swift) coordinates polling. [PayjoinReview](../Core/Payjoin/PayjoinReview.swift) checks the payment against the proposal. [PayjoinSession](../Core/Payjoin/PayjoinSession.swift) holds the state needed to continue. The [Rust adapter](../PayjoinKit/README.md) supplies the protocol state machines. Swift owns the network requests, user decisions and local persistence.

A lost response can leave the result of a submission unknown. Keep that state distinct from a definite rejection. Reconcile history before retrying. Session event logs contain private material and are excluded from portable backups.

## Where data lives

The [vault writer](../Core/Storage/Vault.swift) encrypts the profile before writing it atomically. On iOS it requests complete file protection. [DeviceKeychain](../Core/Storage/AccessControl.swift) stores the access policy locally with synchronization disabled. The vault directory and separate provider directories are marked for exclusion from device backups. The app’s **Backup / Restore** feature uses its own portable format.

| Data | Owner | Portability |
| --- | --- | --- |
| Wallet records and settings | [Vault](../Core/Storage/Vault.swift), [access controls](../Core/Storage/AccessControl.swift) | The device session is local. The [Android backup codec](../Core/Storage/WalletBackup.swift) exports a selected subset. |
| SDK databases and recovery state | Provider directories created by the vault, [Ark database](../Core/Storage/ArkDatabase.swift), [Spark recovery](../Core/Layers/SparkRecovery.swift) | Follow the [separate recovery steps](Android-migration.md). |
| Android comparison inputs | Repository `app/src/` and [TestVectors](../TestVectors/) | Resource importers, storyboard coverage and package tests read them. They are independent of any installed wallet. |
| Simulator examples | [UI tests](../UITests/), [preview scenes](../Tools/Storyboard/Scenes/) | Use disposable state. The [storyboard tools](../Tools/Storyboard/README.md) distinguish test captures from synthetic previews. |

When changing a feature, find its screen in the storyboard, follow the linked view into its service, and run the test closest to the behavior. The [verification record](../PARITY.md#test-coverage) lists the integration gaps that a local test alone cannot settle.
