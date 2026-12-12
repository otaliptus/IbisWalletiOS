import XCTest
import LiquidWalletKit
@testable import IbisKit

final class LiquidTests: XCTestCase {
    let words = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about"

    func testLiquidPSETWithAndWithoutPassphrase() async throws {
        let receiver = try WalletSource.fromWords(RecoveryPhrase(words, passphrase: "Receiver"), type: .segwit)
        let destination = try await LiquidWallet(record: WalletRecord(name: "Receiver", source: receiver)).address(3)
        for passphrase in ["", "Liquid BIP39 extension"] {
            let phrase = try RecoveryPhrase(words, passphrase: passphrase)
            let source = try WalletSource.fromWords(phrase, type: .segwit)
            let wallet = try LiquidWallet(record: WalletRecord(name: "Funding", source: source))
            let state = try await wallet.snapshot(index: 0)
            let watchOnly = try LiquidWallet(record: WalletRecord(name: "Observer", source: .liquid(state.descriptor)))
            let script = try LiquidWallet.validate(state.descriptor).scriptPubkey(extInt: .external, index: 0).bytes()
            let location = try XCTUnwrap(Bundle(for: LiquidTests.self).url(forResource: "liquid-funding", withExtension: "txt"))
            let fixtureData = try String(contentsOf: location, encoding: .utf8).split(whereSeparator: \.isWhitespace)
            XCTAssertEqual(fixtureData.count, 4)
            let slot = passphrase.isEmpty ? 0 : 2
            let id = String(fixtureData[slot])
            let coin = try XCTUnwrap(Data(hex: String(fixtureData[slot + 1])))
            let hash = Data(Cryptography.sha256(script).reversed()).hex
            let fixture = try ElectrumFixture(transactionHex: coin.hex, txid: id, hash: hash, liquid: true,
                                              genesis: LiquidWalletKit.Network.mainnet().genesisHash())
            let ready = expectation(description: "Liquid Electrum ready")
            fixture.start { ready.fulfill() }
            defer { fixture.close() }
            await fulfillment(of: [ready], timeout: 5)
            let server = ElectrumServer(name: "Fixture", url: "127.0.0.1", port: try XCTUnwrap(fixture.port), useSsl: false)
            try await wallet.connect(server, route: .direct)
            try await watchOnly.connect(server, route: .direct)
            let watch = try await wallet.watch(addresses: [state.address, destination])
            do {
                try await watch.run { notification in
                    XCTAssertEqual(notification, .activity)
                    throw WalletError.cancelled
                }
                XCTFail("Missing Liquid script update")
            } catch { XCTAssertEqual(error as? WalletError, .cancelled) }
            let funded = try await wallet.sync(index: 0)
            _ = try await watchOnly.sync(index: 0)
            XCTAssertEqual(funded.assets[LiquidAsset.bitcoin], 500_000)
            XCTAssertEqual(funded.index, 1)
            let used = try await wallet.addresses(group: .used, count: 20, asset: LiquidAsset.bitcoin)
            XCTAssertEqual(used.count, 1)
            XCTAssertEqual(used.first?.address, state.address)
            XCTAssertEqual(used.first?.transactionCount, 1)
            XCTAssertEqual(used.first?.balance, 500_000)
            let unused = try await wallet.addresses(group: .receive, count: 3, asset: LiquidAsset.bitcoin)
            XCTAssertEqual(unused.map(\.index), [1, 2, 3])
            let tokenRows = try await wallet.addresses(group: .used, count: 20, asset: LiquidAsset.tether)
            XCTAssertEqual(tokenRows.first?.balance, 0)
            let reservedAddress = try await wallet.address(1)
            let fresh = try await watchOnly.receivingAddress(reserved: [reservedAddress])
            XCTAssertEqual(fresh.index, 2)
            let advanced = try await wallet.receivingAddress(from: 1, reserved: [reservedAddress])
            XCTAssertEqual(advanced, fresh)
            var reloaded = WalletRecord(name: "Restored", source: source)
            reloaded.liquidStore = funded.store
            reloaded.labels[.liquid].addresses[reservedAddress] = "Prior invoice"
            let saved = try LiquidWallet(record: reloaded)
            let restored = try await saved.initialSnapshot(preferred: 0, reserved: reloaded.reservedLiquidAddresses)
            XCTAssertEqual(restored.address, fresh.address)
            XCTAssertEqual(restored.index, 2)
            let payment = LiquidRecipient(address: destination, asset: LiquidAsset.bitcoin, amount: 125_000)
            let review = try await watchOnly.prepare([payment], rate: 0.1, selected: [], frozen: [], confirmedOnly: false)
            XCTAssertEqual(review.recipients, [payment])
            XCTAssertGreaterThan(review.fee, 0)
            let binary = try XCTUnwrap(Data(base64Encoded: review.pset))
            for bytes in [binary, Data(binary.hex.utf8), Data((" \n" + review.pset + "  ").utf8)] {
                let document = try TransactionFile(bytes)
                XCTAssertEqual(document.kind, .pset)
                XCTAssertNoThrow(try document.validate())
                let reviewed = try await wallet.decode(bytes)
                XCTAssertEqual(reviewed.identifier, review.identifier)
            }
            let imported = try await wallet.decode(Data(review.pset.utf8))
            let signed = try await wallet.sign(imported, frozen: [])
            XCTAssertNotNil(signed.raw)
            XCTAssertNotNil(signed.txid)
            let reopened = try await wallet.decode(Data(signed.pset.utf8))
            XCTAssertEqual(reopened.raw, signed.raw)
            XCTAssertEqual(reopened.txid, signed.txid)
            let drain = LiquidRecipient(address: destination, asset: LiquidAsset.bitcoin, amount: nil)
            let maxReview = try await wallet.prepare([drain], rate: 0.1, selected: [], frozen: [], confirmedOnly: false)
            let funding = SwapFunding.liquid(maxReview)
            let maxAmount = try funding.deposited(to: destination, direction: .pegOut)
            XCTAssertEqual(maxAmount + maxReview.fee, 500_000)
            let maxSigned = try await wallet.sign(maxReview, frozen: [])
            XCTAssertEqual(try SwapFunding.liquid(maxSigned).deposited(to: destination, direction: .pegOut), maxAmount)
            let outpoint = try XCTUnwrap(funded.coins.first?.id)
            XCTAssertNotNil(outpoint.range(of: "^[0-9a-f]{64}:[0-9]+$", options: .regularExpression))
            var importedWallet = WalletRecord(name: "Restored", source: source)
            importedWallet.restoreFrozen(["[elements]" + outpoint])
            XCTAssertTrue(importedWallet.frozen.contains(outpoint))
            do {
                _ = try await wallet.sign(imported, frozen: importedWallet.frozen)
                XCTFail("Frozen coins must be rejected")
            } catch { XCTAssertEqual(error as? WalletError, .stale) }
            let combined = try await watchOnly.combine(Data(signed.pset.utf8), with: review)
            XCTAssertEqual(combined.txid, signed.txid)
            XCTAssertEqual(combined.recipients, [payment])
        }
    }

