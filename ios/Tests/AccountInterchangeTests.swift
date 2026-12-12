import BitcoinDevKit
import XCTest
@testable import IbisKit

final class AccountInterchangeTests: XCTestCase {
    private let words = SeedPhraseTests.mnemonic

    func testMissingMetadataAndUnsupportedTypesAreHandledIndependently() throws {
        let keys = ["watchAddress": "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa", "mnemonic": "null"]
        let wallets: [WalletBackup.Object] = [
            ["wallet": ["addressType": "future"], "keyMaterial": keys],
            ["wallet": ["network": "testnet"], "keyMaterial": keys],
            ["wallet": ["network": " bitcoin ", "addressType": " segwit "], "keyMaterial": keys]
        ]
        let body: WalletBackup.Object = ["ibisFullBackup": true, "version": 1, "wallets": wallets]
        let result = try WalletBackup.decode(JSONSerialization.data(withJSONObject: body), password: "")
        XCTAssertEqual(result.skipped, 2)
        XCTAssertEqual(result.wallets.count, 1)
        XCTAssertEqual(result.wallets.first?.name, "Restored Wallet")
    }

    func testOriginPrefixedPublicAndPrivateBackupsWithLegacyKeyPriority() throws {
        let recovery = try RecoveryPhrase(words)
        for type in AddressType.allCases {
            let account = try recovery.account(path: type.path)
            let expected = try WalletSource.fromWords(recovery, type: type).descriptors()
            let origin = account.origin.replacingOccurrences(of: "'", with: "h")
            for key in [account.xpub, try XCTUnwrap(account.xprv)] {
                let text = origin + key
                let decoded = try WalletImport.decode(Data(text.utf8), preferred: .taproot)
                guard case let .account(_, script, master, path) = decoded else { return XCTFail() }
                XCTAssertEqual(master, account.fingerprint)
                XCTAssertEqual(script, type)
                XCTAssertEqual(path, type.path)
                var keys = ["extendedPublicKey": text]
                let privateKey = key.hasPrefix("xprv")
                if privateKey { keys["watchAddress"] = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa" }
                let wallet = try WalletBackup.parseWallet([
                    "wallet": ["name": "Signer", "addressType": type.rawValue], "keyMaterial": keys
                ])
                XCTAssertEqual(wallet.source.canSign, privateKey)
                let pair = try wallet.source.descriptors()
                XCTAssertEqual(pair.external.description, expected.external.description)
                XCTAssertEqual(pair.change?.description, expected.change?.description)
                if privateKey {
                    let file = try WalletBackup.walletObject(wallet)
                    XCTAssertNotNil(file.object("keyMaterial")["extendedPrivateKey"])
                    XCTAssertNil(file.object("keyMaterial")["extendedPublicKey"])
                    let restored = try WalletBackup.parseWallet(file)
                    XCTAssertTrue(restored.source.canSign)
                }
            }
        }
    }

    func testExplicitScriptConflictsAndMissingFingerprints() throws {
        let account = try RecoveryPhrase(words).account(path: AddressType.segwit.path)
        let zpub = Base58Check.encode(Data([0x04, 0xb2, 0x47, 0x46]) + (try Base58Check.decode(account.xpub)).dropFirst(4))
        XCTAssertThrowsError(try ImportedAccount(zpub, preferred: .nested))
        XCTAssertThrowsError(try ImportedAccount(account.origin + account.xpub, preferred: .taproot))
        XCTAssertThrowsError(try ImportedAccount("[facefeed/49h/0h/0h]" + zpub, preferred: .segwit, inferType: true))
        let missing = try ImportedAccount(account.xpub, preferred: .segwit)
        let descriptor = try missing.source.descriptors().external.description
        XCTAssertTrue(descriptor.contains("[00000000/84'/0'/0']"))
        XCTAssertThrowsError(try ImportedAccount("[nothex01]" + account.xpub, preferred: .segwit))
    }

    func testSingleBranchAndMultipathRolesSurviveAndroidExport() throws {
        for type in AddressType.allCases {
            let key = try RecoveryPhrase(words).account(path: type.path)
            let account = key.origin + key.xpub
            let reference = try DescriptorPair(account: key, type: type)
            for path in ["", "/0/*", "/1/*", "/<0;1>/*", "/<1;0>/*"] {
                let source = try DescriptorPair.imported(type.descriptor(account + path))
                let reversed = path == "/<1;0>/*"
                let entry = try WalletBackup.walletObject(WalletRecord(name: "Public", source: source))
                let text = entry.object("keyMaterial").string("extendedPublicKey")
                XCTAssertFalse(text.contains("\n"))
                XCTAssertTrue(text.contains(reversed ? "/<1;0>/*" : "/<0;1>/*"))
                XCTAssertEqual(entry.object("wallet").string("addressType"), type.rawValue)
                let restored = try WalletBackup.parseWallet(entry)
                let pair = try restored.source.descriptors()
                let change = try XCTUnwrap(reference.change)
                for index: UInt32 in [0, 17] {
                    let first = try (reversed ? change : reference.external).deriveAddress(index: index, network: .bitcoin)
                    let second = try (reversed ? reference.external : change).deriveAddress(index: index, network: .bitcoin)
                    XCTAssertEqual(try pair.external.deriveAddress(index: index, network: .bitcoin), first)
                    XCTAssertEqual(try pair.change?.deriveAddress(index: index, network: .bitcoin), second)
                }
            }
        }
    }

    func testSingleDescriptorSignerIsNeverSilentlyDiscarded() throws {
        let recovery = try RecoveryPhrase(words)
        let account = try recovery.account(path: AddressType.segwit.path)
        let descriptor = "wpkh(\(account.origin)\(account.xpub)/0/*)"
        let signed = try DescriptorPair.imported(descriptor, signers: [recovery])
        let wallet = WalletRecord(name: "Signing", source: signed)
        let entry = try WalletBackup.walletObject(wallet)
        let restored = try WalletBackup.parseWallet(entry)
        XCTAssertTrue(restored.source.canSign)
        let expected = try signed.descriptors()
        XCTAssertEqual(try restored.source.descriptors().external.description, expected.external.description)
        XCTAssertEqual(try restored.source.descriptors().change?.description, expected.change?.description)
    }
}
