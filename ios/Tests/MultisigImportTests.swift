import XCTest
@testable import IbisKit

final class MultisigImportTests: XCTestCase {
    func testMirroredBranchesAndMultipathPastes() throws {
        for script in MultisigScript.allCases {
            let path = script.path()
            let accounts = try ["A", "B", "C"].map {
                try RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: $0).account(path: path)
            }
            let expected = try script.source(threshold: 2, accounts: accounts, sorted: true, signers: [])
            let pair = try expected.descriptors()
            let receive = String(pair.external.description.prefix { $0 != "#" })
            let change = String(try XCTUnwrap(pair.change).description.prefix { $0 != "#" })
            let multi = receive.replacingOccurrences(of: "/0/*", with: "/<0;1>/*")
            let reverse = multi.replacingOccurrences(of: "<0;1>", with: "<1;0>")
            let pasted = multi.replacingOccurrences(of: ",", with: ", ") + "#abcd1234"
            let key = accounts[0].xpub
            let slip = Base58Check.encode(Data([0x02, 0xaa, 0x7e, 0xd3]) + (try Base58Check.decode(key)).dropFirst(4))
            let documents = [
                "\(change)\n\(receive)", "\(multi)\n\(multi)", "\(multi)\n\(change)", pasted, reverse, change,
                receive.replacingOccurrences(of: "/0/*", with: ""),
                multi.replacingOccurrences(of: key, with: slip),
            ]
            for document in documents {
                let imported = try MultisigImport.parse(document)
                XCTAssertEqual(imported.source, expected)
                XCTAssertEqual(imported.accounts.map(\.xpub), accounts.map(\.xpub))
            }
            let other = try script.source(threshold: 2, accounts: accounts.reversed(), sorted: true, signers: [])
            let otherChange = try XCTUnwrap(other.descriptors().change).description
            if script == .taproot {
                XCTAssertThrowsError(try MultisigImport.parse(receive + "\n" + otherChange))
            } else {
                XCTAssertEqual(try MultisigImport.parse(receive + "\n" + otherChange).source, expected)
            }
            let different = try RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: "D").account(path: path)
            let altered = [
                change.replacingOccurrences(of: key, with: different.xpub),
                change.replacingOccurrences(of: key, with: accounts[1].xpub),
                change.replacingOccurrences(of: accounts[0].fingerprint, with: "00000000"),
                change.replacingOccurrences(of: "(2,", with: "(1,"),
                change.replacingOccurrences(of: "/1/*", with: "/3/*"),
                change.replacingOccurrences(of: key + "/1/*", with: key + "/0/*"),
            ]
            for wrong in altered { XCTAssertThrowsError(try MultisigImport.parse(receive + "\n" + wrong)) }
            XCTAssertThrowsError(try MultisigImport.parse(multi + "\n" + altered[0]))
            XCTAssertThrowsError(try MultisigImport.parse(receive + "\n" + change + "\n" + altered[0]))
        }
    }

    func testUnsortedChangeKeyOrderAndWrapperAreBinding() throws {
        let keys = try ["A", "B"].map {
            try RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: $0).account(path: MultisigScript.native.path())
        }
        let source = try MultisigScript.native.source(threshold: 2, accounts: keys, sorted: false, signers: [])
        let receive = try source.descriptors().external.description
        for wrong in [
            try MultisigScript.native.source(threshold: 2, accounts: keys.reversed(), sorted: false, signers: []),
            try MultisigScript.native.source(threshold: 2, accounts: keys, sorted: true, signers: []),
            try MultisigScript.nested.source(threshold: 2, accounts: keys, sorted: false, signers: []),
        ] {
            let change = try XCTUnwrap(wrong.descriptors().change).description
            XCTAssertThrowsError(try MultisigImport.parse(receive + "\n" + change))
        }
    }

    func testChecksumAgainstAndroidAndBDK() throws {
        let example = "sh(multi(2,[00000000/111'/222]xpub6ERApfZwUNrhLCkDtcHTcxd75RbzS1ed54G1LkBUHQVHQKqhMkhgbmJbZRkrgZw4" +
            "koxb5JaHWkY4ALHY2grBGRjaDMzQLcgJvLJuZZvRcEL,xpub68NZiKmJWnxxS6aaHmn81bvJeTESw724CRDs6Hbucc" +
            "FQN9Ku14VQrADWgqbhhTHBaohPX4CjNLf9fq9MYo6oDaPPLPxSb7gwQN3ih19Zm4Y/0))"
        XCTAssertEqual(try DescriptorChecksum.checked(example), example + "#tjg09x5t")
        XCTAssertEqual(try DescriptorChecksum.checked(example + "#old"), example + "#tjg09x5t")
        XCTAssertThrowsError(try DescriptorChecksum.checked("wpkh(∞)"))
    }

    func testCoordinatorExportsPreserveEachPathAndOmitPrivateKeys() throws {
        for script in MultisigScript.allCases {
            let signers = try ["A", "B"].map { try RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: $0) }
            let keys = try signers.enumerated().map { try $0.element.account(path: script.path(account: $0.offset)) }
            for sorted in [false, true] {
                let source = try script.source(threshold: 1, accounts: keys, sorted: sorted, signers: signers)
                let config = try MultisigImport(name: "Shared", source: source)
                let material = try MultisigExport(config)
                XCTAssertEqual(material.receive.count, 3)
                XCTAssertFalse(material.duplicateFingerprints)
                XCTAssertFalse(material.unusualPaths)
                XCTAssertFalse(material.descriptor.contains("prv"))
                XCTAssertFalse(material.bsms.contains("prv"))
                let pair = try source.descriptors()
                XCTAssertEqual(try DescriptorChecksum.checked(pair.external.description), pair.external.description)
                XCTAssertEqual(material.change, try pair.change?.deriveAddress(index: 0, network: .bitcoin).description)
                let watch = try script.source(threshold: 1, accounts: keys, sorted: sorted, signers: [])
                for text in [material.multipath, material.descriptor, material.bsms] {
                    let parsed = try MultisigImport.parse(text)
                    XCTAssertFalse(parsed.source.canSign)
                    XCTAssertEqual(parsed.source, watch)
                    XCTAssertEqual(parsed.accounts.map(\.path), keys.map(\.path))
                }
                if sorted && script != .taproot {
                    let json = String(decoding: try material.caravan(name: "Shared"), as: UTF8.self)
                    XCTAssertFalse(json.contains("prv"))
                    if script == .nested { XCTAssertTrue(json.contains("P2SH_P2WSH")) }
                    XCTAssertEqual(try MultisigImport.parse(json).source, watch)
                } else {
                    XCTAssertFalse(material.supportsCaravan)
                    XCTAssertThrowsError(try material.caravan(name: "Shared"))
                }
            }
        }
    }

    func testReviewWarningsPreserveAccountKeyIdentity() throws {
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        let keys = try [MultisigScript.native.path(), MultisigScript.nested.path()].map { try phrase.account(path: $0) }
        let source = try MultisigScript.native.source(threshold: 2, accounts: keys, sorted: true, signers: [])
        let material = try MultisigExport(MultisigImport(name: nil, source: source))
        XCTAssertTrue(material.duplicateFingerprints)
        XCTAssertTrue(material.unusualPaths)
        XCTAssertEqual(try MultisigImport.parse(material.bsms).accounts.map(\.xpub), keys.map(\.xpub))
    }

    func testLocalSignersRequireEveryKeyToMatchTheSamePolicy() throws {
        for script in MultisigScript.allCases {
            let first = try RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: "first")
            let second = try RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: "second")
            let third = try RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: "other")
            let a = try first.account(path: script.path())
            let b = try second.account(path: script.path(account: 1))
            let c = try third.account(path: script.path())
            let source = try script.source(threshold: 2, accounts: [a, b], sorted: true, signers: [])
            let policy = try MultisigImport(name: nil, source: source)
            let xprvA = try XCTUnwrap(a.xprv)
            let xprvB = try XCTUnwrap(b.xprv)
            let xprvC = try XCTUnwrap(c.xprv)
            let batch = a.origin + xprvA + "\n" + b.origin + xprvB
            let all = try policy.localSigners(batch + "\n" + a.origin + xprvA)
            XCTAssertEqual(all.map(\.xpub), [a.xpub, b.xpub])
            XCTAssertFalse(String(reflecting: all).contains("xprv"))
            let mixed = try policy.localSigners(a.origin + xprvA + "\n" + second.words, passphrase: "second")
            let signed = try policy.attaching(mixed)
            XCTAssertTrue(signed.canSign)
            XCTAssertTrue(try signed == script.source(threshold: 2, accounts: [a, b], sorted: true, signers: [first, second]))
            XCTAssertThrowsError(try policy.localSigners(batch + "\n" + a.origin + xprvC))
            XCTAssertThrowsError(try policy.localSigners(first.words, passphrase: "other"))
            XCTAssertThrowsError(try policy.localSigners(b.origin + xprvA))
            XCTAssertThrowsError(try policy.localSigners(xprvA))
            XCTAssertThrowsError(try policy.localSigners(a.origin + a.xpub))
            var wrong = a
            wrong.xprv = xprvC
            XCTAssertThrowsError(try policy.attaching([wrong]))
            XCTAssertThrowsError(try policy.attaching([a, c]))
            XCTAssertThrowsError(try policy.attaching([a, a]))
        }
    }

    func testCoordinatorExportsDeriveTheSameWallet() throws {
        let phrases = try ["A", "B"].map { try RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: $0) }
        let script = MultisigScript.native
        let keys = try phrases.map { try $0.account(path: script.path()) }
        let expected = try script.source(threshold: 2, accounts: keys, sorted: true, signers: [])
        let ext = try expected.descriptors().external
        let coldcard = """
        Name: Vault
        Policy: 2 of 2
        Format: P2WSH
        Derivation: \(script.path())
        \(keys[0].fingerprint): \(keys[0].xpub)
        \(keys[1].fingerprint): \(keys[1].xpub)
        """
        let objects = keys.map { ["xfp": $0.fingerprint, "xpub": $0.xpub, "bip32Path": script.path()] }
        let caravan: [String: Any] = [
            "quorum": ["requiredSigners": 2, "totalSigners": 2],
            "extendedPublicKeys": objects,
            "addressType": "P2WSH",
        ]
        let keystores: [String: Any] = ["policy": "2 of 2", "keystores": objects]
        let template = String(ext.description.prefix { $0 != "#" }).replacingOccurrences(of: "/0/*", with: "/**")
        let first = try ext.deriveAddress(index: 0, network: .bitcoin)
        let bsms = "BSMS 1.0\n\(template)\n/0/*,/1/*\n\(first.description)"
        let documents = try [caravan, keystores, ["descriptor": ext.description]].map {
            String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self)
        }
        for file in documents + [bsms, coldcard, "BSMS 1.0\n" + coldcard, ext.description] {
            let result = try MultisigImport.parse(file)
            XCTAssertEqual(result.threshold, 2)
            XCTAssertEqual(result.source, expected)
            XCTAssertEqual(result.accounts.map(\.xpub), keys.map(\.xpub))
            let signer = try MultisigImport.parse(file, signers: [phrases[1]])
            XCTAssertTrue(signer.source.canSign)
        }
        XCTAssertThrowsError(try MultisigImport.parse(coldcard.replacingOccurrences(of: "2 of 2", with: "2 of 3")))
        XCTAssertThrowsError(try MultisigImport.parse(coldcard.replacingOccurrences(of: keys[1].xpub, with: keys[0].xpub)))
        XCTAssertThrowsError(try MultisigImport.parse(bsms + "1"))
        XCTAssertThrowsError(try MultisigImport.parse("tr(sortedmulti_a(2,invalid))"))
    }
}
