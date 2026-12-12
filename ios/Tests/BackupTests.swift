import XCTest
@testable import IbisKit

final class BackupTests: XCTestCase {
    let address = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"

    func testPreviewOnlyAsksForAPasswordWhenEncrypted() throws {
        var profile = Profile()
        let wallet = WalletRecord(name: "Public", source: .address(address))
        XCTAssertFalse(wallet.hasPortableLabels)
        try profile.add(wallet)
        let plain = try WalletBackup.encode(profile, password: nil, includeSettings: false, includeServers: true)
        let preview = try XCTUnwrap(WalletBackup.preview(plain))
        XCTAssertEqual(preview.wallets.first?.name, "Public")
        XCTAssertNil(preview.appSettings)
        XCTAssertNotNil(preview.serverSettings)
        XCTAssertThrowsError(try WalletBackup.preview(Data("{}".utf8)))

        let encrypted = try WalletBackup.encode(profile, password: "example1")
        XCTAssertNil(try WalletBackup.preview(encrypted))
        XCTAssertThrowsError(try WalletBackup.decode(encrypted, password: "wrong"))
        XCTAssertEqual(try WalletBackup.decode(encrypted, password: "example1").wallets.count, 1)
    }

    func testBackupPasswordUsesAndroidLengthAndExactConfirmation() {
        XCTAssertFalse(WalletBackup.validPassword("abcdefg", confirmation: "abcdefg"))
        XCTAssertTrue(WalletBackup.validPassword("abcdef🔑", confirmation: "abcdef🔑"))
        XCTAssertFalse(WalletBackup.validPassword("exampleé", confirmation: "examplee\u{301}"))
        XCTAssertTrue(WalletBackup.validPassword("examplee\u{301}", confirmation: "examplee\u{301}"))
    }

    /// Produced independently using JDK 17 PBEKeySpec + AES/GCM/NoPadding as in Android CryptoUtils.
    func testJavaBackup() throws {
        let fixture = """
        {"ibisFullBackup":true,"version":1,"encrypted":true,"salt":"AAAAAAAAAAAAAAAAAAAAAA==",
         "iv":"AAAAAAAAAAAAAAAA","data":"Z7b2fFVFsQZyjipbtagIUQgAgTDT1uekq6nC6aL0/GD1nCujI7Yv+AsYGZ/6CwqNug498Ek/b+3Oh8OUAUqvkaptcCzSFpKEBd/5Cc+TkcZtOZJUxCoi0ImmlRJMjN5fTpynydZUj6n9c7C7X+23K/msEnDWU9qp6CC85NvZmiAs2SroP2pig7+tiCWcylV4fCd632698Le0HKrHS0sXnL6EjXGSfPDkVaLG7h+3mQKjnOqPuMiz50cJptExYIEdIvpOrDywluy7TUmqjGXLPPLNKpvtIEIVzP9Rf2EDNCI19EDojlug86oYbH94fzA6b19BOM8GuKSVmk63gRqgMlOQMCma+I4u9Tl1SEqe4OLmSUHCqOqO7aiguDBf7XN12yKlqvxPcrsjgP+EBl+iHGrsLkQqiiWvj2/hY0JbYmEobz/MjxAGMoTTPA1hpqd/ak6zJ+DhKlS8kSydIhTqCa4bT5MC4l6oJGv9Lriluw5Rv1YVWu8uNj82CDGnr97XgA=="}
        """
        let data = Data(fixture.utf8)
        let result = try WalletBackup.decode(data, password: "IBIS 渡り")
        XCTAssertEqual(result.wallets.count, 1)
        XCTAssertEqual(result.wallets.first?.gap, 25)
        XCTAssertEqual(result.wallets.first?.labels[.bitcoin].addresses[address], "Genesis")
        XCTAssertEqual(result.preferences?.theme, .amoled)
        XCTAssertEqual(result.preferences?.language, "fr")
        XCTAssertThrowsError(try WalletBackup.decode(data, password: "incorrect"))
    }

