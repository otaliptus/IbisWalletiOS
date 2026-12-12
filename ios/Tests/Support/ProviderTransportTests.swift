import XCTest
@testable import IbisKit

final class ProviderTransportTests: XCTestCase {
    func testNodeInvoicesAndStreamingPaymentOverHTTP() async throws {
        for kind in [NodeConfiguration.Kind.cln, .lnd] {
            let invoice = try BoltFixture.invoice()
            let nodeID = try Curve().publicKey(Data(repeating: 3, count: 32)).hex
            let server = try LocalService(.http { request in
                let lnd = kind == .lnd
                XCTAssertEqual(request.headers["rune"], lnd ? nil : "fixture")
                XCTAssertEqual(request.headers["grpc-metadata-macaroon"], lnd ? "1234" : nil)
                XCTAssertEqual(request.headers["accept"], "application/json")
                switch request.path {
                case "/v1/getinfo":
                    XCTAssertEqual(request.method, lnd ? "GET" : "POST")
                    return try .json(["id": nodeID, "alias": "Ibis test", "network": "bitcoin", "blockheight": 1234])
                case "/v1/listfunds":
                    return try .json(["channels": [["our_amount_msat": "45000msat", "amount_msat": 60000]]])
                case "/v1/balance/channels":
                    return try .json(["local_balance": ["sat": "45"], "remote_balance": ["sat": "15"]])
                case "/v1/invoice", "/v1/invoices":
                    XCTAssertEqual(request.method, "POST")
                    let body = try JSON.parse(request.body)
                    XCTAssertEqual(body.string(lnd ? "memo" : "description"), "Coffee")
                    XCTAssertEqual(lnd ? body.sats("value") : body.msat("amount_msat"), lnd ? 1200 : 1_200_000)
                    return try .json([lnd ? "payment_request" : "bolt11": invoice])
                case "/v1/pay", "/v1/channels/transactions":
                    XCTAssertEqual(request.method, "POST")
                    let body = try JSON.parse(request.body)
                    XCTAssertEqual(body.string(lnd ? "payment_request" : "bolt11"), invoice)
                    let proof: JSONObject = ["payment_preimage": BoltFixture.preimage.base64EncodedString(), "fees_paid": 1000]
                    if !lnd { return try .json(proof) }
                    let progress = try JSON.encode(["result": ["status": "IN_FLIGHT"]])
                    let result = try JSON.encode(["result": proof])
                    return .init(data: progress + Data([10]) + result + Data([10]))
                default: throw WalletError.invalidRequest
                }
            })
            defer { server.close() }
            let port = try await server.start(on: self)
            let config = NodeConfiguration(type: kind, host: "127.0.0.1", port: port, useTls: false,
                                           macaroonHex: "1234", rune: "fixture")
            let client = try NodeClient(configuration: config, route: .direct)
            let info = try await client.info()
            XCTAssertEqual(info.height, 1234)
            XCTAssertEqual(info.id, nodeID)
            let balance = try await client.liquidity()
            XCTAssertEqual(balance.local, 45)
            XCTAssertEqual(balance.remote, 15)
            let request = try await client.createInvoice(amount: 1200, memo: "Coffee")
            XCTAssertEqual(request.amountMsat, 1_200_000)
            let preview = try await client.prepare(invoice, sats: nil)
            let receipt = try await client.pay(preview)
            XCTAssertEqual(receipt.hash, Cryptography.sha256(BoltFixture.preimage).hex)
            XCTAssertEqual(receipt.feeMsat, 1000)
        }
    }

    func testLNDRouterFallbackOnlyForMissingMethods() async throws {
        for status in ["404 Not Found", "501 Not Implemented", "503 Service Unavailable", "504 Gateway Timeout"] {
            let invoice = try BoltFixture.invoice()
            let fallback = status.hasPrefix("404") || status.hasPrefix("501")
            let classic = expectation(description: "One classic request")
            let router = expectation(description: "One router request after a missing method")
            router.isInverted = !fallback
            let server = try LocalService(.http { request in
                let body = try JSON.parse(request.body)
                XCTAssertEqual(body.string("payment_request"), invoice)
                XCTAssertEqual(request.method, "POST")
                switch request.path {
                case "/v1/channels/transactions":
                    classic.fulfill()
                    XCTAssertEqual(body.object("fee_limit").msat("fixed_msat"), 60_000)
                    return .init(status: status)
                case "/v2/router/send":
                    router.fulfill()
                    XCTAssertEqual(body.sats("fee_limit_sat"), 60)
                    XCTAssertEqual(body.unsigned("timeout_seconds"), 60)
                    XCTAssertTrue(body.flag("no_inflight_updates"))
                    XCTAssertNil(body["fee_limit"])
                    XCTAssertNil(body["amt"])
                    XCTAssertNil(body["amt_msat"])
                    let proof: JSONObject = ["payment_preimage": BoltFixture.preimage.hex, "status": "SUCCEEDED",
                                              "failure_reason": "FAILURE_REASON_NONE", "fee_msat": "137"]
                    let pending = try JSON.encode(["result": ["status": "IN_FLIGHT"]])
                    let result = try JSON.encode(["result": proof])
                    return .init(data: pending + Data([10]) + result + Data([10]))
                default: throw WalletError.invalidRequest
                }
            })
            defer { server.close() }
            let port = try await server.start(on: self)
            let config = NodeConfiguration(type: .lnd, host: "127.0.0.1", port: port,
                                           useTls: false, macaroonHex: "1234")
            let client = try NodeClient(configuration: config, route: .direct)
            let review = try await client.review(invoice, sats: nil)
            do {
                let proof = try await client.pay(review)
                XCTAssertTrue(fallback)
                XCTAssertEqual(proof.feeMsat, 137)
            } catch {
                XCTAssertFalse(fallback)
                XCTAssertEqual(error as? WalletError, .paymentUnknown)
            }
            await fulfillment(of: [classic, router], timeout: fallback ? 2 : 0.1)
        }
    }

