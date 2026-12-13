import BitcoinDevKit
import Foundation
import SQLite3
import XCTest
@testable import IbisKit

private final class AuditMemoryKeys: KeyStorage {
    var values = [String: Data]()
    func get(_ id: String, reason: String?) throws -> Data? { values[id] }
    func put(_ bytes: Data, id: String, biometric: Bool) throws { values[id] = bytes }
    func delete(_ id: String?) throws {
        if let id { values[id] = nil } else { values.removeAll() }
    }
}

final class AuditRegressionTests: XCTestCase {
    private let destination = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"

    // MARK: - C1: OfflineSigner CVE-2020-14199 & HASH160

    func testHash160MatchesBitcoinVector() {
        XCTAssertEqual(BitcoinEncoding.hash160(Data()).hex, "b472a266d0bd89c13706a4132ccfb16f7c3b9fcb")
    }

    func testOfflineSignerRejectsSegwitV0ForgedSecondInputWithoutNonWitnessUtxo() throws {
        let seed = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        let keys = try WalletSource.fromWords(seed, type: .segwit)
        let coordinator = try BitcoinWallet(source: keys)
        let a0 = try coordinator.receive(index: 0).address
        let a1 = try coordinator.receive(index: 1).address
        coordinator.recordBroadcast(try ElectrumChain(address: a0, value: 500_000, additionalAddresses: [a1]).funding)
        let coins = Set(coordinator.coins().map(\.id))
        XCTAssertEqual(coins.count, 2)
        let plan = try coordinator.prepare([Recipient(address: destination, amount: 400_000)], rate: 2,
                                           selected: coins, frozen: [], policy: CoinPolicy())
        let psbtBytes = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(plan.psbt)))

        // Strip nonWitnessUtxo (0x00) and bip32Derivation (0x06) from input 1 only,
        // leaving a forged witnessUtxo (0x01) — the exact CVE-2020-14199 Pass 1 payload.
        let tampered = try stripSecondInputNonWitness(psbtBytes)
        let signer = try BitcoinWallet(source: keys)
        let record = WalletRecord(name: "Offline", source: keys)
        let review = try OfflineSigner.review(tampered, wallet: signer.wallet)
        let session = OfflineSigner(walletID: record.id)
        XCTAssertThrowsError(try session.sign(review, using: signer, current: record)) { error in
            XCTAssertEqual(error as? WalletError, .signerNeedsParents)
        }
    }

    private func stripSecondInputNonWitness(_ bytes: Data) throws -> Data {
        var reader = BitcoinEncoding.Reader(bytes)
        let magic = try reader.take(5)
        XCTAssertEqual(magic, TransactionReview.psbtMagic)
        func readMap() throws -> [(Data, Data)] {
            var entries = [(Data, Data)]()
            while true {
                let keyLen = try reader.compact()
                if keyLen == 0 { return entries }
                let key = try reader.take(Int(keyLen))
                let val = try reader.sized(maximum: 1_000_000)
                entries.append((key, val))
            }
        }
        func writeMap(_ entries: [(Data, Data)]) -> Data {
            var out = Data()
            for (k, v) in entries { out += BitcoinEncoding.sized(k) + BitcoinEncoding.sized(v) }
            out.append(0)
            return out
        }
        let global = try readMap()
        let txBytes = try XCTUnwrap(global.first(where: { $0.0 == Data([0]) })?.1)
        let tx = try Transaction(transactionBytes: txBytes)
        let inputCount = tx.input().count
        let outputCount = tx.output().count
        var inputs = try (0..<inputCount).map { _ in try readMap() }
        let outputs = try (0..<outputCount).map { _ in try readMap() }
        // Remove nonWitnessUtxo (0x00) and bip32Derivation (0x06) on input 1, keeping witnessUtxo (0x01)
        inputs[1].removeAll { $0.0.first == 0x00 || $0.0.first == 0x06 }
        var rebuilt = magic + writeMap(global)
        for map in inputs { rebuilt += writeMap(map) }
        for map in outputs { rebuilt += writeMap(map) }
        return rebuilt
    }

    // MARK: - H1: TorPool failure recovery and cancellation

    func testTorPoolClearsFailedBootstrapAndCancelsWaiters() async throws {
        actor State {
            var attempts = 0
            var pauses = 0
            func connect() throws -> Route {
                attempts += 1
                if attempts == 1 { throw WalletError.network }
                return Route(proxy: "127.0.0.1:9050")
            }
            func pause() { pauses += 1 }
            func counts() -> (Int, Int) { (attempts, pauses) }
        }
        let state = State()
        let pool = TorPool(connect: { try await state.connect() }, pause: { await state.pause() })
        let a = UUID(), b = UUID()
        do {
            _ = try await pool.route(for: a)
            XCTFail("First attempt should fail")
        } catch {}
        // Even before `a` releases, a retry on `b` must not receive the cached failure forever.
        let route = try await pool.route(for: b)
        XCTAssertEqual(route, Route(proxy: "127.0.0.1:9050"))
        await pool.release(a)
        await pool.release(b)
        let (attempts, pauses) = await state.counts()
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(pauses, 1)
    }

    // MARK: - H3, M5, M6, M7: Multisig & SLIP-132 Import

    func testColdcardP2WSHP2SHAndPerCosignerDerivationsAndUnsortedJSON() throws {
        let phrases = try ["A", "B"].map { try RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: $0) }
        let nested0 = try phrases[0].account(path: "m/48'/0'/0'/1'")
        let nested1 = try phrases[1].account(path: "m/48'/0'/1'/1'")
        let coldcard = """
        Name: Public Vault
        Policy: 2 of 2
        Format: P2WSH-P2SH
        Derivation: m/48'/0'/0'/1'
        \(nested0.fingerprint): \(nested0.xpub)
        Derivation: m/48'/0'/1'/1'
        \(nested1.fingerprint): \(nested1.xpub)
        """
        let imported = try MultisigImport.parse(coldcard)
        let expected = try MultisigScript.nested.source(threshold: 2, accounts: [nested0, nested1], sorted: true, signers: [])
        XCTAssertEqual(imported.source, expected)
        XCTAssertEqual(imported.accounts.map(\.path), ["m/48'/0'/0'/1'", "m/48'/0'/1'/1'"])

        let jsonObj: [String: Any] = [
            "name": "Unsorted",
            "policy": "2 of 2",
            "addressType": "P2SH_WSH",
            "policyType": "unsorted",
            "keys": [
                ["xfp": nested1.fingerprint, "xpub": nested1.xpub],
                ["xfp": nested0.fingerprint, "xpub": nested0.xpub],
            ],
        ]
        let jsonData = try JSONSerialization.data(withJSONObject: jsonObj)
        let parsedJSON = try MultisigImport.parse(String(decoding: jsonData, as: UTF8.self))
        let expectedUnsorted = try MultisigScript.nested.source(
            threshold: 2,
            accounts: [
                try .watch(nested1.xpub, fingerprint: nested1.fingerprint, path: MultisigScript.nested.path()),
                try .watch(nested0.xpub, fingerprint: nested0.fingerprint, path: MultisigScript.nested.path()),
            ],
            sorted: false,
            signers: []
        )
        XCTAssertEqual(parsedJSON.source, expectedUnsorted)

        // M7: Reject uppercase SLIP-132 multisig keys (Ypub/Zpub) in single-sig ImportedAccount
        let rawXpub = try Base58Check.decode(nested0.xpub)
        let zpub = Base58Check.encode(Data([0x02, 0xaa, 0x7e, 0xd3]) + rawXpub.dropFirst(4))
        let ypub = Base58Check.encode(Data([0x02, 0x95, 0xb4, 0x3f]) + rawXpub.dropFirst(4))
        XCTAssertThrowsError(try ImportedAccount(zpub, preferred: .segwit))
        XCTAssertThrowsError(try ImportedAccount(ypub, preferred: .nested))
    }

    // MARK: - H4, H5, H6: Silent Payment Auto-Selection, Weight & CPFP Top-Up

    func testAutoSelectionSkipsSilentUTXOsAndPricesSilentWeightCorrectly() throws {
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: "sp-auto")
        let receiver = try SilentReceiver(phrase: phrase)
        let sender = try BitcoinWallet(source: try .fromWords(RecoveryPhrase(SeedPhraseTests.mnemonic), type: .taproot))
        let senderAddr = try sender.receive(index: 0).address
        sender.recordBroadcast(try ElectrumChain(address: senderAddr, value: 100_000).funding)
        let built = try sender.prepare([Recipient(address: receiver.address.value, amount: 60_000)],
                                       rate: 2, selected: [], frozen: [], policy: CoinPolicy())
        let signed = try sender.sign(built)
        let funding = try Transaction(transactionBytes: XCTUnwrap(signed.raw))
        let prevout = try XCTUnwrap(sender.coins().first)
        let curve = try Curve()
        let point = try XCTUnwrap(SilentPayment.publicInput(prevout: prevout.script,
                                                            scriptSig: funding.input()[0].scriptSig.toBytes(),
                                                            witness: funding.input()[0].witness, curve: curve))
        let tweak = try SilentPayment.tweakKey(publicKeys: [point], outpoints: [prevout.id], curve: curve)
        var ledger = SilentLedger()
        try ledger.receive(funding, item: SilentHistoryItem(txid: signed.txid, tweak: tweak.hex, height: 900_000),
                           receiver: receiver, date: nil)
        let silentCoin = try XCTUnwrap(ledger.spendable.first)

        let wallet = try BitcoinWallet(source: try .fromWords(phrase, type: .segwit), silent: ledger)
        let addr = try wallet.receive(index: 0).address
        wallet.recordBroadcast(try ElectrumChain(address: addr, value: 100_000).funding)

        // H4: Automatic spend of 20,000 sats must NOT force-include the Silent Payment UTXO.
        let autoReview = try wallet.prepare([Recipient(address: destination, amount: 20_000)],
                                            rate: 2, selected: [], frozen: [], policy: CoinPolicy())
        XCTAssertFalse(autoReview.inputs.contains(silentCoin.id))

        // H5: Spending the Silent Payment UTXO directly should price witness satisfaction at ~66 wu, not 230 wu.
        let silentReview = try wallet.prepare([Recipient(address: destination, amount: nil)],
                                              rate: 10, selected: [silentCoin.id], frozen: [], policy: CoinPolicy())
        let signedSilent = try wallet.sign(silentReview)
        let fee = try XCTUnwrap(signedSilent.fee)
        // Actual 1-in P2TR + 1-out P2PKH tx is ~103 vB -> ~1030 sats at 10 sat/vB (buggy weight charged ~1440 sats).
        XCTAssertLessThan(fee, 1_200)
    }

    func testCPFPTopUpSelectsMinimalConfirmedExtraCoin() throws {
        let seed = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        let engine = try BitcoinWallet(source: try .fromWords(seed, type: .segwit))
        let a0 = try engine.receive(index: 0).address
        let a1 = try engine.receive(index: 1).address
        let a2 = try engine.receive(index: 2).address
        let a3 = try engine.receive(index: 3).address
        let parentTx = try ElectrumChain(address: a0, value: 500).funding
        engine.recordBroadcast(parentTx)
        engine.recordBroadcast(try ElectrumChain(address: a1, value: 50_000, additionalAddresses: [a2, a3]).funding)
        XCTAssertEqual(engine.coins().count, 4)
        let review = try engine.bump(parentTx.computeTxid().description, action: .child, rate: 5,
                                     frozen: [], policy: CoinPolicy())
        // Should pick parent + only 1 top-up coin (2 total), never sweeping all 4 UTXOs.
        XCTAssertEqual(review.inputs.count, 2)
    }

    // MARK: - H7: Ark Exit Safety Includes Rollback

    func testArkExitSafetyChecksRollback() throws {
        let seed = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        var record = WalletRecord(name: "Ark", source: try .fromWords(seed, type: .segwit))
        var exiting = ArkSnapshot()
        exiting.exitSafety = ArkExitSafety(pending: true, claimable: false, unknown: false)
        record.arkSnapshot = exiting
        record.switchArkDatabase(to: UUID(), state: ArkSnapshot(), sidecars: nil, canRollback: true)
        XCTAssertThrowsError(try record.requireSettledExits()) { error in
            XCTAssertEqual(error as? WalletError, .arkExitPending)
        }
    }

    // MARK: - H10, M13, M15: Vault Reinstall Reset, PIN Backoff, Calculator

    func testVaultResetsOrphanedKeychainOnFreshSandboxAndEnforcesSpendWalletBackoff() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keys = AuditMemoryKeys()
        let vault = Vault(directory: folder, keys: keys)
        let opened = try await vault.openAutomatic()
        let first = try XCTUnwrap(opened)
        try await vault.configure(.pin("111111"), session: first.session)
        try await vault.configure(.cloak("222222"), session: first.session)

        // M13: Spend PIN and Wallet PIN enforce lockout after 5 wrong guesses.
        let spendEnv = try PINEnvelope.verifier("333333")
        let walletID = UUID()
        let walletEnv = try PINEnvelope.verifier("444444")
        for _ in 0..<5 {
            let okSpend = try await vault.verifySpendPIN("999999", expected: spendEnv, session: first.session)
            let okWallet = try await vault.verifyWalletPIN("999999", walletID: walletID, expected: walletEnv, session: first.session)
            XCTAssertFalse(okSpend)
            XCTAssertFalse(okWallet)
        }
        let lockedSpend = try await vault.verifySpendPIN("333333", expected: spendEnv, session: first.session)
        let lockedWallet = try await vault.verifyWalletPIN("444444", walletID: walletID, expected: walletEnv, session: first.session)
        XCTAssertFalse(lockedSpend)
        XCTAssertFalse(lockedWallet)

        // M15: Ordinary calculator inputs (short/decimal) must not trigger cloak lockout.
        await vault.lock()
        for ordinary in ["3", "0.25", "12", "-5", "7", "99"] {
            let hit = try await vault.checkCloak(ordinary)
            XCTAssertFalse(hit)
        }
        let cloakOpened = try await vault.checkCloak("222222")
        XCTAssertTrue(cloakOpened)

        // M15: Bare `=` clears typed buffer.
        var calc = Calculator()
        _ = calc.press("1")
        _ = calc.press("2")
        XCTAssertEqual(calc.press("="), "12")
        XCTAssertNil(calc.press("="))

        // H10: Simulating iOS uninstall (wiping sandbox directory while Keychain survives) recovers cleanly.
        try FileManager.default.removeItem(at: folder)
        let reinstalled = Vault(directory: folder, keys: keys)
        let config = try await reinstalled.configuration()
        XCTAssertFalse(config.hasPIN)
        XCTAssertFalse(config.cloak)
        let auto = try await reinstalled.openAutomatic()
        XCTAssertNotNil(auto)
    }

    // MARK: - M3, M21, M23: Trailing-Dot Onion Rejection, IPv6, ws://.onion NWC

    func testTrailingDotOnionRejectedAndIPv6AndOnionNWCAccepted() throws {
        XCTAssertThrowsError(try Route.direct.validate(XCTUnwrap(URL(string: "https://hidden.onion./pay"))))
        XCTAssertThrowsError(try ServiceHost.base("https://hidden.onion."))
        XCTAssertThrowsError(try NodeConfiguration(type: .lnd, host: "hidden.onion.", port: 8080).baseURL())

        let ipv6 = try NodeConfiguration(type: .lnd, host: "::1", port: 8080, useTls: false).baseURL()
        XCTAssertEqual(ipv6.absoluteString, "http://[::1]:8080")
        let bracketed = try NodeConfiguration(type: .lnd, host: "[fd00::1]", port: 8080, useTls: true).baseURL()
        XCTAssertEqual(bracketed.absoluteString, "https://[fd00::1]:8080")

        let secret = Data(repeating: 7, count: 32)
        let peer = try Curve().publicKey(secret).dropFirst()
        let onionNWC = "nostr+walletconnect://\(peer.hex)?relay=ws://relay.onion&secret=\(secret.hex)"
        let parsed = try NWCConnection(onionNWC)
        XCTAssertEqual(parsed.relays.first?.scheme, "ws")
        let clearPlainNWC = "nostr+walletconnect://\(peer.hex)?relay=ws://relay.example.com&secret=\(secret.hex)"
        XCTAssertThrowsError(try NWCConnection(clearPlainNWC))
    }

    // MARK: - M9: Batch Cancellation RBF Fee Validation

    func testBatchCancellationPassesValidateFee() throws {
        let seed = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        let engine = try BitcoinWallet(source: try .fromWords(seed, type: .segwit))
        let receive = try engine.receive(index: 0).address
        engine.recordBroadcast(try ElectrumChain(address: receive, value: 500_000).funding)
        // 40-output batch at 10 sat/vB (~1,400 vB -> ~14,000 sat fee)
        let recipients = try (0..<40).map { i in
            Recipient(address: try engine.receive(index: UInt32(i + 1)).address, amount: 2_000)
        }
        let external = [Recipient(address: destination, amount: 2_000)] + recipients.dropFirst()
        let batch = try engine.prepare(external, rate: 10, selected: [], frozen: [], policy: CoinPolicy())
        let signedBatch = try engine.sign(batch)
        engine.recordBroadcast(try Transaction(transactionBytes: XCTUnwrap(signedBatch.raw)))
        // Cancel at 11 sat/vB -> 1-in-1-out (~110 vB) pays ~14,110 sats (> 10x of 1,210 sats)
        let cancel = try engine.bump(signedBatch.txid, action: .cancel, rate: 11, frozen: [], policy: CoinPolicy())
        let signedCancel = try engine.sign(cancel)
        XCTAssertTrue(signedCancel.finalized)
        try engine.validateSpend(signedCancel, frozen: [])
    }

    // MARK: - M10 & L7: Multi-Label Shuffled Silent RBF & Non-Reused Label IDs

    func testSilentLabelIDsNeverReuseDeletedIndexAndShuffledRBFWorks() throws {
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: "sp-labels")
        let receiver = try SilentReceiver(phrase: phrase)
        var ledger = SilentLedger()
        try ledger.addLabel("First", receiver: receiver)
        XCTAssertEqual(ledger.labels.map(\.id), [1])
        try ledger.delete(1)
        try ledger.addLabel("Second", receiver: receiver)
        XCTAssertEqual(ledger.labels.map(\.id), [2])

        // Shuffled multi-label outputs sharing the same B_scan
        let l1 = try receiver.labeled(1).value
        let l2 = try receiver.labeled(2).value
        let sender = try BitcoinWallet(source: try .fromWords(RecoveryPhrase(SeedPhraseTests.mnemonic), type: .segwit))
        sender.recordBroadcast(try ElectrumChain(address: try sender.receive(index: 0).address, value: 60_000).funding)
        let review = try sender.prepare([Recipient(address: l1, amount: 15_000), Recipient(address: l2, amount: 18_000)],
                                        rate: 2, selected: [], frozen: [], policy: CoinPolicy())
        let signed = try sender.sign(review)
        let originalTx = try Transaction(transactionBytes: XCTUnwrap(signed.raw))
        sender.recordBroadcast(originalTx)
        // Add a second input and rebuild replacement with both outputs (regardless of BDK output shuffle).
        sender.recordBroadcast(try ElectrumChain(address: try sender.receive(index: 1).address, value: 80_000).funding)
        let scratch = try sender.replacementWallet(for: originalTx.computeTxid())
        let allInputs = Set(scratch.coins().map(\.id))
        XCTAssertEqual(allInputs.count, 2)
        let oneTimes = signed.silentRecipients.keys.sorted()
        XCTAssertEqual(oneTimes.count, 2)
        let template = try scratch.prepare([
            Recipient(address: oneTimes[0], amount: 15_000),
            Recipient(address: oneTimes[1], amount: 18_000),
        ], rate: 10, selected: allInputs, frozen: [], policy: CoinPolicy())
        let rebuilt = try sender.rebuildSilentReplacement(template, original: originalTx, destinations: signed.silentRecipients)
        XCTAssertEqual(rebuilt.silentRecipients.count, 2)
        XCTAssertEqual(Set(rebuilt.silentRecipients.values), [l1, l2])
        XCTAssertTrue(try sender.sign(rebuilt).finalized)

        // L12 + M10: Android destinationsForBump with uppercase txid and reversed order
        var record = WalletRecord(name: "Sender", source: sender.source)
        let reversedEntries: [[String: Any]] = [
            ["address": l2, "amountSats": UInt64(18_000)],
            ["address": l1, "amountSats": UInt64(15_000)],
        ]
        let extras: [String: Any] = ["walletSettings": ["silentPaymentDestinations": [signed.txid.uppercased(): reversedEntries]]]
        record.androidExtras = try JSONSerialization.data(withJSONObject: extras)
        let resolved = try record.destinationsForBump(signed.txid, in: sender)
        XCTAssertEqual(resolved, signed.silentRecipients)
    }

    // MARK: - M18, M19, L6, L8, L10, L11: Backups, BIP 322, PaymentRequest, HistorySearch

    func testBackupSilentLabelMergeAndExtremeTimestampsAndLiquidGap() throws {
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        let receiver = try SilentReceiver(phrase: phrase)
        var wallet = WalletRecord(name: "Main", source: try .fromWords(phrase, type: .segwit))
        wallet.created = Date(timeIntervalSince1970: 1e20) // extreme timestamp must not trap on export
        var ledger = SilentLedger()
        try ledger.addLabel("Work", receiver: receiver)
        wallet.silentLedger = ledger

        var profile = Profile()
        try profile.add(wallet)
        let data = try WalletBackup.encode(profile, password: nil)
        let contents = try WalletBackup.decode(data, password: "")

        // Label-only restore into existing wallet without silent labels must merge them.
        var existingProfile = Profile()
        let bareWallet = WalletRecord(name: "Main", source: try .fromWords(phrase, type: .segwit))
        try existingProfile.add(bareWallet)
        let merged = try contents.merging(into: existingProfile, selected: [], labelIDs: [try XCTUnwrap(contents.wallets.first?.id)], settings: false)
        XCTAssertEqual(merged.wallets.first?.silentLedger?.labels.map(\.name), ["Work"])

        // L11: Standalone Liquid watch-only gap limit export respects updated wallet.gap.
        var liquidWallet = WalletRecord(name: "Watch Liquid", source: .liquid("ct(slip77(0000000000000000000000000000000000000000000000000000000000000000),elwpkh(xpub661MyMwAqRbcFtXgS5sYJABqqG9YLmC4Q1Rdap9gSE8NqtwybGhePY2gZ29ESFjqJoCu1Rupje8YtGqsefD265TMg7usUDFdp6W1EGMcet8/0/*))"))
        liquidWallet.liquidGap = 20
        liquidWallet.gap = 55
        let exportedLiquid = try WalletBackup.walletObject(liquidWallet)
        XCTAssertEqual(exportedLiquid.object("walletSettings")["liquidGapLimit"] as? UInt32, 55)
    }

    func testUnprefixedBIP322FullAndAddresslessLightningValidationAndHistorySearch() throws {
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        let key = try SigningKey.derive(source: try .fromWords(phrase, type: .legacy), change: false, index: 0)
        let engine = try BitcoinWallet(source: try .fromWords(phrase, type: .legacy))
        let legacyAddr = try engine.receive(index: 0).address
        let proof = try MessageProof(address: legacyAddr, message: "hello")
        let prefixed = try proof.sign(key)
        XCTAssertTrue(prefixed.hasPrefix("ful"))
        let unprefixed = String(prefixed.dropFirst(3))
        XCTAssertEqual(proof.verify(unprefixed), .full)

        // L8: Addressless bitcoin:?lightning=... validates amount agreement.
        let invoice = try BoltFixture.invoice()
        XCTAssertThrowsError(try PaymentRequest.parse("bitcoin:?amount=0.5&lightning=\(invoice)"))
        let valid = try PaymentRequest.parse("bitcoin:?amount=0.000012&lightning=\(invoice)")
        XCTAssertEqual(valid.amount, 1_200)

        // L10: HistorySearch matches Spark deposit address via item.onchainID.
        var record = WalletRecord(name: "Spark", source: try .fromWords(phrase, type: .segwit))
        let txid = String(repeating: "ab", count: 32)
        record[history: .spark].depositAddresses[txid] = "bc1qsparkdepositaddress"
        let item = Activity(id: "spark-uuid-1", rail: .spark, delta: 10_000, onchainID: txid)
        let search = HistorySearch("bc1qsparkdepositaddress", wallet: record, rail: .spark)
        XCTAssertTrue(search.matches(item))
    }

    func testSweepAcceptsUppercaseBech32Destination() throws {
        let wif = Base58Check.encode(Data([0x80]) + Data(repeating: 3, count: 32) + Data([1]))
        let engine = try BitcoinWallet(source: .wif(wif, .segwit))
        engine.recordBroadcast(try ElectrumChain(address: try engine.receive(index: 0).address, value: 100_000).funding)
        let upper = "BC1QWJVN8QF27G6FESNA35828U4WJPEH325RLU05A8"
        let sweep = try Sweep(engine: engine, type: .segwit, destination: upper, rate: 2)
        let signed = try sweep.sign()
        XCTAssertEqual(signed.outputs.map(\.destination), [upper.lowercased()])
    }
}
