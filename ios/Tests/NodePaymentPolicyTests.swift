import XCTest
@testable import IbisKit

final class NodePaymentPolicyTests: XCTestCase {
    private func payment(amount: UInt64, rate: UInt64 = 500) -> LightningPayment {
        LightningPayment(invoice: "fixture", amountMsat: amount, openAmount: false,
                         hash: Cryptography.sha256(BoltFixture.preimage), memo: "", payee: "",
                         expires: Date().addingTimeInterval(3600), origin: nil, feeBasisPoints: rate)
    }

    func testFeeLimitsInBackendUnitsAndSupplyCap() {
        let small = payment(amount: 1_000, rate: 1)
        XCTAssertEqual(small.maxFeeMsat(for: .lnd), 1000)
        XCTAssertEqual(small.maxFeeMsat(for: .cln), 1)
        XCTAssertEqual(small.maxFeeMsat(for: .nwc), 1)
        let ordinary = payment(amount: 123_000)
        XCTAssertEqual(ordinary.maxFeeMsat(for: .lnd), 7000)
        XCTAssertEqual(ordinary.maxFeeMsat(for: .cln), 6150)
        XCTAssertEqual(ordinary.maxFeeMsat(for: .nwc), 6150)
        let large = payment(amount: AmountUnit.maxMoney * 1000, rate: 10_000)
        XCTAssertEqual(large.maxFeeMsat(for: .lnd), 100_000_000)
        XCTAssertEqual(large.maxFeeMsat(for: .cln), 100_000_000)
        XCTAssertEqual(large.maxFeeMsat(for: .nwc), AmountUnit.maxMoney * 1000)
        for backend in NodeConfiguration.Kind.allCases {
            XCTAssertEqual(payment(amount: 1200, rate: 0).maxFeeMsat(for: backend), 0)
        }
    }

    func testNoRetryOnUncertainOrFailedPayment() async throws {
        let preview = payment(amount: 1_200_000)
        for status in ["IN_FLIGHT", "INFLIGHT", "FAILED", "PENDING", "FAILURE_REASON_NO_ROUTE", "timeout"] {
            var requests = [String]()
            let client = NodeClient(kind: .lnd) { _, path, _ in
                requests.append(path)
                if status == "timeout" { throw URLError(.timedOut) }
                let field = status.hasPrefix("FAILURE_REASON") ? "failure_reason" : "status"
                return [field: status, "payment_preimage": BoltFixture.preimage.hex]
            }
            do {
                _ = try await client.pay(preview)
                XCTFail("Accepted an inconclusive payment")
            } catch {
                let failed = status == "FAILED" || status.hasPrefix("FAILURE_REASON")
                XCTAssertEqual(error as? WalletError, failed ? .nodeRejected : .paymentUnknown)
            }
            XCTAssertEqual(requests, ["/v1/channels/transactions"])
        }
    }

    func testNodeScreenRejectsOpenInvoicesWithoutHidingOtherNetworks() async throws {
        let invoice = try BoltFixture.invoice(amount: "")
        let bare = try PaymentRequest.parse(invoice)
        let combined = "bitcoin:1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa?amount=0.000012&lightning=\(invoice)"
        for kind in NodeConfiguration.Kind.allCases {
            let client = NodeClient(kind: kind) { _, _, _ in
                XCTFail("Should reject before contacting a service")
                return [:]
            }
            for value in [invoice, combined] {
                do {
                    _ = try await client.review(value, sats: 1200)
                    XCTFail("Open BOLT 11 invoice was accepted by the node screen")
                } catch { XCTAssertEqual(error as? WalletError, .amountlessInvoice) }
            }
            var record = WalletRecord(name: "Node", source: .lightning)
            record.node = NodeConfiguration(type: kind)
            XCTAssertThrowsError(try bare.routes(in: record))
            if kind != .nwc {
                XCTAssertEqual(try PaymentRequest.parse(combined).routes(in: record).map(\.rail), [.bitcoin])
            }
        }
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        var record = WalletRecord(name: "Wallet", source: try .fromWords(phrase, type: .segwit))
        record.enabled = [.ark, .spark]
        XCTAssertEqual(try bare.routes(in: record).map(\.rail), [.spark, .ark])
    }
}
