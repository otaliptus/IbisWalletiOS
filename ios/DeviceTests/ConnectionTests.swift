import BitcoinDevKit
import Combine
import XCTest
@testable import IbisKit

private final class FixtureKeys: KeyStorage {
    private var values = [String: Data]()
    func get(_ id: String, reason: String?) throws -> Data? { values[id] }
    func put(_ bytes: Data, id: String, biometric: Bool) throws { values[id] = bytes }
    func delete(_ id: String?) throws {
        if let id { values[id] = nil } else { values.removeAll() }
    }
}

final class ConnectionTests: XCTestCase {
    @MainActor
    func testBiometricOwnerAndSeparatePINKeepIndependentAccessAfterRelaunch() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = FixtureKeys()
        let vault = Vault(directory: root, keys: keys)
        let owner = WalletModel(vault: vault)
        await owner.start()
        await owner.finishWelcome()
        let primary = WalletRecord(name: "Main", source: .address("1BoatSLRHtKNngkdXEeobR76b53LETtpyT"))
        let travel = WalletRecord(name: "Travel", source: .address("1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"))
        try await owner.add(primary)
        try await owner.applySecurity(.biometrics(true))
        try await owner.applySecurity(.addDuress(pin: "200002", wallet: DuressWallet(travel)))
        await vault.lock()

        let reopened = WalletModel(vault: Vault(directory: root, keys: keys))
        await reopened.start()
        XCTAssertEqual(reopened.phase, .locked)
        XCTAssertTrue(reopened.configuration?.biometricsOnClear == true)
        XCTAssertTrue(reopened.configuration?.acceptsUnlockPIN == true)
        let secondary = try await reopened.vault.openPIN("200002")
        try reopened.enter(secondary)
        XCTAssertEqual(reopened.current?.source, travel.source)
        XCTAssertTrue(reopened.configuration?.hasPIN == true)
        XCTAssertFalse(reopened.configuration?.biometrics == true)
        XCTAssertFalse(reopened.configuration?.hasDuress == true)
        var accepted = false
        reopened.authorize { accepted = true }
        XCTAssertFalse(accepted)
        let challenge = try XCTUnwrap(reopened.challenge)
        let correct = try await challenge.verify("200002")
        XCTAssertTrue(correct)
        await reopened.vault.lock()

