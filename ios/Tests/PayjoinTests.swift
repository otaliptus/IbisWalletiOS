import BitcoinDevKit
import XCTest
@testable import IbisKit

final class PayjoinTests: XCTestCase {
    let directory = "https://directory.example"
    let relay = "https://relay.example"
    let address = "bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu"

    /// A synthetic K256 public key configuration for a local protocol test.
    static func keys() throws -> Data {
        let publicKey = try Curve().publicKey(Data(repeating: 3, count: 32), compressed: false)
        return Data([1, 0, 22]) + publicKey + Data([0, 4, 0, 1, 0, 3])
    }

    func testOfferAndReplayedPoll() throws {
        let offer = try PayjoinProtocol.offer(address: address, amount: 30_000, directory: directory, keys: Self.keys())
        XCTAssertEqual(offer.phase, .awaitingOriginal)
        let request = try PaymentRequest.parse(XCTUnwrap(offer.uri))
        let invitation = try PayjoinProtocol.inspect(request)
        XCTAssertEqual(invitation.address, address)
        XCTAssertEqual(invitation.amount, 30_000)
        XCTAssertEqual(try invitation.expiry().timeIntervalSinceNow, 1800, accuracy: 10)
        let a = try PayjoinExchange(sender: false, events: offer.events, relay: relay)
        let b = try PayjoinExchange(sender: false, events: offer.events, relay: relay)
        XCTAssertEqual(a.packet.url.host, "relay.example")
        XCTAssertNotEqual(a.packet.body, b.packet.body)
        XCTAssertThrowsError(try a.finish(Data(repeating: 0, count: 8192)))
        XCTAssertThrowsError(try a.finish(Data(repeating: 0, count: 8192)))
        XCTAssertThrowsError(try PayjoinProtocol.offer(address: address, amount: 50, directory: directory, keys: Data()))
    }

    func testEncryptedProfileRetainsSessionButPortableBackupExcludesIt() throws {
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        var record = WalletRecord(name: "Bookstore", source: try .fromWords(phrase, type: .segwit))
        let offer = try PayjoinProtocol.offer(address: address, amount: 2_500, directory: directory, keys: Self.keys())
        let request = try PaymentRequest.parse(XCTUnwrap(offer.uri))
        let session = try PayjoinSession(request: request, relay: PayjoinEndpoint(relay), tor: true, update: offer)
        record.payjoins = [session]
        var profile = Profile()
        let custom = PayjoinServers(directories: [directory], relays: [relay])
        profile.preferences.payjoinServers = custom
        profile.preferences.payjoin = true
        try profile.add(record)
        let stored = try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(profile))
        XCTAssertEqual(stored.current?.payjoins?.first?.events, offer.events)
        XCTAssertEqual(stored.current?.payjoins?.first?.tor, true)
        let portable = try WalletBackup.encode(profile, password: nil)
        XCTAssertNil(portable.range(of: Data(offer.events.utf8)))
        let restored = try WalletBackup.decode(portable, password: "")
        XCTAssertNil(restored.wallets.first?.payjoins)
        XCTAssertEqual(restored.servers?.payjoinServers, custom)
        XCTAssertTrue(restored.preferences?.payjoin == true)
        let withoutServers = try WalletBackup.encode(profile, password: nil, includeServers: false)
        XCTAssertNil(withoutServers.range(of: Data("relay.example".utf8)))
    }

    func testOfflineInvitationExpiresWithoutNetworkWorker() throws {
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        var record = WalletRecord(name: "Bookstore", source: try .fromWords(phrase, type: .segwit))
        let offer = try PayjoinProtocol.offer(address: address, amount: 2_500, directory: directory, keys: Self.keys())
        let request = try PaymentRequest.parse(XCTUnwrap(offer.uri))
        let session = try PayjoinSession(request: request, relay: PayjoinEndpoint(relay), tor: true, update: offer)
        record.payjoins = [session]
        let alternative = try WalletSource.fromWords(phrase, type: .taproot)
        XCTAssertThrowsError(try record.changeAccount(to: alternative)) { error in
            XCTAssertEqual(error as? WalletError, .payjoinPending)
        }
        XCTAssertEqual(record.nextPayjoinDeadline, session.expires)
        XCTAssertEqual(record.expirePayjoins(at: session.expires.addingTimeInterval(-1)), [])
        XCTAssertEqual(record.expirePayjoins(at: session.expires), [session.id])
        XCTAssertNil(record.nextPayjoinDeadline)
        XCTAssertEqual(record.payjoins?.first?.phase, .expired)
        XCTAssertEqual(record.payjoins?.first?.events, "")
        XCTAssertEqual(record.expirePayjoins(at: session.expires), [])
        XCTAssertNoThrow(try record.changeAccount(to: alternative))
    }

    func testEndpointsAndTransportBinding() throws {
        try PayjoinServers().validate()
        for bad in ["http://example.com", "https://example.com:0", "https://example.com:65536",
                    "https://user@example.com", "https://example.com/?q=test", "https://example.com/#fragment"] {
            XCTAssertThrowsError(try PayjoinEndpoint(bad))
        }
        let privateRelay = try PayjoinEndpoint("http://abcd.onion")
        XCTAssertThrowsError(try privateRelay.tunnel())
        let candidate = try PayjoinEndpoint(relay)
        XCTAssertFalse(try candidate.tunnel().allowFailover)
        XCTAssertThrowsError(try candidate.verifyRelayTarget(XCTUnwrap(URL(string: "https://different.example"))))
        XCTAssertThrowsError(try candidate.verifyRelayTarget(XCTUnwrap(URL(string: "https://relay.example:444/"))))
        var servers = PayjoinServers()
        servers.directories = [directory]
        servers.relays = ["https://DIRECTORY.example:8443/path"]
        XCTAssertThrowsError(try servers.validate())
        servers.relays.append(relay)
        XCTAssertEqual(try servers.compatible(with: "directory.example"), [candidate])
    }

    func testRequiredPayjoinIsIndependentFromOutputSubstitution() throws {
        let uri = "bitcoin:\(address)?amount=0.001&req-pj=https://example.com/box#RK1test+OH1test+EX1test"
        let required = try PaymentRequest.parse(uri)
        XCTAssertTrue(required.payjoinRequired)
        XCTAssertFalse(required.disableOutputSubstitution)
        XCTAssertTrue(required.payjoin?.contains("+OH1") == true)
        XCTAssertEqual(try PaymentRequest.parse(required.uri), required)
        let optional = try PaymentRequest.parse("bitcoin:\(address)?pjos=0&pj=https://example.com/box")
        XCTAssertTrue(optional.disableOutputSubstitution)
        XCTAssertFalse(optional.payjoinRequired)
        XCTAssertThrowsError(try PayjoinProtocol.inspect(optional))
        for query in ["pj=&req-pj=x", "pj=a&req-pj=b", "req-pj", "pjos=0", "pj=x&pjos=3", "pj=%23a#b"] {
            XCTAssertThrowsError(try PaymentRequest.parse("bitcoin:\(address)?\(query)"))
        }
    }
}
