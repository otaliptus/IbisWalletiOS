import XCTest
@testable import IbisKit

final class BackupMergeTests: XCTestCase {
    typealias Object = WalletBackup.Object

    private func backup(app: Object = [:], servers: Object = [:]) throws -> WalletBackup.Contents {
        let body: Object = [
            "ibisFullBackup": true, "version": 1, "wallets": [],
            "appSettings": app, "serverSettings": servers
        ]
        return try WalletBackup.decode(JSONSerialization.data(withJSONObject: body), password: "")
    }

    func testRepeatedEndpointsAndIDCollisionsPreserveLocalTrustAndSelection() throws {
        var local = ElectrumServer(id: "installed", name: "Original", url: "one.example", useTor: true)
        local.certificate = ElectrumCertificate(server: local, der: Data([1, 2, 3]))
        var profile = Profile()
        profile.preferences.bitcoinServers = [local]
        profile.preferences.bitcoinServerID = local.id
        profile.preferences.liquidServerID = profile.preferences.liquidServers.last?.id
        let bitcoin: [Any] = [
            "unreadable",
            ["id": "different", "url": "ONE.EXAMPLE", "port": 50002, "name": "New", "useSsl": true] as Object,
            ["id": "installed", "url": "two.example", "port": 50002, "useSsl": true, "isActive": true] as Object,
            ["url": "two.example", "port": 50002, "useSsl": true, "name": "New name"] as Object,
            ["url": "one.example", "port": 50002, "useSsl": false, "useTor": true, "isActive": true] as Object,
            ["url": "bad/path", "useSsl": true, "isActive": true] as Object
        ]
        let imported = try backup(servers: ["electrumServers": bitcoin, "liquidServers": []])
        let first = try imported.merging(into: profile, selected: [], labels: false, settings: true)
        let again = try imported.merging(into: first, selected: [], labels: false, settings: true)
        let result = again.preferences
        XCTAssertEqual(first.preferences.bitcoinServers, result.bitcoinServers)
        XCTAssertEqual(result.bitcoinServers.count, 2)
        XCTAssertEqual(result.bitcoinServer?.host, "two.example")
        XCTAssertEqual(result.bitcoinServer?.name, "New name")
        XCTAssertNotEqual(result.bitcoinServerID, local.id)
        let updated = try XCTUnwrap(result.bitcoinServers.first)
        XCTAssertEqual(updated.id, local.id)
        XCTAssertEqual(updated.name, "New")
        XCTAssertEqual(updated.certificate, local.certificate)
        XCTAssertTrue(updated.useTor && updated.useSsl)
        XCTAssertEqual(result.liquidServers, profile.preferences.liquidServers)
        XCTAssertEqual(result.liquidServerID, profile.preferences.liquidServerID)
    }

    func testPartialSettingsLeaveUnrelatedPreferencesAndCredentialsAlone() throws {
        var profile = Profile()
        profile.preferences.hidden = true
        profile.preferences.coinPolicy.requireSelection = true
        profile.preferences.tor = true
        profile.preferences.language = "es"
        profile.preferences.checkUpdates = true
        profile.preferences.sparkAPIKey = "fixture"
        profile.preferences.arkServer = "https://local.example"
        profile.preferences.explorer = "https://explorer.example/path"
        profile.preferences.unit = .sats
        let file = try backup(app: [
            "layer1Denomination": "BTC", "layer2Denomination": "BTC",
            "themeMode": "AMOLED", "appUpdateCheckEnabled": false,
            "arkCustomEsploraAddress": "https://saved.example/api/", "arkEsploraAutoFallback": false
        ])
        let app = try file.merging(into: profile, selected: [], labels: false, settings: true, includeServers: false)
        XCTAssertEqual(app.preferences.unit, .bitcoin)
        XCTAssertEqual(app.preferences.layerUnit, .bitcoin)
        XCTAssertEqual(app.preferences.theme, .amoled)
        XCTAssertEqual(app.preferences.language, "es")
        XCTAssertTrue(app.preferences.hidden)
        XCTAssertTrue(app.preferences.coinPolicy.requireSelection)
        XCTAssertTrue(app.preferences.checkUpdates)
        XCTAssertEqual(app.preferences.sparkAPIKey, "fixture")
        XCTAssertNil(app.preferences.customArkEsplora)
        let both = try file.merging(into: profile, selected: [], labels: false, settings: true)
        XCTAssertEqual(both.preferences.arkServer, profile.preferences.arkServer)
        XCTAssertEqual(both.preferences.customArkEsplora, "https://saved.example/api")
        XCTAssertEqual(both.preferences.explorer, profile.preferences.explorer)
        XCTAssertTrue(both.preferences.tor)
        XCTAssertFalse(both.preferences.esploraFallback)
    }

    func testInvalidOrDifferentNetworkEndpointsDoNotReplaceInstalledPair() throws {
        var profile = Profile()
        profile.preferences.arkServer = "https://local.example"
        for url in ["https://asp.testnet4.example", "https://signet-asp.example", "https://bad.example?x=1"] {
            let file = try backup(app: ["arkServerAddress": url, "arkEsploraAddress": "https://other.example/api"])
            let restored = try file.merging(into: profile, selected: [], labels: false, settings: true)
            XCTAssertEqual(restored.preferences.arkServer, profile.preferences.arkServer)
            XCTAssertEqual(restored.preferences.arkEsplora, profile.preferences.arkEsplora)
        }
        let file = try backup(app: ["arkServerAddress": "https://mytestnet.example/testnet"])
        XCTAssertEqual(file.servers?.arkServer, "https://mytestnet.example/testnet")
    }

    func testLegacyNodeTransportAndUntrustedLabelCleanup() throws {
        var config: Object = ["type": "CLN_REST", "host": "node.onion", "clnRune": "example"]
        func restore() throws -> WalletRecord {
            try WalletBackup.parseWallet([
                "wallet": ["name": "Fixture", "walletKind": "LIGHTNING_NODE"],
                "lightningNodeConfig": config,
                "labels": ["lnNodeLabels": ["1": "\nDinner\t   last\u{0}night ", "2": 14, "3": "  "] as Object]
            ])
        }
        let legacy = try restore()
        XCTAssertTrue(legacy.node?.useTor == true)
        XCTAssertEqual(legacy.node?.useTls, false)
        XCTAssertEqual(legacy.nodeNeedsReview, true)
        XCTAssertEqual(legacy.labels[.lightning].transactions, ["1": "Dinner last night"])
        config["allowInsecureTls"] = false
        XCTAssertEqual(try restore().node?.useTls, true)
        config["useTls"] = false
        config["tlsCertPem"] = "unused"
        let explicit = try restore()
        XCTAssertEqual(explicit.node?.tlsCertPem, "")
        XCTAssertEqual(explicit.node?.useTls, false)
    }
}