        let restored = WalletModel(vault: Vault(directory: root, keys: keys))
        await restored.start()
        let main = try await restored.vault.openBiometric(reason: "Test")
        try restored.enter(main)
        XCTAssertEqual(restored.current?.id, primary.id)
        XCTAssertFalse(restored.configuration?.hasPIN == true)
        XCTAssertTrue(restored.configuration?.hasDuress == true)
    }

    @MainActor
    func testBirthdayBoundUsesBitcoinTipWhileViewingOtherNetworks() {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        let model = WalletModel(vault: Vault(directory: root, keys: FixtureKeys()))
        XCTAssertNil(model.bitcoinTip)
        var wallet = WalletRecord(name: "Watch", source: .address("1BoatSLRHtKNngkdXEeobR76b53LETtpyT"))
        wallet.watched = AddressHistory(entries: [], tip: 800_000)
        model.profile.wallets = [wallet]
        model.rail = .liquid
        model.balance.height = 3_000_000
        XCTAssertEqual(model.bitcoinTip, 800_000)
        model.rail = .bitcoin
        model.balance.height = 800_005
        XCTAssertEqual(model.bitcoinTip, 800_005)
    }

    @MainActor
    func testPrivacyModeMasksAmountConversionsInBothDirections() {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        let model = WalletModel(vault: Vault(directory: root, keys: FixtureKeys()))
        model.profile.preferences.selectedPrice = .mempool
        model.price = 80_000
        func hint(_ enteringFiat: Bool) -> String? {
            model.conversionHint("12500", unit: .sats, symbol: "sats", enteringFiat: enteringFiat)
        }

        XCTAssertEqual(hint(true), "≈ 12500 sats")
        XCTAssertEqual(hint(false), model.fiat(12_500).map { "≈ " + $0 })
        XCTAssertNotNil(hint(false))
        model.profile.preferences.hidden = true
        XCTAssertEqual(hint(true), "≈ ••••••")
        XCTAssertEqual(hint(false), "≈ ••••••")
        XCTAssertNil(model.conversionHint("", unit: .bitcoin, symbol: "BTC", enteringFiat: true))
        XCTAssertNil(model.conversionHint("0", unit: .bitcoin, symbol: "BTC", enteringFiat: false))
        model.profile.preferences.hidden = false
        XCTAssertEqual(hint(true), "≈ 12500 sats")
    }

    @MainActor
    func testSilentStartForInactiveAndActiveWalletsStaysOffline() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        let model = WalletModel(vault: Vault(directory: root, keys: FixtureKeys()))
        await model.start()
        await model.finishWelcome()
        let words = String(repeating: "abandon ", count: 11) + "about"
        let first = try WalletRecord(name: "First", source: .fromWords(RecoveryPhrase(words), type: .segwit))
        let second = try WalletRecord(name: "Second", source: .fromWords(RecoveryPhrase(words, passphrase: "2"), type: .taproot))
        try await model.add(first)
        try await model.add(second)
        try await model.setSilentStart(.custom("800000"), for: first.id, tip: nil)
        try await model.setSilentStart(.custom("880000"), for: second.id, tip: nil)
        XCTAssertEqual(model.current?.id, second.id)
        XCTAssertEqual(model.bitcoin?.silentLedger.requestedStart, 880_000)
        XCTAssertNil(model.silentTask)
        XCTAssertNil(model.networkTask)
        await model.vault.lock()
        let reopened = WalletModel(vault: model.vault)
        await reopened.start()
        XCTAssertEqual(reopened.profile.wallets.first(where: { $0.id == first.id })?.silentLedger?.requestedStart, 800_000)
        XCTAssertEqual(reopened.bitcoin?.silentLedger.startHeight(birthday: nil), 879_900)
        XCTAssertEqual(reopened.bitcoin?.silentLedger.enabled, false)
        XCTAssertNil(reopened.bitcoin?.silentLedger.approvedServer)
        XCTAssertEqual(reopened.status, .offline)
        try await reopened.vault.erase()
    }

    @MainActor
    func testCertificateReviewExpiresWhenRouteChangesOrWalletDisconnects() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        let model = WalletModel(vault: Vault(directory: root, keys: FixtureKeys()))
        await model.start()
        await model.finishWelcome()
        let record = WalletRecord(name: "Fixture", source: .address("1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"))
        try await model.add(record)

        let endpoint = ElectrumServer(name: "Fixture", url: "127.0.0.1")
        let presented = ElectrumCertificate(server: endpoint, der: Data([1, 2, 3]))
        let request = ElectrumTrustRequest(epoch: model.networkID, server: endpoint,
                                           presented: presented, liquid: false, tor: false)
        model.profile.preferences.bitcoinServers = [endpoint]
        model.certificateReview = request
        model.profile.preferences.tor = true
        do {
            try await model.approveCertificate(request)
            XCTFail("Approved an unreviewed route")
        } catch { XCTAssertEqual(error as? WalletError, .stale) }

        model.profile.preferences.tor = false
        model.disconnect()
        XCTAssertNil(model.certificateReview)
        do {
            try await model.approveCertificate(request)
            XCTFail("Approved a certificate after disconnecting")
        } catch { XCTAssertEqual(error as? WalletError, .stale) }
        XCTAssertEqual(model.preferences.bitcoinServers, [endpoint])
        XCTAssertNil(model.networkTask)
        XCTAssertEqual(model.status, .offline)
        try await model.vault.erase()
    }

    @MainActor
    func testTransferTrustResumesOnlyTheSelectedProviderAndCancelsOnDismissal() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        let model = WalletModel(vault: Vault(directory: root, keys: FixtureKeys()))
        await model.start()
        await model.finishWelcome()
        let phrase = try RecoveryPhrase(String(repeating: "abandon ", count: 11) + "about")
        var wallet = try WalletRecord(name: "Fixture", source: .fromWords(phrase, type: .segwit))
        wallet.enabled = [.spark, .ark]
        try await model.add(wallet)
        model.switchRail(.spark)
        let endpoint = ElectrumServer(name: "Fixture", url: "127.0.0.1")
        model.profile.preferences.bitcoinServers = [endpoint]
        model.profile.preferences.bitcoinServerID = endpoint.id
        let first = ElectrumCertificate(server: endpoint, der: Data([1]))
        let rotated = ElectrumCertificate(server: endpoint, der: Data([2]))

        func prompt(_ cert: ElectrumCertificate) async throws -> (ElectrumTrustRequest, Task<ElectrumServer, Error>) {
            let ready = expectation(description: "Certificate review")
            let subscription = model.$certificateReview.compactMap { $0 }.first().sink { _ in ready.fulfill() }
            defer { subscription.cancel() }
            let selected = try XCTUnwrap(model.preferences.bitcoinServer)
            let task = Task {
                try await model.reviewTransferCertificate(cert, for: selected, tor: false, epoch: model.networkID)
            }
            await fulfillment(of: [ready], timeout: 3)
            return (try XCTUnwrap(model.certificateReview), task)
        }

        let epoch = model.networkID
        let (review, original) = try await prompt(first)
        try await model.approveCertificate(review)
        let approved = try await original.value
        XCTAssertEqual(approved.certificate, first)
        XCTAssertEqual(model.preferences.bitcoinServer, approved)
        XCTAssertEqual(model.networkID, epoch)
        XCTAssertEqual(model.rail, .spark)
        XCTAssertNil(model.networkTask)
        XCTAssertNil(model.certificateReview)
        XCTAssertFalse(model.spending)

        let (_, dismissed) = try await prompt(rotated)
        model.certificateReview = nil
        do { _ = try await dismissed.value; XCTFail("Dismissal approved a changed certificate") }
        catch { XCTAssertTrue(error is CancellationError) }

        let (stale, invalidated) = try await prompt(rotated)
        model.switchRail(.ark)
        do { _ = try await invalidated.value; XCTFail("The request crossed providers") }
        catch { XCTAssertTrue(error is CancellationError) }
        do { try await model.approveCertificate(stale); XCTFail("Accepted an expired request") }
        catch { XCTAssertEqual(error as? WalletError, .stale) }

        let (_, cancelled) = try await prompt(rotated)
        cancelled.cancel()
        do { _ = try await cancelled.value; XCTFail("An interrupted sync continued") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertNil(model.certificateReview)
        XCTAssertEqual(model.preferences.bitcoinServer, approved)

        let (replacement, updated) = try await prompt(rotated)
        try await model.approveCertificate(replacement)
        let replaced = try await updated.value
        XCTAssertEqual(replaced.certificate, rotated)
        XCTAssertEqual(model.rail, .ark)
        XCTAssertNil(model.networkTask)
        await model.vault.lock()
        let reopened = WalletModel(vault: model.vault)
        await reopened.start()
        XCTAssertEqual(reopened.preferences.bitcoinServer, replaced)
        try await reopened.vault.erase()
    }

    @MainActor
    func testTemporaryBitcoinSyncLeavesSparkAndArkSelected() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        let model = WalletModel(vault: Vault(directory: root, keys: FixtureKeys()))
        await model.start()
        await model.finishWelcome()
        let phrase = try RecoveryPhrase(String(repeating: "abandon ", count: 11) + "about")
        var wallet = try WalletRecord(name: "Fixture", source: .fromWords(phrase, type: .taproot))
        wallet.enabled = [.spark, .ark]
        try await model.add(wallet)
        let fixture = try ElectrumFixture(chain: ElectrumChain(address: model.receiveAddress, rejectFirstBroadcast: false))
        let ready = expectation(description: "Temporary Electrum connection")
        fixture.start { ready.fulfill() }
        defer { fixture.close() }
        await fulfillment(of: [ready], timeout: 5)
        let server = ElectrumServer(name: "Local", url: "127.0.0.1", port: try XCTUnwrap(fixture.port), useSsl: false)
        model.profile.preferences.bitcoinServers = [server]
        model.profile.preferences.bitcoinServerID = server.id
        for rail in [PaymentRail.spark, .ark] {
            model.switchRail(rail)
            let epoch = model.networkID
            let session = try await model.refreshTransferBitcoin()
            XCTAssertEqual(session.coins.first?.value, 100_000)
            XCTAssertEqual(session.selected, server)
            XCTAssertEqual(model.networkID, epoch)
            XCTAssertEqual(model.rail, rail)
            XCTAssertNil(model.server)
            XCTAssertNil(model.certificateReview)
            await session.backend.disconnect()
        }
        try await model.commit(model.profile)
        try await model.vault.erase()
    }

    @MainActor
    func testRestoredLightningRequiresReviewBeforeConnecting() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        let model = WalletModel(vault: Vault(directory: root, keys: FixtureKeys()))
        await model.start()
        await model.finishWelcome()
        let node = try WalletBackup.parseWallet([
            "wallet": ["name": "Node", "walletKind": "LIGHTNING_NODE"],
            "lightningNodeConfig": ["type": "CLN_REST", "host": "127.0.0.1", "clnRune": "local"]
        ])
        try await model.add(node)
        model.connectNode()
        XCTAssertEqual(model.path.last, .servers)
        XCTAssertNil(model.networkTask)
        XCTAssertEqual(model.status, .offline)
        var stale = node
        stale.node?.host = "localhost"
        do {
            try await model.approveRestoredNode(stale)
            XCTFail("Approved an unreviewed host")
        } catch { XCTAssertEqual(error as? WalletError, .stale) }
        XCTAssertEqual(model.current?.nodeNeedsReview, true)
        try await model.approveRestoredNode(node)
        await model.vault.lock()
        let restored = WalletModel(vault: model.vault)
        await restored.start()
        XCTAssertNil(restored.current?.nodeNeedsReview)
        XCTAssertEqual(restored.current?.node, node.node)
        XCTAssertEqual(restored.status, .offline)
        try await restored.vault.erase()
    }

    @MainActor
    func testProviderSwitchHidesOnlyEligibleRoutesAndClosesActiveSession() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        let model = WalletModel(vault: Vault(directory: root, keys: FixtureKeys()))
        await model.start()
        await model.finishWelcome()
        let phrase = try RecoveryPhrase(String(repeating: "abandon ", count: 11) + "about")
        var wallet = try WalletRecord(name: "Fixture", source: .fromWords(phrase, type: .segwit))
        wallet.enabled = [.spark, .ark]
        try await model.add(wallet)
        model.switchRail(.spark)
        model.spark = SparkWallet()
        let epoch = model.networkID
        try await model.setProvider(.spark, available: false)
        XCTAssertNotEqual(epoch, model.networkID)
        XCTAssertEqual(model.rail, .bitcoin)
        XCTAssertNil(model.spark)
        XCTAssertEqual(model.availableRails, [.bitcoin, .ark])
        XCTAssertEqual(model.current?.enabled, [.spark, .ark])
        let invoice = try BoltFixture.invoice()
        try model.previewPayment(invoice)
        XCTAssertEqual(model.incomingPayment?.choices.map(\.rail), [.ark])
        model.incomingPayment = nil
        model.switchRail(.spark)
        XCTAssertEqual(model.rail, .bitcoin)
        await model.vault.lock()
        let restored = WalletModel(vault: model.vault)
        await restored.start()
        XCTAssertEqual(restored.availableRails, [.bitcoin, .ark])
        try await restored.setProvider(.spark, available: true)
        XCTAssertEqual(restored.availableRails, [.bitcoin, .spark, .ark])
        restored.switchRail(.spark)
        XCTAssertEqual(restored.status, .offline)
        try await restored.vault.erase()
    }

    @MainActor
    func testInterruptedSparkBatchSurvivesLockUntilExplicitReset() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        let model = WalletModel(vault: Vault(directory: root, keys: FixtureKeys()))
        await model.start()
        await model.finishWelcome()
        let phrase = try RecoveryPhrase(String(repeating: "abandon ", count: 11) + "about")
        var wallet = try WalletRecord(name: "Fixture", source: .fromWords(phrase, type: .segwit))
        wallet.enabled = [.spark]
        let id = UUID()
        try wallet.startSparkBatch(id: id, total: 3)
        let sent = Activity(id: "first", rail: .spark, delta: -1_000)
        try wallet.recordSparkPayment(sent, recipient: "recipient", label: "Batch", batchID: id)
        try await model.add(wallet)
        await model.vault.lock()
        let reopened = WalletModel(vault: model.vault)
        await reopened.start()
        reopened.switchRail(.spark)
        let saved = try XCTUnwrap(reopened.current?.sparkBatch)
        XCTAssertEqual(saved.receipts, ["first"])
        XCTAssertNil(reopened.networkTask)
        let other = SparkBatchProgress(id: UUID(), total: 3)
        do {
            try await reopened.resetSparkBatch(other)
            XCTFail("Accepted an unrelated reset")
        } catch { XCTAssertEqual(error as? WalletError, .stale) }
        XCTAssertEqual(reopened.current?.sparkBatch, saved)
        try await reopened.resetSparkBatch(saved)
        XCTAssertNil(reopened.current?.sparkBatch)
        XCTAssertEqual(reopened.current?.sparkSnapshot?.payments.first?.id, "first")
        XCTAssertEqual(reopened.current?.labels[.spark].transactions["first"], "Batch")
        await reopened.vault.lock()
        let final = WalletModel(vault: model.vault)
        await final.start()
        XCTAssertNil(final.current?.sparkBatch)
        XCTAssertNil(final.networkTask)
        try await final.vault.erase()
    }

    @MainActor
    func testSparkDisconnectCancelsNetworkRecoveryAndHeartbeat() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        let model = WalletModel(vault: Vault(directory: root, keys: FixtureKeys()))
        await model.start()
        await model.finishWelcome()
        let phrase = try RecoveryPhrase(String(repeating: "abandon ", count: 11) + "about")
        var wallet = try WalletRecord(name: "Fixture", source: .fromWords(phrase, type: .segwit))
        wallet.enabled.insert(.spark)
        try await model.add(wallet)
        model.switchRail(.spark)
        XCTAssertNil(model.sparkWatch)
        XCTAssertEqual(model.status, .offline)

        // Simulate the connected state without opening Breez or using an API key.
        let observer = SparkNetworkWatch(model: model)
        model.sparkWatch = observer
        model.spark = SparkWallet()
        model.status = .syncing
        model.status = .online
        XCTAssertNotNil(model.refreshTimer)
        observer.update(.unavailable)
        observer.update(.connected(interfaces: [1], expensive: false, constrained: false))
        model.spending = true
        XCTAssertFalse(observer.refreshed(success: false, explicit: true))
        model.spending = false
        model.foreground = false
        XCTAssertFalse(observer.refreshed(success: false, explicit: true))
        model.foreground = true
        model.disconnect()
        let disconnected = model.networkID
        await model.disconnectTask?.value
        XCTAssertNil(model.spark)
        XCTAssertNil(model.sparkWatch)
        XCTAssertNil(model.refreshTimer)
        XCTAssertFalse(observer.refreshed(success: false, explicit: true))
        observer.update(.connected(interfaces: [3], expensive: true, constrained: false))
        try await Task.sleep(for: .milliseconds(2100))
        XCTAssertEqual(model.networkID, disconnected)
        XCTAssertNil(model.message)
        XCTAssertEqual(model.status, .offline)
        try await model.vault.erase()
    }

    @MainActor
    func testWalletRemovalPreservesUnfinishedArkExit() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = Vault(directory: root, keys: FixtureKeys())
        let model = WalletModel(vault: vault)
        await model.start()
        await model.finishWelcome()
        let phrase = try RecoveryPhrase(String(repeating: "abandon ", count: 11) + "about")
        var wallet = try WalletRecord(name: "Fixture", source: .fromWords(phrase, type: .segwit))
        wallet.enabled.insert(.ark)
        wallet.arkExitRegistrationPending = true
        try await model.add(wallet)
        let session = try XCTUnwrap(model.session)
        let folder = try await vault.arkDirectory(for: wallet, session: session)
        do {
            try await model.removeWallet(wallet.id)
            XCTFail("Pending registration should prevent removal")
        } catch { XCTAssertEqual(error as? WalletError, .arkExitPending) }
        XCTAssertEqual(model.current?.id, wallet.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        var settled = model.profile
        settled.wallets[0].arkExitRegistrationPending = nil
        try await model.commit(settled)
        try await model.removeWallet(wallet.id)
        XCTAssertNil(model.current)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        await vault.lock()
        let reopened = try await vault.openAutomatic()
        XCTAssertTrue(try XCTUnwrap(reopened).profile.wallets.isEmpty)
    }

    @MainActor
    func testPSBTFileActionsFollowCompletionAndWalletCapability() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        let model = WalletModel(vault: Vault(directory: root, keys: FixtureKeys()))
        await model.start()
        await model.finishWelcome()
        let words = String(repeating: "abandon ", count: 11) + "about"
        let keys = try WalletSource.fromWords(RecoveryPhrase(words), type: .segwit)
        let coordinator = try BitcoinWallet(source: keys)
        let first = try coordinator.receive(index: 0).address
        coordinator.recordBroadcast(try ElectrumChain(address: first).funding)
        let plan = try coordinator.prepare([Recipient(address: "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa", amount: 25_000)],
                                           rate: 3, selected: [], frozen: [], policy: CoinPolicy())
        let signed = try coordinator.sign(plan)
        let url = root.appending(component: "import.psbt")
        try await model.add(WalletRecord(name: "Public", source: keys))
        for (review, expected) in [(plan, IncomingTransaction.Action.sign), (signed, .broadcast)] {
            try XCTUnwrap(Data(base64Encoded: XCTUnwrap(review.psbt))).write(to: url)
            try model.previewTransaction(at: url)
            XCTAssertEqual(model.incomingTransaction?.actions, [expected, .decode])
            XCTAssertNil(model.importedFile)
            model.incomingTransaction = nil
        }
        try await model.add(WalletRecord(name: "Watch only", source: .address(first)))
        try XCTUnwrap(Data(base64Encoded: XCTUnwrap(plan.psbt))).write(to: url)
        try model.previewTransaction(at: url)
        XCTAssertEqual(model.incomingTransaction?.actions, [.decode])
        XCTAssertEqual(model.status, .offline)
        try await model.vault.erase()
    }

    @MainActor
    func testRenamedTransactionOpensOnlyAfterReviewAndCannotSwitchWallets() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        let model = WalletModel(vault: Vault(directory: root, keys: FixtureKeys()))
        await model.start()
        await model.finishWelcome()
        let address = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"
        try await model.add(WalletRecord(name: "Fixture", source: .address(address)))
        let bytes = try ElectrumChain(address: address).funding.serialize()
        let url = root.appending(component: "renamed.pset")
        try Data(bytes.hex.utf8).write(to: url)
        model.bitcoinDraft.label = "In progress"
        model.route(url)
        let prompt = try XCTUnwrap(model.incomingTransaction)
        XCTAssertEqual(prompt.actions, [.broadcast, .decode])
        XCTAssertNil(model.importedFile)
        XCTAssertTrue(model.path.isEmpty)
        XCTAssertEqual(model.bitcoinDraft.label, "In progress")
        model.incomingTransaction = nil
        model.acceptTransaction(.broadcast, from: prompt)
        XCTAssertTrue(model.path.isEmpty)
        try model.previewTransaction(at: url)
        let second = try XCTUnwrap(model.incomingTransaction)
        model.disconnect()
        model.acceptTransaction(.broadcast, from: second)
        XCTAssertNil(model.importedFile)
        XCTAssertTrue(model.path.isEmpty)
        try model.previewTransaction(at: url)
        model.acceptTransaction(.broadcast, from: try XCTUnwrap(model.incomingTransaction))
        XCTAssertEqual(model.path.last, .broadcast)
        XCTAssertEqual(model.importedFile, bytes)
        XCTAssertEqual(model.status, .offline)
        XCTAssertEqual(model.bitcoinDraft.label, "In progress")
        try await model.vault.erase()
    }

    @MainActor
    func testExternalLinkNeedsApprovalAndCannotReplaceAnOpenDraft() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        let vault = Vault(directory: root, keys: FixtureKeys())
        let model = WalletModel(vault: vault)
        let address = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"
        let url = try XCTUnwrap(URL(string: "bitcoin:\(address)?amount=0.000012&label=Coffee"))
        model.route(url)
        await model.start()
        await model.finishWelcome()
        XCTAssertNil(model.payment)
        let phrase = try RecoveryPhrase(String(repeating: "abandon ", count: 11) + "about")
        var wallet = try WalletRecord(name: "Fixture", source: .fromWords(phrase, type: .segwit))
        wallet.enabled = [.ark, .spark]
        try await model.add(wallet)
        let first = try XCTUnwrap(model.incomingPayment)
        XCTAssertEqual(first.choices.map(\.rail), [.bitcoin, .spark, .ark])
        XCTAssertEqual(model.tab, .balance)
        XCTAssertNil(model.payment)
        XCTAssertNil(model.queuedURL)
        model.incomingPayment = nil
        model.acceptPayment(try XCTUnwrap(first.choices.first), from: first)
        XCTAssertNil(model.payment)

        model.tab = .send
        let draft = PaymentRequest(rail: .bitcoin, destination: model.receiveAddress, amount: 2_500)
        model.payment = draft
        model.bitcoinDraft = BitcoinSendDraft(unit: .sats, payment: draft)
        model.bitcoinDraft.label = "In progress"
        model.route(url)
        let preview = try XCTUnwrap(model.incomingPayment)
        XCTAssertEqual(model.payment, draft)
        XCTAssertEqual(model.bitcoinDraft.entries[0].amount, "2500")
        XCTAssertEqual(model.bitcoinDraft.label, "In progress")
        let option = try XCTUnwrap(preview.choices.first)
        model.acceptPayment(option, from: preview)
        XCTAssertEqual(model.payment?.destination, address)
        XCTAssertEqual(model.payment?.amount, 1_200)
        XCTAssertEqual(model.bitcoinDraft.entries[0].address, address)
        XCTAssertEqual(model.bitcoinDraft.label, "Coffee")
        XCTAssertEqual(model.rail, .bitcoin)

        let invoice = try BoltFixture.invoice()
        try model.previewPayment(url.absoluteString + "&lightning=" + invoice)
        let choices = try XCTUnwrap(model.incomingPayment)
        XCTAssertEqual(choices.choices.map(\.rail), [.bitcoin, .spark, .ark])
        let ark = try XCTUnwrap(choices.choices.first { $0.rail == .ark })
        model.acceptPayment(ark, from: choices)
        XCTAssertEqual(model.payment?.destination, invoice)
        XCTAssertEqual(model.layerDraft.entries.first?.address, invoice)
        XCTAssertEqual(model.layerDraft.entries.first?.amount, model.preferences.layerUnit.format(1_200))
        XCTAssertEqual(model.layerDraft.label, "Coffee")
        XCTAssertEqual(model.rail, .ark)
        XCTAssertEqual(model.bitcoinDraft.entries[0].address, "")
        XCTAssertEqual(model.bitcoinDraft.label, "")
        XCTAssertEqual(model.status, .offline)
        XCTAssertEqual(model.tab, .send)
        model.route(url)
        let withdrawal = try XCTUnwrap(model.incomingPayment)
        let spark = try XCTUnwrap(withdrawal.choices.first { $0.rail == .spark })
        model.acceptPayment(spark, from: withdrawal)
        XCTAssertEqual(model.rail, .spark)
        XCTAssertEqual(model.layerDraft.entries.first?.address, address)
        XCTAssertEqual(model.layerDraft.entries.first?.amount, model.preferences.layerUnit.format(1_200))
        XCTAssertEqual(model.layerDraft.label, "Coffee")
        model.chooseSparkAsset("test")
        XCTAssertEqual(model.layerDraft.entries.first?.amount, "")
        model.layerDraft.entries[0].amount = "0.5"
        model.route(url)
        let next = try XCTUnwrap(model.incomingPayment)
        XCTAssertEqual(model.layerDraft.entries.first?.amount, "0.5")
        model.acceptPayment(spark, from: next)
        XCTAssertNil(model.sparkAsset)
        XCTAssertEqual(model.layerDraft.entries.first?.amount, model.preferences.layerUnit.format(1_200))
        model.route(url)
        let stale = try XCTUnwrap(model.incomingPayment)
        model.switchRail(.bitcoin)
        model.acceptPayment(option, from: stale)
        XCTAssertEqual(model.layerDraft.entries.first?.address, "")
        XCTAssertTrue(model.layerDraft.label.isEmpty)
        XCTAssertNil(model.payment)
        XCTAssertNil(model.incomingPayment)
        try await vault.erase()
    }

    @MainActor
    func testFundFreezeSubmitAndOpenOffline() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        let vault = Vault(directory: root, keys: FixtureKeys())
        let model = WalletModel(vault: vault)
        await model.start()
        await model.finishWelcome()
        let phrase = try RecoveryPhrase(String(repeating: "abandon ", count: 11) + "about")
        let record = try WalletRecord(name: "Fixture", source: .fromWords(phrase, type: .taproot))
        try await model.add(record)
        let first = model.receiveAddress
        let fixture = try ElectrumFixture(chain: ElectrumChain(address: first, rejectFirstBroadcast: true))
        let ready = expectation(description: "Local Bitcoin test server")
        fixture.start { ready.fulfill() }
        defer { fixture.close() }
        await fulfillment(of: [ready], timeout: 5)
        let server = ElectrumServer(name: "Local", url: "127.0.0.1", port: try XCTUnwrap(fixture.port), useSsl: false)
        model.profile.preferences.bitcoinServers = [server]
        model.connect(server)
        await model.networkTask?.value
        XCTAssertEqual(model.status, .online)
        XCTAssertEqual(model.balance.total, 100_000)
        XCTAssertEqual(model.current?.receiveIndex, 1)
        XCTAssertNotEqual(model.receiveAddress, first)
        let coin = try XCTUnwrap(model.balance.coins.first)
        let engine = try XCTUnwrap(model.bitcoin)
        let recipientSeed = try RecoveryPhrase(String(repeating: "abandon ", count: 11) + "about", passphrase: "recipient")
        let destination = try SilentReceiver(phrase: recipientSeed).address.value
        let recipient = Recipient(address: destination, amount: 25_000)
        let proposal = try engine.prepare([recipient], rate: 3, selected: [coin.id], frozen: [], policy: CoinPolicy())
        XCTAssertEqual(Array(proposal.silentRecipients.values), [destination])
        let signed = try engine.sign(proposal)
        model.selectedCoins = [coin.id, "spent:0"]
        model.reconcileSelectedCoins()
        XCTAssertEqual(model.selectedCoins, [coin.id])
        model.bitcoinDraft.label = "Draft payment"
        model.updateWallet {
            $0.frozen = [coin.id]
            $0.pendingPSBT = proposal.psbt
        }
        // Freezing an input between signing and submission invalidates approval.
        for manual in [false, true] {
            do {
                _ = try await model.broadcast(signed, manual: manual)
                XCTFail("Broadcast with a frozen input")
            } catch { XCTAssertEqual(error as? WalletError, .stale) }
        }
        XCTAssertNil(model.current?.silentRecipients?[signed.txid])
        model.updateWallet { $0.frozen = [] }
        do {
            _ = try await model.broadcast(signed)
            XCTFail("Accepted the wrong transaction identifier")
        } catch { XCTAssertEqual(error as? WalletError, .invalidTransaction) }
        XCTAssertFalse(model.spending)
        XCTAssertEqual(model.balance.total, 100_000)
        XCTAssertNotNil(model.current?.pendingPSBT)
        XCTAssertEqual(model.bitcoinDraft.label, "Draft payment")
        XCTAssertEqual(model.current?.silentRecipients?[signed.txid], signed.silentRecipients)
        XCTAssertEqual(model.selectedCoins, [coin.id])
        fixture.rejectBroadcasts("sendrawtransaction RPC error - bad-txns-inputs-missingorspent")
        do {
            _ = try await model.broadcast(signed)
            XCTFail("Accepted spent inputs")
        } catch { XCTAssertEqual(error as? WalletError, .spentInputs) }
        XCTAssertFalse(model.spending)
        XCTAssertNotNil(model.pendingSync)
        XCTAssertTrue(model.pendingBlock)
        await model.pendingSync?.value
        await model.networkTask?.value
        XCTAssertEqual(model.status, .online)
        XCTAssertEqual(model.balance.total, 100_000)
        XCTAssertNotNil(model.current?.pendingPSBT)
        fixture.rejectBroadcasts(nil)
        let txid = try await model.broadcast(signed)
        XCTAssertEqual(txid, signed.txid)
        XCTAssertNil(model.current?.pendingPSBT)
        XCTAssertTrue(model.bitcoinDraft.label.isEmpty)
        XCTAssertTrue(model.selectedCoins.isEmpty)
        let change = 75_000 - (try XCTUnwrap(signed.fee))
        XCTAssertEqual(model.balance.total, change)
        do {
            _ = try await model.broadcast(signed)
            XCTFail("A spent coin was accepted twice")
        } catch { XCTAssertEqual(error as? WalletError, .stale) }
        model.sync()
        await model.networkTask?.value
        XCTAssertEqual(model.balance.history.count, 2)
        XCTAssertEqual(model.balance.total, change)
        model.disconnect()
        await model.disconnectTask?.value
        try await model.commit(model.profile)
        await vault.lock()
        let reopened = WalletModel(vault: vault)
        await reopened.start()
        XCTAssertEqual(reopened.status, .offline)
        XCTAssertEqual(reopened.receiveAddress, model.receiveAddress)
        XCTAssertEqual(reopened.balance.total, change)
        XCTAssertEqual(reopened.balance.coins.first?.txid, signed.txid)
        XCTAssertEqual(reopened.current?.silentRecipients?[signed.txid], signed.silentRecipients)
        XCTAssertNil(reopened.current?.pendingPSBT)
        try await vault.erase()
    }

    @MainActor
    func testWalletConnectionFailoverAndDisconnect() async throws {
        let address = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"
        let script = try Address(address: address, network: .bitcoin).scriptPubkey().toBytes()
        let input = "0100000001" + String(repeating: "22", count: 32) + "0000000000ffffffff01"
        var raw = try XCTUnwrap(Data(hex: input))
        raw += BitcoinEncoding.little(UInt64(80_000)) + BitcoinEncoding.sized(script) + Data(repeating: 0, count: 4)
        let tx = try Transaction(transactionBytes: raw)
        let fixture = try ElectrumFixture(transactionHex: raw.hex, txid: tx.computeTxid().description,
                                         hash: AddressHistory.scriptHash(address))
        let ready = expectation(description: "Local Electrum fixture ready")
        fixture.start { ready.fulfill() }
        defer { fixture.close() }
        await fulfillment(of: [ready], timeout: 5)
        let first = ElectrumServer(name: "Unavailable", url: "127.0.0.1", port: 1, useSsl: false)
        let backup = ElectrumServer(name: "Fixture", url: "127.0.0.1", port: try XCTUnwrap(fixture.port), useSsl: false)
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        let vault = Vault(directory: root, keys: FixtureKeys())
        let model = WalletModel(vault: vault)
        await model.start()
        await model.finishWelcome()
        let record = WalletRecord(name: "Fixture", source: .address(address))
        try await model.add(record)
        XCTAssertEqual(model.status, .offline)
        XCTAssertNil(model.server)
        XCTAssertNil(model.refreshTimer)
        model.profile.preferences.bitcoinServers = [first, backup]
        model.profile.preferences.automaticBitcoin = true
        model.profile.preferences.selectedFees = .electrum
        model.connect(first)
        await model.networkTask?.value
        await model.marketTask?.value
        XCTAssertEqual(model.status, .online)
        XCTAssertEqual(model.preferences.bitcoinServerID, backup.id)
        let connected = await model.server?.settings
        XCTAssertEqual(connected, backup)
        XCTAssertEqual(model.balance.total, 80_000)
        XCTAssertEqual(model.balance.history.first?.id, tx.computeTxid().description)
        XCTAssertNotNil(model.subscription)
        XCTAssertNotNil(model.refreshTimer)
        XCTAssertNotNil(model.current?.alerts)
        XCTAssertEqual(try XCTUnwrap(model.fees?.medium), 2, accuracy: 1e-8)
        func feeCalls() -> Int { fixture.receivedMethods.filter { $0 == "blockchain.estimatefee" }.count }
        let initialCalls = feeCalls()
        XCTAssertEqual(initialCalls, 3)
        model.refreshMarket()
        await model.marketTask?.value
        XCTAssertEqual(feeCalls(), initialCalls)
        fixture.setFeeRate(-1)
        model.refreshMarket(force: true)
        model.refreshMarket()
        await model.marketTask?.value
        XCTAssertTrue(model.feeUnavailable)
        XCTAssertNil(model.fees)
        let failedCalls = feeCalls()
        XCTAssertGreaterThan(failedCalls, initialCalls)
        fixture.setFeeRate(0.00004)
        model.refreshMarket()
        await model.marketTask?.value
        XCTAssertFalse(model.feeUnavailable)
        XCTAssertEqual(try XCTUnwrap(model.fees?.medium), 4, accuracy: 1e-8)
        XCTAssertEqual(feeCalls(), failedCalls + 3)
        model.feesUpdated = .now.advanced(by: .seconds(-61))
        model.refreshMarket()
        await model.marketTask?.value
        XCTAssertEqual(feeCalls(), failedCalls + 6)
        XCTAssertNil(model.price)
        model.sync()
        await model.networkTask?.value
        XCTAssertEqual(model.status, .online)
        XCTAssertEqual(model.balance.history.count, 1)
        model.disconnect()
        await model.disconnectTask?.value
        XCTAssertEqual(model.status, .offline)
        XCTAssertNil(model.server)
        XCTAssertNil(model.fees)
        XCTAssertNil(model.refreshTimer)
        XCTAssertNil(model.subscription)
        XCTAssertNil(model.pendingSync)
        XCTAssertEqual(model.balance.total, 80_000)
        try await model.commit(model.profile)
        await vault.lock()
        let reopened = WalletModel(vault: vault)
        await reopened.start()
        XCTAssertEqual(reopened.current?.id, record.id)
        XCTAssertEqual(reopened.status, .offline)
        XCTAssertEqual(reopened.preferences.bitcoinServer, backup)
        XCTAssertEqual(reopened.balance.total, 80_000)
        XCTAssertNil(reopened.server)
        try await vault.erase()
    }
}
