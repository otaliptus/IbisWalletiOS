import XCTest
@testable import IbisKit

final class SparkReconnectTests: XCTestCase {
    let wifi = SparkRoute.connected(interfaces: [3], expensive: false, constrained: false)
    let cellular = SparkRoute.connected(interfaces: [4], expensive: true, constrained: false)
    let start = ContinuousClock.now

    func testIgnoreInitialAndIdenticalRoutesAndWaitForStableRecovery() {
        var policy = SparkReconnectPolicy()
        policy.update(wifi, at: start)
        policy.update(wifi, at: start + .seconds(1))
        XCTAssertNil(policy.deadline)
        policy.update(.unavailable, at: start + .seconds(2))
        XCTAssertFalse(policy.begin(forced: true, at: start + .seconds(2)))
        policy.update(cellular, at: start + .seconds(3))
        XCTAssertEqual(policy.deadline, start + .seconds(5))
        policy.update(wifi, at: start + .seconds(4))
        XCTAssertFalse(policy.begin(forced: false, at: start + .seconds(5)))
        policy.update(wifi, at: start + .seconds(5))
        XCTAssertTrue(policy.begin(forced: false, at: start + .seconds(6)))
        XCTAssertNil(policy.deadline)
        XCTAssertFalse(policy.begin(forced: false, at: start + .seconds(15)))
    }

    func testOutageCancelsTrailingCallbackAndRecoveryOnSameInterfaceRestartsIt() {
        var policy = SparkReconnectPolicy()
        policy.update(.unavailable, at: start)
        policy.update(wifi, at: start + .seconds(2))
        policy.update(.unavailable, at: start + .seconds(3))
        XCTAssertNil(policy.deadline)
        XCTAssertFalse(policy.begin(forced: false, at: start + .seconds(5)))
        policy.update(wifi, at: start + .seconds(5))
        XCTAssertTrue(policy.begin(forced: false, at: start + .seconds(7)))
    }

    func testManualRecoveryAndNetworkChangeShareThrottleAcrossSDKReplacement() {
        var policy = SparkReconnectPolicy()
        policy.update(wifi, at: start)
        policy.update(cellular, at: start + .seconds(1))
        XCTAssertTrue(policy.begin(forced: true, at: start + .seconds(2)))
        XCTAssertNil(policy.deadline)
        XCTAssertFalse(policy.begin(forced: false, at: start + .seconds(3)))
        var next = SparkReconnectPolicy(lastAttempt: policy.lastAttempt)
        next.update(cellular, at: start + .seconds(3))
        next.update(wifi, at: start + .seconds(4))
        XCTAssertNil(next.deadline)
        XCTAssertFalse(next.begin(forced: true, at: start + .seconds(6)))
        XCTAssertTrue(next.begin(forced: true, at: start + .seconds(7)))
    }

    func testCachedRefreshRetriesAndResetsAfterSuccess() {
        var policy = SparkReconnectPolicy()
        XCTAssertEqual(policy.heartbeat, .seconds(60))
        XCTAssertFalse(policy.refreshed(success: false, explicit: false))
        XCTAssertEqual(policy.heartbeat, .seconds(15))
        XCTAssertFalse(policy.refreshed(success: false, explicit: false))
        XCTAssertTrue(policy.refreshed(success: false, explicit: false))
        XCTAssertFalse(policy.refreshed(success: true, explicit: true))
        XCTAssertEqual(policy.heartbeat, .seconds(60))
        XCTAssertTrue(policy.refreshed(success: false, explicit: true))
    }
}
