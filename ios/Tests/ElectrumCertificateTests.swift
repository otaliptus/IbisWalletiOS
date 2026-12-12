import Network
import Security
import XCTest
@testable import IbisKit

final class ElectrumCertificateTests: XCTestCase {
    func testPinBelongsToOneEndpointAndIsNotPortable() throws {
        var server = ElectrumServer(name: "Local", url: "example.com")
        let identity = ElectrumCertificate(server: server, der: Data([1, 2, 3]))
        XCTAssertEqual(identity.fingerprint.split(separator: ":").count, 32)
        XCTAssertThrowsError(try ElectrumTLS.parameters(for: server, route: .direct))
        server.certificate = identity
        XCTAssertTrue(identity.belongs(to: server))
        XCTAssertNotNil(try ElectrumTLS.parameters(for: server, route: .direct))
        XCTAssertEqual(try ServerInput("EXAMPLE.COM:50002:s").applying(to: server).certificate, identity)
        XCTAssertNil(try ServerInput("other.example:50002:s").applying(to: server).certificate)
        XCTAssertNil(try ServerInput("example.com:50001:t").applying(to: server).certificate)
        XCTAssertNil(try ServerInput("example.com:50003:s").applying(to: server).certificate)
        var downgraded = server
        downgraded.useSsl = false
        let plan = ServerPlan(first: downgraded, alternatives: [], autoSwitch: false, forceTor: false)
        XCTAssertTrue(plan.servers.isEmpty)
        XCTAssertThrowsError(try ElectrumTLS.parameters(for: downgraded, route: .direct))
        var profile = Profile()
        profile.preferences.bitcoinServers = [server]
        profile.preferences.liquidServers = [server]
        let portable = try WalletBackup.encode(profile, password: nil)
        let backup = try WalletBackup.decode(portable, password: "")
        XCTAssertNil(backup.servers?.bitcoinServers.first?.certificate)
        XCTAssertNil(backup.servers?.liquidServers.first?.certificate)
        let local = try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(profile))
        XCTAssertEqual(local.preferences.bitcoinServers.first?.certificate, identity)
    }

    func testScanKeyConsentDoesNotCarryOverToAReplacement() throws {
        var server = ElectrumServer(name: "Fixture", url: "example.com")
        XCTAssertThrowsError(try SilentScanner.approvalID(settings: server, tor: false))
        server.certificate = ElectrumCertificate(server: server, der: Data([1]))
        let consent = try SilentScanner.approvalID(settings: server, tor: false)
        XCTAssertNotEqual(consent, try SilentScanner.approvalID(settings: server, tor: true))
        server.certificate = ElectrumCertificate(server: server, der: Data([2]))
        XCTAssertNotEqual(consent, try SilentScanner.approvalID(settings: server, tor: false))
    }

    func testServerEditorChecksOnlyVersionAndTip() async throws {
        let fixture = try ElectrumFixture(transactionHex: "", txid: "", hash: "", liquid: true)
        let ready = expectation(description: "Liquid Electrum test endpoint")
        fixture.start { ready.fulfill() }
        defer { fixture.close() }
        await fulfillment(of: [ready], timeout: 5)
        var server = ElectrumServer(name: "Local", url: "127.0.0.1", port: try XCTUnwrap(fixture.port), useSsl: false)
        let first = await ElectrumConnectionTest.run(server, forceTor: false)
        XCTAssertEqual(first, .connected(version: "Ibis fixture", height: 1))
        XCTAssertEqual(fixture.receivedMethods, ["server.version", "blockchain.headers.subscribe"])
        fixture.setHandshake(version: "Single string", rejectHeaders: true)
        let partial = await ElectrumConnectionTest.run(server, forceTor: false)
        XCTAssertEqual(partial, .connected(version: "Single string", height: nil))
        fixture.setHandshake(rejection: "\npeer\trefused\n" + String(repeating: "x", count: 300))
        let failed = await ElectrumConnectionTest.run(server, forceTor: false)
        guard case let .failed(detail) = failed else { return XCTFail("Accepted RPC error") }
        let message = try XCTUnwrap(detail)
        XCTAssertTrue(message.hasPrefix("peer refused "))
        XCTAssertLessThanOrEqual(message.count, 160)
        server.useTor = true
        let direct = await ElectrumConnectionTest.handshake(server, route: .direct)
        XCTAssertEqual(direct, .failed(nil))
        XCTAssertEqual(fixture.receivedMethods.count, 5)
    }

    #if os(macOS)
    func testLocalSelfSignedServerWithBDKAndRPC() async throws {
        guard #available(macOS 15, *) else { throw XCTSkip("In-memory test identity requires macOS 15") }
        let (tls, der) = try Self.testIdentity()
        let fixture = try ElectrumFixture(transactionHex: "", txid: "", hash: "", tls: tls)
        defer { fixture.close() }
        let ready = expectation(description: "Local TLS server")
        fixture.start { ready.fulfill() }
        await fulfillment(of: [ready], timeout: 5)
        var server = ElectrumServer(name: "Fixture", url: "127.0.0.1", port: try XCTUnwrap(fixture.port))
        let actual = try await ElectrumProbe.certificate(for: server, route: .direct)
        XCTAssertEqual(actual, ElectrumCertificate(server: server, der: der))
        let firstUse = await ElectrumConnectionTest.run(server, forceTor: false)
        XCTAssertEqual(firstUse, .needsTrust)
        XCTAssertTrue(fixture.receivedMethods.isEmpty)
        server.certificate = ElectrumCertificate(server: server, der: Data([1]))
        let mismatch = await ElectrumConnectionTest.run(server, forceTor: false)
        XCTAssertEqual(mismatch, .certificateChanged)
        XCTAssertTrue(fixture.receivedMethods.isEmpty)
        server.certificate = actual
        let trusted = await ElectrumConnectionTest.run(server, forceTor: false)
        XCTAssertEqual(trusted, .connected(version: "Ibis fixture", height: nil))

        let wallet = BitcoinServer(settings: server, route: .direct)
        _ = try await wallet.connect()
        let fees = try await wallet.fees()
        XCTAssertGreaterThan(fees.medium, 0)
        await wallet.disconnect()
        let rpc = try ElectrumRPC(settings: server, route: .direct)
        let version: [String] = try await rpc.request("server.version", parameters: ["Ibis", "1.4"])
        XCTAssertFalse(version.isEmpty)
        await rpc.close()

        server.certificate = ElectrumCertificate(server: server, der: Data("other".utf8))
        let changed = try ElectrumRPC(settings: server, route: .direct)
        do {
            let _: [String] = try await changed.request("server.version", parameters: ["Ibis", "1.4"])
            XCTFail("Accepted an unapproved certificate")
        } catch { XCTAssertEqual(error as? WalletError, .network) }
        await changed.close()
    }

    /// The test identity exists only in this private temporary folder and
    /// in memory. It is never added to the user's Keychain or trust store.
    @available(macOS 15, *)
    private static func testIdentity() throws -> (NWProtocolTLS.Options, Data) {
        let directory = URL.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        func openssl(_ args: [String]) throws {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/openssl")
            process.currentDirectoryURL = directory
            process.arguments = args
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw WalletError.invalidKey }
        }
        try openssl(["req", "-newkey", "rsa:2048", "-nodes", "-x509", "-days", "1",
                     "-subj", "/CN=localhost", "-keyout", "test.key", "-out", "test.crt"])
        try openssl(["pkcs12", "-export", "-inkey", "test.key", "-in", "test.crt",
                     "-passout", "pass:fixture", "-out", "test.p12"])
        let data = try Data(contentsOf: directory.appending(component: "test.p12"))
        let options: [String: Any] = [kSecImportExportPassphrase as String: "fixture",
                                      kSecImportToMemoryOnly as String: true]
        var items: CFArray?
        guard SecPKCS12Import(data as CFData, options as CFDictionary, &items) == errSecSuccess,
              let rows = items as? [[String: Any]],
              let value = rows.first?[kSecImportItemIdentity as String] else { throw WalletError.invalidKey }
        let identity = value as! SecIdentity
        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess,
              let certificate, let native = sec_identity_create(identity) else { throw WalletError.invalidKey }
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, native)
        return (tls, SecCertificateCopyData(certificate) as Data)
    }
    #endif
}
