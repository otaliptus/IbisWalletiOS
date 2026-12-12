# Moving a wallet from Android to iOS

[Wallet guide](Wallet-guide.md) · [Networks](Networks.md) · [Android compatibility tests](../PARITY.md#android-comparisons)

A full backup transfers selected wallet records and preferences. Importing a recovery phrase reconstructs keys but leaves labels, wallet settings and provider state behind. A public descriptor is useful for a watch-only comparison before you move any signing material.

> Keep the original Android installation, independent recovery material and any provider-specific backups available. Rehearse with disposable wallets first. Restoring a wallet requires no payment.

## 1. Inventory the Android wallet

For each account, note which network it uses, the script type, account path, signer fingerprint and an address at a known index. For multisig, also record the threshold, cosigners and descriptor policy. Keep this information private. Check for unfinished swaps, Payjoins, transfers or exits before changing devices.

| Item | How iOS handles it |
| --- | --- |
| Supported wallet records and account settings | The preview lists recognized wallets and counts skipped entries. Check the account and signer identities after import. |
| Labels and history metadata | Select these separately. **Restore labels only** updates an existing matching wallet without importing another set of credentials. Matching labels can be replaced. |
| App and server settings | Separate choices in the preview. Keep either unchecked to retain the current configuration. Check imported endpoints before connecting. |
| App PIN, biometric unlock and local certificate approvals | Set up access again on the iPhone. Verify each new certificate independently. |
| Ark | Export the encrypted Ark database separately. Keep the matching seed and passphrase. Check the exit state before rebuilding or removing a wallet. |
| Spark | Supply the API key separately and keep the provider’s recovery export. |
| Lightning nodes | Restored nodes start offline. Confirm the endpoint, account identity and authorization before connecting. |
| Active Payjoins, retry transactions and reserved inputs | These are local to the original installation. Resolve uncertain outcomes there before attempting another payment. |

## 2. Export and preview

1. On Android create an **encrypted full backup** for the test wallet. Transfer the file privately to a location available through Files. Treat the file and password as sensitive.
2. On iOS open **Options → Backup / Restore → Restore**. Select the file. Enter the backup password and choose **Preview**. Unencrypted files open directly in preview. The full-backup reader has a 16 MiB limit.
3. Compare the preview against your inventory. Deselect wallets, labels, app settings or server settings you want to leave unchanged. Investigate skipped or missing entries before proceeding.
4. Choose **Restore** and confirm. Existing matching wallets stay in place. A new wallet with a conflicting display name can receive a numbered suffix. Check identity by keys and addresses rather than by display name alone.

## 3. Check the result before spending

- Compare the first receive address **at the same index** and the master fingerprint on both devices. A fresh address can advance past labeled or reserved entries. In **Addresses**, search by index, for example `#0`.
- For multisig compare the full policy, local signer count, receive addresses and change address. A public configuration can derive addresses without granting any signing ability.
- Verify labels, frozen outputs, birthday height and expected network tabs. Review **Layer 2 Options → Networks for all wallets** if a saved network is hidden.
- Verify server identities, connect one account at a time and allow the relevant service to synchronize. Compare transaction history as well as balances. A cached balance alone does not demonstrate recovery.
- Recheck app and wallet locks on the iPhone. Make an independent backup of the resulting configuration before retiring an old installation.

**If an address differs**, stop. Compare the seed format, passphrase, derivation path, address type, account number and index. For a watch-only wallet, verify the exported descriptor branches. A difference in any of these can select a different account.

## Ark database recovery

For Ark, open **Recovery and backups → Ark database** and export an encrypted snapshot separately. The same seed and passphrase are required to restore it. Choose a folder in Files to keep the two most recent automatic snapshots. A fresh copy is required before advancing unilateral exits. Restoring disconnects Ark, disables automatic snapshots and refresh, and preserves the previous database for rollback. Reconnect and verify the wallet before using it. Never rely on a stale database as your only recovery method.

Use **Ark database → Rebuild session** to start a fresh off-chain database after saving a local checkpoint. Reconnect for mailbox recovery. The previous database remains accessible through **Switch back to previous database**. Keep an independent backup in Files. A pending or unverified unilateral exit blocks a rebuild and individual wallet deletion.

## Reproduce the compatibility checks

From the `ios/` directory, these tests use repository fixtures and disposable wallets.

```sh
swift test --filter BackupTests
swift test --filter TransactionFileTests.testAndroidOfflineSignerRoundTrip
```

Read [the backup merge rules](../Core/Storage/WalletBackup.swift), [backup tests](../Tests/BackupTests.swift) and [PSBT return tests](../Tests/TransactionFileTests.swift). The [remaining checks](../PARITY.md#what-still-needs-a-device-or-a-provider) include recovery against active provider accounts.
