import BitcoinDevKit
import Foundation

struct NodeChannel: Identifiable {
    let id: String
    let peer: String
    let name: String
    let point: String
    let status: String
    let active: Bool
    let isPrivate: Bool
    let capacity: UInt64
    let local: UInt64
    let remote: UInt64
    var pending = false
}

struct NodePeer: Identifiable {
    let id: String
    let address: String
    let connected: Bool
    let channels: Int
    let sent: UInt64?
    let received: UInt64?
}

struct ChannelFunding {
    var peer: String
    var host = ""
    var amount: UInt64
    var push: UInt64 = 0
    var privateChannel = false
    var rate: Double?
    var closeTo: String?

    func validate() throws {
        try NodeClient.validatePeer(peer, host: host)
        guard amount > 0, amount <= AmountUnit.maxMoney, push < amount else { throw WalletError.invalidAmount }
        try NodeClient.validateOptions(rate: rate, address: closeTo)
    }
}

extension NodeClient {
    func peers() async throws -> [NodePeer] {
        guard kind != .nwc else { throw WalletError.unavailable }
        let result = try await call(kind == .lnd ? "/v1/peers" : "listpeers")
        return result.rows("peers").compactMap { peer in
            let id = peer.string("pub_key", peer.string("id"))
            guard !id.isEmpty else { return nil }
            let addresses = peer["netaddr"] as? [String]
            let count = peer.unsigned("num_channels") ?? UInt64(peer.rows("channels").count)
            return NodePeer(id: id, address: peer.string("address", addresses?.first ?? ""),
                            connected: peer.flag("connected", true), channels: Int(clamping: count),
                            sent: peer.sats("sat_sent"), received: peer.sats("sat_recv"))
        }
    }

    func channels() async throws -> [NodeChannel] {
        guard kind != .nwc else { throw WalletError.unavailable }
        guard kind == .lnd else {
            let response = try await call("listpeerchannels")
            return response.rows("channels").compactMap { row in
                let state = row.string("state")
                let peer = row.string("peer_id")
                let local = (row.msat("to_us_msat") ?? row.msat("our_amount_msat") ?? 0) / 1000
                let capacity = (row.msat("total_msat") ?? row.msat("amount_msat") ?? 0) / 1000
                let point = row.string("funding_txid") + ":" + String(row.unsigned("funding_outnum") ?? 0)
                guard let id = row.string("channel_id").nonempty ?? row.string("short_channel_id").nonempty else {
                    return nil
                }
                return NodeChannel(id: id, peer: peer, name: row.string("peer_alias"), point: point,
                                   status: state, active: state == "CHANNELD_NORMAL" && row.flag("peer_connected", true),
                                   isPrivate: row.flag("private"), capacity: capacity, local: local,
                                   remote: capacity > local ? capacity - local : 0, pending: state.contains("AWAITING"))
            }
        }
        let open = try await call("/v1/channels")
        let pending = try? await call("/v1/channels/pending")
        func decode(_ row: JSONObject, status: String? = nil) -> NodeChannel? {
            guard let point = row.string("channel_point").nonempty else { return nil }
            return NodeChannel(id: point, peer: row.string("remote_pubkey", row.string("remote_node_pub")),
                               name: row.string("peer_alias"), point: point,
                               status: status ?? (row.flag("active") ? "Active" : "Inactive"),
                               active: row.flag("active"), isPrivate: row.flag("private"),
                               capacity: row.sats("capacity") ?? 0, local: row.sats("local_balance") ?? 0,
                               remote: row.sats("remote_balance") ?? 0, pending: status != nil)
        }
        var result = open.rows("channels").compactMap { decode($0) }
        let groups = [("pending_open_channels", "Opening"), ("pending_closing_channels", "Closing"),
                      ("pending_force_closing_channels", "Force closing"), ("waiting_close_channels", "Waiting close")]
        for (key, status) in groups {
            for item in pending?.rows(key) ?? [] {
                if let channel = decode(item.object("channel"), status: status),
                   !result.contains(where: { $0.id == channel.id }) { result.append(channel) }
            }
        }
        return result
    }

    static func validatePeer(_ key: String, host: String) throws {
        guard let bytes = Data(hex: key), bytes.count == 33, host.utf8.count <= 300,
              host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-.[]:".contains($0)) })
        else { throw WalletError.invalidAddress }
        _ = try Curve().point(bytes)
    }

    static func validateOptions(rate: Double?, address: String?) throws {
        if let rate, !(0.1...10_000).contains(rate) { throw WalletError.invalidAmount }
        if let address, (try? Address(address: address, network: .bitcoin)) == nil { throw WalletError.invalidAddress }
    }

    func connectPeer(_ key: String, host: String) async throws {
        try Self.validatePeer(key, host: host)
        switch kind {
        case .lnd:
            guard !host.isEmpty else { throw WalletError.invalidAddress }
            _ = try await call("/v1/peers", ["addr": ["pubkey": key, "host": host], "perm": false, "timeout": "15"])
        case .cln:
            _ = try await call("connect", ["id": host.isEmpty ? key : key + "@" + host])
        case .nwc: throw WalletError.unavailable
        }
    }

    func disconnectPeer(_ key: String, force: Bool) async throws {
        try Self.validatePeer(key, host: "")
        switch kind {
        case .lnd: _ = try await call("/v1/peers/" + key, verb: "DELETE")
        case .cln: _ = try await call("disconnect", ["id": key, "force": force])
        case .nwc: throw WalletError.unavailable
        }
    }

    func openChannel(_ funding: ChannelFunding) async throws {
        try funding.validate()
        if !funding.host.isEmpty {
            let connected = try? await peers().contains { $0.id == funding.peer && $0.connected }
            if connected != true { try await connectPeer(funding.peer, host: funding.host) }
        }
        switch kind {
        case .lnd:
            var body: JSONObject = ["node_pubkey_string": funding.peer, "local_funding_amount": String(funding.amount),
                                    "push_sat": String(funding.push), "private": funding.privateChannel,
                                    "spend_unconfirmed": false, "min_confs": 1]
            body["close_address"] = funding.closeTo
            if let rate = funding.rate { body["sat_per_vbyte"] = String(max(1, Int(rate.rounded()))) }
            _ = try await call("/v1/channels", body)
        case .cln:
            var body: JSONObject = ["id": funding.peer, "amount": funding.amount, "push_msat": funding.push * 1000,
                                    "announce": !funding.privateChannel, "minconf": 1]
            body["close_to"] = funding.closeTo
            if let rate = funding.rate { body["feerate"] = "\(Int(ceil(rate * 250)))perkw" }
            _ = try await call("fundchannel", body)
        case .nwc: throw WalletError.unavailable
        }
    }
}
