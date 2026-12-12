import BitcoinDevKit
import Network
import XCTest
@testable import IbisKit

final class ElectrumTests: XCTestCase {
    func testSyncSizesAndDeadlineMatchAndroid() throws {
        let direct = ElectrumSync.scanBatch(route: .direct)
        let tor = ElectrumSync.scanBatch(route: Route(proxy: "127.0.0.1:9050"))
        XCTAssertEqual(direct, 500)
        XCTAssertEqual(tor, 50)
        let full = ElectrumSync(full: true, savedBatch: nil)
        XCTAssertFalse(full.timedOut(after: .seconds(240)))
        var settings = Preferences()
        for expected in [500, 250, 125, 62, 31, 25, 25] {
            let quick = ElectrumSync(full: false, savedBatch: settings.quickSyncBatch)
            XCTAssertEqual(quick.quickBatch, UInt64(expected))
            XCTAssertFalse(quick.timedOut(after: .seconds(59)))
            XCTAssertTrue(quick.timedOut(after: .seconds(60)))
            settings.quickSyncBatch = quick.reducedBatch
            settings = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(settings))
        }
        XCTAssertEqual(ElectrumSync(full: false, savedBatch: .max).quickBatch, 500)
        XCTAssertEqual(ElectrumSync(full: false, savedBatch: 0).quickBatch, 25)
    }

    @MainActor
    func testSyncRebuildsTheRequestOnlyForATransientReadFailure() async throws {
        let plan = ElectrumSync(full: false, savedBatch: nil)
        var calls = 0
        let result = try await plan.read {
            calls += 1
            if calls == 1 { throw ElectrumError.IoError(errorMessage: "Connection reset") }
            return 42
        }
        XCTAssertEqual(result, 42)
        XCTAssertEqual(calls, 2)
        for error in [ElectrumError.RequestAlreadyConsumed, .Protocol(errorMessage: "bad request"),
                      .Json(errorMessage: "unexpected EOF")] {
            XCTAssertFalse(ElectrumSync.isTransient(error))
        }
        for error in [ElectrumError.AllAttemptsErrored, .SharedIoError(errorMessage: "broken pipe"),
                      .IoError(errorMessage: "timed out"), .Message(errorMessage: "EOF")] {
            XCTAssertTrue(ElectrumSync.isTransient(error))
        }
        calls = 0
        do {
            try await plan.read {
                calls += 1
                throw ElectrumError.AllAttemptsErrored
            }
            XCTFail("Repeated read failure was ignored")
        } catch { XCTAssertEqual(error as? ElectrumError, .AllAttemptsErrored) }
        XCTAssertEqual(calls, 2)
    }

    func testBroadcastRejectionMatchesAndroidReasons() {
        for reason in ["txn-already-known", "Already in block chain", "already in blockchain",
                       "transaction already in mempool", "txn-already-in-mempool", "duplicate tx",
                       "txn-mempool-conflict, already in mempool"] {
            XCTAssertEqual(BitcoinBroadcastRejection(reason), .knownTransaction)
        }
        let wrapped = #"sendrawtransaction RPC error - {\"code\":-25,\"message\":\"bad-txns-inputs-missingorspent\"}"#
        for reason in [wrapped, "bad-txns-inputs-missingorspent, already spent", "sendrawtransaction error -25"] {
            XCTAssertEqual(BitcoinBroadcastRejection(reason), .staleInputs)
        }
        for reason in ["already spent", "Insufficient funds", "Not connected to Electrum server",
                       "txn-mempool-conflict"] {
            XCTAssertEqual(BitcoinBroadcastRejection(reason), .other)
        }
        XCTAssertEqual(BitcoinBroadcastRejection(.Protocol(errorMessage: wrapped)), .staleInputs)
        XCTAssertEqual(BitcoinBroadcastRejection(ElectrumError.AllAttemptsErrored), .other)
    }

    func testFullScanSignedPaymentAndSync() async throws {
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        let source = try WalletSource.fromWords(phrase, type: .segwit)
        let engine = try BitcoinWallet(source: source)
        let first = try engine.receive(index: 0).address
        let chain = try ElectrumChain(address: first, rejectFirstBroadcast: true)
        let fixture = try ElectrumFixture(chain: chain)
        let ready = expectation(description: "Wallet listener ready")
        fixture.start { ready.fulfill() }
        defer { fixture.close() }
        await fulfillment(of: [ready], timeout: 5)
        let settings = ElectrumServer(name: "Local", url: "127.0.0.1", port: try XCTUnwrap(fixture.port), useSsl: false)
        let server = BitcoinServer(settings: settings, route: .direct)
        _ = try await server.connect()
        let update = try await server.scan(engine.wallet.startFullScan().build(), gap: 20)
        try engine.wallet.applyUpdate(update: update)
        XCTAssertEqual(engine.balance().total, 100_000)
        XCTAssertTrue(try engine.receive(index: 0).used)
        let coin = try XCTUnwrap(engine.coins().first)
        let payment = Recipient(address: "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa", amount: 25_000)
        let review = try engine.prepare([payment], rate: 3, selected: [coin.id], frozen: [], policy: CoinPolicy())
        let signed = try engine.sign(review)
        let tx = try Transaction(transactionBytes: XCTUnwrap(signed.raw))
        do {
            _ = try await server.broadcast(tx)
            XCTFail("Accepted the wrong transaction identifier")
        } catch { XCTAssertEqual(error as? WalletError, .invalidTransaction) }
        XCTAssertEqual(engine.balance().total, 100_000)
        fixture.rejectBroadcasts("sendrawtransaction RPC error - bad-txns-inputs-missingorspent")
        do {
            _ = try await server.broadcast(tx)
            XCTFail("Accepted spent inputs")
        } catch { XCTAssertEqual(error as? WalletError, .spentInputs) }
        fixture.rejectBroadcasts("unrelated transport failure")
        do {
            _ = try await server.broadcast(tx)
            XCTFail("Accepted an unclassified error")
        } catch { XCTAssertEqual(error as? WalletError, .paymentUnknown) }
        fixture.rejectBroadcasts(nil)
        let id = try await server.broadcast(tx)
        XCTAssertEqual(id, signed.txid)
        fixture.rejectBroadcasts("txn-already-known")
        let retry = try await server.broadcast(tx)
        XCTAssertEqual(retry, signed.txid)

        // Recover by querying the network, as on a restart during submission.
        let restored = try BitcoinWallet(source: source, snapshot: engine.snapshot())
        let request = try restored.wallet.startSyncWithRevealedSpks().build()
        let next = try await server.synchronize(request)
        try restored.wallet.applyUpdate(update: next)
        XCTAssertEqual(restored.balance().total, 75_000 - (try XCTUnwrap(signed.fee)))
        XCTAssertEqual(restored.balance().history.count, 2)
        XCTAssertEqual(restored.balance().coins.first?.txid, signed.txid)
        XCTAssertThrowsError(try restored.validateSpend(signed, frozen: []))
        await server.disconnect()
    }

    func testSilentPaymentLoopbackSubscriptionAndRecovery() async throws {
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: "local scanner")
        let receiver = try SilentReceiver(phrase: phrase)
        let curve = try Curve()
        let input = SilentPayment.Input(secret: Data(repeating: 1, count: 32), taproot: false)
        let id = String(repeating: "22", count: 32) + ":0"
        let outputs = try SilentPayment.create(inputs: [input], outpoints: [id],
                                               recipients: [receiver.labeled(1).value], curve: curve)
        let script = try XCTUnwrap(outputs.first?.script)
        let pubkey = try curve.publicKey(input.secret)
        let tweak = try SilentPayment.tweakKey(publicKeys: [pubkey], outpoints: [id], curve: curve)
        var raw = try XCTUnwrap(Data(hex: "0100000001" + String(repeating: "22", count: 32) + "0000000000ffffffff01"))
        raw += BitcoinEncoding.little(UInt64(80_000)) + BitcoinEncoding.sized(script) + Data(repeating: 0, count: 4)
        let tx = try Transaction(transactionBytes: raw)
        let hash = Data(Cryptography.sha256(script).reversed()).hex
        let fixture = try ElectrumFixture(transactionHex: raw.hex, txid: tx.computeTxid().description, hash: hash,
                                          silent: (receiver.address.value, tweak.hex))
        let ready = expectation(description: "Silent payment listener ready")
        fixture.start { ready.fulfill() }
        defer { fixture.close() }
        await fulfillment(of: [ready], timeout: 5)
        let settings = ElectrumServer(name: "Local", url: "127.0.0.1", port: try XCTUnwrap(fixture.port), useSsl: false)
        let server = BitcoinServer(settings: settings, route: .direct)
        _ = try await server.connect()
        var ledger = SilentLedger()
        ledger.enabled = true
        try ledger.addLabel("First", receiver: receiver)
        let unauthorized = SilentScanner(server: server, receiver: receiver, start: 850_000, ledger: ledger)
        do {
            try await unauthorized.run { _ in XCTFail("Unapproved subscription") }
            XCTFail("Unapproved scan completed")
        } catch { XCTAssertEqual(error as? WalletError, .declined) }
        ledger.approvedServer = try SilentScanner.approvalID(settings: settings, tor: false)
        let scanner = SilentScanner(server: server, receiver: receiver, start: 850_000, ledger: ledger)
        do {
            var starts = [UInt32]()
            try await scanner.run(tip: 900_000) { update in
                starts.append(update.subscription.start)
                let result = try await scanner.process(update, prior: ledger, tip: 900_000)
                if update.progress < 1 {
                    XCTAssertEqual(starts, [899_900])
                    XCTAssertNil(result.scanHeight)
                    XCTAssertEqual(result.spendable.first?.amount, 80_000)
                    ledger = result
                    return
                }
                XCTAssertEqual(starts, [899_900, 850_000])
                XCTAssertEqual(result.spendable.count, 1)
                XCTAssertEqual(result.spendable.first?.amount, 80_000)
                XCTAssertEqual(result.spendable.first?.label, 1)
                XCTAssertTrue(result.pending.isEmpty)
                XCTAssertEqual(result.scanHeight, 900_000)
                ledger = result
                throw WalletError.cancelled
            }
        } catch { XCTAssertEqual(error as? WalletError, .cancelled) }

        // A server can confirm or drop a receive without any new Frigate push.
        // Refresh known outputs while new scans are disabled.
        ledger.enabled = false
        let subscriptions = fixture.silentSubscriptions
        func history(_ state: SilentLedger) async throws -> SilentLedger {
            let scanner = SilentScanner(server: server, receiver: receiver, start: 850_000, ledger: state)
            return try await scanner.refreshKnownOutputs()
        }
        fixture.reportHeight(900_001)
        ledger = try await history(ledger)
        XCTAssertEqual(ledger.spendable.first?.height, 900_001)
        XCTAssertNotNil(ledger.transactions[tx.computeTxid().description]?.timestamp)
        XCTAssertEqual(ledger.scanHeight, 900_000)
        fixture.reportHeight(nil)
        ledger = try await history(ledger)
        XCTAssertTrue(ledger.spendable.isEmpty)
        fixture.reportHeight(0)
        ledger = try await history(ledger)
        XCTAssertEqual(ledger.spendable.count, 1)
        XCTAssertNil(ledger.spendable.first?.height)
        XCTAssertEqual(fixture.silentSubscriptions, subscriptions)
        ledger.approvedServer = nil
        do {
            _ = try await history(ledger)
            XCTFail("Unapproved history refresh")
        } catch { XCTAssertEqual(error as? WalletError, .declined) }
        await server.disconnect()
    }

    func testSilentVersionAdvertisementMatchesAndroid() throws {
        func supported(_ version: Any?) throws -> Bool {
            var features: JSONObject = ["genesis_hash": BitcoinServer.mainnetGenesis]
            features["silent_payments"] = version
            return try JSONDecoder().decode(ElectrumFeatures.self, from: JSON.encode(features)).supportsSilentPayments
        }
        let accepted: [Any] = [0, "0", " 0 ", [1, 0], ["1", "0"], [NSNull(), 0, "10"] as [Any]]
        for value in accepted { XCTAssertTrue(try supported(value)) }
        let refused: [Any?] = [nil, NSNull(), false, true, "10", "0.1", 10, [10, 1], ["10"], [String]()]
        for value in refused { XCTAssertFalse(try supported(value)) }
    }

    func testUnlabeledScanStillFindsDefaultPaymentsAndKeepsLabelCheckpoint() async throws {
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: "default only")
        let receiver = try SilentReceiver(phrase: phrase)
        let curve = try Curve()
        let input = SilentPayment.Input(secret: Data(repeating: 3, count: 32), taproot: false)
        let id = String(repeating: "22", count: 32) + ":0"
        let outputs = try SilentPayment.create(inputs: [input], outpoints: [id],
                                               recipients: [receiver.address.value], curve: curve)
        let script = try XCTUnwrap(outputs.first?.script)
        let tweak = try SilentPayment.tweakKey(publicKeys: [curve.publicKey(input.secret)], outpoints: [id], curve: curve)
        var raw = try XCTUnwrap(Data(hex: "0100000001" + String(repeating: "22", count: 32) + "0000000000ffffffff01"))
        raw += BitcoinEncoding.little(UInt64(25_000)) + BitcoinEncoding.sized(script) + Data(repeating: 0, count: 4)
        let tx = try Transaction(transactionBytes: raw)
        let hash = Data(Cryptography.sha256(script).reversed()).hex
        for support in [ElectrumFixture.LabelSupport.reject, .omit] {
            let fixture = try ElectrumFixture(transactionHex: raw.hex, txid: tx.computeTxid().description, hash: hash,
                                              silent: (receiver.address.value, tweak.hex), labelSupport: support)
            let ready = expectation(description: "Default-only Electrum server")
            fixture.start { ready.fulfill() }
            defer { fixture.close() }
            await fulfillment(of: [ready], timeout: 5)
            let settings = ElectrumServer(name: "Local", url: "127.0.0.1", port: try XCTUnwrap(fixture.port), useSsl: false)
            let server = BitcoinServer(settings: settings, route: .direct)
            _ = try await server.connect()
            var ledger = SilentLedger()
            ledger.enabled = true
            ledger.approvedServer = try SilentScanner.approvalID(settings: settings, tor: false)
            try ledger.addLabel("First", receiver: receiver)
            ledger.scanHeight = 850_000
            let scanner = SilentScanner(server: server, receiver: receiver, start: 849_900, ledger: ledger)
            var availability = [Bool]()
            do {
                try await scanner.run(tip: 900_000, onLabels: { availability.append($0) }) { update in
                    XCTAssertEqual(availability, [false])
                    XCTAssertNil(update.subscription.labels)
                    let result = try await scanner.process(update, prior: ledger, tip: 900_000)
                    if update.progress < 1 { ledger = result; return }
                    XCTAssertEqual(result.scanHeight, 850_000)
                    XCTAssertEqual(result.spendable.map(\.amount), [25_000])
                    XCTAssertEqual(result.labels.count, 1)
                    throw WalletError.cancelled
                }
                XCTFail("No full scan result")
            } catch { XCTAssertEqual(error as? WalletError, .cancelled) }
            await server.disconnect()
        }
    }

    func testSilentSubscriptionChecksServerAndReturnedScope() throws {
        let plain = ElectrumServer(name: "Example", url: "example.com", useSsl: false)
        XCTAssertThrowsError(try SilentScanner.approvalID(settings: plain, tor: false))
        let value: JSONObject = ["subscription": ["address": "sp1test", "labels": [0, 3], "start_height": 810_000] as JSONObject,
                                 "progress": 0.75, "history": []]
        let reply = try JSONDecoder().decode(SilentUpdate.self, from: JSON.encode(value))
        try reply.subscription.verify(address: "sp1test", labels: [3], start: 815_000)
        XCTAssertThrowsError(try reply.subscription.verify(address: "sp1other", labels: [3], start: 815_000))
        XCTAssertThrowsError(try reply.subscription.verify(address: "sp1test", labels: [3, 5], start: 815_000))
        XCTAssertThrowsError(try reply.subscription.verify(address: "sp1test", labels: [3], start: 800_000))
    }

    func testPendingPaymentExpiresFromLatestAdvertisement() throws {
        var ledger = SilentLedger()
        let item = SilentHistoryItem(txid: String(repeating: "a", count: 64), tweak: "02" + String(repeating: "b", count: 64), height: 0)
        let start = Date(timeIntervalSince1970: 1_000_000)
        try ledger.queue([item], now: start)
        let day: TimeInterval = 86_400
        try ledger.queue([item], now: start.addingTimeInterval(day * 6))
        try ledger.queue([], now: start.addingTimeInterval(day * 8))
        XCTAssertEqual(ledger.pending[item.txid]?.firstSeenMs, 1_000_000_000)
        try ledger.queue([], now: start.addingTimeInterval(day * 14))
        XCTAssertTrue(ledger.pending.isEmpty)
    }

    func testSwitchPlanDoesNotDowngradeTorOrTLS() {
        let onion = ElectrumServer(name: "Private", url: "private.onion")
        let first = ElectrumServer(name: "First", url: "example.com")
        let second = ElectrumServer(name: "Second", url: "backup.example", useTor: true)
        let plain = ElectrumServer(name: "Plain", url: "plain.example", useSsl: false)
        let all = [onion, first, second, plain, first]
        let explicit = ServerPlan(first: first, alternatives: all, autoSwitch: false, forceTor: false)
        XCTAssertEqual(explicit.servers, [first])
        let privatePlan = ServerPlan(first: onion, alternatives: all, autoSwitch: true, forceTor: false)
        XCTAssertEqual(privatePlan.servers, [onion, second])
        let forced = ServerPlan(first: onion, alternatives: all, autoSwitch: true, forceTor: true)
        XCTAssertEqual(forced.servers, [onion, first, second])
        XCTAssertTrue(forced.servers.allSatisfy(forced.usesTor))
        let direct = ServerPlan(first: first, alternatives: all, autoSwitch: true, forceTor: false)
        XCTAssertEqual(direct.servers, [first, onion, second])
    }

    func testLoopbackActivityWhileSubscribing() async throws {
        let address = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"
        let fixture = try ElectrumFixture(transactionHex: "", txid: String(repeating: "1", count: 64),
                                          hash: AddressHistory.scriptHash(address))
        let ready = expectation(description: "Wallet activity listener ready")
        fixture.start { ready.fulfill() }
        defer { fixture.close() }
        await fulfillment(of: [ready], timeout: 5)
        let settings = ElectrumServer(name: "Local", url: "127.0.0.1", port: try XCTUnwrap(fixture.port), useSsl: false)
        let server = BitcoinServer(settings: settings, route: .direct)
        let watcher = try ElectrumWatch(server: server,
                                        addresses: [address, address, "bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu"])
        let task = Task {
            try await watcher.run { event in
                XCTAssertEqual(event, .activity)
                throw WalletError.cancelled
            }
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(8))
            task.cancel()
        }
        defer { timeout.cancel() }
        do {
            try await task.value
            XCTFail("No activity received")
        } catch { XCTAssertEqual(error as? WalletError, .cancelled) }
    }

    func testTorDoesNotFallBackToDirect() async throws {
        let direct = Route.direct
        XCTAssertThrowsError(try direct.validate(XCTUnwrap(URL(string: "http://example.onion/"))))
        XCTAssertThrowsError(try direct.validate(XCTUnwrap(URL(string: "http://example.com/"))))
        XCTAssertThrowsError(try direct.validate(XCTUnwrap(URL(string: "https://user@example.com/"))))
        let required = ElectrumServer(name: "Local", url: "127.0.0.1", port: 1, useSsl: false, useTor: true)
        XCTAssertThrowsError(try ElectrumRPC(settings: required, route: direct))
        let proxy = try XCTUnwrap(Route(proxy: "127.0.0.1:9050").proxyConfiguration())
        XCTAssertFalse(proxy.allowFailover)
    }

    /// The listener and client are both on the loopback interface. The fixture has no external route.
    func testLoopbackElectrum() async throws {
        let source = try WalletSource.fromWords(RecoveryPhrase(SeedPhraseTests.mnemonic), type: .segwit)
        let engine = try BitcoinWallet(source: source)
        let address = try engine.receive(index: 0).address
        let script = try Address(address: address, network: .bitcoin).scriptPubkey().toBytes()
        let input = "0100000001" + String(repeating: "22", count: 32) + "0000000000ffffffff01"
        var raw = try XCTUnwrap(Data(hex: input))
        raw += BitcoinEncoding.little(UInt64(80_000)) + BitcoinEncoding.sized(script) + Data(repeating: 0, count: 4)
        let tx = try Transaction(transactionBytes: raw)
        let fixture = try ElectrumFixture(transactionHex: raw.hex, txid: tx.computeTxid().description,
                                          hash: AddressHistory.scriptHash(address))
        let ready = expectation(description: "loopback listener ready")
        fixture.start { ready.fulfill() }
        defer { fixture.close() }
        await fulfillment(of: [ready], timeout: 5)
        let port = try XCTUnwrap(fixture.port)
        let settings = ElectrumServer(name: "Local fixture", url: "127.0.0.1", port: port, useSsl: false)
        let backend = BitcoinServer(settings: settings, route: .direct)
        let tip = try await backend.connect()
        XCTAssertEqual(tip, 0)
        let estimates = try await backend.fees()
        XCTAssertEqual(estimates.medium, 2, accuracy: 1e-8)
        let history = try await backend.watch(address, previous: nil)
        let balance = try history.balance(for: address)
        XCTAssertEqual(balance.total, 80_000)
        XCTAssertEqual(balance.confirmed, 0)
        XCTAssertEqual(balance.history.first?.id, tx.computeTxid().description)
        await backend.disconnect()
        do {
            _ = try await backend.fees()
            XCTFail("Disconnected server should refuse requests")
        } catch { XCTAssertEqual(error as? WalletError, .offline) }
    }
}
