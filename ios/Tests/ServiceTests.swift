import XCTest
@testable import IbisKit

final class ServiceTests: XCTestCase {
    func testAndroidServersWithNoIdentifiers() throws {
        let data = Data("""
        {
          "ibisFullBackup": true, "version": 1, "wallets": [],
          "appSettings": {"priceSource":"COINGECKO","psbtQrDensity":"HIGH","psbtQrBrightness":0.55,"swipeMode":"LAYERS"},
          "serverSettings": {
            "electrumServers":[
              {"name":"Ignored","url":"bad/path","isActive":true},
              {"name":"First","url":"first.example","port":50002,"useSsl":true},
              {"name":"Dropped","url":"plaintext.example","useSsl":false,"isActive":true},
              {"name":"Preferred","url":"selected.example","useTor":true,"isActive":true}
            ],
            "liquidServers":[{"url":"liquid.example","isActive":true}],
            "blockExplorer":{"source":"MEMPOOL_CUSTOM","customUrl":"https://explorer.example/path/"},
            "feeSource":{"source":"RBITCOIN_ONION"},
            "priceSource":"YADIO","priceCurrency":"try","historicalTxFiatEnabled":true,
            "liquidExplorer":"LIQUID_EXPLORER_BLOCKSTREAM","arkExplorer":"ARK_EXPLORER_DISABLED"
          }
        }
        """.utf8)
        let result = try WalletBackup.decode(data, password: "")
        let servers = try XCTUnwrap(result.servers)
        XCTAssertEqual(servers.bitcoinServers.count, 2)
        XCTAssertEqual(try servers.bitcoinServer?.endpoint(), "tcp://selected.example:50001")
        XCTAssertEqual(try servers.liquidServer?.endpoint(), "ssl://liquid.example:995")
        XCTAssertEqual(servers.selectedExplorer, .bitcoinCustom)
        XCTAssertEqual(servers.selectedLiquidExplorer, .blockstream)
        XCTAssertEqual(servers.selectedArkExplorer, .arkOff)
        XCTAssertEqual(servers.selectedFees, .rbitcoinOnion)
        XCTAssertEqual(servers.selectedPrice, .yadio)
        XCTAssertEqual(servers.currency, "TRY")
        XCTAssertTrue(servers.historicalFiat)
        let profile = try result.merging(into: Profile(), selected: [], labels: true, settings: true)
        XCTAssertEqual(profile.preferences.density, .high)
        XCTAssertEqual(profile.preferences.swipeMode, .layers)
        XCTAssertEqual(profile.preferences.qrBrightness, 0.55)
        let file = try WalletBackup.encode(profile, password: nil)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: file) as? WalletBackup.Object)
        let array = try XCTUnwrap(object.object("serverSettings")["electrumServers"] as? [WalletBackup.Object])
        XCTAssertTrue(servers.bitcoinServer?.useTor == true)
        XCTAssertEqual(array.filter { $0.flag("isActive") }.map { $0.string("url") }, ["selected.example"])
        XCTAssertTrue(array.contains { $0.string("url") == "first.example" && !$0.flag("isActive") })
        XCTAssertFalse(array.contains { $0.string("url") == "plaintext.example" })
        let roundTrip = try WalletBackup.decode(file, password: "")
        XCTAssertEqual(roundTrip.servers?.bitcoinServer, servers.bitcoinServer)
        XCTAssertEqual(roundTrip.servers?.liquidServer, servers.liquidServer)
    }

    func testIsolatedSettingsDoNotRevealOrOverwriteServiceChoices() throws {
        var profile = Profile()
        profile.preferences.feeURL = "https://fees.example"
        profile.preferences.explorer = "https://explorer.example"
        profile.preferences.customArkExplorer = "https://ark.example"
        profile.preferences.liquidExplorer = "https://liquid.example"
        profile.preferences.selectedPrice = .mempoolOnion
        profile.preferences.currency = "GBP"
        profile.preferences.tor = true
        let file = try WalletBackup.encode(profile, password: nil, includeServers: false)
        XCTAssertNil(file.range(of: Data(".example".utf8)))
        XCTAssertNil(file.range(of: Data("MEMPOOL_ONION".utf8)))
        let settings = try WalletBackup.decode(file, password: "")
        XCTAssertNil(settings.servers)
        var existing = Profile()
        existing.preferences.selectedFees = .electrum
        existing.preferences.selectedPrice = .yadio
        existing.preferences.currency = "ZMW"
        let restored = try settings.merging(into: existing, selected: [], labels: true, settings: true)
        XCTAssertEqual(restored.preferences.selectedPrice, .yadio)
        XCTAssertEqual(restored.preferences.currency, "ZMW")
        XCTAssertEqual(restored.preferences.selectedFees, .electrum)
    }

    func testPriceProvidersAndBulkHistory() throws {
        let market = FiatMarket(source: .mempoolOnion, currency: "TRY")
        XCTAssertEqual(market.currency, "USD")
        XCTAssertThrowsError(try Route.direct.validate(market.endpoint(historical: true)))
        XCTAssertEqual(try market.price(from: Data(#"{"USD":47000,"EUR":41500}"#.utf8)), 47000)
        XCTAssertThrowsError(try market.price(from: Data(#"{"USD":true}"#.utf8)))
        let prices = try PriceSeries(market: market, data: Data("""
            {"prices":[{"time":567,"USD":11},{"time":345,"USD":8},{"time":520,"USD":false},
                       {"time":323,"USD":0},{"time":450,"USD":9}]}
            """.utf8))
        XCTAssertEqual(prices.price(at: Date(timeIntervalSince1970: 300)), 8)
        XCTAssertEqual(prices.price(at: Date(timeIntervalSince1970: 500)), 9)
        XCTAssertEqual(prices.price(at: Date(timeIntervalSince1970: 567)), 11)
        XCTAssertNil(prices.price(at: Date(timeIntervalSince1970: 0)))
        let yadio = FiatMarket(source: .yadio, currency: "KWD")
        XCTAssertEqual(try yadio.endpoint(historical: true).path, "/hist/365/KWD")
        XCTAssertEqual(try yadio.price(from: Data(#"{"rate":10000.23,"currency":"KWD"}"#.utf8)), 10000.23)
        let history = try PriceSeries(market: yadio, data: Data("""
            [{"date":"01/02/1970","avg24h":20},{"date":"01/03/1970","avg24h":40}]
            """.utf8))
        XCTAssertEqual(history.price(at: Date(timeIntervalSince1970: 172799)), 20)
        XCTAssertEqual(history.price(at: Date(timeIntervalSince1970: 172800)), 40)
        let gecko = FiatMarket(source: .coinGecko, currency: "try")
        XCTAssertThrowsError(try gecko.endpoint(historical: true))
        XCTAssertEqual(try gecko.price(from: Data(#"{"bitcoin":{"try":210}}"#.utf8)), 210)
    }

    func testExplorerLinks() throws {
        let id = String(repeating: "a", count: 64)
        XCTAssertNil(Preferences().link(id, rail: .bitcoin, address: false))
        XCTAssertEqual(ExplorerProvider.blockstream.link(id, custom: "")?.path, "/liquid/tx/" + id)
        XCTAssertEqual(ExplorerProvider.ark.link(id + ":0", custom: "")?.path, "/ark/bark/vtxo/" + id + ":0")
        XCTAssertNil(ExplorerProvider.bitcoin.link("invalid/path", custom: "", address: true))
        XCTAssertNil(ExplorerProvider.ark.link(id + ":3?x", custom: ""))
        XCTAssertThrowsError(try ServiceHost.base("http://fees.example"))
        XCTAssertThrowsError(try ServiceHost.base("https://a:b@example.com"))
        XCTAssertThrowsError(try ServiceHost.base("https://example.com?url=x"))
        XCTAssertThrowsError(try ServiceHost.base("file:///example"))
    }

    func testNotificationBaselineDeduplicatesAcrossRestartsAndRails() throws {
        var baseline = WalletAlerts()
        let old = Activity(id: "old", rail: .bitcoin, delta: 1)
        let incoming = Activity(id: "new", rail: .bitcoin, delta: 3, pending: true)
        let outgoing = Activity(id: "outgoing", rail: .bitcoin, delta: -2)
        let failed = Activity(id: "failed", rail: .bitcoin, delta: 4, failed: true)
        XCTAssertEqual(baseline.incoming([old], rail: .bitcoin), [])
        XCTAssertEqual(baseline.incoming([incoming, outgoing, failed, incoming], rail: .bitcoin), ["new"])
        XCTAssertTrue(baseline.incoming([], rail: .bitcoin).isEmpty)
        let bytes = try JSONEncoder().encode(baseline)
        var restored = try JSONDecoder().decode(WalletAlerts.self, from: bytes)
        var confirmed = incoming
        confirmed.pending = false
        XCTAssertEqual(restored.incoming([old, confirmed], rail: .bitcoin), [])
        let liquid = Activity(id: "new", rail: .liquid, delta: 3)
        XCTAssertEqual(restored.incoming([], rail: .liquid), [])
        XCTAssertEqual(restored.incoming([liquid], rail: .liquid), ["new"])
        XCTAssertEqual(restored.incoming([liquid], rail: .liquid), [])
    }

    func testReleaseCheckIgnoresAndroidAndUnpublishedBuilds() throws {
        let releases = Data("""
        [
          {"tag_name":"v9.0.0","assets":[{"name":"ibis.apk"}]},
          {"tag_name":"ios-v9.1","draft":true},
          {"tag_name":"ios-8.0","prerelease":true},
          {"tag_name":"ios-6.0-beta.1"},
          {"tag_name":"v1.13.4","assets":[{"name":"IbisWallet.ipa"}],
           "html_url":"https://other.example/","body":" Notes\\r\\nRelease\\u0000 "},
          {"tag_name":"ios-v1.9.4"},
          {"tag_name":"ios-1.11.4/other"}
        ]
        """.utf8)
        let release = try XCTUnwrap(AppRelease.latest(from: releases, installed: "1.2"))
        XCTAssertEqual(release.tag, "v1.13.4")
        XCTAssertEqual(release.page.absoluteString, "https://github.com/aeonBTC/IbisWallet/releases/tag/v1.13.4")
        XCTAssertEqual(release.notes, "Notes\nRelease")
        XCTAssertNil(try AppRelease.latest(from: releases, installed: "1.13.4"))
        XCTAssertEqual(ReleaseVersion("1.2"), ReleaseVersion("1.2.0+123"))
        XCTAssertNotNil(ReleaseVersion("ios-v1.0"))
        XCTAssertNil(ReleaseVersion("v1..0"))
        XCTAssertNil(ReleaseVersion("1.2-beta"))
    }

    func testDeletionIsScopedAndKeepsFundsAndAddressLabels() throws {
        let address = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"
        var record = WalletRecord(name: "Main", source: .address(address))
        record.labels[.bitcoin].transactions["shared"] = "Example"
        record.labels[.bitcoin].addresses[address] = "Original"
        record.labels[.lightning].transactions["shared"] = "Invoice"
        record.frozen = ["shared:0"]
        record.silentRecipients = ["shared": ["addr": "sp1value"]]
        record.removeFromHistory(["shared"], rail: .bitcoin)
        let data = try JSONEncoder().encode(record)
        let restored = try JSONDecoder().decode(WalletRecord.self, from: data)
        XCTAssertEqual(restored.hiddenIDs(on: .bitcoin), ["shared"])
        XCTAssertTrue(restored.hiddenIDs(on: .lightning).isEmpty)
        XCTAssertNil(restored.labels[.bitcoin].transactions["shared"])
        XCTAssertEqual(restored.labels[.lightning].transactions["shared"], "Invoice")
        XCTAssertEqual(restored.labels[.bitcoin].addresses[address], "Original")
        XCTAssertEqual(restored.frozen, ["shared:0"])
        XCTAssertNil(restored.silentRecipients?["shared"])
    }

    func testQRFragmentSizes() {
        XCTAssertEqual(QRDensity.low.fragmentLength(count: 100, liquid: true), 100)
        XCTAssertEqual(QRDensity.medium.fragmentLength(count: 6000, liquid: false), 320)
        XCTAssertEqual(QRDensity.high.fragmentLength(count: 12000, liquid: true), 300)
    }
}
