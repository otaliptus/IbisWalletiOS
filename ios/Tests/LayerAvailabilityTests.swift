import XCTest
@testable import IbisKit

final class LayerAvailabilityTests: XCTestCase {
    private func seedWallet() throws -> WalletRecord {
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        return try WalletRecord(name: "Fixture", source: .fromWords(phrase, type: .segwit))
    }

    func testPreferredProviderOrLegacyFlagRestoresASeedWallet() throws {
        var entry = try WalletBackup.walletObject(seedWallet())
        for rail in [PaymentRail.liquid, .spark, .ark] {
            let name = rail.rawValue.uppercased()
            let key = rail.rawValue.lowercased() + "Enabled"
            entry["walletSettings"] = ["layer2Provider": name, key: false] as WalletBackup.Object
            let preferred = try WalletBackup.parseWallet(entry)
            XCTAssertEqual(preferred.rails, [.bitcoin, rail])
            entry["walletSettings"] = ["layer2Provider": "NONE", key: true] as WalletBackup.Object
            let flag = try WalletBackup.parseWallet(entry)
            XCTAssertEqual(flag.rails, [.bitcoin, rail])
            let exported = try WalletBackup.walletObject(flag).object("walletSettings")
            XCTAssertEqual(exported.string("layer2Provider"), name)
            XCTAssertTrue(exported.flag(key))
        }
    }

    func testGlobalAvailabilitySurvivesRestoreWithoutForgettingWalletChoices() throws {
        var wallet = try seedWallet()
        wallet.enabled = [.ark, .spark, .liquid]
        var profile = Profile()
        try profile.add(wallet)
        profile.preferences.setAvailable(false, for: .ark)
        profile.preferences.setAvailable(false, for: .liquid)
        let file = try WalletBackup.encode(profile, password: nil)
        let restored = try WalletBackup.decode(file, password: "")
        let record = try XCTUnwrap(restored.wallets.first)
        let object = try WalletBackup.walletObject(record).object("walletSettings")
        XCTAssertEqual(object.string("layer2Provider"), "ARK")
        var preferences = try XCTUnwrap(restored.preferences)
        XCTAssertEqual(preferences.networks(for: record), [.bitcoin, .spark])
        preferences.setAvailable(true, for: .ark)
        XCTAssertEqual(preferences.networks(for: record), [.bitcoin, .spark, .ark])
        preferences.setAvailable(false, for: .bitcoin)
        XCTAssertTrue(preferences.allows(.bitcoin))
        let settings = WalletBackup.settingsObject(preferences)
        XCTAssertFalse(settings.flag("layer2Enabled"))
        XCTAssertTrue(settings.flag("sparkLayer2Enabled"))
    }

    func testSeedWalletCannotBeReplacedByDescriptorSettings() throws {
        let original = try seedWallet()
        var entry = try WalletBackup.walletObject(original)
        entry["walletSettings"] = [
            "liquidWatchOnly": true, "liquidDescriptor": "ct(unrelated)", "liquidEnabled": true,
            "liquidGapLimit": 99_999
        ] as WalletBackup.Object
        let restored = try WalletBackup.parseWallet(entry)
        XCTAssertEqual(restored.source, original.source)
        XCTAssertEqual(restored.rails, [.bitcoin, .liquid])
        XCTAssertEqual(restored.liquidGap, 5000)
        XCTAssertFalse(try WalletBackup.walletObject(restored).object("walletSettings").flag("liquidWatchOnly"))
    }

    func testStandaloneNodesAndWatchOnlyDescriptorsRespectProviderAvailability() throws {
        let address = WalletRecord(name: "Observer", source: .address("1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"))
        var entry = try WalletBackup.walletObject(address)
        entry["walletSettings"] = ["layer2Provider": "SPARK", "arkEnabled": true] as WalletBackup.Object
        XCTAssertEqual(try WalletBackup.parseWallet(entry).rails, [.bitcoin])
        let node = WalletRecord(name: "Node", source: .lightning)
        let liquid = WalletRecord(name: "Watch", source: .liquid("ct(test)"))
        var options = Preferences()
        XCTAssertEqual(options.networks(for: node), [.lightning, .bitcoin])
        XCTAssertEqual(options.networks(for: liquid), [.liquid])
        options.setAvailable(false, for: .lightning)
        options.setAvailable(false, for: .liquid)
        XCTAssertTrue(options.networks(for: node).isEmpty)
        XCTAssertTrue(options.networks(for: liquid).isEmpty)
        XCTAssertEqual(options.networks(for: address), [.bitcoin])
    }
}
