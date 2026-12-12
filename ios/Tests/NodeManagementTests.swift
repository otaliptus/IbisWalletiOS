import XCTest
@testable import IbisKit

final class NodeManagementTests: XCTestCase {
    let txid = String(repeating: "a1", count: 32)
    let destination = "bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu"
    let second = "1BoatSLRHtKNngkdXEeobR76b53LETtpyT"

    func testChannelPolicyAlwaysSelectsOneChannel() async throws {
        let channel = NodeChannel(id: txid, peer: "", name: "", point: txid + ":1", status: "Active",
                                  active: true, isPrivate: false, capacity: 10_000, local: 6000, remote: 4000)
        let lnd = NodeClient(kind: .lnd) { verb, path, body in
            XCTAssertEqual(verb, "POST")
            XCTAssertEqual(path, "/v1/chanpolicy")
            XCTAssertNil(body["global"])
            XCTAssertEqual(body.object("chan_point").string("funding_txid_str"), self.txid)
            XCTAssertEqual(body.object("chan_point").unsigned("output_index"), 1)
            XCTAssertEqual(body.unsigned("fee_rate_ppm"), 90)
            return [:]
        }
        try await lnd.applyPolicy(channel, baseMsat: 50, ppm: 90, delta: 40)
        let cln = NodeClient(kind: .cln) { _, path, body in
            XCTAssertEqual(path, "setchannel")
            XCTAssertEqual(body.string("id"), self.txid)
            return [:]
        }
        try await cln.applyPolicy(channel, baseMsat: 100, ppm: 20, delta: 40)
        for bad in ["all", "", txid + ":", txid + ":1/2", txid + ":-1", txid + ":4294967296"] {
            XCTAssertThrowsError(try FundingPoint(bad))
        }
        let invalid = NodeChannel(id: "all", peer: "", name: "", point: "all", status: "Active",
                                  active: true, isPrivate: false, capacity: 10_000, local: 6000, remote: 4000)
        for client in [cln, lnd] {
            do {
                try await client.applyPolicy(invalid, baseMsat: 0, ppm: 1, delta: 40)
                XCTFail("Unscoped policy accepted")
            } catch { XCTAssertEqual(error as? WalletError, .invalidRequest) }
        }
    }

    func testWithdrawalsUseExplicitUnitsAndUniqueOutputs() async throws {
        let plan = NodeWithdrawal(recipients: [Recipient(address: destination, amount: 2300),
                                                Recipient(address: second, amount: 3000)],
                                  rate: 1.25, label: "withdraw", unconfirmed: false)
        let cln = NodeClient(kind: .cln) { _, path, body in
            XCTAssertEqual(path, "multiwithdraw")
            XCTAssertEqual(body.rows("outputs").first?.string(self.destination), "2300sat")
            XCTAssertEqual(body.string("feerate"), "313perkw")
            XCTAssertEqual(body.unsigned("minconf"), 1)
            return ["txid": self.txid]
        }
        let lnd = NodeClient(kind: .lnd) { _, path, body in
            XCTAssertEqual(path, "/v2/wallet/send")
            XCTAssertEqual(body.rows("outputs").first?.sats("value"), 2300)
            XCTAssertEqual(body.unsigned("sat_per_kw"), 313)
            return ["txid": self.txid]
        }
        for client in [cln, lnd] {
            let hash = try await client.withdraw(plan)
            XCTAssertEqual(hash, txid)
        }
        let duplicate = NodeWithdrawal(recipients: plan.recipients + [plan.recipients[0]], rate: nil,
                                       label: "", unconfirmed: true)
        XCTAssertThrowsError(try duplicate.validate())
        let bad = ChannelFunding(peer: "not a public key", amount: 500)
        XCTAssertThrowsError(try bad.validate())
    }

    func testCLNSpentInputsAndReservedOutputs() async throws {
        let changeID = String(repeating: "12", count: 32)
        let node = NodeClient(kind: .cln) { _, path, _ in
            switch path {
            case "listfunds":
                return ["outputs": [
                    ["txid": self.txid, "output": 0, "amount_msat": "8000000msat", "status": "spent"],
                    ["txid": changeID, "output": 1, "amount_msat": "1000000msat", "status": "confirmed",
                     "reserved": true, "address": self.destination],
                ]]
            case "listtransactions":
                return ["transactions": [
                    ["hash": changeID, "blockheight": 10, "inputs": [["txid": self.txid, "index": 0]],
                     "outputs": [["amount_msat": "6500000msat", "address": self.second], ["amount_msat": "1000000msat"]]],
                ]]
            case "feerates": return ["perkw": ["min_acceptable": 250]]
            default: throw WalletError.invalidRequest
            }
        }
        let state = try await node.chain(previous: nil)
        XCTAssertEqual(state.total, 1000)
        XCTAssertEqual(state.spendable, 0)
        XCTAssertEqual(state.confirmed, 1000)
        XCTAssertEqual(state.reserved, [changeID + ":1"])
        XCTAssertEqual(state.history.first?.delta, -7000)
        XCTAssertEqual(state.history.first?.fee, 500)
        XCTAssertEqual(state.history.first?.outputs.last?.mine, true)
        XCTAssertEqual(state.minimumRate, 1)
    }

    func testNodeBackupAndWalletSelection() throws {
        var record = WalletRecord(name: "Node", source: .lightning)
        record.node = try NodeConfiguration.parse("lndconnect://node.example?macaroon=AQID")
        XCTAssertEqual(record.rails, [.lightning, .bitcoin])
        var profile = Profile()
        try profile.add(record)
        let data = try JSONEncoder().encode(profile)
        let restored = try JSONDecoder().decode(Profile.self, from: data)
        XCTAssertEqual(restored.current?.node, record.node)
        XCTAssertThrowsError(try profile.add(record))
    }
}