    // The Android app restored a Swift backup in an isolated offline emulator,
    // then exported this file from Backup / Restore. Only public vectors are used.
    func testEncryptedAndroidAppExportKeepsWalletsAndReservesLabeledAddress() throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let file = try Data(contentsOf: project.appending(path: "TestVectors/AndroidFullBackup.json"))
        let backup = try WalletBackup.decode(file, password: "Example123")
        XCTAssertEqual(backup.skipped, 0)
        XCTAssertEqual(backup.wallets.count, 2)
        XCTAssertEqual(backup.preferences?.coinPolicy.dustLimit, 777)
        let watch = try XCTUnwrap(backup.wallets.first { $0.name == "Genesis" })
        XCTAssertEqual(watch.source, .address(address))
        XCTAssertEqual(watch.labels[.bitcoin].addresses[address], "Read only")

        let record = try XCTUnwrap(backup.wallets.first { $0.name == "Public vector" })
        XCTAssertEqual(record.source, try .fromWords(RecoveryPhrase(SeedPhraseTests.mnemonic), type: .segwit))
        XCTAssertEqual(record.gap, 25)
        let engine = try BitcoinWallet(source: record.source)
        let first = try engine.receive(index: 0).address
        XCTAssertEqual(first, "bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu")
        XCTAssertEqual(record.labels[.bitcoin].addresses[first], "Counter")
        let current = try engine.freshReceive(from: record.receiveIndex, reserved: record.reservedBitcoinAddresses)
        XCTAssertEqual(current.address, "bc1qnjg0jd8228aq7egyzacy8cys3knf9xvrerkf9g")
    }

    func testAndroidPreviewClassifiesSingleAddressesAndKeys() throws {
        let wif = Base58Check.encode(Data([0x80]) + Data(repeating: 3, count: 32) + Data([1]))
        for type in AddressType.allCases {
            let key = WalletSource.wif(wif, type)
            let address = try BitcoinWallet(source: key).receive(index: 0).address
            for source in [key, .address(address)] {
                let wallet = WalletRecord(name: "Single", source: source)
                let entry = try WalletBackup.walletObject(wallet)
                let metadata = entry.object("wallet")
                XCTAssertEqual(metadata.string("addressType"), type.rawValue)
                XCTAssertEqual(metadata.string("derivationPath"), "single")
                XCTAssertEqual(metadata.flag("isWatchOnly"), !source.canSign)
                XCTAssertEqual(try WalletBackup.parseWallet(entry).source, source)
            }
        }
    }

    func testPortableBackupRoundTrip() throws {
        var profile = Profile()
        let words = try RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: "é")
        var wallet = WalletRecord(name: "Primary", source: try .fromWords(words, type: .taproot))
        wallet.receiveIndex = 5
        wallet.frozen.insert(String(repeating: "9", count: 64) + ":1")
        wallet.labels[.spark].transactions["payment"] = "Example"
        wallet.lock = try .verifier("342867")
        try profile.add(wallet)
        let signers = try [words, RecoveryPhrase(SeedPhraseTests.mnemonic)]
        let accounts = try signers.map { try $0.account(path: MultisigScript.taproot.path()) }
        let multisig = try MultisigScript.taproot.source(threshold: 2, accounts: accounts, sorted: false, signers: [words])
        try profile.add(WalletRecord(name: "Quorum", source: multisig))
        profile.preferences.spendPin = try .verifier("153174")
        profile.preferences.hidden = true
        let backup = try WalletBackup.encode(profile, password: "example 🔑")
        XCTAssertNil(backup.range(of: Data("abandon".utf8)))
        let decoded = try WalletBackup.decode(backup, password: "example 🔑")
        XCTAssertEqual(decoded.skipped, 0)
        XCTAssertEqual(decoded.wallets.map(\.source), profile.wallets.map(\.source))
        XCTAssertEqual(decoded.wallets.first?.labels, wallet.labels)
        XCTAssertEqual(decoded.wallets.first?.receiveIndex, wallet.receiveIndex)
        XCTAssertEqual(decoded.wallets.first?.frozen, wallet.frozen)
        XCTAssertTrue(decoded.preferences?.hidden ?? false)
        XCTAssertNil(decoded.preferences?.spendPin)
        XCTAssertNil(decoded.wallets.first?.lock)
        let merged = try decoded.merging(into: profile, selected: Set(decoded.wallets.map(\.id)), labels: true, settings: true)
        XCTAssertEqual(merged.wallets.count, 2)
        XCTAssertEqual(merged.preferences.spendPin, profile.preferences.spendPin)
    }

    func testSilentPaymentMetadataRequiresFreshApprovalAndVerification() throws {
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        let receiver = try SilentReceiver(phrase: phrase)
        var record = WalletRecord(name: "Bookstore", source: try .fromWords(phrase, type: .segwit))
        var state = SilentLedger()
        state.enabled = true
        state.approvedServer = "ssl://private.example:50002"
        try state.addLabel("Old name", receiver: receiver)
        let address = try XCTUnwrap(state.labels.first?.address)
        try state.rename(1, to: "Counter")
        XCTAssertEqual(state.labels.first?.address, address)
        XCTAssertThrowsError(try state.addLabel("counter", receiver: receiver))
        state.scanHeight = 900_000
        let id = String(repeating: "d", count: 64)
        let item = SilentHistoryItem(txid: id, tweak: receiver.address.spend.hex, height: 895_123)
        state.pending[id] = item
        record.silentLedger = state
        var profile = Profile()
        try profile.add(record)
        let file = try WalletBackup.encode(profile, password: nil)
        XCTAssertNil(file.range(of: Data("private.example".utf8)))
        let backup = try WalletBackup.decode(file, password: "")
        let restored = try XCTUnwrap(backup.wallets.first?.silentLedger)
        XCTAssertNil(restored.approvedServer)
        XCTAssertTrue(restored.enabled)
        XCTAssertEqual(restored.labels.first?.name, "Counter")
        XCTAssertEqual(restored.labels.first?.address, address)
        XCTAssertEqual(restored.pending[id]?.tweak, item.tweak)
        XCTAssertNil(restored.scanHeight)
        XCTAssertTrue(restored.coins.isEmpty)
        var invalid = try WalletBackup.walletObject(record)
        var settings = invalid.object("walletSettings")
        settings["silentPaymentLabels"] = [["label": 1, "name": "Forged", "address": receiver.address.value]]
        invalid["walletSettings"] = settings
        XCTAssertThrowsError(try WalletBackup.parseWallet(invalid))
        try state.delete(1)
        XCTAssertTrue(state.labels.isEmpty)
    }

    func testChangingAccountsKeepsIndependentReceivePositionsAcrossBackup() throws {
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        let first = try WalletSource.fromWords(phrase, type: .segwit)
        let second = try WalletSource.fromWords(phrase, type: .taproot)
        var record = WalletRecord(name: "Multiple accounts", source: first)
        record.receiveIndex = 42
        record.pendingPSBT = "pending"
        XCTAssertThrowsError(try record.changeAccount(to: second))
        XCTAssertEqual(record.source, first)
        XCTAssertEqual(record.receiveIndex, 42)
        record.pendingPSBT = nil
        record.pendingRate = 2
        try record.changeAccount(to: second)
        XCTAssertEqual(record.receiveIndex, 0)
        XCTAssertNil(record.pendingRate)
        record.receiveIndex = 5
        var restored = try WalletBackup.parseWallet(WalletBackup.walletObject(record))
        try restored.changeAccount(to: first)
        XCTAssertEqual(restored.receiveIndex, 42)
        try restored.changeAccount(to: second)
        XCTAssertEqual(restored.receiveIndex, 5)
        let unrelated = try RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: "another")
        XCTAssertThrowsError(try restored.changeAccount(to: .fromWords(unrelated, type: .taproot)))
        XCTAssertEqual(restored.source, second)
    }

    func testAndroidQuorumMetadataMatchesAllScriptsAndLocalSigners() throws {
        let phrases = try ["", "other", "third"].map { try RecoveryPhrase(SeedPhraseTests.mnemonic, passphrase: $0) }
        for script in MultisigScript.allCases {
            let accounts = try phrases.map { try $0.account(path: script.path()) }
            let source = try script.source(threshold: 2, accounts: accounts, sorted: true,
                                           signers: Array(phrases.prefix(2)))
            let wallet = WalletRecord(name: "Shared", source: source)
            let entry = try WalletBackup.walletObject(wallet)
            let metadata = entry.object("wallet")
            let config = entry.object("keyMaterial").object("multisigConfig")
            let signers = try XCTUnwrap(metadata["localCosignerFingerprints"] as? [String])
            XCTAssertEqual(Set(signers), Set(accounts.prefix(2).map(\.fingerprint)))
            let keys = try XCTUnwrap(config["cosigners"] as? [WalletBackup.Object])
            XCTAssertEqual(keys.count, 3)
            XCTAssertEqual(keys.first?.string("derivationPath"), String(script.path().dropFirst(2)))
            XCTAssertEqual(config["threshold"] as? Int, 2)
            XCTAssertEqual(config["isSorted"] as? Bool, script != .taproot)
            XCTAssertEqual(config.string("scriptType"), script == .nested ? "P2SH_P2WSH" : script.rawValue)
            XCTAssertNil(try JSONSerialization.data(withJSONObject: config).range(of: Data("xprv".utf8)))
            let imported = try WalletBackup.parseWallet(entry)
            XCTAssertEqual(imported.source, source)
            var changed = config
            changed["threshold"] = 1
            XCTAssertThrowsError(try MultisigImport.restore(changed, local: nil))
            changed = config
            changed["cosigners"] = Array(keys.dropLast())
            XCTAssertThrowsError(try MultisigImport.restore(changed, local: nil))
        }
    }

    func testAndroidAndEarlyLiquidFreezesUseSameOutpoint() throws {
        let first = String(repeating: "a1", count: 32) + ":0"
        let second = String(repeating: "bb", count: 32) + ":1"
        let entry: WalletBackup.Object = [
            "wallet": ["name": "Frozen"],
            "keyMaterial": ["watchAddress": address],
            "walletSettings": ["frozenUtxos": [first], "liquidFrozenUtxos": ["[elements]" + second]],
        ]
        let restored = try WalletBackup.parseWallet(entry)
        XCTAssertEqual(restored.frozen, [first, second])
        let exported = try WalletBackup.walletObject(restored).object("walletSettings")
        XCTAssertEqual(exported["frozenUtxos"] as? [String], [first, second])
        XCTAssertNil(exported["liquidFrozenUtxos"])
    }

    func testServersAndSettingsAreIndependent() throws {
        var before = Profile()
        before.preferences.bitcoinServers = [.init(name: "Private", url: "example.com")]
        before.preferences.hidden = true
        before.preferences.swapRoute = .tor
        before.preferences.arkServer = "https://provider.example"
        before.preferences.sparkAPIKey = "fixture-test-key"
        let settingsFile = try WalletBackup.encode(before, password: nil, includeSettings: true, includeServers: false)
        XCTAssertNil(settingsFile.range(of: Data("example.com".utf8)))
        let settings = try WalletBackup.decode(settingsFile, password: "")
        XCTAssertNil(settings.servers)
        XCTAssertFalse(String(decoding: settingsFile, as: UTF8.self).contains("fixture-test-key"))
        XCTAssertFalse(String(decoding: settingsFile, as: UTF8.self).contains("provider.example"))
        let updated = try settings.merging(into: Profile(), selected: [], labels: false, settings: true)
        XCTAssertTrue(updated.preferences.hidden)
        XCTAssertEqual(updated.preferences.bitcoinServers, ElectrumServer.bitcoinDefaults)
        let serverFile = try WalletBackup.encode(before, password: nil, includeSettings: false, includeServers: true)
        let servers = try WalletBackup.decode(serverFile, password: "")
        XCTAssertNil(servers.preferences)
        let imported = try servers.merging(into: Profile(), selected: [], labels: false, settings: false, includeServers: true)
        XCTAssertFalse(imported.preferences.hidden)
        XCTAssertEqual(imported.preferences.swapRoute, .tor)
        XCTAssertEqual(imported.preferences.arkServer, before.preferences.arkServer)
        XCTAssertEqual(imported.preferences.bitcoinServers, ElectrumServer.bitcoinDefaults + before.preferences.bitcoinServers)
        XCTAssertThrowsError(try WalletBackup.encode(before, password: ""))
    }

    func testBIP329RoutesAndroidLabelsAndScopesPreview() throws {
        let txid = String(repeating: "AB", count: 32)
        let rows = #"""
        {"type":"ADDR","ref":"sp1sample","label":"A\tB\n C"}
        {"type":"addr","ref":"liquidnetwork:Vj","label":"L"}
        {"type":"addr","ref":"sparkregtest1sample","label":"Spark"}
        {"type":"addr","ref":"ark1sample","label":"Ark"}
        {"type":"tx","ref":"12","label":"refresh","network":"ARK"}
        {"type":"tx","ref":"12","label":"unknown"}
        {"type":"output","ref":"\#(txid):001","spendable":false}
        {"type":"output","ref":"\#(txid):+1","spendable":true}
        42,\#(txid),"Lunch, ""Sandwich""",EUR
        """#
        let input = Data(rows.utf8)
        var labels = WalletLabels()
        let stats = try labels.merge(input)
        XCTAssertEqual(stats.imported, 7)
        XCTAssertEqual(stats.skipped, 2)
        XCTAssertEqual(stats.spendable, [txid.lowercased() + ":1": false])
        XCTAssertEqual(labels[.bitcoin].transactions[txid.lowercased()], #"Lunch, "Sandwich""#)
        XCTAssertEqual(labels[.bitcoin].addresses["sp1sample"], "A B C")
        XCTAssertEqual(labels[.spark].addresses["sparkregtest1sample"], "Spark")
        XCTAssertEqual(labels[.liquid].addresses["liquidnetwork:Vj"], "L")
        XCTAssertEqual(labels[.ark].transactions["12"], "refresh")
        var liquid = WalletLabels()
        let scoped = try liquid.merge(input, defaultRail: .liquid, scope: .liquid)
        XCTAssertEqual(scoped.imported, 2)
        XCTAssertTrue(scoped.spendable.isEmpty)
        XCTAssertTrue(liquid[.ark].transactions.isEmpty)
        XCTAssertEqual(liquid[.liquid].transactions.count, 1)
    }

    func testBIP329ImportAndCSV() throws {
        let id = String(repeating: "f", count: 64)
        var labels = WalletLabels()
        labels[.bitcoin].addresses[address] = "A\nB"
        labels[.liquid].transactions[id] = "swap"
        labels[.ark].transactions["movement"] = "expired"
        let file = try labels.export(frozen: ["\(id):1"])
        var imported = WalletLabels()
        let stats = try imported.merge(file)
        XCTAssertEqual(stats.imported, 4)
        XCTAssertEqual(stats.spendable, ["\(id):1": false])
        labels[.bitcoin].addresses[address] = "A B"
        XCTAssertEqual(imported, labels)
        let csv = "\(id),\"coffee, lunch\",1,2\nbad data"
        let result = try imported.merge(Data(csv.utf8))
        XCTAssertEqual(result.skipped, 1)
        XCTAssertEqual(imported[.bitcoin].transactions[id], "coffee, lunch")
    }
}