    func testConfidentialAddressFormsParseWithLWK() throws {
        let blinder = try Curve().publicKey(Data(repeating: 7, count: 32))
        let hash = Data(repeating: 1, count: 20)
        let program = Data(repeating: 2, count: 32)
        let legacy = Data([0x76, 0xa9, 20]) + hash + Data([0x88, 0xac])
        let nested = Data([0xa9, 20]) + hash + Data([0x87])
        let witnessKey = Data([0, 20]) + hash
        let witnessScript = Data([0, 32]) + program
        let taproot = Data([0x51, 32]) + program
        let scripts: [Data] = [legacy, nested, witnessKey, witnessScript, taproot]
        for script in scripts {
            let encoded = try LiquidConfidentialAddress.encode(script: script, blindingKey: blinder)
            let parsed = try LiquidWalletKit.Address(s: encoded)
            XCTAssertTrue(parsed.isBlinded())
            XCTAssertTrue(parsed.network().isMainnet())
            XCTAssertEqual(parsed.scriptPubkey().bytes(), script)
            XCTAssertEqual(parsed.description, encoded)
        }
    }

    func testLiquidRejectsBitcoinServerBeforeSync() async throws {
        let phrase = try RecoveryPhrase(words)
        let record = try WalletRecord(name: "Fixture", source: .fromWords(phrase, type: .segwit))
        let wallet = try LiquidWallet(record: record)
        let fixture = try ElectrumFixture(transactionHex: "", txid: "", hash: "")
        let ready = expectation(description: "Bitcoin fixture ready")
        fixture.start { ready.fulfill() }
        defer { fixture.close() }
        await fulfillment(of: [ready], timeout: 5)
        let server = ElectrumServer(name: "Bitcoin", url: "127.0.0.1", port: try XCTUnwrap(fixture.port), useSsl: false)
        do {
            try await wallet.connect(server, route: .direct)
            XCTFail("Accepted the wrong network")
        } catch { XCTAssertEqual(error as? WalletError, .network) }
        do {
            _ = try await wallet.watch(addresses: [])
            XCTFail("Started a watcher with an unverified endpoint")
        } catch { XCTAssertEqual(error as? WalletError, .offline) }
    }

