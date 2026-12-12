import XCTest
@testable import IbisKit

final class ArkEsploraTests: XCTestCase {
    func testPresetOrderAndExplicitFallbackSelection() async throws {
        var settings = Preferences()
        settings.lastArkEsplora = ArkEsploraProvider.rbitcoin.base
        let plan = try ArkEsploraPlan(settings)
        XCTAssertEqual(plan.candidates.map(\.absoluteString), [
            "https://mempool.second.tech/api", "https://rbitcoin.space/api", "https://mempool.space/api"
        ])
        var requests = [URL]()
        let result = try await plan.select { url in
            requests.append(url)
            return url.host == "rbitcoin.space"
        }
        XCTAssertEqual(result.host, "rbitcoin.space")
        XCTAssertEqual(requests.count, 2)
        settings.arkEsplora = "https://my-explorer.example/api/"
        XCTAssertEqual(try ArkEsploraPlan(settings).candidates.count, 1)
        settings.esploraFallback = true
        let restored = WalletBackup.parseSettings([:], servers: try WalletBackup.serverObject(settings))
        XCTAssertTrue(restored.esploraFallback)
        XCTAssertEqual(try ArkEsploraPlan(restored).candidates.count, 4)
    }

    func testOnionNeverFallsBackOrConnectsDirectly() async throws {
        for preset in [ArkEsploraProvider.mempoolTor, .rbitcoinTor] {
            var settings = Preferences()
            settings.arkEsplora = try XCTUnwrap(preset.base)
            settings.esploraFallback = true
            let plan = try ArkEsploraPlan(settings)
            XCTAssertTrue(plan.onion)
            XCTAssertEqual(plan.candidates, [plan.preferred])
            let chosen = try await plan.select { _ in
                XCTFail("The onion route should never use a direct preflight")
                return false
            }
            XCTAssertEqual(chosen, plan.preferred)
            XCTAssertThrowsError(try ArkEsploraRelay(upstream: chosen, route: .direct))
            XCTAssertThrowsError(try ArkEndpoints(server: settings.arkServer, explorer: chosen.absoluteString))
            XCTAssertEqual(ArkEsploraProvider.match(settings.arkEsplora + "/"), preset)
        }
    }

    func testBarkAdapterReadsOneBoundedRequestAtATime() throws {
        let base = try ServiceHost.base("https://example.com/api")
        func read(_ text: String) throws -> URLRequest? {
            try ArkEsploraRequest(Data(text.utf8), prefix: "/local", upstream: base)?.request
        }
        let post = "POST /local/tx HTTP/1.1\r\nHost: localhost\r\nContent-Length: 4\r\n\r\n"
        XCTAssertNil(try read(String(post.prefix(10))))
        XCTAssertNil(try read(post + "00"))
        let request = try XCTUnwrap(read(post + "0011"))
        XCTAssertEqual(request.url?.absoluteString, "https://example.com/api/tx")
        XCTAssertEqual(request.httpBody, Data("0011".utf8))
        XCTAssertNil(request.value(forHTTPHeaderField: "Host"))
        XCTAssertThrowsError(try read(post + "001122"))
        XCTAssertThrowsError(try read("GET /other/blocks HTTP/1.1\r\n\r\n"))
        XCTAssertThrowsError(try read("POST /local/other HTTP/1.1\r\nContent-Length: 4\r\n\r\n0011"))
    }
}
