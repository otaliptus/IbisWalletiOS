import URKit
import XCTest
@testable import IbisKit

final class URAccountTests: XCTestCase {
    private func key(_ path: String, legacy: Bool, passphrase: String = "") throws -> (AccountKey, CBOR) {
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: passphrase)
        let account = try phrase.account(path: path)
        let bytes = try Base58Check.decode(account.xpub)
        let fingerprint = try XCTUnwrap(UInt64(account.fingerprint, radix: 16))
        let parent = bytes[5...8].reduce(UInt64.zero) { ($0 << 8) | UInt64($1) }
        var components = [CBOR]()
        for step in path.split(separator: "/").dropFirst() {
            components.append(.unsigned(try XCTUnwrap(UInt64(step.dropLast()))))
            components.append(.true)
        }
        let origin = CBOR.tagged(legacy ? 304 : 40304, .map([1: components, 2: fingerprint]))
        let value = CBOR.map([3: Data(bytes.suffix(33)), 4: Data(bytes[13..<45]), 6: origin, 8: parent])
        return (account, .tagged(legacy ? 303 : 40303, value))
    }

    private func scan(_ resource: UR, for purpose: URAccount) throws -> String {
        let encoder = UREncoder(resource, maxFragmentLen: 64)
        let scanner = QRTransfer()
        let frames = (0..<encoder.seqLen).map { _ in encoder.nextPart() }
        var bytes: Data?
        for frame in frames.reversed() where bytes == nil {
            bytes = try scanner.accept(frame, account: purpose)
        }
        return try XCTUnwrap(String(data: XCTUnwrap(bytes), encoding: .utf8))
    }

    func testAccountsSelectCorrectScriptAndDeriveSameReceiveAndChange() throws {
        for legacy in [true, false] {
            var outputs = [CBOR]()
            for type in AddressType.allCases {
                let (_, hdkey) = try key(type.path, legacy: legacy)
                if legacy {
                    let script: CBOR
                    switch type {
                    case .legacy: script = .tagged(403, hdkey)
                    case .segwit: script = .tagged(404, hdkey)
                    case .nested: script = .tagged(400, .tagged(404, hdkey))
                    case .taproot: script = .tagged(409, hdkey)
                    }
                    outputs.append(.tagged(308, script))
                } else {
                    outputs.append(.tagged(40308, .map([1: type.descriptor("@0"), 2: [hdkey]])))
                }
            }
            let bundle = try UR(type: legacy ? "crypto-account" : "account-descriptor",
                                cbor: .map([1: UInt64(0x73c5da0a), 2: outputs]))
            XCTAssertThrowsError(try QRTransfer().accept(bundle.string))
            for type in AddressType.allCases {
                let imported = try DescriptorPair.imported(scan(bundle, for: .wallet(type)))
                let expected = try WalletSource.fromWords(RecoveryPhrase(SeedPhraseTests.mnemonic), type: type)
                XCTAssertFalse(imported.canSign)
                XCTAssertEqual(try imported.descriptors().external.description, try expected.descriptors().external.description)
                XCTAssertEqual(try imported.descriptors().change?.description, try expected.descriptors().change?.description)
            }
        }
    }

    func testSeparateSignerAndCompletePolicy() throws {
        for legacy in [true, false] {
            let path = MultisigScript.native.path()
            let (a, first) = try key(path, legacy: legacy)
            let (b, second) = try key(path, legacy: legacy, passphrase: "test")
            let signer: CBOR = legacy
                ? .tagged(401, .tagged(410, first))
                : .map([1: "wsh(cosigner(@0))", 2: [first]])
            let type = legacy ? "crypto-output" : "output-descriptor"
            let single = try UR(type: type, cbor: signer)
            XCTAssertEqual(try scan(single, for: .cosigner(.native)), a.origin + a.xpub)
            XCTAssertThrowsError(try scan(single, for: .cosigner(.legacy)))
            XCTAssertThrowsError(try scan(single, for: .wallet(.segwit)))
            let output: CBOR = legacy
                ? .tagged(401, .tagged(407, .map([1: 2, 2: [first, second]])))
                : .map([1: "wsh(sortedmulti(2,@0,@1))", 2: [first, second]])
            let material = try scan(UR(type: type, cbor: output), for: .configuration)
            let imported = try MultisigImport.parse(material)
            XCTAssertEqual(imported.threshold, 2)
            XCTAssertEqual(imported.accounts.map(\.xpub), [a.xpub, b.xpub])
            XCTAssertEqual(try imported.source.descriptors().external.deriveAddress(index: 0, network: .bitcoin).description,
                           "bc1qe7mys8yvxsad4zl7lpvdgcqtz049l5sv3g6n2gv2s2x4r67ya7uq7axfds")
        }
    }

    func testMixedSignerBundleSelectsBeforeValidatingKeyMaterial() throws {
        for legacy in [true, false] {
            let (account, key) = try key(AddressType.segwit.path, legacy: legacy)
            let supported: CBOR = legacy
                ? .tagged(308, .tagged(404, key))
                : .tagged(40308, .map([1: "wpkh(@0)", 2: [key]]))
            let unrelated: CBOR = legacy
                ? .tagged(308, .tagged(408, .bytes(Data([0x51]))))
                : .tagged(40308, .map([1: "raw(51)"]))
            let broken: CBOR = legacy
                ? .tagged(308, .tagged(403, .tagged(303, .map([:]))))
                : .tagged(40308, .map([1: "pkh(@0)", 2: [CBOR.map([:])]]))
            let bundle = try UR(type: legacy ? "crypto-account" : "account-descriptor",
                                cbor: .map([1: UInt64(0x73c5da0a), 2: [unrelated, broken, supported]]))
            let result = try scan(bundle, for: .wallet(.segwit))
            XCTAssertEqual(result, "wpkh(\(account.origin)\(account.xpub)/0/*)")
            XCTAssertThrowsError(try scan(bundle, for: .wallet(.legacy)))
            XCTAssertThrowsError(try scan(bundle, for: .configuration))
        }
    }

    func testAccountContainingCompleteMultisigPreservesIndependentOrigins() throws {
        for legacy in [true, false] {
            let path = MultisigScript.native.path()
            let (a, first) = try key(path, legacy: legacy)
            let (b, second) = try key(path, legacy: legacy, passphrase: "another signer")
            let output: CBOR = legacy
                ? .tagged(308, .tagged(401, .tagged(407, .map([1: 2, 2: [first, second]]))))
                : .tagged(40308, .map([1: "wsh(sortedmulti(2,@0,@1))", 2: [first, second]]))
            let bundle = try UR(type: legacy ? "crypto-account" : "account-descriptor",
                                cbor: .map([1: UInt64(0x73c5da0a), 2: [output]]))
            for purpose in [URAccount.configuration, .wallet(.segwit)] {
                let imported = try MultisigImport.parse(scan(bundle, for: purpose))
                XCTAssertEqual(imported.threshold, 2)
                XCTAssertEqual(imported.accounts.map(\.fingerprint), [a.fingerprint, b.fingerprint])
                XCTAssertEqual(imported.accounts.map(\.xpub), [a.xpub, b.xpub])
            }
        }
    }

    func testHDKeyBranchesAndInvalidAccountMetadata() throws {
        let (account, key) = try key(AddressType.segwit.path, legacy: false)
        var info = try key.urMap(tags: [40303])
        let children = CBOR.array([.array([.unsigned(0), .false, .unsigned(1), .false]), .array([]), .false])
        info.insert(7, CBOR.tagged(40304, .map([1: children])))
        let exported = try UR(type: "hdkey", cbor: .map(info))
        let text = try scan(exported, for: .wallet(.segwit))
        XCTAssertEqual(text, "wpkh(\(account.origin)\(account.xpub)/<0;1>/*)")
        let malformed: [(Int, CBOR)] = [
            (1, .true), (2, .true), (3, .bytes(Data(repeating: 0, count: 33))),
            (4, .bytes(Data())), (5, .tagged(40305, .map([2: 1]))),
            (5, .tagged(40305, .map([1: 60]))), (6, .tagged(40304, .map([1: [1, 2]]))),
            (7, .tagged(40304, .map([1: CBOR.array([.unsigned(1), .true])]))),
        ]
        for (index, replacement) in malformed {
            var changed = info
            changed.insert(index, replacement)
            XCTAssertThrowsError(try URAccount.wallet(.segwit).decode(UR(type: "hdkey", cbor: .map(changed))))
        }
        let unbound = try UR(type: "output-descriptor", cbor: .map([1: "wpkh(@10)", 2: [key]]))
        XCTAssertThrowsError(try URAccount.wallet(.segwit).decode(unbound))
    }
}
