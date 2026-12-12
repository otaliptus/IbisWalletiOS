# Using Ibis on iPhone and iPad

[Build the app](../README.md) · [Move from Android](Android-migration.md) · [Network setup](Networks.md) · [Device checklist](../PHONE-TEST.md)

This guide follows the English controls. On a first launch, choose your language and continue to **No Wallet**. Open the menu at the top left for setup, servers, security and tools. Inside a wallet, the bottom tabs switch between **Receive**, **Balance** and **Send**. The account name selects the wallet. The network row selects which balance you are looking at.

[Wallet setup](#choose-a-wallet) · [Receiving](#receive-and-find-a-payment) · [Spending](#spend-and-review) · [External signing](#offline-and-multisig-signing) · [Pending transactions](#a-payment-is-still-pending) · [Locks and data](#locks-and-local-data)

> Use disposable test data in this development build. Leave recording and screen sharing off during setup, backup, unlock and signing. The app switcher cover does not hide a foreground screen recording.

## Choose a wallet

| What you have | Start here | What stays on this device |
| --- | --- | --- |
| No keys yet | **Generate Wallet** | The new wallet can sign. Record its recovery information before saving. |
| A seed, private key or account export | **Import Wallet** | Signing depends on which private keys you import. A public account key can derive addresses and prepare payments. |
| A separate hardware signer | **Import Wallet** with a public account or descriptor | The phone can coordinate transactions. Keep the signing key on the signer. |
| Several cosigners | **Multisig** | The policy defines how many signatures each input needs. Only matching local private keys can sign here. |
| An Android full backup | **Backup / Restore → Restore** | Preview the wallets and settings first. Follow the [migration checklist](Android-migration.md). |
| An existing Lightning node | **Import Wallet → Lightning node** | The node or connected account controls its funds. See [node setup](Networks.md#lightning-nodes). |

### Generate or import

Before saving a generated wallet, check the **Master fingerprint** and record the recovery words. A passphrase affects the fingerprint. **SeedQR** encodes only the words, so record the passphrase separately. The clipboard copy from **Copy seed phrase** expires after one minute.

**Regenerate** clears the backup checkmark. The same dice rolls reproduce the same words. If you supplied dice rolls, return to the previous step to enter a new sequence.

**Import Wallet** accepts typed input, a file in Files, a QR scan or a photo. When importing a hardware wallet, select the intended script type first. Some exports contain multiple accounts. Check the master fingerprint, account path and first receive address on the signer. For a multisig wallet also check every cosigner and the signing threshold. Keep seed and private key material out of cloud folders and photo libraries.

If the restored fingerprint or first address differs, check the passphrase, script type, account number and derivation path before connecting.

### Multisig

**Multisig → Review** and **Key material → Multisig** show three receive addresses and the first change address. Compare them on a separate signer. Under **Wallet configuration**, export the public descriptor pair, a single BIP 389 descriptor, or a BSMS file. Caravan JSON is available for sorted legacy and SegWit wallets. Imported multisig descriptors are rebuilt from their keys and policy, including recalculating the checksum. These public files reveal wallet activity and cannot replace private key backups.

When importing a configuration, you can attach a matching local signer from an existing seed wallet, a recovery phrase, or an account private key with its origin. Pasting several signers accepts one per line. All must match the configured keys. Check the local signer count before saving. Only the derived private account keys are stored in the multisig wallet.

## Receive and find a payment

1. Check the wallet name and network. Tap **Receive**. On Bitcoin, compare the address against the intended account or the separate signer.
2. Enter an amount if the request needs one. Check the unit. Decide whether the recipient of the request should see its label.
3. After connecting and synchronizing, return to **Balance**. Open the transaction to distinguish a pending receipt from a confirmed one.

On **Receive**, leave **Embed in QR** off to keep an address label local. Use **Save** for the address book. Turning embedding on adds the label to the QR, copy, share and NFC payloads. Ark and Spark also offer **Embed in invoice**. Labels in a shared request are visible to its recipients.

Tap a QR to enlarge it. The back and forward controls pause on one frame. Resume to continue cycling. If the camera is unavailable, you can import a QR image from Photos. Keep private key material out of your photo library.

In **Addresses**, search the entire selected group by address, label or exact index such as **#42**. **Used → Show all** expands the remaining history, including spent receive and change addresses. On Bitcoin, search for **sp** or **silent** to locate silent-payment outputs.

To transfer labels, open **Manage Wallets → Wallet settings → Labels**. Select the network or all networks, then export a file or choose **Show QR**. Import by scanning the animated BBQr, loading a file or pasting BIP 329 or CSV text. Check the preview and choose whether to apply output freeze changes. Use a file if the transfer exceeds 500 frames.

## Spend and review

<p>
  <img src="../Storyboard/images/test-chosen.png" width="29%" alt="UTXO selection with one test output selected">
  <img src="../Storyboard/images/test-batch.png" width="29%" alt="Two recipients in the Bitcoin send form">
  <img src="../Storyboard/images/test-review.png" width="29%" alt="Test review with recipient, change, inputs and fee">
</p>

1. Start from **Send**, or open **UTXOs** to select particular unspent outputs. Frozen outputs stay out of automatic selection.
2. Check the network, each recipient, the unit and the total. If a link offers multiple payment methods, choose which balance should pay it.
3. In **Review**, check the recipient outputs, change, selected inputs, fee and replacement policy. The next action depends on whether this device can sign.
4. After a submission, check the transaction history before retrying. A connection loss can leave the result unknown.

When an external payment link opens Ibis, review the destination and network before applying it to Send. A request can offer both Bitcoin and Lightning. When Ark or Spark is enabled, you can also use its balance to pay a regular Bitcoin address. Payjoin and silent payments require the Bitcoin wallet. Cancelling leaves the current draft unchanged. Confirm the final amount and fee separately before signing.

The Send form keeps recipients and amounts in memory across tab changes. Changing between BTC and sats converts complete entries. Changing the Spark asset clears the amount and Max for every recipient. Locking Ibis or opening another wallet clears the forms. Leaving a review discards its quote.

### How coin selection works

Each unspent transaction output (UTXO) is a coin you can select. You can spend several together. If the selected inputs exceed the recipient amount and fee, the review usually includes an output returning the difference to your wallet as change.

**Settings → Transactions** includes a change-first spending preference. Manual coin selection takes priority. For automatic spending, Ibis tries change first and falls back to the full set of eligible inputs if needed. Review all inputs before signing.

Search history with terms from the date, transaction ID, address or label, for example `April 14 26 coffee`. In the coin picker, search by outpoint, label, amount or status. **Select all** adds the visible eligible outputs. Selected totals are shown separately for each asset. Freezing an output prevents a new transaction from using it. A transaction already signed elsewhere can still spend it.

### Offline and multisig signing

A PSBT is a partially signed Bitcoin transaction. The **coordinator** prepares a payment and collects signatures. The **signer** checks the proposal and returns a signature. The coordinator can be watch-only.

| Step | On the coordinator | On the signer |
| --- | --- | --- |
| Prepare | Leave the payment review open and export the PSBT. Use **Resume signing** if the saved draft is interrupted. | Select the account matching the proposal. |
| Check | Keep the original proposal for comparison. | Open **Send → Sign PSBT**. Check every output, input and fee. Confirm the review, sign and export. |
| Combine | Scan, import the file or paste the signed result into the same review. Repeat for additional cosigners. | The offline signing screen exports the result without broadcasting. |
| Submit | Review the combined transaction and confirm broadcast separately. | No further action is needed on the offline signer. |

Keep **Include previous transactions** on when moving a PSBT between Ibis devices. A fresh offline signer can need the original transaction even for SegWit inputs. If a hardware signer supports a compact payload, turn the switch off to reduce the file or QR size. Ibis keeps the original proposal for combining signatures.

In an open review, choose **Paste Signed Transaction**, enter the signed PSBT in Base64 or the raw transaction in hexadecimal and tap **Combine**. Scan and Files returns use the same checks. **Signatures** shows progress for the least-signed input on a multisig proposal. A duplicate or mismatched return leaves the current proposal intact. Broadcasting is a separate confirmation.

Files can open Bitcoin `.psbt`, `.txn` and `.rawtx` documents and Liquid `.pset` documents in Ibis. The app checks the bytes, including text encoded as hex or Base64, and asks which review to open. Cancel to leave the current network and draft unchanged. Opening the broadcast review still requires a separate broadcast confirmation.

For example, if one input has all three required signatures and another has two, the review shows **2 / 3**. A second copy of the same signature cannot advance that count. **Tools → Broadcast Transaction** accepts a signed PSBT or raw transaction and requires a separate review and confirmation.

You can [rehearse the full round trip locally](../PHONE-TEST.md#rehearse-a-payment-locally) with Bitcoin Core and disposable keys.

### A payment is still pending

| Goal | How Ibis handles it |
| --- | --- |
| Speed up an eligible outgoing transaction | **Speed up** prepares a replacement with a higher fee using replace-by-fee (RBF). |
| Try to cancel an outgoing payment | **Cancel transaction** offers a replacement paying your wallet or a custom destination. The original can still confirm first. |
| Speed up a spendable incoming payment | Child pays for parent (CPFP) spends an output from the pending transaction. The estimate uses the parent’s fee and size. If that fee is unknown, Ibis counts it as zero. Check any extra inputs needed to cover the child fee. |

## Locks and local data

**App lock** controls opening the profile. A wallet can have an additional lock. **Spending confirmation** protects actions that authorize spending. Check the owner unlock path with a disposable wallet before trying advanced controls.

In **Security**, enable **Randomize PIN pad** to shuffle the digits on unlock and confirmation screens. Positions stay fixed while you enter a PIN. The calculator keeps its usual layout.

**Clear Clipboard** affects only the last item copied by Ibis. The choices cover locking, closing, both, minimizing or disabling event-based clearing. New installs default to **On app close**. iOS [can terminate a suspended app without a callback](https://developer.apple.com/documentation/uikit/uiapplicationdelegate/applicationwillterminate(_:)). Use **When minimized** to clear earlier. Copies stay on this device and expire after one minute for sensitive items or five minutes for other items.

**Security → Duress PIN** prepares a separate Bitcoin wallet when a primary wallet exists and either an app PIN or biometrics is enabled. Generate or import the separate wallet and back it up independently. With duress and biometrics enabled, press **C** on the lock screen PIN pad to request biometric unlock. Removing the duress PIN deletes the separate profile. Keep at least one owner unlock method while the duress PIN is active.

> [!WARNING]
> The optional **Wipe PIN** requires an app PIN. It erases local profiles when entered on the lock screen or followed by **=** in calculator mode. This also applies to the last operand in a calculation. Calculator guesses do not count toward automatic erasure.

### Wallet maintenance

The optional **Birthday height** accepts a positive Bitcoin block height up to the known Bitcoin tip. Clear it to remove the override. Wallet removal requires checking the box for the named wallet and confirming **Delete**. Unresolved Ark exits still prevent deletion.

**Options → About → Donate** shows the same address as the Android app. Tap the QR to enlarge, hold it or tap the address to copy, or choose **Donate** to review the request. The amount is left blank.

For Payjoin, silent payments, other networks, provider recovery and connection errors, continue to [Networks and services](Networks.md).
