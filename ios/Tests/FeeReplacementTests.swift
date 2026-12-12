import BitcoinDevKit
import XCTest
@testable import IbisKit

extension BitcoinWalletTests {
    private func sentPayment(_ engine: BitcoinWallet, recipient: String, rbf: Bool = true) throws -> TransactionReview {
        try fund(engine)
        var settings = policy
        settings.replaceByFee = rbf
        let payment = Recipient(address: recipient, amount: 25_000)
        let draft = try engine.prepare([payment], rate: 2, selected: [], frozen: [], policy: settings)
        let signed = try engine.sign(draft)
        let tx = try Transaction(transactionBytes: XCTUnwrap(signed.raw))
        engine.recordBroadcast(tx, at: Date(timeIntervalSince1970: 1_700_000_100))
        return signed
    }

    func testCancellationRedirectOnlySpendsOriginalInputs() throws {
        let engine = try BitcoinWallet(source: source())
        let parent = try sentPayment(engine, recipient: destination)
        try fund(engine, value: 10_000, index: 1)
        let untouched = engine.balance().total
        let address = try BitcoinWallet(source: source(.taproot)).receive(index: 5).address
        let receiver = try SilentReceiver(phrase: RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: "redirect"))
        for target in ["bitcoin:" + address, receiver.address.value] {
            let draft = try engine.bump(parent.txid, action: .cancel, rate: 12, frozen: [], policy: policy, redirect: target)
            try engine.validateSpend(draft, frozen: [])
            let signed = try engine.sign(draft)
            try engine.validateSpend(signed, frozen: [])
            XCTAssertEqual(Set(signed.inputs), Set(parent.inputs))
            XCTAssertEqual(signed.outputs.count, 1)
            let output = try XCTUnwrap(signed.outputs.first)
            XCTAssertFalse(output.mine)
            XCTAssertEqual(output.amount + (signed.fee ?? 0), 100_000)
            if target == receiver.address.value {
                XCTAssertEqual(signed.silentRecipients[output.destination], target)
            } else {
                XCTAssertEqual(output.destination, address)
                XCTAssertTrue(signed.silentRecipients.isEmpty)
            }
            XCTAssertEqual(engine.balance().total, untouched)
            XCTAssertTrue(engine.balance().history.contains { $0.id == parent.txid && $0.pending })
            XCTAssertThrowsError(try engine.validateSpend(signed, frozen: Set(parent.inputs)))
        }
        for invalid in ["", "not-an-address", "bitcoin:" + address + "?amount=1", "lightning:user@example.org"] {
            XCTAssertThrowsError(try engine.bump(parent.txid, action: .cancel, rate: 12, frozen: [],
                                                 policy: policy, redirect: invalid))
        }
        for action in [FeeAction.cancel, .replace] {
            XCTAssertThrowsError(try engine.bump(parent.txid, action: action, rate: 1, frozen: [], policy: policy))
        }
        let cancel = try engine.bump(parent.txid, action: .cancel, rate: 12, frozen: [], policy: policy)
        let final = try engine.sign(cancel)
        engine.recordBroadcast(try Transaction(transactionBytes: XCTUnwrap(final.raw)), replacing: parent.txid)
        XCTAssertFalse(engine.balance().history.contains { $0.id == parent.txid })
        XCTAssertThrowsError(try engine.validateSpend(final, frozen: []))
        XCTAssertThrowsError(try engine.bump(parent.txid, action: .replace, rate: 15, frozen: [], policy: policy))
    }

    func testCancelRejectsSequenceWithoutOptIn() throws {
        let engine = try BitcoinWallet(source: source())
        let parent = try sentPayment(engine, recipient: destination, rbf: false)
        XCTAssertFalse(parent.replaceable)
        XCTAssertThrowsError(try engine.bump(parent.txid, action: .cancel, rate: 5, frozen: [], policy: policy)) {
            XCTAssertEqual($0 as? WalletError, .notReplaceable)
        }
    }

    func testSilentTopUpRekeysOnlyTheOneTimeOutputs() throws {
        let receiver = try SilentReceiver(phrase: RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: "silent RBF"))
        let engine = try BitcoinWallet(source: source())
        let parent = try sentPayment(engine, recipient: receiver.address.value)
        let original = try Transaction(transactionBytes: XCTUnwrap(parent.raw))
        let oneTime = try XCTUnwrap(parent.silentRecipients.keys.first)
        var record = WalletRecord(name: "Sender", source: engine.source)
        XCTAssertTrue(try record.recordDestinations(parent))
        XCTAssertFalse(try record.recordDestinations(parent))
        let sameInputs = try engine.bump(parent.txid, action: .replace, rate: 6, frozen: [], policy: policy,
                                         silentRecipients: record.silentRecipients?[parent.txid])
        XCTAssertEqual(sameInputs.silentRecipients, parent.silentRecipients)
        XCTAssertTrue(sameInputs.outputs.contains { $0.destination == oneTime && $0.amount == 25_000 })

        // Simulate BDK adding another input to finance a larger fee.
        try fund(engine, value: 50_000, index: 1)
        let scratch = try engine.replacementWallet(for: original.computeTxid())
        let selected = Set(scratch.coins().map(\.id))
        XCTAssertEqual(selected.count, 2)
        let target = [Recipient(address: oneTime, amount: 25_000)]
        let template = try scratch.prepare(target, rate: 9, selected: selected, frozen: [], policy: policy)
        let rebuilt = try engine.rebuildSilentReplacement(template, original: original, destinations: parent.silentRecipients)
        let expected = try scratch.silentOutputs(template.inputs, recipients: [receiver.address.value], curve: Curve())
        let fresh = try XCTUnwrap(expected.first?.address())
        XCTAssertNotEqual(fresh, oneTime)
        XCTAssertEqual(rebuilt.silentRecipients, [fresh: receiver.address.value])
        XCTAssertEqual(rebuilt.fee, template.fee)
        XCTAssertTrue(rebuilt.outputs.contains { $0.destination == fresh && $0.amount == 25_000 })
        XCTAssertTrue(try engine.sign(rebuilt).finalized)
        let wrong = try receiver.labeled(1).value
        XCTAssertThrowsError(try engine.rebuildSilentReplacement(template, original: original, destinations: [oneTime: wrong]))
    }

    func testAndroidSilentDestinationsReconstructedOnlyWithMatchingAmountAndKey() throws {
        let engine = try BitcoinWallet(source: source())
        let receiver = try SilentReceiver(phrase: RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: "Android SP"))
        let parent = try sentPayment(engine, recipient: receiver.address.value)
        let ordinary = String(repeating: "b", count: 64)
        func restore(_ amount: Int) throws -> WalletRecord {
            var object = try WalletBackup.walletObject(WalletRecord(name: "Test", source: engine.source))
            var settings = object.object("walletSettings")
            settings["silentPaymentKnownNonSp"] = [ordinary, parent.txid]
            settings["silentPaymentDestinations"] = [
                parent.txid: [["address": receiver.address.value, "amountSats": amount]],
            ]
            object["walletSettings"] = settings
            return try WalletBackup.parseWallet(object)
        }
        let restored = try restore(25_000)
        XCTAssertEqual(try restored.destinationsForBump(parent.txid, in: engine), parent.silentRecipients)
        XCTAssertEqual(try restored.destinationsForBump(ordinary, in: engine), [:])
        XCTAssertThrowsError(try restore(500).destinationsForBump(parent.txid, in: engine))
        let settings = try WalletBackup.walletObject(restored).object("walletSettings")
        XCTAssertEqual(settings["silentPaymentKnownNonSp"] as? [String], [ordinary])
    }

    func testOrdinaryTaprootSendStoresExplicitEmptyRecipientRecord() throws {
        let recipient = try BitcoinWallet(source: source(.taproot)).receive(index: 3).address
        let engine = try BitcoinWallet(source: source())
        let signed = try sentPayment(engine, recipient: recipient)
        var record = WalletRecord(name: "Sender", source: engine.source)
        let imported = try TransactionReview.decode(XCTUnwrap(signed.raw), wallet: engine.wallet)
        XCTAssertFalse(try record.recordDestinations(imported))
        XCTAssertNil(record.silentRecipients?[signed.txid])
        XCTAssertTrue(try record.recordDestinations(signed))
        XCTAssertEqual(record.silentRecipients?[signed.txid], [:])
    }
}
