# Testing on an iPhone

[Device setup](README.md#physical-device) · [Network setup](Docs/Networks.md) · [Verification record](PARITY.md)

## Offline check

The app starts offline. Start with **Tools → Decoder** and a public example such as `user@example.org`. Check that it displays a Lightning address, then edit the input and make sure the old result disappears. This step needs no wallet or funds.

For a wired preview on a Mac, connect the unlocked phone and open [QuickTime Player](https://support.apple.com/en-gb/guide/quicktime-player/qtp356b55534/mac). Choose **File → New Movie Recording**, open the menu beside Record and select the iPhone under **Camera**. Leave recording off. Tap on the phone and close the preview before entering credentials or approving payments. [Xcode UI tests](https://developer.apple.com/documentation/xcuiautomation) can exercise an isolated test app over the cable without screen sharing.

## Bitcoin server checks without funds

1. Open **Server Settings → Bitcoin** and use the pencil beside **SethForPrivacy (Tor)**. Tap **Test connection**. Cancel while Tor connects, then try again. A new TLS certificate should stop at review with an inline notice directing you to connect in Server Settings first. An unreachable server should return an error and leave the editor usable.
2. Dismiss the editor and repeat with **Bull Bitcoin**. Test it with **Use Tor** enabled. Only try a direct connection if you want the provider to see your IP address. Restore your original setting afterward.
3. Switch back to SethForPrivacy. The app should stay open through every switch. Testing a saved server should leave any existing wallet connection intact. There is no need to approve a new certificate, start a wallet sync or make a payment.

## Rehearse a payment locally

Before using any funds, run this test from the iOS directory on the Mac with `bitcoind` and `bitcoin-cli` on PATH. It creates a private test chain and exercises both sides of the signing workflow. You can complete this check without a phone or a funded account.

```sh
IBIS_REGTEST=1 swift test --filter BitcoinCoreTests.testWatchOnlyRoundTripWithOfflineSigner
```

## Optional mainnet checks

The build is under test. Skip these checks if you cannot afford to lose the test amount or cannot independently recover the receiving wallet. Use a fresh account and keep existing recovery words, pairing links, credentials and payment approvals off any shared screen. Never pay an example from the storyboard. See [Bitcoin wallet precautions](https://bitcoin.org/en/secure-your-wallet).

## Lightning receipt

Use a second wallet you control as the payer. Start with **100 sats** if the receiver accepts it. This is a suggested test budget, independent of provider minimums. Skip the payment if the provider requires more or the fees are unclear. Check the destination account and unit before creating the invoice.

| Receiver | Where to create the request |
| --- | --- |
| Existing NWC, LND or Core Lightning test account | **Import Wallet → Lightning node**. Connect privately with a dedicated test account. Select **Lightning → Receive → Create invoice** after entering the amount. |
| Spark | A new, backed-up BIP39 wallet with Spark enabled under **Layer 2 Options** needs a Breez API key. Choose **Open Spark → Connect**, select BTC, then **Receive → Type → Lightning invoice → Generate** with the amount filled in. |
| Ark | A new, backed-up BIP39 wallet with Ark enabled under **Layer 2 Options** needs a connected Ark service. Choose **Open Ark → Connect**, then **Receive → Lightning → Create invoice** with the amount filled in. |

1. Check the unit is sats, the request has the exact amount, the expiry is in the future and you recognize the receiving account. Check the receive fee in Ibis and the routing fee on the payer. For this trial, stop if the combined fees exceed 5 sats or if either wallet proposes opening a channel or depositing on-chain.
2. Pay the fresh invoice once. Verify the payer reports success and Ibis shows **Payment received** or one settled incoming payment. Compare the balance change with the invoice less any receive fee.
3. Relaunch Ibis, reconnect and check that the same payment appears once. If either side is pending or inconsistent, stop. Check both histories and the receiving service before attempting another payment. [Lightning Labs describes invoice settlement](https://docs.lightning.engineering/lightning-network-tools/lnd/receiving).
4. An optional return test uses a new, smaller invoice from the original payer. Keep enough for the quoted fee. Review and approve it yourself. A tiny balance may be below a provider's spending minimum. Do not top up just to complete the test.

## On-chain watch-only round trip

This separate test keeps the signing key on a trusted external signer. A watch-only account does not enable Spark or Ark.

1. On the signer, create and back up a fresh mainnet SegWit account. In Ibis choose **Import Wallet → Extended key → SegWit**. Import only the account public key, its master fingerprint and the matching path, typically `m/84'/0'/0'`. Keep the public key private too, since it reveals account activity.
2. Compare the entire first **Receive** address on both devices. In **Server Settings → Bitcoin**, connect to a trusted Electrum server and wait for sync. If shown a new TLS fingerprint, verify it independently with the operator. Stop on any mismatch.
3. From a separate funding wallet you control, send **5,000 sats** to that verified address. Use **500 sats per transaction** as an absolute fee ceiling for both legs. Skip the test if fees are higher or a high-fee warning appears. Wait for a confirmation. Reopen Ibis and verify the single deposit and balance.
4. Get a fresh Bitcoin return address from the funding wallet. In Ibis choose **Send → Max → Review**. Check one input, one output to that exact address and **output + network fee = 5,000 sats**. Leave **Include previous transactions** on. Export the PSBT. If interrupted, use **Send → Resume signing**.
5. Check every output, address and the fee independently on the signer. Sign only if they match. In the same Ibis review, use **Scan signed PSBT**, **Import file** or **Paste Signed Transaction → Combine**. Recheck the details. Only you should confirm **Broadcast**. If the result is unclear, check both histories before doing anything else.
6. After confirmation and sync, expect a zero balance in the watch-only account and the exact return amount in the funding wallet. Keep the signer and backups until the funds are accounted for. [Bitcoin payments are irreversible](https://bitcoin.org/en/you-need-to-know).

The [automated round trip](Tests/BitcoinCoreTests.swift) uses an isolated Bitcoin Core regtest node with networking disabled. It checks the public-key import, address match, 5,000-sat funding output, wallet reopen, Max, saved draft, offline signing, signed PSBT return, Bitcoin Core acceptance and confirmed receipt. It exercises no live provider.
