import XCTest
@testable import IbisKit

final class PaymentInspectionTests: XCTestCase {
    // Official BOLT 12 offers-test.json vectors for Bitcoin, testnet and USD.
    private let minimal = "lno1zcss9mk8y3wkklfvevcrszlmu23kfrxh49px20665dqwmn4p72pksese"
    private let testnet = "lno1qgsyxjtl6luzd9t3pr62xr7eemp6awnejusgf6gw45q75vcfqqqqqqq2p32x2um5ypmx2cm5dae8x93pqthvwfzadd7jejes8q9lhc4rvjxd022zv5l44g6qah82ru5rdpnpj"
    private let mainnet = "lno1qgsxlc5vp2m0rvmjcxn2y34wv0m5lyc7sdj7zksgn35dvxgqqqqqqqq2p32x2um5ypmx2cm5dae8x93pqthvwfzadd7jejes8q9lhc4rvjxd022zv5l44g6qah82ru5rdpnpj"
    private let withAmount = "lno1pqpzwyq2p32x2um5ypmx2cm5dae8x93pqthvwfzadd7jejes8q9lhc4rvjxd022zv5l44g6qah82ru5rdpnpj"
    private let withCurrency = "lno1qcp4256ypqpzwyq2p32x2um5ypmx2cm5dae8x93pqthvwfzadd7jejes8q9lhc4rvjxd022zv5l44g6qah82ru5rdpnpj"

    func testOfferDetailsAndChains() throws {
        XCTAssertNil(try Bolt12Offer(minimal).description)
        XCTAssertFalse(try Bolt12Offer(testnet).supportsBitcoin)
        XCTAssertTrue(try Bolt12Offer(mainnet).supportsBitcoin)
        let split = String(withAmount.prefix(24)) + "+\n  " + withAmount.dropFirst(24)
        let inspection = try PaymentInspection("lightning:" + split.uppercased())
        let offer = try XCTUnwrap(inspection.offer)
        XCTAssertEqual(offer.description, "Test vectors")
        XCTAssertEqual(offer.amount, 10_000)
        XCTAssertNil(offer.currency)
        XCTAssertEqual(offer.encoded, withAmount)
        XCTAssertEqual(offer.issuerID?.count, 33)
        let fiat = try Bolt12Offer(withCurrency)
        XCTAssertEqual(fiat.currency, "USD")
        XCTAssertEqual(fiat.amount, 10_000)
    }

    func testRejectInvalidOfferStructure() throws {
        let valid = try Bech32.uncheckedPayload(minimal, prefix: "lno")
        let path: Data = Data([0]) + Data(repeating: 0, count: 8) + valid.dropFirst(2)
        let paths = Data([16, UInt8(path.count + 1)]) + path + [0]
        for invalid in [valid + valid, Data([8, 1, 0]) + valid, Data([8, 1, 42]) + valid,
                        Data([12, 1, 1]) + valid, Data([6, 3, 85, 83, 68]) + valid,
                        Data([253, 0, 22]) + valid.dropFirst(), paths, valid + [24, 0]] {
            let words = try Bech32.words(invalid)
            let encoded = try Bech32.encode("lno", words: words, checksum: .modified)
            XCTAssertThrowsError(try Bolt12Offer(String(encoded.dropLast(6))))
        }
        XCTAssertThrowsError(try Bolt12Offer(minimal + "+"))
        XCTAssertThrowsError(try Bolt12Offer("L" + minimal.dropFirst()))
    }

    func testInvoiceAndAddressDecoderAreOffline() throws {
        let decoded = try PaymentInspection(LightningTests.request)
        XCTAssertEqual(decoded.invoice?.amountMsat, 2_000_000_000)
        XCTAssertEqual(decoded.invoice?.hash.count, 32)
        XCTAssertEqual(decoded.invoice?.payee.count, 33)
        let ln = try PaymentInspection("user@example.org")
        XCTAssertEqual(ln.endpoint?.absoluteString, "https://example.org/.well-known/lnurlp/user")
        XCTAssertEqual(try PaymentRequest.parse("₿user@example.org").destination, "user@example.org")
        XCTAssertThrowsError(try PaymentInspection("lnbc1234"))
        let btc = try PaymentInspection("bitcoin:1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa?amount=0.00001")
        XCTAssertEqual(btc.type, "Legacy (P2PKH)")
        XCTAssertEqual(btc.request.amount, 1000)
        let identity = try Curve().publicKey(Data(repeating: 1, count: 32))
        let words = try Bech32.words(Data([10, 33]) + identity)
        let address = try Bech32.encode("spark", words: words, checksum: .modified)
        XCTAssertEqual(try PaymentInspection(address).identity, identity)
        XCTAssertThrowsError(try PaymentInspection(address + "z"))
        XCTAssertThrowsError(try PaymentInspection("ark1wrong"))
    }

    func testMoneyBadgerMatchesAndroidRequestVectors() throws {
        let examples = [
            "https://za.wigroup.co/bill/415267598": "https%3A%2F%2Fza.wigroup.co%2Fbill%2F415267598",
            "http://2.zap.pe?t=6&i=40895:49955:7[34|0.00": "http%3A%2F%2F2.zap.pe%3Ft%3D6%26i%3D40895%3A49955%3A7%5B34%7C0.00",
            "pay SK-123-12345678901234567890123 now": "SK-123-12345678901234567890123",
            "CRSTPC-1-22-333-4444-55555": "CRSTPC-1-22-333-4444-55555",
            "ab/abcd/abcdefghijklmnopqrst": "ab%2Fabcd%2Fabcdefghijklmnopqrst",
            " 9876543210 ": "9876543210",
        ]
        for (qr, result) in examples {
            let expected = MerchantQR.base + result
            let parsed = try PaymentInspection(qr)
            XCTAssertEqual(parsed.type, "LNURL")
            XCTAssertEqual(parsed.endpoint?.absoluteString, expected)
            XCTAssertEqual(try PaymentRequest.parse(expected), parsed.request)
            XCTAssertEqual(try PaymentRequest.parse(parsed.request.uri), parsed.request)
        }
        for invalid in ["987654321", "CRSTPC-1-22-333-4444", "https://example.com/pay",
                        "https://pos.snapscan.io/qr/" + String(repeating: "a", count: 620),
                        "bitcoin:invalid?label=snapscan", "bitcoin:invalid?message=zapper.com"] {
            XCTAssertThrowsError(try PaymentRequest.parse(invalid))
        }
    }
}
