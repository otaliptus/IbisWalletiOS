import XCTest
@testable import IbisKit

final class LightningTests: XCTestCase {
    // Lightning BOLTs, 11-payment-encoding, 20 mBTC with a P2SH fallback.
    static let request = "lnbc20m1pvjluezsp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygshp58yjmdan79s6qqdhdzgynm4zwqd5d7xmw5fk98klysy043l2ahrqspp5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypqfppj3a24vwu6r8ejrss3axul8rxldph2q7z99qrsgqz6qsgww34xlatfj6e3sngrwfy3ytkt29d2qttr8qz2mnedfqysuqypgqex4haa2h8fx3wnypranf3pdwyluftwe680jjcfp438u82xqphf75ym"

    func testNIP44PublishedVector() throws {
        // NIP-44 v2, encryption example, public test secrets 1 and 2.
        let one = Data(repeating: 0, count: 31) + [1]
        let two = Data(repeating: 0, count: 31) + [2]
        let curve = try Curve()
        let sender = try NIP44(secret: one, peer: Data(curve.publicKey(two).dropFirst()))
        let receiver = try NIP44(secret: two, peer: Data(curve.publicKey(one).dropFirst()))
        let example = "AgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABee0G5VSK0/9YypIObAtDKfYEAjD35uVkHyB0F4DwrcNaCXlCWZKaArsGrY6M9wnuTMxWfp1RTN9Xga8no+kF5Vsb"
        XCTAssertEqual(try sender.encrypt(Data("a".utf8), nonce: one), example)
        XCTAssertEqual(try receiver.decrypt(example), Data("a".utf8))
        var invalid = try XCTUnwrap(Data(base64Encoded: example))
        invalid[40] ^= 1
        XCTAssertThrowsError(try receiver.decrypt(invalid.base64EncodedString()))
        for size in [2, 31, 32, 33, 257, 65_535, 65_536, 100_000] {
            let input = Data(repeating: 97, count: size)
            XCTAssertEqual(try receiver.decrypt(sender.encrypt(input)), input)
        }
    }

    func testConnectionQRFormats() throws {
        let cln = "clnrest+https://node.example.onion:2107?rune=a%2Bb%3D%3D&amp;certs=ZZZ"
        for wrapped in [cln, Data(cln.utf8).base64EncodedString(), cln.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!] {
            let config = try NodeConfiguration.parse(wrapped)
            XCTAssertTrue(config.useTor)
            XCTAssertEqual(config.port, 2107)
            XCTAssertEqual(config.rune, "a+b==")
            XCTAssertEqual(config.tlsCertPem, "ZZZ")
            XCTAssertThrowsError(try config.pinnedCertificate())
        }
        let lnd = try NodeConfiguration.parse("lndconnect://node.example?macaroon=AQID")
        XCTAssertEqual(lnd.macaroonHex, "010203")
        XCTAssertEqual(try lnd.baseURL().absoluteString, "https://node.example:8080")
        let json = #"{"host":"node.example","port":3010,"rune":"abc","protocol":"https"}"#
        XCTAssertEqual(try NodeConfiguration.parse(json).type, .cln)
        XCTAssertThrowsError(try NodeConfiguration.parse("lndconnect://node.example?macaroon=ff&macaroon=ee"))
        XCTAssertThrowsError(try NodeConfiguration.parse("clnrest://user@node.example:3010?rune=abc"))
        let plain = try NodeConfiguration.parse("clnrest+http://node.example?rune=abc")
        XCTAssertThrowsError(try Route.direct.validate(plain.baseURL()))
    }

    func testNostrEnvelopeRequiresAuthenticResponseToThisRequest() throws {
        let one = Data(repeating: 0, count: 31) + [1]
        let two = Data(repeating: 0, count: 31) + [2]
        let peer = try Data(Curve().publicKey(two).dropFirst())
        let raw = "nostr+walletconnect://\(peer.hex)?secret=\(one.hex)&relay=wss%3A%2F%2Frelay.example"
        let config = try NodeConfiguration.parse(raw)
        XCTAssertEqual(config.type, .nwc)
        XCTAssertEqual(try NWCConnection(config.nwcUri).relays.first?.host, "relay.example")
        XCTAssertThrowsError(try NWCConnection(raw + "&secret=" + two.hex))
        let request = try NostrEvent.sign(kind: 23194, tags: [["p", peer.hex]], content: "abc/def", secret: one)
        let tags = [["e", request.id], ["p", request.pubkey]]
        let answer = try NostrEvent.sign(kind: 23195, tags: tags, content: "response", secret: two)
        XCTAssertTrue(answer.isValidResponse(to: request, from: peer))
        let other = try NostrEvent.sign(kind: 23194, tags: request.tags, content: "other", secret: one)
        XCTAssertFalse(answer.isValidResponse(to: other, from: peer))
        let changed = NostrEvent(id: answer.id, pubkey: answer.pubkey, createdAt: answer.createdAt,
                                  kind: answer.kind, tags: tags, content: "other", sig: answer.sig)
        XCTAssertFalse(changed.isValidResponse(to: request, from: peer))
    }

    func testInvoiceAndExpiry() throws {
        let invoice = try Bolt11(Self.request)
        XCTAssertEqual(invoice, try Bolt11(Self.request.uppercased()))
        XCTAssertEqual(invoice.amountMsat, 2_000_000_000)
        XCTAssertEqual(invoice.created.timeIntervalSince1970, 1496314658)
        XCTAssertEqual(invoice.expires.timeIntervalSince(invoice.created), 3600)
        XCTAssertEqual(invoice.hash.hex, "0001020304050607080900010203040506070809000102030405060708090102")
        XCTAssertEqual(invoice.payee.hex, "03e7156ae33b0a208d0744199163177e909e80176e55d97a2f221ede0f934dd9ad")
        XCTAssertEqual(try invoice.amountToPay(nil, now: invoice.created), 2_000_000_000)
        XCTAssertThrowsError(try invoice.amountToPay(1, now: invoice.created))
        XCTAssertThrowsError(try invoice.amountToPay(nil, now: invoice.expires))
        XCTAssertThrowsError(try Bolt11(Self.request.dropLast() + "q"))
        XCTAssertThrowsError(try Bolt11("L" + Self.request.dropFirst()))
        XCTAssertFalse(invoice.verify(preimage: Data(repeating: 0, count: 32)))
    }

    func testMillisatoshiUnits() throws {
        XCTAssertNil(try Bolt11.amount(""))
        XCTAssertEqual(try Bolt11.amount("1"), 100_000_000_000)
        XCTAssertEqual(try Bolt11.amount("5u"), 500_000)
        XCTAssertEqual(try Bolt11.amount("82n"), 8200)
        XCTAssertEqual(try Bolt11.amount("10p"), 1)
        XCTAssertEqual(try Bolt11.amount("21000000000000000000p"), 2_100_000_000_000_000_000)
        for value in ["0", "p", "m", "1a", "1p", "11p", "-2", "21000001", "18446744073709551615m"] {
            XCTAssertThrowsError(try Bolt11.amount(value))
        }
    }

    func testBech32RoundTripAndPadding() throws {
        for size in 0...45 {
            let input = Data((0..<size).map(UInt8.init))
            let words = try Bech32.words(input)
            let value = try Bech32.encode("sp", words: words, checksum: .modified)
            XCTAssertThrowsError(try Bech32.decode(value, checksum: .original))
            let decoded = try Bech32.decode(value.uppercased(), checksum: .modified)
            XCTAssertEqual(try Bech32.bytes(decoded.words), input)
        }
        XCTAssertThrowsError(try Bech32.bytes([1]))
    }
}