    func testMainnetDescriptorsAndAddresses() async throws {
        var addresses = Set<String>()
        for passphrase in ["", "Liquid BIP39 extension"] {
            let phrase = try RecoveryPhrase(words, passphrase: passphrase)
            let source = try WalletSource.fromWords(phrase, type: .segwit)
            let record = WalletRecord(name: "Liquid", source: source)
            let wallet = try LiquidWallet(record: record)
            let state = try await wallet.snapshot(index: 0)
            XCTAssertTrue(state.address.hasPrefix("lq1"))
            XCTAssertTrue(state.descriptor.hasPrefix("ct(slip77("))
            XCTAssertTrue(state.descriptor.contains("elwpkh"))
            XCTAssertFalse(state.descriptor.contains("xprv"))
            XCTAssertTrue(state.coins.isEmpty)
            let watch = try LiquidWallet(record: WalletRecord(name: "Monitor", source: .liquid(state.descriptor)))
            let descriptor = try LiquidWallet.validate(state.descriptor)
            let curve = try Curve()
            let changes = try await watch.addresses(group: .change, count: 20, asset: LiquidAsset.bitcoin)
            XCTAssertEqual(changes.count, 20)
            let all = try await watch.addresses(group: .change, asset: LiquidAsset.bitcoin)
            XCTAssertEqual(all.count, 60)
            var browser = AddressBrowser()
            browser.query = "#48"
            XCTAssertEqual(browser.results(all, labels: [:]).first?.index, 48)
            for row in changes {
                let external = try LiquidAddressBook.confidentialAddress(descriptor: descriptor, chain: .external,
                                                                         index: row.index, curve: curve)
                let native = try await wallet.address(row.index)
                XCTAssertEqual(external, native)
                XCTAssertNotEqual(external, row.address)
                let script = try LiquidWalletKit.Address(s: row.address).scriptPubkey().bytes()
                XCTAssertEqual(script, try descriptor.scriptPubkey(extInt: .internal, index: row.index).bytes())
            }
            let watched = try await watch.address(0)
            let next = try await watch.address(1)
            XCTAssertEqual(watched, state.address)
            XCTAssertNotEqual(watched, next)
            XCTAssertTrue(addresses.insert(watched).inserted)
            do {
                _ = try await wallet.prepare([LiquidRecipient(address: watched, asset: LiquidAsset.bitcoin, amount: 1_000)],
                                             rate: 0.1, selected: [], frozen: [], confirmedOnly: false)
                XCTFail("Unfunded Liquid wallet should reject payment")
            } catch { XCTAssertEqual(error as? WalletError, .coinSelection) }
        }
        XCTAssertThrowsError(try LiquidWallet.validate("ct(unknown)"))
    }
}