    func testHTTPRejectsRedirectAndOversizedData() async throws {
        let server = try LocalService(.http { request in
            switch request.path {
            case "/redirect": return .init(status: "302 Found", headers: ["Location": "/unexpected"])
            case "/oversized": return .init(data: Data(repeating: 7, count: 512))
            default: throw WalletError.invalidRequest
            }
        })
        defer { server.close() }
        let port = try await server.start(on: self)
        for path in ["redirect", "oversized"] {
            let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/\(path)"))
            do {
                _ = try await WalletHTTP(route: .direct).data(URLRequest(url: url), limit: 128)
                XCTFail("Accepted unwanted reply")
            } catch { XCTAssertEqual(error as? WalletError, .network) }
        }
    }

    func testSideSwapWebSocketWithInterleavedUpdates() async throws {
        let server = try LocalService(.webSocket { bytes in
            let request = try JSON.parse(bytes)
            let id = try XCTUnwrap(request.unsigned("id"))
            switch request.string("method") {
            case "server_status":
                let info: JSONObject = [
                    "min_peg_in_amount": 1286, "min_peg_out_amount": 100_000,
                    "server_fee_percent_peg_in": 0.1, "server_fee_percent_peg_out": 0.1,
                    "elements_fee_rate": 0.000001, "bitcoin_fee_rates": [["value": 2.5]]
                ]
                return [try JSON.encode(["id": id, "result": info])]
            case "subscribe_value":
                let key = request.object("params").string("value")
                let payload = key == "PegInWalletBalance" ? ["available": 40_000] : ["min_amount": 2_500]
                let update: JSONObject = ["method": "subscribed_value", "params": ["value": [key: payload]]]
                // Updates can arrive before the acknowledgment of the subscription.
                return [try JSON.encode(update), try JSON.encode(["id": id, "result": JSONObject()])]
            default: throw WalletError.invalidRequest
            }
        })
        defer { server.close() }
        let port = try await server.start(on: self)
        let endpoint = try XCTUnwrap(URL(string: "ws://127.0.0.1:\(port)"))
        let client = try SideSwapClient(route: .direct, mode: .direct) { url, route in
            XCTAssertEqual(url.scheme, "wss")
            XCTAssertEqual(url.host, "api.sideswap.io")
            return try WalletSocket(endpoint, route)
        }
        let quote = try await client.terms(.pegIn)
        XCTAssertEqual(quote.minimum, 2500)
        XCTAssertEqual(try quote.quote(amount: 50_500).withinHotBalance, false)
    }

    func testNostrWebSocketSubscriptionAndEncryptedResponse() async throws {
        let peerKey = Data(repeating: 5, count: 32)
        let peer = try Curve().publicKey(peerKey).dropFirst().hex
        let caller = Data(repeating: 3, count: 32)
        let configuration = try NWCConnection("nostr+walletconnect://\(peer)?relay=wss://example.test&secret=\(caller.hex)")
        var subscription: String?
        var filter = JSONObject()
        let server = try LocalService(.webSocket { bytes in
            let array = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [Any])
            switch array.first as? String {
            case "REQ":
                subscription = try XCTUnwrap(array[1] as? String)
                filter = try XCTUnwrap(array[2] as? JSONObject)
                return [try JSON.encode(["EOSE", try XCTUnwrap(subscription)])]
            case "EVENT":
                let id = try XCTUnwrap(subscription)
                let request = try JSONDecoder().decode(NostrEvent.self, from: JSON.encode(array[1]))
                XCTAssertEqual(request.kind, 23194)
                XCTAssertEqual(filter["#e"] as? [String], [request.id])
                XCTAssertEqual(filter["#p"] as? [String], [request.pubkey])
                XCTAssertEqual(filter["authors"] as? [String], [peer])
                let cipher = try NIP44(secret: peerKey, peer: XCTUnwrap(Data(hex: request.pubkey)))
                let input = try JSON.parse(cipher.decrypt(request.content))
                XCTAssertEqual(input.string("method"), "get_balance")
                let result = try cipher.encrypt(JSON.encode(["result_type": "get_balance", "result": ["balance": 500_000]]))
                let response = try NostrEvent.sign(kind: 23195, tags: [["p", request.pubkey], ["e", request.id]],
                                                   content: result, secret: peerKey)
                let event = try JSON.parse(JSONEncoder().encode(response))
                return [try JSON.encode(["EVENT", id, event] as [Any])]
            default: throw WalletError.invalidRequest
            }
        })
        defer { server.close() }
        let port = try await server.start(on: self)
        let endpoint = try XCTUnwrap(URL(string: "ws://127.0.0.1:\(port)"))
        let client = try NostrWalletConnect(connection: configuration, route: .direct) { url, route in
            XCTAssertEqual(url.scheme, "wss")
            XCTAssertEqual(url.host, "example.test")
            return try WalletSocket(endpoint, route)
        }
        let reply = try await client.call("get_balance", params: [:])
        XCTAssertEqual(reply.msat("balance"), 500_000)
    }
}
