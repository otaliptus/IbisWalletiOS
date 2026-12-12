import XCTest
@testable import IbisKit

final class EmbeddedTorTests: XCTestCase {
    func testNativeStartupStaysOfflineBetweenUses() async throws {
        let first = try await EmbeddedTor.shared.value
        for _ in 0..<3 {
            let instance = try await EmbeddedTor.shared.value
            XCTAssertTrue(instance === first)
            let version = try await instance.control.getInfo("version")
            XCTAssertFalse(version?.isEmpty ?? true)
            try await instance.pause()
            let state = try await instance.control.sendRaw("GETCONF DisableNetwork")
            XCTAssertTrue(state.contains("DisableNetwork=1"))
        }
    }

    func testClosingServerProbeKeepsWalletConnected() async throws {
        actor Counts {
            var starts = 0
            var stops = 0
            func connect() -> Route {
                starts += 1
                return Route(proxy: "127.0.0.1:9050")
            }
            func pause() { stops += 1 }
            func snapshot() -> [Int] { [starts, stops] }
        }
        let counts = Counts()
        let pool = TorPool(connect: { await counts.connect() }, pause: { await counts.pause() })
        let wallet = UUID(), probe = UUID()
        let primary = try await pool.route(for: wallet)
        let test = try await pool.route(for: probe)
        XCTAssertEqual(test, primary)
        await pool.release(probe)
        let active = await counts.snapshot()
        XCTAssertEqual(active, [1, 0])
        await pool.release(wallet)
        _ = try await pool.route(for: probe)
        await pool.release(probe)
        let finished = await counts.snapshot()
        XCTAssertEqual(finished, [2, 2])
    }
}
