import Network
import XCTest
@testable import IbisKit

final class ElectrumProviderTests: XCTestCase {
    /// The local listener accepts only the initial SOCKS greeting and hostname.
    /// Never resolve an onion name on the device or connect to a real relay.
    func testOnionProbeAsksLocalProxyToResolveHostname() async throws {
        let queue = DispatchQueue(label: "ibis.test.proxy")
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        defer { listener.cancel() }
        let ready = expectation(description: "Loopback proxy listening")
        let requested = expectation(description: "Onion host received by proxy")
        let server = ElectrumServer(name: "Fixture", url: "fixture.onion", useTor: true)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 3, maximumLength: 257) { data, _, _, _ in
                guard data?.first == 5 else { connection.cancel(); return }
                connection.send(content: Data([5, 0]), completion: .contentProcessed { _ in
                    let name = Data(server.host.utf8)
                    let port = UInt16(server.port)
                    let request = Data([5, 1, 0, 3, UInt8(name.count)]) + name
                        + Data([UInt8(port >> 8), UInt8(port & 0xff)])
                    connection.receive(minimumIncompleteLength: request.count, maximumLength: request.count) { data, _, _, _ in
                        XCTAssertEqual(data, request)
                        connection.cancel()
                        requested.fulfill()
                    }
                })
            }
        }
        listener.start(queue: queue)
        await fulfillment(of: [ready], timeout: 3)
        let port = try XCTUnwrap(listener.port)
        let route = Route(proxy: "127.0.0.1:\(port.rawValue)")
        let task = Task { await ElectrumConnectionTest.handshake(server, route: route) }
        await fulfillment(of: [requested], timeout: 5)
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result, .failed(nil))
    }

    /// Opt in explicitly. The initial TLS probe stops at certificate review,
    /// without approving a certificate, opening a wallet or sharing any scripts.
    private func provider(_ id: String) throws -> ElectrumServer {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["IBIS_TEST_ELECTRUM_PROVIDERS"] == "1")
        return try XCTUnwrap(ElectrumServer.bitcoinDefaults.first { $0.id == id })
    }

    func testLiveBullBitcoinDirectAndOverTor() async throws {
        let server = try provider("bull")
        for forceTor in [false, true] {
            let result = await ElectrumConnectionTest.run(server, forceTor: forceTor)
            XCTAssertEqual(result, .needsTrust, "\(server.name), forceTor=\(forceTor)")
        }
    }

    func testLiveSethForPrivacyOverTor() async throws {
        let server = try provider("seth")
        XCTAssertTrue(server.onion && server.useTor)
        let result = await ElectrumConnectionTest.run(server, forceTor: false)
        XCTAssertEqual(result, .needsTrust)
    }
}
