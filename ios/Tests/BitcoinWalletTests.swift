import Bark
import BitcoinDevKit
import XCTest
@testable import IbisKit

final class BitcoinWalletTests: XCTestCase {
    let destination = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"
    let feeRate = 3.0
    let policy = CoinPolicy()

    func source(_ type: AddressType = .segwit) throws -> WalletSource {
        try .fromWords(RecoveryPhrase(SeedPhraseTests.mnemonic), type: type)
    }

    #if os(macOS)
    private var chain: PrivateChain?
    #endif

    /// Use the same scenarios and assertions for offline fixtures and regtest.
    private func enableRegtestIfRequested() throws {
        #if os(macOS)
        guard PrivateChain.enabled else { return }
        let node = PrivateChain()
        try node.start()
        addTeardownBlock { node.stop() }
        chain = node
        #endif
    }

    private func checkAcceptance(_ transaction: TransactionReview) throws {
        #if os(macOS)
        try chain?.check(transaction)
        #endif
    }

    /// Synthetic funding never touches a server. A distinct fictitious input makes each txid unique.
    func fund(_ engine: BitcoinWallet, value: UInt64 = 100_000, index: UInt32 = 0) throws {
        #if os(macOS)
        if let chain { return try chain.fund(engine, value: value, index: index) }
        #endif
        let address = try engine.receive(index: index).address
        let script = try Address(address: address, network: .bitcoin).scriptPubkey().toBytes()
        let fakeInput = String(repeating: index == 0 ? "11" : "22", count: 32)
        let input = "0100000001" + fakeInput + "0000000000ffffffff01"
        var raw = try XCTUnwrap(Data(hex: input))
        raw.append(withUnsafeBytes(of: value.littleEndian) { Data($0) })
        raw.append(UInt8(script.count))
        raw.append(script)
        raw.append(Data(repeating: 0, count: 4))
        let tx = try Transaction(transactionBytes: raw)
        XCTAssertFalse(try TransactionReview(transaction: tx, wallet: engine.wallet).finalized)
        engine.recordBroadcast(tx, at: Date(timeIntervalSince1970: 1_700_000_000))
    }

    #if os(macOS)
    func testPayjoinExchangeWithBDKWallets() throws {
        try enableRegtestIfRequested()
        for type in AddressType.allCases {
            try checkPayjoin(senderType: type, receiverType: type)
        }
        try checkPayjoin(senderType: .segwit, receiverType: .taproot, substitute: true)
        try checkPayjoin(senderType: .taproot, receiverType: .nested)
    }

    private func checkPayjoin(senderType: AddressType, receiverType: AddressType, substitute: Bool = false) throws {
        let mailbox = try PayjoinMailbox()
        let payer = try BitcoinWallet(source: source(senderType))
        let payerRecord = WalletRecord(name: "Sender", source: payer.source)
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: "receiver")
        let payee = try BitcoinWallet(source: .fromWords(phrase, type: receiverType))
        var payeeRecord = WalletRecord(name: "Receiver", source: payee.source)
        try fund(payer)
        try fund(payee, value: 62_000)

