import BreezSdkSpark
import XCTest
@testable import IbisKit

final class SparkFailureTests: XCTestCase {
    func testProviderBodiesDoNotBecomeWalletMessages() {
        let html = "<!doctype><html><body>403 ERROR CloudFront</body></html>"
        XCTAssertEqual(SparkFailure.message(for: SdkError.Generic(html)), .sparkUnavailable)
        XCTAssertEqual(SparkFailure.sync(.network(message: html)), .sparkUnavailable)
        let response = "PermissionDenied, metadata: MetadataMap { content-type: application/grpc }"
        XCTAssertEqual(SparkFailure.message(for: SdkError.SparkError(response)), .sparkConnection)
        XCTAssertEqual(SparkFailure.sync(.network(message: "busy")), .sparkConnection)
        XCTAssertEqual(SparkFailure.sync(.generic(message: "network is unreachable")), .sparkConnection)
        XCTAssertEqual(SparkFailure.sync(.generic(message: "")), .sparkRequest)
        XCTAssertEqual(SparkFailure.message(for: SdkError.Generic("opaque service detail")), .sparkRequest)
        XCTAssertEqual(SparkFailure.message(for: WalletError.expired), .expired)
    }

    func testRejectionAndUncertainDeliveryHaveDifferentRecoveryPaths() {
        let own = SdkError.InvalidInput("Service error - cannot send to self")
        let small = SdkError.InvalidInput("Amount below minimum")
        let funds = SdkError.InsufficientFunds(tokenIdentifier: nil)
        XCTAssertEqual(SparkFailure.message(for: own), .sparkSelfPayment)
        XCTAssertEqual(SparkFailure.message(for: small), .sparkBelowMinimum)
        XCTAssertEqual(SparkFailure.message(for: funds), .insufficientFunds)
        XCTAssertEqual(SparkFailure.message(for: SdkError.SparkError("Insufficient funds")), .insufficientFunds)
        XCTAssertEqual(SparkFailure.submission(funds), .insufficientFunds)
        XCTAssertEqual(SparkFailure.submission(own), .sparkSelfPayment)
        XCTAssertEqual(SparkFailure.submission(SdkError.NetworkError("timed out")), .paymentUnknown)
        XCTAssertEqual(SparkFailure.submission(SdkError.Generic("403 ERROR")), .paymentUnknown)
        XCTAssertEqual(SparkFailure.submission(CancellationError()), .paymentUnknown)
    }
}
