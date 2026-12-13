import BitcoinDevKit
import XCTest
@testable import IbisKit

final class TransactionFileTests: XCTestCase {
    private let source = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"

    /// Swift prepared a spend on a private regtest chain. Android's Sign PSBT
    /// screen signed the file offline. Bitcoin Core accepted the returned bytes.
    func testAndroidOfflineSignerRoundTrip() throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let folder = project.appending(path: "TestVectors/AndroidSigner")
        let seed = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        let engine = try BitcoinWallet(source: .fromWords(seed, type: .segwit))
        let original = try Data(contentsOf: folder.appending(path: "unsigned.psbt"))
        let response = try Data(contentsOf: folder.appending(path: "signed.psbt"))
        let plan = try OfflineSigner.review(original, wallet: engine.wallet)
        let signed = try TransactionReview.decode(response, wallet: engine.wallet)
        let combined = try plan.combine(with: signed, wallet: engine.wallet)
        XCTAssertFalse(plan.finalized)
        XCTAssertTrue(combined.finalized)
        XCTAssertEqual(combined.fee, 431)
        XCTAssertEqual(combined.outputs, plan.outputs)
        XCTAssertEqual(combined.outputs.first(where: { !$0.mine })?.amount, 25_000)
        XCTAssertEqual(combined.outputs.first(where: \.mine)?.amount, 74_569)
        XCTAssertEqual(combined.raw, signed.raw)
        XCTAssertNil(plan.signatures)
        XCTAssertThrowsError(try plan.importingSignature(original, wallet: engine.wallet)) {
            XCTAssertEqual($0 as? WalletError, .noNewSignatures)
        }
        for text in [try XCTUnwrap(signed.psbt), try XCTUnwrap(signed.raw).hex] {
            let pasted = try plan.importingSignature(Data(" \n\(text)\n".utf8), wallet: engine.wallet)
            XCTAssertEqual(pasted.raw, signed.raw)
            XCTAssertEqual(pasted.fee, plan.fee)
            XCTAssertThrowsError(try pasted.importingSignature(response, wallet: engine.wallet))
        }
        XCTAssertThrowsError(try plan.importingSignature(Data("invalid paste".utf8), wallet: engine.wallet))
        var wallet = WalletRecord(name: "Public vector", source: engine.source)
        let signer = OfflineSigner(walletID: wallet.id)
        XCTAssertEqual(plan.knownInputs, 0)
        XCTAssertEqual(plan.weight, 464)
        XCTAssertEqual(try signer.sign(plan, using: engine, current: wallet).raw, signed.raw)
        let other = WalletRecord(name: "Other", source: engine.source)
        XCTAssertThrowsError(try signer.sign(plan, using: engine, current: other)) { error in
            XCTAssertEqual(error as? WalletError, .signerWalletChanged)
        }
        wallet.frozen = Set(plan.inputs)
        XCTAssertThrowsError(try signer.sign(plan, using: engine, current: wallet))
    }

    func testOfflineSigningOfTheCoordinatorsDefaultExport() throws {
        let seed = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        for type in AddressType.allCases {
            let keys = try WalletSource.fromWords(seed, type: type)
            let coordinator = try BitcoinWallet(source: keys)
            let address = try coordinator.receive(index: 0).address
            coordinator.recordBroadcast(try ElectrumChain(address: address).funding)
            let plan = try coordinator.prepare([Recipient(address: source, amount: 25_000)], rate: 3,
                                               selected: [], frozen: [], policy: CoinPolicy())
            let file = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(plan.psbt)))
            let record = WalletRecord(name: "Offline", source: keys)
            let signer = try BitcoinWallet(source: keys)
            let review = try OfflineSigner.review(file, wallet: signer.wallet)
            let session = OfflineSigner(walletID: record.id)
            if let compact = plan.compactPSBT, type == .nested || type == .segwit {
                let smaller = try OfflineSigner.review(compact, wallet: signer.wallet)
                XCTAssertThrowsError(try session.sign(smaller, using: signer, current: record)) { error in
                    XCTAssertEqual(error as? WalletError, .signerNeedsParents)
                }
            }
            let response = try session.sign(review, using: signer, current: record)
            let complete = try plan.combine(with: response, wallet: coordinator.wallet)
            XCTAssertTrue(complete.finalized, type.title)
            XCTAssertEqual(complete.fee, plan.fee)
            XCTAssertEqual(complete.outputs, plan.outputs)
        }
    }

    func testOfflineSignerFeeLimitsAndInputTypes() throws {
        XCTAssertNoThrow(try OfflineSigner.checkFee(50_000, inputs: 100_000, weight: 420))
        XCTAssertThrowsError(try OfflineSigner.checkFee(50_001, inputs: 100_000, weight: 420))
        XCTAssertNoThrow(try OfflineSigner.checkFee(100_000, inputs: 1_000_000, weight: 401))
        XCTAssertThrowsError(try OfflineSigner.checkFee(100_001, inputs: 1_000_000, weight: 401))
        XCTAssertNoThrow(try OfflineSigner.checkFee(100_250, inputs: 5_000_000, weight: 401))
        XCTAssertThrowsError(try OfflineSigner.checkFee(100_251, inputs: 5_000_000, weight: 401))

        let legacy = try Address(address: source, network: .bitcoin).scriptPubkey().toBytes()
        let witness = Data([0, 20]) + Data(repeating: 3, count: 20)
        let taproot = Data([0x51, 32]) + Data(repeating: 4, count: 32)
        let wrongScriptHash = Data([0xa9, 20]) + Data(repeating: 2, count: 20) + Data([0x87])
        let matchingScriptHash = Data([0xa9, 20]) + BitcoinEncoding.hash160(witness) + Data([0x87])
        XCTAssertFalse(OfflineSigner.commitsAllInputAmounts(legacy))
        XCTAssertFalse(OfflineSigner.commitsAllInputAmounts(witness))
        XCTAssertFalse(OfflineSigner.commitsAllInputAmounts(matchingScriptHash))
        XCTAssertTrue(OfflineSigner.commitsAllInputAmounts(taproot))
        XCTAssertFalse(OfflineSigner.isSegwitV0(legacy, redeem: nil))
        XCTAssertFalse(OfflineSigner.isSegwitV0(wrongScriptHash, redeem: nil))
        XCTAssertFalse(OfflineSigner.isSegwitV0(wrongScriptHash, redeem: witness))
        XCTAssertTrue(OfflineSigner.isSegwitV0(matchingScriptHash, redeem: witness))
        XCTAssertTrue(OfflineSigner.isSegwitV0(witness, redeem: nil))
        XCTAssertFalse(TransactionReview.signsAllOutputs("SINGLE"))
        XCTAssertTrue(TransactionReview.signsAllOutputs(" 0x1 "))
        XCTAssertThrowsError(try OfflineSigner.review(TransactionFile.psetMagic, wallet: nil)) { error in
            XCTAssertEqual(error as? WalletError, .signerLiquid)
        }
        let raw = try ElectrumChain(address: source).funding.serialize()
        XCTAssertThrowsError(try OfflineSigner.review(raw, wallet: nil)) { error in
            XCTAssertEqual(error as? WalletError, .signerRawTransaction)
        }
    }

    func testRecognizesFullMagicOnlyAndRejectsWhitespace() throws {
        for data in [Data(), Data("\n \t".utf8), Data("not a transaction".utf8)] {
            XCTAssertThrowsError(try TransactionFile(data))
        }
        let truncated = try TransactionFile(Data("psbt".utf8))
        XCTAssertNotEqual(truncated.kind, .psbt)
        XCTAssertThrowsError(try truncated.validate())
        for magic in [TransactionReview.psbtMagic, TransactionFile.psetMagic] {
            let raw = magic + Data(repeating: 0, count: 10)
            let expected: TransactionFile.Kind = magic == TransactionReview.psbtMagic ? .psbt : .pset
            for input in [raw, Data(raw.hex.utf8), Data((" \n" + raw.base64EncodedString() + "\t").utf8)] {
                let document = try TransactionFile(input)
                XCTAssertEqual(document.kind, expected)
                XCTAssertEqual(document.bytes, raw)
                XCTAssertThrowsError(try document.validate())
            }
        }
        XCTAssertThrowsError(try TransactionFile(Data(repeating: 0, count: TransactionReview.maxBytes + 1)))
    }

    func testRawTransactionRoundTripsAsBinaryHexAndBase64() throws {
        let tx = try ElectrumChain(address: source).funding
        let raw = tx.serialize()
        for input in [raw, Data(raw.hex.uppercased().utf8), Data(("  \n" + raw.base64EncodedString() + "\n").utf8)] {
            let document = try TransactionFile(input)
            XCTAssertEqual(document.kind, .transaction)
            XCTAssertEqual(document.bytes, raw)
            XCTAssertNoThrow(try document.validate())
            XCTAssertEqual(try TransactionReview.decode(input).txid, tx.computeTxid().description)
        }
    }
}
