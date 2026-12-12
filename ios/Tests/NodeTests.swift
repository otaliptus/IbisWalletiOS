import XCTest
@testable import IbisKit

final class NodeTests: XCTestCase {
    func testInvoicePaymentRequestsAndProof() async throws {
        for kind in NodeConfiguration.Kind.allCases {
            for fixed in [false, true] {
                let invoice = try BoltFixture.invoice(amount: fixed ? "12u" : "")
                let client = NodeClient(kind: kind) { verb, path, body in
                    XCTAssertEqual(verb, "POST")
                    switch path {
                    case "/v1/invoices", "invoice", "make_invoice":
                        return ["payment_request": invoice, "bolt11": invoice, "invoice": invoice]
                    case "/v1/channels/transactions":
                        XCTAssertEqual(kind, .lnd)
                        XCTAssertEqual(body.object("fee_limit").msat("fixed_msat"), 60_000)
                        XCTAssertEqual(body.msat("amt_msat"), fixed ? nil : 1_200_000)
                    case "pay":
                        XCTAssertEqual(kind, .cln)
                        XCTAssertEqual(body.msat("maxfee"), 60_000)
                        XCTAssertEqual(body.msat("amount_msat"), fixed ? nil : 1_200_000)
                    case "pay_invoice":
                        XCTAssertEqual(kind, .nwc)
                        XCTAssertEqual(body.msat("max_fee"), 60_000)
                        XCTAssertEqual(body.msat("amount"), fixed ? nil : 1_200_000)
                    default: XCTFail("Unexpected request")
                    }
                    return ["payment_preimage": BoltFixture.preimage.base64EncodedString(), "fees_paid": 1000]
                }
                let generated = try await client.createInvoice(amount: fixed ? 1200 : nil, memo: "Coffee")
                XCTAssertEqual(generated.memo, "Coffee")
                let preview = try await client.prepare(invoice, sats: 1200)
                let receipt = try await client.pay(preview)
                XCTAssertEqual(receipt.hash, Cryptography.sha256(BoltFixture.preimage).hex)
                XCTAssertEqual(receipt.feeMsat, 1000)
                let wrong = NodeClient(kind: kind) { _, _, _ in ["preimage": Data(repeating: 1, count: 32).hex] }
                do {
                    _ = try await wrong.pay(preview)
                    XCTFail("Must validate the payment proof")
                } catch { XCTAssertEqual(error as? WalletError, .paymentUnknown) }
            }
        }
    }

    func testLNURLMetadataAndAmount() throws {
        let request = try LNURL("alice@example.org")
        XCTAssertEqual(request.endpoint.absoluteString, "https://example.org/.well-known/lnurlp/alice")
        let encoded = try Bech32.encode("lnurl", words: Bech32.words(Data(request.endpoint.absoluteString.utf8)), checksum: .original)
        XCTAssertEqual(try LNURL(encoded).endpoint, request.endpoint)
        let data: JSONObject = ["tag": "payRequest", "minSendable": 1000, "maxSendable": 2_000_000,
                                "metadata": #"[["text/plain","Coffee"]]"#, "callback": "https://example.org/cb?shop=1"]
        let details = try request.details(data, route: .direct)
        let url = try details.request(amountMsat: 1_200_000).url
        XCTAssertEqual(url?.query, "shop=1&amount=1200000")
        XCTAssertThrowsError(try details.request(amountMsat: 999))
        let invoice = try BoltFixture.invoice(metadata: details.metadata)
        XCTAssertNoThrow(try details.verify(["pr": invoice], amountMsat: 1_200_000))
        XCTAssertThrowsError(try details.verify(["pr": invoice], amountMsat: 1_200_001))
        let changed = try BoltFixture.invoice(metadata: Data("other".utf8))
        XCTAssertThrowsError(try details.verify(["pr": changed], amountMsat: 1_200_000))
    }

    func testBIP21LightningAmountCannotChangeDuringReview() async throws {
        let invoice = try BoltFixture.invoice(amount: "")
        let uri = "bitcoin:1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa?amount=0.000012&lightning=\(invoice)"
        for kind in NodeConfiguration.Kind.allCases {
            let client = NodeClient(kind: kind) { _, _, _ in
                XCTFail("No backend calls expected for local invoice validation")
                return [:]
            }
            let payment = try await client.prepare(uri, sats: nil)
            XCTAssertTrue(payment.openAmount)
            XCTAssertEqual(payment.amountMsat, 1_200_000)
            do {
                _ = try await client.prepare(uri, sats: 1_201)
                XCTFail("Changed requested amount")
            } catch { XCTAssertEqual(error as? WalletError, .invalidAmount) }
            do {
                _ = try await client.prepare(uri + "&req-pj=https://example.com/pj", sats: 1_200)
                XCTFail("Ignored required Payjoin")
            } catch { XCTAssertEqual(error as? WalletError, .invalidRequest) }
        }
    }

    func testProviderBalancesAndHistory() async throws {
        let hash = Cryptography.sha256(BoltFixture.preimage)
        let client = NodeClient(kind: .cln) { _, path, _ in
            switch path {
            case "listfunds":
                return ["channels": [["amount_msat": "110000msat", "our_amount_msat": "80000msat"],
                                     ["amount_msat": "90000msat", "our_amount_msat": "70000msat"]]]
            case "listpays":
                return ["pays": [["amount_msat": "12500msat", "amount_sent_msat": 14000, "status": "complete",
                                  "payment_hash": hash.hex, "created_at": 1_700_000_000]]]
            case "listinvoices":
                return ["invoices": [["status": "unpaid", "amount_msat": 52000, "payment_hash": hash.hex]]]
            default: throw WalletError.invalidRequest
            }
        }
        let liquidity = try await client.liquidity()
        XCTAssertEqual(liquidity.local, 150)
        XCTAssertEqual(liquidity.remote, 50)
        let history = try await client.history()
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history.first?.fee, 1)
        XCTAssertEqual(history.first?.delta, -12)
        XCTAssertEqual(history.first?.pending, false)
    }
}
