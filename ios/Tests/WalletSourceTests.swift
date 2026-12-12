import BitcoinDevKit
import XCTest
@testable import IbisKit

final class WalletSourceTests: XCTestCase {
    let words = SeedPhraseTests.mnemonic

    func testBranchSuffixIsRemovedOnlyAtTheSeedEntryBoundary() throws {
        let phrase = try RecoveryPhrase(words)
        let source = try WalletSource.fromWords(phrase, type: .segwit, customPath: " M /84H/0h/0'/1/0/ ")
        guard case .mnemonic(_, _, let accountPath) = source else { return XCTFail("Missing mnemonic") }
        XCTAssertEqual(accountPath, "m/84'/0'/0'/1")
        XCTAssertEqual(try AccountKey.normalize("m/"), "m")
        let root = DescriptorSecretKey(networkKind: .main, mnemonic: try Mnemonic.fromString(mnemonic: words), password: nil)
        let account = try root.derive(path: DerivationPath(path: accountPath))
        let encoded = try XCTUnwrap(account.asPublic().description.split(separator: "]").last.map(String.init))
        let key = try phrase.account(path: accountPath)
        XCTAssertEqual(key.xpub, encoded)
        XCTAssertEqual(key.path, accountPath)
        for path in [accountPath, accountPath + "/0", accountPath + "/1"] {
            let watch = try AccountKey.watch(encoded, fingerprint: key.fingerprint, path: path)
            XCTAssertEqual(watch.path, accountPath)
            XCTAssertEqual(try DescriptorPair(account: watch, type: .segwit).external.description,
                           try source.descriptors().external.description)
        }
        let receiveKey = try root.derive(path: DerivationPath(path: "m/84'/0'/0'/1/0/0"))
        let privateAddress = try Descriptor(descriptor: "wpkh(\(receiveKey.asPublic().description))", networkKind: .main)
        let reference = try privateAddress.deriveAddress(index: 0, network: .bitcoin)
        let wallet = try BitcoinWallet(source: source)
        XCTAssertEqual(try wallet.receive(index: 0).address, reference.description)
        var profile = Profile()
        try profile.add(WalletRecord(name: "Custom", source: source))
        let file = try WalletBackup.encode(profile, password: nil)
        let restore = try WalletBackup.decode(file, password: "")
        XCTAssertEqual(restore.wallets.first?.source, source)
        let restored = try BitcoinWallet(source: XCTUnwrap(restore.wallets.first?.source))
        XCTAssertEqual(try restored.receive(index: 0).address, reference.description)
    }

    func testMainnetImportsAgreeWithBDK() throws {
        let phrase = try RecoveryPhrase(words)
        let root = DescriptorSecretKey(networkKind: .main, mnemonic: try Mnemonic.fromString(mnemonic: words), password: nil)
        for type in AddressType.allCases {
            let source = try WalletSource.fromWords(phrase, type: type)
            let pair = try source.descriptors()
            let wallet = try pair.makeWallet(Persister.newInMemory())
            let account = try phrase.account(path: type.path)
            let watch = WalletSource.extendedKey(account.xpub, type, fingerprint: account.fingerprint, path: type.path)
            for chain in [KeychainKind.external, .internal] {
                let bdk: Descriptor
                switch type {
                case .legacy: bdk = .newBip44(secretKey: root, keychainKind: chain, networkKind: .main)
                case .nested: bdk = .newBip49(secretKey: root, keychainKind: chain, networkKind: .main)
                case .segwit: bdk = .newBip84(secretKey: root, keychainKind: chain, networkKind: .main)
                case .taproot: bdk = .newBip86(secretKey: root, keychainKind: chain, networkKind: .main)
                }
                let expected = try bdk.deriveAddress(index: 4, network: .bitcoin)
                XCTAssertEqual(wallet.peekAddress(keychain: chain, index: 4).address, expected)
                let observer = try watch.descriptors().makeWallet(Persister.newInMemory())
                XCTAssertEqual(observer.peekAddress(keychain: chain, index: 4).address, expected)
            }
        }
    }

    func testMultisigQuorumsAndPublicExport() throws {
        let a = try RecoveryPhrase(words)
        let b = try RecoveryPhrase(words, passphrase: "test")
        for script in MultisigScript.allCases {
            let accounts = try [a, b].map { try $0.account(path: script.path()) }
            let source = try script.source(threshold: 2, accounts: accounts, sorted: true, signers: [a])
            let descriptors = try source.descriptors()
            let wallet = try descriptors.makeWallet(Persister.newInMemory())
            if script == .native {
                XCTAssertEqual(wallet.peekAddress(keychain: .external, index: 0).address.description,
                               "bc1qe7mys8yvxsad4zl7lpvdgcqtz049l5sv3g6n2gv2s2x4r67ya7uq7axfds")
            }
            let pub = wallet.publicDescriptor(keychain: .external)
            XCTAssertFalse(pub.contains("xprv"))
            XCTAssertTrue(descriptors.external.toStringWithSecret().contains("xprv"))
            let observer = try DescriptorPair.imported(pub)
            XCTAssertFalse(observer.canSign)
            XCTAssertEqual(try observer.descriptors().change?.description, descriptors.change?.description)
            XCTAssertThrowsError(try script.source(threshold: 1, accounts: [accounts[0], accounts[0]], sorted: true, signers: []))
        }
    }

    func testRejectsWrongCosigner() throws {
        let signers = try ["one", "two"].map { try RecoveryPhrase(words, passphrase: $0) }
        let accounts = try signers.map { try $0.account(path: MultisigScript.native.path()) }
        let wrong = try RecoveryPhrase(words)
        XCTAssertThrowsError(try MultisigScript.native.source(threshold: 1, accounts: accounts, sorted: true, signers: [wrong]))
    }
}
