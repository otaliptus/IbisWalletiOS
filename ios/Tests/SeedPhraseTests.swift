import BitcoinDevKit
import XCTest
@testable import IbisKit

final class SeedPhraseTests: XCTestCase {
    static let mnemonic = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about"

    func testBIP39And84Vectors() throws {
        let seed = try SeedPhrase.seed(Self.mnemonic, passphrase: "TREZOR", format: .bip39)
        XCTAssertEqual(seed.hex, "c55257c360c07c72029aebc1b53c05ed0362ada38ead3e3e9efa3708e53495531f09a6987599d18264c1e1c92f2cf141630c7a3c4ab7c81b2f001698e7463b04")
        let root = try SeedPhrase.root(seed: SeedPhrase.seed(Self.mnemonic, passphrase: "", format: .bip39))
        XCTAssertEqual(root.asPublic().masterFingerprint(), "73c5da0a")
        let descriptor = Descriptor.newBip84(secretKey: root, keychainKind: .external, networkKind: .main)
        XCTAssertEqual(try descriptor.deriveAddress(index: 0, network: .bitcoin).description,
                       "bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu")
    }

    func testGeneratedBackupMatchesSavedAccountAndDiceMode() throws {
        for count in [12, 24] {
            let rolls = String(repeating: "123456", count: count)
            let generated = try GeneratedSeed(count: count, dice: rolls, passphrase: "test")
            let repeated = try GeneratedSeed(count: count, dice: rolls, passphrase: "")
            XCTAssertEqual(try SeedPhrase.fromQR(generated.qr), generated.recovery.words)
            XCTAssertEqual(generated.qr, repeated.qr)
            XCTAssertNotEqual(generated.fingerprint, repeated.fingerprint)
            let key = try generated.recovery.account(path: AddressType.segwit.path)
            XCTAssertEqual(generated.fingerprint, key.fingerprint)
            XCTAssertThrowsError(try GeneratedSeed(count: count, dice: "111", passphrase: ""))
        }
    }

    func testChecksumAndSeedQR() throws {
        let prefix = String(repeating: "aban ", count: 11)
        let candidates = try SeedPhrase.checksumCandidates(prefix)
        XCTAssertEqual(candidates.count, 128)
        XCTAssertEqual(candidates.first, "about")
        XCTAssertEqual(try SeedPhrase.checksumCandidates(String(repeating: "abandon ", count: 23)).count, 8)
        XCTAssertThrowsError(try SeedPhrase.checksumCandidates(prefix + "zzzz"))
        let qr = try SeedPhrase.seedQR(Self.mnemonic)
        XCTAssertEqual(qr, String(repeating: "0000", count: 11) + "0003")
        XCTAssertEqual(try SeedPhrase.fromQR(qr), Self.mnemonic)
        XCTAssertThrowsError(try SeedPhrase.fromQR(String(repeating: "9999", count: 12)))
    }

    func testCursorCompletionMatchesAndroidWordEntry() throws {
        XCTAssertEqual(SeedWordCompletion("ab", cursor: 2)?.suggestions, ["abandon", "ability", "able", "about"])
        XCTAssertEqual(SeedWordCompletion("act", cursor: 3)?.suggestions, ["action", "actor", "actress", "actual"])
        for input in ["AB", "able", "zoo", "ab1", "xpu", "abandon "] {
            XCTAssertNil(SeedWordCompletion(input, cursor: input.utf16.count))
        }
        let middle = try XCTUnwrap(SeedWordCompletion("abandon abi about", cursor: 11)?.complete("ability"))
        XCTAssertEqual(middle.text, "abandon ability about")
        XCTAssertEqual(middle.cursor, 15)
        let last = try XCTUnwrap(SeedWordCompletion("abandon abi", cursor: 11)?.complete("ability"))
        XCTAssertEqual(last.text, "abandon ability ")
        XCTAssertEqual(last.cursor, 16)
        let fix = try XCTUnwrap(SeedWordCompletion("abandxn ability", cursor: 4)?.complete("abandon"))
        XCTAssertEqual(fix.text, "abandon ability")
        XCTAssertNil(SeedWordCompletion("🙃", cursor: 1))
        XCTAssertNil(SeedWordCompletion("ab", cursor: 3))
    }

    func testDiceEntropy() throws {
        XCTAssertThrowsError(try SeedPhrase.generate(count: 12, dice: "12345"))
        XCTAssertThrowsError(try SeedPhrase.generate(count: 24, dice: String(repeating: "7", count: 100)))
        let dice = String(repeating: "123456", count: 9)
        let entropy = Cryptography.sha256(Data(dice.utf8)).prefix(16)
        XCTAssertEqual(try SeedPhrase.generate(count: 12, dice: dice + "\n"), try Mnemonic.fromEntropy(entropy: entropy).description)
    }

    func testElectrum() throws {
        XCTAssertEqual(SeedPhrase.normalizedElectrum(" CAFÉ\u{3000}一 二 "), "cafe 一二")
        let words = "wild father tree among universe such mobile favorite target dynamic credit identify"
        let format = try XCTUnwrap(SeedPhrase.electrumFormat(words))
        XCTAssertEqual(try SeedPhrase.seed(words, passphrase: " FÖO ", format: format),
                       try SeedPhrase.seed(words.uppercased(), passphrase: "foo", format: format))
        XCTAssertThrowsError(try SeedPhrase.canonical("invalid seed", format: .electrumSegwit))
    }

    func testBase58Check() throws {
        let address = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"
        let payload = try Base58Check.decode(address)
        XCTAssertEqual(payload.hex, "0062e907b15cbf27d5425399ebf6f0fb50ebb88f18")
        XCTAssertEqual(Base58Check.encode(payload), address)
        XCTAssertThrowsError(try Base58Check.decode(address + "a"))
    }
}
