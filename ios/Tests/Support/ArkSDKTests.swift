import Bark
import XCTest
@testable import IbisKit

final class ArkSDKTests: XCTestCase {
    /// Exercise the shipping Bark library and an actual SQLite wallet. Use only
    /// public phrases and a loopback Esplora fixture, with daemons disabled.
    func testNativeWalletArchiveRestoresSeedIdentity() async throws {
        let explorer = try LocalService(.http { request in
            switch request.path {
            case "/block-height/0": return .init(data: Data(BitcoinServer.mainnetGenesis.utf8))
            case "/blocks/tip/height": return .init(data: Data("900000".utf8))
            default:
                XCTFail("Unexpected request to the Esplora fixture: \(request.path)")
                return .init(status: "404 Not Found")
            }
        })
        defer { explorer.close() }
        let port = try await explorer.start(on: self)
        let direct = "http://127.0.0.1:\(port)"
        let upstream = try XCTUnwrap(URL(string: direct))
        let relay = try ArkEsploraRelay(upstream: upstream, route: .direct)
        let local = try await relay.start()
        defer { relay.close() }
        let words = String(repeating: "abandon ", count: 11) + "about"
        var identities = Set<String>()
        for passphrase in ["", "passphrase"] {
            let phrase = try RecoveryPhrase(words, passphrase: passphrase)
            let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let folder = root.appending(component: "wallet")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let original = try await open(folder: folder, phrase: phrase, new: true, explorer: direct)
            let fingerprint = original.fingerprint()
            XCTAssertFalse(fingerprint.isEmpty)
            XCTAssertTrue(identities.insert(fingerprint).inserted)
            XCTAssertEqual(original.recoveryStatus(), .notRun)
            let database = try ArkDatabase.snapshot(at: folder)
            let encryption = try ArkArchive(phrase: phrase)
            let archive = try encryption.encode(database: database, wallet: UUID(), snapshot: ArkSnapshot(), sidecars: [:])
            let decoded = try encryption.decode(archive)
            let restored = root.appending(component: "staged")
            try ArkDatabase.stage(decoded, at: restored)
            let reopened = try await open(folder: restored.appending(component: "wallet"),
                                          phrase: phrase, new: false, explorer: local)
            let live = try ArkKeyHistory.verify(fingerprint: reopened.fingerprint(), bound: fingerprint)
            XCTAssertEqual(live, fingerprint.lowercased())
            XCTAssertEqual(reopened.recoveryStatus(), .notRun)
            let pending = try await reopened.pendingRecovery()
            XCTAssertNil(pending)
        }
    }

    func testEsploraRelayPreservesMissingTransactionsAndPostBodies() async throws {
        let explorer = try LocalService(.http { request in
            switch request.path {
            case "/api/tx/unconfirmed":
                XCTAssertEqual(request.method, "GET")
                return .init(status: "404 Not Found", data: Data("Transaction not found".utf8))
            case "/api/tx":
                XCTAssertEqual(request.method, "POST")
                XCTAssertEqual(request.body, Data("0001".utf8))
                return .init(data: Data("received".utf8))
            case "/api/blocks/tip/height": return .init(data: Data("900000".utf8))
            case "/api/block-height/0": return .init(data: Data(BitcoinServer.mainnetGenesis.utf8))
            default: throw WalletError.invalidRequest
            }
        })
        defer { explorer.close() }
        let port = try await explorer.start(on: self)
        let upstream = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/api"))
        let relay = try ArkEsploraRelay(upstream: upstream, route: .direct)
        defer { relay.close() }
        let address = try await relay.start()
        let base = try XCTUnwrap(URL(string: address))
        let reachable = try await ArkEsploraPlan.reachable(base)
        XCTAssertTrue(reachable)
        let client = WalletHTTP(route: .direct)
        let request = URLRequest(url: base.appending(path: "tx/unconfirmed"))
        let reply = try await client.response(request, limit: 2048, includeErrors: true)
        XCTAssertEqual(reply.status, 404)
        XCTAssertEqual(reply.body, Data("Transaction not found".utf8))
        var transaction = URLRequest(url: base.appending(path: "tx"))
        transaction.httpMethod = "POST"
        transaction.httpBody = Data("0001".utf8)
        let result = try await client.data(transaction)
        XCTAssertEqual(result, Data("received".utf8))
    }

    private func open(folder: URL, phrase: RecoveryPhrase, new: Bool, explorer: String) async throws -> Bark.Wallet {
        let local = "http://127.0.0.1:1"
        let config = try ArkEndpoints(server: local, explorer: explorer).config
        let args = WalletOpenArgs(runDaemon: false, datadir: folder.path, onchain: nil,
                                  createIfNotExists: new, createWithoutServer: true, skipRecovery: true)
        let credentials = try ArkCredentials(phrase)
        return try await Bark.Wallet.open(network: .bitcoin, mnemonicOrSeed: credentials.mnemonicOrSeed,
                                          config: config, args: args)
    }
}