        let address = try payee.receive(index: 1).address
        let relay = try PayjoinEndpoint("https://relay.example")
        let offer = try PayjoinProtocol.offer(address: address, amount: 45_000, directory: "https://directory.example",
                                              keys: mailbox.read())
        var request = try PaymentRequest.parse(XCTUnwrap(offer.uri))
        request.disableOutputSubstitution = !substitute
        var receiver = try PayjoinSession(request: request, relay: relay, tor: false, update: offer)
        receiver.substitute = payee.wallet.revealNextAddress(keychain: .internal).address.scriptPubkey().toBytes()
        let built = try payer.payjoinOriginal(request, rate: 3, selected: [], record: payerRecord, policy: policy)
        let signed = try payer.sign(built)
        let start = try PayjoinProtocol.start(request, signed: signed, rate: 3)
        var sender = try PayjoinSession(request: request, relay: relay, tor: false, update: start, original: signed)
        try mailbox.advance(&sender)
        try mailbox.advance(&receiver)
        XCTAssertEqual(receiver.phase, .checkingOriginal)
        let selection = try payee.payjoinSelection(session: receiver, record: payeeRecord, policy: policy, feeRate: 3)
        try receiver.apply(PayjoinProtocol.contribute(events: receiver.events, selection: selection))
        XCTAssertEqual(receiver.phase, .reviewReceiver)
        payeeRecord.payjoins = [receiver]
        XCTAssertEqual(payeeRecord.payjoinReservations.count, 1)
        XCTAssertTrue(try payee.payjoinCandidates(record: payeeRecord, policy: policy, feeRate: 3).isEmpty)
        let review = try PayjoinReview(session: receiver, engine: payee, record: payeeRecord)
        let contribution = try review.sign(engine: payee, session: receiver)
        XCTAssertFalse(contribution.finalized)
        let finalized = try PayjoinProtocol.finalize(events: receiver.events, psbt: XCTUnwrap(contribution.psbt))
        try receiver.apply(finalized)
        try mailbox.advance(&receiver)
        try mailbox.advance(&sender)
        XCTAssertEqual(sender.phase, .reviewSender)
        let payment = try PayjoinReview(session: sender, engine: payer, record: payerRecord)
        XCTAssertEqual(payment.walletFee + review.walletFee, payment.totalFee)
        XCTAssertEqual(payment.transaction.outputs.contains { $0.destination == address }, !substitute)
        let final = try payment.sign(engine: payer, session: sender)
        XCTAssertTrue(final.finalized)
        XCTAssertNotEqual(final.txid, signed.txid)
        try checkAcceptance(final)
        try checkAcceptance(signed)
        XCTAssertEqual(try PayjoinProtocol.classify(events: receiver.events, transaction: XCTUnwrap(final.raw)), .payjoin)
        XCTAssertEqual(try PayjoinProtocol.classify(events: receiver.events, transaction: XCTUnwrap(signed.raw)), .fallback)
        var frozen = payerRecord
        frozen.frozen = sender.reserved
        XCTAssertThrowsError(try PayjoinReview(session: sender, engine: payer, record: frozen))
        let fallback = try sender.fallbackTransaction(engine: payer, record: payerRecord)
        XCTAssertEqual(fallback.txid, signed.txid)
        XCTAssertThrowsError(try sender.fallbackTransaction(engine: payer, record: frozen))
        let history = Activity(id: final.txid, rail: .bitcoin, delta: 44_800, pending: true, bytes: final.raw)
        // Persist the post-signing event log, as the live worker does. Before
        // that state there is no approved proposal for the SDK to recognize.
        XCTAssertNil(payeeRecord.payjoins?.first?.settlement(in: [history]))
        payeeRecord.payjoins = [receiver]
        payeeRecord.reconcilePayjoins([history])
        XCTAssertEqual(payeeRecord.payjoins?.first?.phase, .completed)
        XCTAssertTrue(payeeRecord.payjoinReservations.isEmpty)
        var requiredRequest = request
        requiredRequest.payjoinRequired = true
        var mandatory = try PayjoinSession(request: requiredRequest, relay: relay, tor: false, update: start, original: signed)
        XCTAssertFalse(mandatory.canFallback)
        mandatory.end(.expired)
        XCTAssertTrue(mandatory.reserved.isEmpty)
        sender.end(.expired)
        XCTAssertTrue(sender.canFallback)
        XCTAssertFalse(sender.reserved.isEmpty)
        sender.end(.cancelled)
        XCTAssertTrue(sender.reserved.isEmpty)
        receiver.end(.completed, txid: final.txid)
        XCTAssertFalse(receiver.active)
        XCTAssertTrue(receiver.reserved.isEmpty)
    }
    #endif

    func testSignedBDKFallbackEntersPayjoinSender() throws {
        let engine = try BitcoinWallet(source: source())
        try fund(engine)
        let receiver = try BitcoinWallet(source: source(.taproot))
        let address = try receiver.receive(index: 0).address
        let offer = try PayjoinProtocol.offer(address: address, amount: 30_000,
                                               directory: "https://directory.example", keys: PayjoinTests.keys())
        let request = try PaymentRequest.parse(XCTUnwrap(offer.uri))
        let payment = Recipient(address: request.destination, amount: request.amount)
        let proposal = try engine.prepare([payment], rate: feeRate, selected: [], frozen: [], policy: policy)
        XCTAssertThrowsError(try PayjoinProtocol.start(request, signed: proposal, rate: feeRate))
        let signed = try engine.sign(proposal)
        let sender = try PayjoinProtocol.start(request, signed: signed, rate: feeRate)
        XCTAssertEqual(sender.phase, .postingOriginal)
        XCTAssertEqual(sender.fallback, signed.raw)
        let post = try PayjoinExchange(sender: true, events: sender.events, relay: "https://relay.example")
        XCTAssertEqual(post.packet.url.host, "relay.example")
        XCTAssertEqual(post.packet.contentType, "message/ohttp-req")
    }

    func testArkRegistrationAndClaimBindTheReviewedTransaction() throws {
        let engine = try BitcoinWallet(source: source())
        try fund(engine)
        let send = Recipient(address: destination, amount: nil)
        let proposal = try engine.prepare([send], rate: feeRate, selected: [], frozen: [], policy: policy)
        let fee = try XCTUnwrap(proposal.fee)
        let psbt = try XCTUnwrap(proposal.psbt)
        let signed = try engine.sign(proposal)
        let funding = BoardFundingInfo(address: destination, expiryHeight: 1234, userPubkey: "synthetic")
        XCTAssertThrowsError(try ArkBoardRegistration(signed: proposal, funding: funding))
        let registration = try ArkBoardRegistration(signed: signed, funding: funding)
        let reopened = try JSONDecoder().decode(ArkBoardRegistration.self, from: JSONEncoder().encode(registration))
        XCTAssertEqual(try reopened.transaction().computeTxid().description, signed.txid)
        XCTAssertEqual(reopened.amount, 100_000 - fee)
        var record = WalletRecord(name: "Ark", source: engine.source)
        record.arkBoardTransaction = reopened
        XCTAssertEqual(record.unavailableCoins, Set(signed.inputs))
        XCTAssertTrue(record.unavailableCoins(except: .ark(signed.txid)).isEmpty)
        XCTAssertFalse(record.unavailableCoins(except: .spark(signed.txid)).isEmpty)
        let failed = Activity(id: signed.txid, rail: .bitcoin, delta: -100_000, failed: true)
        record.reconcileFunding([failed], on: .bitcoin)
        XCTAssertNotNil(record.arkBoardTransaction)
        record.reconcileFunding([Activity(id: signed.txid, rail: .bitcoin, delta: -100_000)], on: .bitcoin)
        XCTAssertNil(record.arkBoardTransaction)
        XCTAssertTrue(record.unavailableCoins.isEmpty)
        XCTAssertThrowsError(try ArkBoardQuote.fundingAmount(signed, to: "other"))
        let claim = ExitClaimTransaction(psbtBase64: psbt, feeSats: fee, vtxoIds: ["a"], skippedVtxoIds: [])
        let preview = try ArkClaim(claim, ids: ["a"], destination: destination, gross: 100_000)
        XCTAssertThrowsError(try ArkClaim(claim, ids: ["b"], destination: destination, gross: 100_000))
        XCTAssertThrowsError(try ArkClaim(claim, ids: ["a"], destination: "other", gross: 100_000))
        XCTAssertThrowsError(try ArkClaim(claim, ids: ["a"], destination: destination, gross: 100_001))
        XCTAssertThrowsError(try preview.finalize(psbt))
        let final = try preview.finalize(XCTUnwrap(signed.psbt))
        XCTAssertEqual(final.raw, registration.raw)
    }

    func testArkBroadcastRaceChecksTheSignedPaymentWithoutResending() async throws {
        let engine = try BitcoinWallet(source: source())
        try fund(engine)
        let payment = Recipient(address: destination, amount: 25_000)
        let review = try engine.prepare([payment], rate: feeRate, selected: [], frozen: [], policy: policy)
        let signed = try engine.sign(review)
        let attempt = try ArkBroadcast(raw: XCTUnwrap(signed.raw))
        let local = try LocalService(.http { request in
            XCTAssertEqual(request.method, "GET")
            XCTAssertEqual(request.path, "/api/tx/\(attempt.txid)/raw")
            return LocalService.Reply(data: attempt.raw)
        })
        let port = try await local.start(on: self)
        defer { local.close() }
        var submissions = 0
        var checks = 0
        let recovered = try await attempt.resolve(delay: .zero) {
            submissions += 1
            throw WalletError.network
        } lookup: {
            checks += 1
            if checks < 3 { throw WalletError.network }
            return try await attempt.lookup(on: "http://127.0.0.1:\(port)/api")
        }
        XCTAssertEqual(recovered, signed.txid)
        XCTAssertEqual(submissions, 1)
        XCTAssertEqual(checks, 3)

        let observed = try await attempt.resolve(publish: false, delay: .zero) {
            XCTFail("Published even though the board was no longer pending")
            return attempt.txid
        } lookup: { attempt.raw }
        XCTAssertEqual(observed, signed.txid)
        struct Duplicate: Swift.Error, CustomStringConvertible {
            let description = "txn-already-known"
        }
        let duplicate = try await attempt.resolve(delay: .zero) { throw Duplicate() } lookup: { throw WalletError.network }
        XCTAssertEqual(duplicate, signed.txid)
        do {
            _ = try await attempt.resolve(delay: .zero) { throw WalletError.network } lookup: { throw WalletError.network }
            XCTFail("A timeout was treated as successful")
        } catch { XCTAssertEqual(error as? WalletError, .paymentUnknown) }
        do {
            _ = try await attempt.resolve(delay: .zero) { throw Duplicate() } lookup: { Data([0]) }
            XCTFail("Accepted invalid transaction bytes")
        } catch { XCTAssertEqual(error as? WalletError, .invalidTransaction) }
    }

    func testSparkDepositSignsSelectedCoinsAndPersistsExactRetry() throws {
        for script in AddressType.allCases {
            let engine = try BitcoinWallet(source: source(script))
            try fund(engine)
            try fund(engine, value: 20_000, index: 1)
            var wallet = WalletRecord(name: "Deposit", source: engine.source)
            wallet.snapshot = try engine.snapshot()
            let coin = try XCTUnwrap(engine.coins().first(where: { $0.value == 100_000 }))
            let server = ElectrumServer(name: "Offline", url: "example.org")
            let funding = try SparkFunding(record: wallet, address: destination, personal: true,
                                           amount: script == .segwit ? nil : 25_000,
                                           rate: feeRate, selected: [coin.id], policy: policy, server: server)
            XCTAssertEqual(funding.review.inputs, [coin.id])
            wallet.frozen.insert(coin.id)
            XCTAssertThrowsError(try funding.sign(in: &wallet, label: nil))
            wallet.frozen = []
            let pending = try funding.sign(in: &wallet, label: "Top up")
            if script == .segwit { XCTAssertEqual(pending.amount + pending.fee, coin.value) }
            else { XCTAssertEqual(pending.amount, 25_000) }
            XCTAssertTrue(wallet.unavailableCoins.contains(coin.id))
            XCTAssertThrowsError(try funding.sign(in: &wallet, label: nil))
            let bytes = try JSONEncoder().encode(wallet)
            var reopened = try JSONDecoder().decode(WalletRecord.self, from: bytes)
            let saved = try XCTUnwrap(reopened.pendingSparkDeposit)
            XCTAssertEqual(try saved.transaction(for: reopened).serialize(), pending.raw)
            var seen = reopened
            seen.reconcileFunding([Activity(id: pending.txid, rail: .bitcoin, delta: -25_000)], on: .bitcoin)
            XCTAssertNil(seen.pendingSparkDeposit)
            XCTAssertEqual(seen.labels[.bitcoin].transactions[pending.txid], "Top up")
            XCTAssertFalse(seen.unavailableCoins.contains(coin.id))
            reopened.frozen.insert(coin.id)
            XCTAssertThrowsError(try saved.transaction(for: reopened))
            reopened.frozen = []
            try reopened.finishSparkDeposit(saved)
            XCTAssertNil(reopened.pendingSparkDeposit)
            XCTAssertFalse(reopened.unavailableCoins.contains(coin.id))
            XCTAssertEqual(reopened[history: .spark].depositAddresses[pending.txid], destination)
            XCTAssertEqual(reopened.labels[.bitcoin].transactions[pending.txid], "Top up")
            XCTAssertEqual(reopened[history: .bitcoin].transactionSources[pending.txid], .transfer)
            XCTAssertThrowsError(try reopened.finishSparkDeposit(saved))
            let updated = try reopened.transferWallet()
            XCTAssertFalse(updated.coins().contains(where: { $0.id == coin.id }))
        }
    }

    func testWithdrawalReservesLocalAddressAndValidatesCustomTarget() throws {
        let engine = try BitcoinWallet(source: source())
        try fund(engine)
        var record = WalletRecord(name: "Withdraw", source: engine.source)
        record.snapshot = try engine.snapshot()
        let target = try BitcoinTransferTarget(record: record, custom: nil, amount: 10_000)
        XCTAssertEqual(target.index, 1)
        XCTAssertEqual(target.address, try engine.receive(index: 1).address)
        try target.reserve(in: &record)
        XCTAssertEqual(record.receiveIndex, 2)
        XCTAssertThrowsError(try target.reserve(in: &record))
        let custom = try BitcoinTransferTarget(record: record, custom: destination, amount: 10_000)
        try custom.reserve(in: &record)
        XCTAssertEqual(record.receiveIndex, 2)
        XCTAssertThrowsError(try BitcoinTransferTarget(record: record, custom: "bitcoin:\(destination)?amount=0.1",
                                                       amount: 10_000))
        XCTAssertThrowsError(try BitcoinTransferTarget(record: record, custom: "bitcoin:\(destination)?pj=https://example.com",
                                                       amount: 10_000))
    }

    func testSearchIncludesUnloadedPagesAndShowAllPreservesSpentRows() throws {
        let engine = try BitcoinWallet(source: source(), gap: 30)
        _ = try engine.receive(index: 145)
        let addresses = BitcoinAddressBook(engine)
        let unused = try addresses.rows(group: .receive)
        XCTAssertEqual(unused.count, 146)
        let before = engine.wallet.derivationIndex(keychain: .internal)
        XCTAssertEqual(try addresses.rows(group: .change).count, 100)
        XCTAssertEqual(engine.wallet.derivationIndex(keychain: .internal), before)
        var browser = AddressBrowser()
        let last = try XCTUnwrap(unused.last)
        XCTAssertEqual(browser.results(unused, labels: [:]).count, 20)
        browser.query = "#145"
        XCTAssertEqual(browser.results(unused, labels: [:]), [last])
        browser.query = "savings"
        XCTAssertEqual(browser.results(unused, labels: [last.address: "Savings account"]), [last])
        browser.query = String(last.address.uppercased().suffix(14))
        XCTAssertEqual(browser.results(unused, labels: [:]), [last])
        browser.query = ""
        browser.expand(.receive)
        XCTAssertEqual(browser.results(unused, labels: [:]).count, 40)
        XCTAssertEqual(AddressBrowser.unusedCount(used: [1, 202], revealed: 3, gap: 50, minimum: 100), 251)

        var history = [AddressEntry]()
        for index: UInt32 in 0..<51 {
            let balance: UInt64 = index == 0 ? 50 : 0
            history.append(AddressEntry(address: "row-\(index)", index: index, change: index == 0,
                                        transactionCount: 1, balance: balance, silent: index == 2))
        }
        history.sort(by: AddressEntry.fundedFirst)
        XCTAssertEqual(history.first?.address, "row-0")
        var used = AddressBrowser()
        used.query = "sp"
        XCTAssertEqual(used.results(history, labels: [:]).map(\.address), ["row-2"])
        used.query = "row-"
        XCTAssertEqual(used.results(history, labels: [:]).count, 51)
        used.query = ""
        XCTAssertEqual(used.results(history, labels: [:]).count, 20)
        used.expand(.used)
        XCTAssertEqual(used.results(history, labels: [:]), history)
    }

    func testAddressBookSeparatesGapsAndRetainsSpentOutputs() throws {
        let engine = try BitcoinWallet(source: source())
        try fund(engine, index: 2)
        let emptyIndex = engine.wallet.derivationIndex(keychain: .external)
        let before = BitcoinAddressBook(engine)
        XCTAssertEqual(try before.rows(group: .receive, count: 4).map(\.index), [0, 1, 3, 4])
        XCTAssertEqual(try before.rows(group: .change, count: 2).map(\.index), [0, 1])
        XCTAssertEqual(try before.rows(group: .used, count: 20).map(\.index), [2])
        XCTAssertEqual(engine.wallet.derivationIndex(keychain: .external), emptyIndex)
        let payment = Recipient(address: destination, amount: 25_000)
        let review = try engine.prepare([payment], rate: feeRate, selected: [], frozen: [], policy: policy)
        let signed = try engine.sign(review)
        engine.recordBroadcast(try Transaction(transactionBytes: XCTUnwrap(signed.raw)))
        let after = BitcoinAddressBook(engine)
        let history = try after.rows(group: .used, count: 20)
        XCTAssertEqual(history.count, 2)
        let spent = try XCTUnwrap(history.first { !$0.change })
        XCTAssertEqual(spent.index, 2)
        XCTAssertTrue(spent.used)
        XCTAssertEqual(spent.balance, 0)
        XCTAssertEqual(spent.transactionCount, 1)
        let receivedChange = try XCTUnwrap(history.first { $0.change })
        XCTAssertEqual(receivedChange.balance, engine.balance().total)
        XCTAssertFalse(try after.rows(group: .change, count: 20).contains { $0.index == receivedChange.index })
        XCTAssertThrowsError(try after.rows(group: .used, count: 5001))
    }

    func testFreshAddressesSkipLabelsAndStaleWithdrawalIsRejected() throws {
        let engine = try BitcoinWallet(source: source())
        try fund(engine, index: 1)
        var record = WalletRecord(name: "Withdraw", source: engine.source)
        let first = try engine.receive(index: 0).address
        record.labels[.bitcoin].addresses[first.uppercased()] = "Invoice"
        record.snapshot = try engine.snapshot()
        let reserved = record.reservedBitcoinAddresses
        XCTAssertTrue(reserved.contains(first))
        XCTAssertEqual(try engine.freshReceive(from: 0, reserved: reserved).index, 2)
        let target = try BitcoinTransferTarget(record: record, custom: nil, amount: 1000)
        XCTAssertEqual(target.index, 2)
        record.labels[.bitcoin].addresses[target.address] = "A new label"
        XCTAssertThrowsError(try target.reserve(in: &record)) { error in
            XCTAssertEqual(error as? WalletError, .stale)
        }
        let next = try BitcoinTransferTarget(record: record, custom: nil, amount: 1000)
        XCTAssertEqual(next.index, 3)
        record.labels[.bitcoin].addresses[try engine.receive(index: 4).address] = "Pending payment"
        try next.reserve(in: &record)
        XCTAssertEqual(record.receiveIndex, 5)
    }

    func testFundReviewSignAndReload() throws {
        for type in AddressType.allCases {
            let engine = try BitcoinWallet(source: source(type))
            try fund(engine)
            let snapshot = try JSONEncoder().encode(engine.snapshot())
            XCTAssertFalse(String(decoding: snapshot, as: UTF8.self).contains("xprv"))
            let loaded = try BitcoinWallet(source: source(type), snapshot: JSONDecoder().decode(ChainSnapshot.self, from: snapshot))
            XCTAssertEqual(loaded.balance().total, 100_000)
            let coin = try XCTUnwrap(loaded.coins().first)
            let payment = Recipient(address: destination, amount: 25_000)
            let review = try loaded.prepare([payment], rate: feeRate, selected: [coin.id], frozen: [], policy: policy)
            XCTAssertTrue(review.replaceable)
            XCTAssertEqual(review.inputs, [coin.id])
            XCTAssertEqual(review.outputs.first { !$0.mine }?.amount, 25_000)
            XCTAssertFalse(review.finalized)
            try loaded.validateSpend(review, frozen: [])
            XCTAssertThrowsError(try loaded.validateSpend(review, frozen: [coin.id]))
            let signed = try loaded.sign(review)
            try loaded.validateSpend(signed, frozen: [])
            XCTAssertTrue(signed.finalized)
            XCTAssertEqual(signed.fee, review.fee)
            let proposal = try TransactionFile(Data(XCTUnwrap(review.psbt).utf8))
            XCTAssertEqual(proposal.kind, .psbt)
            XCTAssertNoThrow(try proposal.validate())
            let raw = try XCTUnwrap(signed.raw)
            let decoded = try TransactionReview.decode(raw, wallet: loaded.wallet)
            XCTAssertEqual(decoded.txid, signed.txid)
            loaded.recordBroadcast(try Transaction(transactionBytes: raw))
            XCTAssertThrowsError(try loaded.validateSpend(signed, frozen: []))
            XCTAssertEqual(loaded.balance().total, 75_000 - (signed.fee ?? 0))
            XCTAssertEqual(loaded.balance().history.count, 2)
        }
    }

    func testFinalizedNFCReturnMatchesOnlyOriginalPlan() throws {
        let engine = try BitcoinWallet(source: source())
        try fund(engine)
        func proposal(_ amount: UInt64) throws -> TransactionReview {
            try engine.prepare([Recipient(address: destination, amount: amount)], rate: feeRate,
                               selected: [], frozen: [], policy: policy)
        }
        let plan = try proposal(10_000)
        let signature = try engine.sign(plan)
        let raw = try XCTUnwrap(signature.raw)
        let message = try NFCTransfer.records(for: .transaction(raw))
        let scan = try NFCTransfer.parse(message)
        XCTAssertTrue(scan.verified)
        let response = try TransactionReview.decode(scan.data, wallet: engine.wallet)
        let final = try plan.acceptingFinalTransaction(response, wallet: engine.wallet)
        XCTAssertEqual(final.raw, raw)
        XCTAssertEqual(final.fee, plan.fee)
        try engine.validateSpend(final, frozen: [])
        XCTAssertThrowsError(try proposal(20_000).acceptingFinalTransaction(response, wallet: engine.wallet))
        XCTAssertThrowsError(try plan.acceptingFinalTransaction(signature, wallet: engine.wallet))
        var changed = raw
        changed[changed.endIndex - 1] ^= 0x01
        let changedLocktime = try TransactionReview.decode(changed, wallet: engine.wallet)
        XCTAssertThrowsError(try plan.acceptingFinalTransaction(changedLocktime, wallet: engine.wallet))
    }

    func testSilentPaymentSignedTransactionRecoveredByReceiver() throws {
        try enableRegtestIfRequested()
        let receiver = try SilentReceiver(phrase: RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: "recipient"))
        let label = try receiver.labeled(8)
        let payments = [Recipient(address: label.value, amount: 25_000), Recipient(address: destination, amount: 17_000),
                        Recipient(address: receiver.address.value, amount: nil)]
        let curve = try Curve()
        for type in AddressType.allCases {
            let engine = try BitcoinWallet(source: source(type))
            try fund(engine)
            // Android's sender does not infer a key type from an outer P2SH script.
            if type == .nested {
                XCTAssertThrowsError(try engine.prepare(payments, rate: 3, selected: [], frozen: [], policy: policy)) {
                    XCTAssertEqual($0 as? WalletError, .unavailable)
                }
                continue
            }
            let coin = try XCTUnwrap(engine.coins().first)
            let built = try engine.prepare(payments, rate: 3, selected: [], frozen: [], policy: policy)
            let signed = try engine.sign(built)
            XCTAssertTrue(signed.finalized)
            XCTAssertEqual(signed.silentRecipients.count, 2)
            try checkAcceptance(signed)
            let tx = try Transaction(transactionBytes: XCTUnwrap(signed.raw))
            let input = try XCTUnwrap(tx.input().first)
            let point = try XCTUnwrap(SilentPayment.publicInput(prevout: coin.script, scriptSig: input.scriptSig.toBytes(),
                                                                 witness: input.witness, curve: curve))
            let tweak = try SilentPayment.tweakKey(publicKeys: [point], outpoints: [coin.id], curve: curve)
            let outputs = tx.output().map { $0.scriptPubkey.toBytes() }
            let matches = try receiver.scan(tweak: tweak, outputs: outputs, labels: [8])
            XCTAssertEqual(matches.count, 2)
            let labeled = try XCTUnwrap(matches.first { $0.label == 8 })
            XCTAssertEqual(tx.output()[labeled.index].value.toSat(), 25_000)
            let ordinary = try XCTUnwrap(matches.first { $0.label == nil })
            XCTAssertEqual(tx.output()[ordinary.index].value.toSat(), 58_000 - (signed.fee ?? 0))
            try engine.validateSpend(signed, frozen: [])
            XCTAssertThrowsError(try engine.validateSpend(signed, frozen: [coin.id]))
        }
    }

    func testSpendRecoveredSilentOutputIndividuallyAndWithDescriptorFunds() throws {
        try enableRegtestIfRequested()
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: "silent test")
        let receiver = try SilentReceiver(phrase: phrase)
        let receivedSource = try WalletSource.fromWords(phrase, type: .segwit)
        let sender = try BitcoinWallet(source: source(.taproot))
        try fund(sender)
        let send = Recipient(address: try receiver.labeled(1).value, amount: 65_000)
        let built = try sender.prepare([send], rate: 2, selected: [], frozen: [], policy: policy)
        let signed = try sender.sign(built)
        let funding = try Transaction(transactionBytes: XCTUnwrap(signed.raw))
        let prevout = try XCTUnwrap(sender.coins().first)
        #if os(macOS)
        try chain?.submit(signed, to: sender)
        #endif
        let curve = try Curve()
        let input = try XCTUnwrap(funding.input().first)
        let point = try XCTUnwrap(SilentPayment.publicInput(prevout: prevout.script, scriptSig: input.scriptSig.toBytes(),
                                                            witness: input.witness, curve: curve))
        let tweak = try SilentPayment.tweakKey(publicKeys: [point], outpoints: [prevout.id], curve: curve)
        let item = SilentHistoryItem(txid: signed.txid, tweak: tweak.hex, height: 900_000)
        var ledger = SilentLedger()
        try ledger.addLabel("Test", receiver: receiver)
        try ledger.receive(funding, item: item, receiver: receiver, date: nil)
        try ledger.receive(funding, item: item, receiver: receiver, date: nil)
        XCTAssertEqual(ledger.spendable.count, 1)
        let silent = try XCTUnwrap(ledger.spendable.first)
        XCTAssertEqual(silent.amount, 65_000)
        XCTAssertEqual(silent.label, 1)
        XCTAssertThrowsError(try ledger.delete(1))
        var unconfirmed = ledger
        unconfirmed.transactions[item.txid]?.pending = true
        unconfirmed.transactions[item.txid]?.height = nil
        unconfirmed.coins[silent.id]?.height = nil
        let childWallet = try BitcoinWallet(source: receivedSource, silent: unconfirmed)
        let usedAddresses = try BitcoinAddressBook(childWallet).rows(group: .used)
        let silentRow = try XCTUnwrap(usedAddresses.first(where: \.silent))
        XCTAssertEqual(silentRow.address, silent.coin.address)
        XCTAssertEqual(silentRow.balance, silent.amount)
        XCTAssertEqual(silentRow.transactionCount, 1)
        XCTAssertThrowsError(try childWallet.bump(item.txid, action: .child, rate: 4, frozen: [silent.id], policy: policy))
        let child = try childWallet.bump(item.txid, action: .child, rate: 4, frozen: [], policy: policy)
        let completedChild = try childWallet.sign(child)
        XCTAssertTrue(completedChild.finalized)
        try checkAcceptance(completedChild)
        XCTAssertEqual(completedChild.inputs, [silent.id])
        XCTAssertEqual(completedChild.feePackage?.weight, funding.weight())
        try childWallet.validateSpend(completedChild, frozen: [])
        try childWallet.attachSilentLedger(ledger)
        XCTAssertThrowsError(try childWallet.validateSpend(completedChild, frozen: []))
        XCTAssertThrowsError(try childWallet.bump(item.txid, action: .child, rate: 4, frozen: [], policy: policy))
        var record = WalletRecord(name: "Received", source: receivedSource)
        record.silentLedger = ledger
        let exported = try WalletBackup.walletObject(record)
        let settings = exported.object("walletSettings")
        let outputs = try XCTUnwrap(settings["silentPaymentUtxos"] as? [WalletBackup.Object])
        XCTAssertEqual(outputs.first?["valueSats"] as? UInt64, 65_000)
        let parsed = try WalletBackup.parseWallet(exported)
        XCTAssertEqual(parsed.silentLedger?.spendable.count, 0)
        XCTAssertEqual(parsed.silentLedger?.pending[item.txid]?.tweak, item.tweak)
        for mixed in [false, true] {
            let engine = try BitcoinWallet(source: receivedSource, silent: ledger)
            if mixed { try fund(engine) }
            XCTAssertEqual(engine.balance().total, mixed ? 165_000 : 65_000)
            let payment = Recipient(address: destination, amount: nil)
            let selected = Set(engine.coins().map(\.id))
            XCTAssertThrowsError(try engine.prepare([payment], rate: 3, selected: selected, frozen: [silent.id], policy: policy))
            let proposal = try engine.prepare([payment], rate: 3, selected: selected, frozen: [], policy: policy)
            try engine.validateSpend(proposal, frozen: [])
            let completed = try engine.sign(proposal)
            XCTAssertTrue(completed.finalized)
            let tx = try Transaction(transactionBytes: XCTUnwrap(completed.raw))
            try checkAcceptance(completed)
            let index = try XCTUnwrap(completed.inputs.firstIndex(of: silent.id))
            let witness = tx.input()[index].witness
            XCTAssertEqual(witness.count, 1)
            let previous = try tx.input().map { input -> TxOut in
                if input.previousOutput.identifier == silent.id { return silent.txout }
                return try XCTUnwrap(engine.wallet.getUtxo(op: input.previousOutput)?.txout)
            }
            let digest = try SilentSigner.digest(transaction: tx, previous: previous, index: index)
            XCTAssertTrue(curve.verifySchnorr(try XCTUnwrap(witness.first), digest: digest,
                                             xOnly: Data(silent.script.dropFirst(2))))
            try engine.validateSpend(completed, frozen: [])
            engine.recordBroadcast(tx)
            XCTAssertEqual(engine.balance().total, 0)
            XCTAssertEqual(engine.balance().history.first(where: { $0.id == completed.txid })?.delta,
                           mixed ? -165_000 : -65_000)
            let restored = try BitcoinWallet(source: receivedSource, snapshot: engine.snapshot(),
                                             silent: engine.silentLedger)
            XCTAssertEqual(restored.balance().total, 0)
            XCTAssertThrowsError(try restored.validateSpend(completed, frozen: []))
        }
    }

    func testPreferChangeFallsBackButRespectsExplicitInputsAndFreeze() throws {
        let engine = try BitcoinWallet(source: source())
        try fund(engine, value: 100_000)
        var policy = self.policy
        policy.consolidateChange = true
        func build(_ amount: UInt64?, selected: Set<String> = [], frozen: Set<String> = []) throws -> TransactionReview {
            try engine.prepare([Recipient(address: destination, amount: amount)], rate: 1.5,
                               selected: selected, frozen: frozen, policy: policy)
        }
        let first = try engine.sign(build(80_000))
        let parent = try Transaction(transactionBytes: XCTUnwrap(first.raw))
        engine.recordBroadcast(parent, at: Date(timeIntervalSince1970: 1_700_000_100))
        try fund(engine, value: 200_000, index: 1)
        let change = try XCTUnwrap(engine.coins().first(where: \.isChange))
        let received = try XCTUnwrap(engine.coins().first(where: { !$0.isChange }))
        XCTAssertEqual(try build(10_000).inputs, [change.id])
        XCTAssertEqual(try build(nil).inputs, [change.id])
        XCTAssertTrue(try build(100_000).inputs.contains(received.id))
        XCTAssertEqual(try build(10_000, selected: [received.id]).inputs, [received.id])
        XCTAssertThrowsError(try build(100_000, frozen: [received.id]))
        XCTAssertEqual(try build(10_000, frozen: [change.id]).inputs, [received.id])
        policy.requireSelection = true
        XCTAssertThrowsError(try build(10_000))
    }

    func testBatchDrainNoRBFAndFrozen() throws {
        let engine = try BitcoinWallet(source: source())
        try fund(engine)
        let coin = try XCTUnwrap(engine.coins().first)
        var policy = self.policy
        policy.replaceByFee = false
        let recipients = [Recipient(address: destination, amount: 2000), Recipient(address: destination, amount: nil)]
        let result = try engine.prepare(recipients, rate: 1.5, selected: [], frozen: [], policy: policy)
        XCTAssertFalse(result.replaceable)
        XCTAssertEqual(result.outputs.count, 2)
        XCTAssertEqual(result.outputs.reduce(0) { $0 + $1.amount } + (result.fee ?? 0), coin.value)
        XCTAssertThrowsError(try engine.prepare(recipients, rate: feeRate, selected: [], frozen: [coin.id], policy: policy))
    }

    func testChildFeeIncludesUnpricedParentAndSurvivesExternalSigning() throws {
        for type in AddressType.allCases {
            let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
            let account = try phrase.account(path: type.path)
            let watch = WalletSource.extendedKey(account.xpub, type, fingerprint: account.fingerprint, path: type.path)
            let engine = try BitcoinWallet(source: watch)
            try fund(engine)
            let parent = try XCTUnwrap(engine.balance().history.first)
            let child = try engine.bump(parent.id, action: .child, rate: 9.5, frozen: [], policy: policy)
            let package = try XCTUnwrap(child.feePackage)
            XCTAssertNil(package.fee)
            XCTAssertEqual(package.parent, parent.id)
            var record = WalletRecord(name: "Offline", source: watch)
            record.saveSigningDraft(child)
            let stored = try JSONDecoder().decode(WalletRecord.self, from: JSONEncoder().encode(record))
            let restored = try stored.resumeSigning(in: engine)
            let signer = try BitcoinWallet(source: source(type))
            let signed = try signer.sign(restored)
            let raw = try TransactionReview.decode(XCTUnwrap(signed.raw), wallet: engine.wallet)
            let result = try restored.acceptingFinalTransaction(raw, wallet: engine.wallet)
            XCTAssertEqual(result.feePackage, package)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(result.fee), try package.childFee(vsize: result.vsize, rate: 9.5))
            try engine.validateSpend(result, frozen: [])
            XCTAssertThrowsError(try engine.validateSpend(result, frozen: Set(result.inputs)))
            engine.recordBroadcast(try Transaction(transactionBytes: XCTUnwrap(result.raw)))
            XCTAssertThrowsError(try stored.resumeSigning(in: engine))
            record.saveSigningDraft(nil)
            XCTAssertNil(record.pendingFeePackage)
            XCTAssertNil(record.pendingRate)
        }
    }

    func testSmallParentTopUpHonorsCoinPolicy() throws {
        let engine = try BitcoinWallet(source: source())
        try fund(engine, value: 500)
        let parent = try XCTUnwrap(engine.coins().first)
        XCTAssertThrowsError(try engine.bump(parent.txid, action: .child, rate: 7, frozen: [], policy: policy))
        try fund(engine, value: 50_000, index: 1)
        let extra = try XCTUnwrap(engine.coins().first)
        XCTAssertThrowsError(try engine.bump(parent.txid, action: .child, rate: 7, frozen: [extra.id], policy: policy))
        XCTAssertThrowsError(try engine.bump(parent.txid, action: .child, rate: 7, frozen: [parent.id], policy: policy))
        var confirmed = policy
        confirmed.confirmedOnly = true
        XCTAssertThrowsError(try engine.bump(parent.txid, action: .child, rate: 7, frozen: [], policy: confirmed))
        let review = try engine.bump(parent.txid, action: .child, rate: 7, frozen: [], policy: policy)
        let signed = try engine.sign(review)
        try engine.validateSpend(signed, frozen: [])
        XCTAssertEqual(Set(signed.inputs), [parent.id, extra.id])
        let package = try XCTUnwrap(review.feePackage)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(signed.fee), try package.childFee(vsize: signed.vsize, rate: 7))
        let prepaid = FeePackage(parent: parent.txid, weight: 499, fee: 100_000)
        XCTAssertEqual(try prepaid.childFee(vsize: 110, rate: 2), 110)
        XCTAssertThrowsError(try prepaid.childFee(vsize: 110, rate: .nan))
    }

    func testFeeBumpsAndCancellationDoNotMutateParent() throws {
        let engine = try BitcoinWallet(source: source())
        try fund(engine)
        let send = try engine.prepare([Recipient(address: destination, amount: 10_000)], rate: 1,
                                      selected: [], frozen: [], policy: policy)
        let signed = try engine.sign(send)
        let parent = try Transaction(transactionBytes: XCTUnwrap(signed.raw))
        engine.recordBroadcast(parent, at: Date(timeIntervalSince1970: 1_700_000_100))
        let initialBalance = engine.balance().total
        for action in FeeAction.allCases {
            let bump = try engine.bump(signed.txid, action: action, rate: 10, frozen: [], policy: policy)
            try engine.validateSpend(bump, frozen: [])
            let result = try engine.sign(bump)
            try engine.validateSpend(result, frozen: [])
            XCTAssertTrue(result.finalized)
            XCTAssertGreaterThan(try XCTUnwrap(result.fee), try XCTUnwrap(signed.fee))
            if action == .child {
                let package = try XCTUnwrap(result.feePackage)
                XCTAssertEqual(package.fee, signed.fee)
                XCTAssertEqual(package.weight, parent.weight())
                let expected = try package.childFee(vsize: result.vsize, rate: 10)
                XCTAssertGreaterThanOrEqual(try XCTUnwrap(result.fee), expected)
                XCTAssertLessThanOrEqual(try XCTUnwrap(result.fee), expected + 20)
            }
            if action == .replace {
                XCTAssertEqual(result.outputs.filter { !$0.mine }, signed.outputs.filter { !$0.mine })
            } else {
                XCTAssertTrue(result.outputs.allSatisfy(\.mine))
            }
            XCTAssertEqual(engine.balance().total, initialBalance)
            XCTAssertThrowsError(try engine.bump(signed.txid, action: action, rate: 10,
                                                 frozen: Set(result.inputs), policy: policy))
        }
    }

    func testAddressHistoryMatchesDescriptorWallet() throws {
        let engine = try BitcoinWallet(source: source())
        try fund(engine)
        let address = try engine.receive(index: 0).address
        let first = try XCTUnwrap(engine.balance().history.first?.bytes)
        let funding = AddressHistory.Entry(bytes: first, height: 100, time: Date(timeIntervalSince1970: 12345))
        let deposit = AddressHistory(entries: [funding], tip: 101)
        let watched = try deposit.balance(for: address)
        XCTAssertEqual(watched.total, 100_000)
        XCTAssertEqual(watched.confirmed, 100_000)
        XCTAssertEqual(watched.coins.map(\.id), engine.coins().map(\.id))
        let review = try engine.prepare([Recipient(address: destination, amount: nil)], rate: feeRate,
                                        selected: [], frozen: [], policy: policy)
        let raw = try XCTUnwrap(engine.sign(review).raw)
        let spending = AddressHistory.Entry(bytes: raw, height: nil, time: nil)
        let after = try AddressHistory(entries: [spending, funding], tip: 102).balance(for: address)
        XCTAssertTrue(after.coins.isEmpty)
        XCTAssertEqual(after.total, 0)
        XCTAssertEqual(after.history.first?.delta, -100_000)
        XCTAssertEqual(after.history.first?.fee, review.fee)
        XCTAssertThrowsError(try deposit.balance(for: destination))
        XCTAssertThrowsError(try AddressHistory(entries: [funding, funding], tip: 101).balance(for: address))
    }

    func testSweepUsesOnlyItsTemporaryWallet() throws {
        let wif = Base58Check.encode(Data([0x80]) + Data(repeating: 3, count: 32) + Data([1]))
        for type in AddressType.allCases {
            let engine = try BitcoinWallet(source: .wif(wif, type))
            try fund(engine)
            let proposed = try Sweep(engine: engine, type: type, destination: destination, rate: 3)
            let signed = try proposed.sign()
            XCTAssertEqual(proposed.amount + proposed.fee, 100_000)
            XCTAssertTrue(signed.finalized)
            XCTAssertEqual(signed.outputs.map(\.destination), [destination])
            XCTAssertThrowsError(try Sweep(engine: engine, type: type, destination: proposed.address, rate: 3))
        }
    }

    func testCompactSignerResponseCombinesWithFullProposal() throws {
        for type in AddressType.allCases {
            let engine = try BitcoinWallet(source: source(type))
            try fund(engine)
            let review = try engine.prepare([Recipient(address: destination, amount: 25_000)],
                                            rate: 3, selected: [], frozen: [], policy: policy)
            let original = try XCTUnwrap(review.psbt)
            if type == .legacy {
                XCTAssertNil(review.compactPSBT)
            } else if type != .taproot {
                XCTAssertNotNil(review.compactPSBT)
            }
            let signed = try engine.sign(review)
            let response = try signed.compactPSBT ?? XCTUnwrap(Data(base64Encoded: XCTUnwrap(signed.psbt)))
            let external = try TransactionReview.decode(response, wallet: engine.wallet)
            let combined = try review.combine(with: external, wallet: engine.wallet)
            XCTAssertTrue(combined.finalized)
            XCTAssertEqual(combined.raw, signed.raw)
            XCTAssertEqual(review.psbt, original)
            XCTAssertEqual(combined.fee, review.fee)
            XCTAssertEqual(SwapFunding.bitcoin(review).file, Data(base64Encoded: original))
            try engine.validateSpend(combined, frozen: [])
        }
    }

    func testOfflinePSBTAndQuorum() throws {
        let signers = try ["one", "two"].map { try RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: $0) }
        for script in MultisigScript.allCases {
            let accounts = try signers.map { try $0.account(path: script.path()) }
            func makeWallet(_ keys: [RecoveryPhrase]) throws -> BitcoinWallet {
                try BitcoinWallet(source: script.source(threshold: 2, accounts: accounts, sorted: true, signers: keys))
            }
            let coordinator = try makeWallet([])
            try fund(coordinator)
            let send = try coordinator.prepare([Recipient(address: destination, amount: 5000)],
                                               rate: 2, selected: [], frozen: [], policy: policy)
            XCTAssertThrowsError(try coordinator.sign(send))
            let binary = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(send.psbt)))
            let signatures = try signers.map { signer -> TransactionReview in
                let offline = try makeWallet([signer])
                let review = try TransactionReview.decode(binary, wallet: offline.wallet)
                XCTAssertEqual(review.signatures, SignatureProgress(present: 0, required: 2), script.rawValue)
                let partial = try offline.sign(review)
                XCTAssertEqual(partial.signatures, SignatureProgress(present: 1, required: 2), script.rawValue)
                XCTAssertFalse(partial.finalized)
                return partial
            }
            let quorum = try MultisigImport(name: nil, source: coordinator.source)
            let batch = try accounts.map { try $0.origin + XCTUnwrap($0.xprv) }.joined(separator: "\n")
            let restored = try BitcoinWallet(source: quorum.attaching(quorum.localSigners(batch)))
            let signed = try restored.sign(TransactionReview.decode(binary, wallet: restored.wallet))
            XCTAssertTrue(signed.finalized)
            XCTAssertEqual(signed.outputs, send.outputs)
            XCTAssertEqual(signed.fee, send.fee)
            let first = try send.combine(with: signatures[0], wallet: coordinator.wallet)
            let result = try first.combine(with: signatures[1], wallet: coordinator.wallet)
            XCTAssertEqual(send.signatures, SignatureProgress(present: 0, required: 2), script.rawValue)
            XCTAssertEqual(first.signatures, SignatureProgress(present: 1, required: 2), script.rawValue)
            XCTAssertEqual(result.signatures, SignatureProgress(present: 2, required: 2), script.rawValue)
            let pasted = try Data(XCTUnwrap(signatures[0].psbt).utf8)
            let imported = try send.importingSignature(pasted, wallet: coordinator.wallet)
            XCTAssertEqual(imported.signatures, first.signatures)
            XCTAssertThrowsError(try imported.importingSignature(pasted, wallet: coordinator.wallet)) {
                XCTAssertEqual($0 as? WalletError, .noNewSignatures)
            }
            var stored = WalletRecord(name: "Coordinator", source: coordinator.source)
            stored.saveSigningDraft(imported)
            let resumed = try stored.resumeSigning(in: coordinator)
            XCTAssertEqual(resumed.signatures, first.signatures)
            let second = try Data(XCTUnwrap(signatures[1].psbt).utf8)
            let complete = try resumed.importingSignature(second, wallet: coordinator.wallet)
            XCTAssertEqual(complete.signatures, result.signatures)
            XCTAssertTrue(complete.finalized)
            let raw = try Data(XCTUnwrap(result.raw).hex.utf8)
            XCTAssertEqual(try first.importingSignature(raw, wallet: coordinator.wallet).signatures, result.signatures)
            XCTAssertTrue(result.finalized)
            XCTAssertEqual(send.outputs, result.outputs)
            XCTAssertNotNil(result.raw)
        }
    }
}
