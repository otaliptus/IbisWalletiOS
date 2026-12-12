import BitcoinDevKit
import XCTest
@testable import IbisKit

extension BitcoinWalletTests {
    func testSignerReturnCanAddTwoOfThreeSignaturesWithoutLosingTheFirstTwo() throws {
        let keys = try ["first", "second", "third"].map {
            try RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: $0)
        }
        let script = MultisigScript.native
        let accounts = try keys.map { try $0.account(path: script.path()) }
        func wallet(_ signers: [RecoveryPhrase]) throws -> BitcoinWallet {
            try BitcoinWallet(source: script.source(threshold: 3, accounts: accounts, sorted: true, signers: signers))
        }
        let coordinator = try wallet([])
        try fund(coordinator)
        try fund(coordinator, index: 1)
        func proposal(_ amount: UInt64?) throws -> TransactionReview {
            try coordinator.prepare([Recipient(address: destination, amount: amount)], rate: 3,
                                    selected: [], frozen: [], policy: policy)
        }
        let all = try proposal(nil)
        XCTAssertEqual(all.inputs.count, 2)
        let two = try wallet(Array(keys.prefix(2)))
        let third = try wallet([keys[2]])
        let returned = try two.sign(all)
        let partial = try all.importingSignature(Data(XCTUnwrap(returned.psbt).utf8), wallet: coordinator.wallet)
        XCTAssertEqual(partial.signatures, SignatureProgress(present: 2, required: 3))
        XCTAssertFalse(partial.finalized)
        let mismatch = try third.sign(proposal(30_000))
        let wrong = try Data(XCTUnwrap(mismatch.psbt).utf8)
        XCTAssertThrowsError(try partial.importingSignature(wrong, wallet: coordinator.wallet))
        let single = try third.sign(all)
        let finished = try partial.importingSignature(Data(XCTUnwrap(single.psbt).utf8), wallet: coordinator.wallet)
        XCTAssertTrue(finished.finalized)
        XCTAssertEqual(finished.signatures, SignatureProgress(present: 3, required: 3))
        XCTAssertEqual(finished.outputs, all.outputs)
    }

    func testProgressTakesMinimumAcrossInputsAndCountsDistinctTaprootKeys() throws {
        let plan = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "TestVectors/AndroidSigner/unsigned.psbt"))
        let original = try TransactionReview.decode(plan)
        let psbt = try Psbt(psbtBase64: XCTUnwrap(original.psbt))
        var first = try XCTUnwrap(psbt.input().first)
        var second = first
        first.partialSigs = ["a": Data([1]), "b": Data([2])]
        XCTAssertEqual(SignatureProgress.count([first, second], required: 3).present, 0)
        second.tapScriptSigs = [
            TapScriptSigKey(xonlyPubkey: "aa", tapLeafHash: "1"): Data([1]),
            TapScriptSigKey(xonlyPubkey: "AA", tapLeafHash: "2"): Data([2])
        ]
        XCTAssertEqual(SignatureProgress.count([first, second], required: 3).present, 1)
        second.finalScriptWitness = [Data([1])]
        XCTAssertEqual(SignatureProgress.count([first, second], required: 3).present, 2)
        XCTAssertEqual(SignatureProgress.count([first, second], required: 1).present, 1)
    }
}
