import Foundation

/// A funding output identifies exactly one LND channel. Never submit an
/// unscoped update, which can change the fee policy on every channel.
struct FundingPoint: Equatable {
    let txid: String
    let index: UInt32

    init(_ point: String) throws {
        let parts = point.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, Data(hex: String(parts[0]))?.count == 32,
              let index = UInt32(parts[1]), String(index) == parts[1] else { throw WalletError.invalidRequest }
        self.txid = parts[0].lowercased()
        self.index = index
    }

    var channel: JSONObject { ["funding_txid_str": txid, "output_index": index] }
    var outpoint: JSONObject { ["txid_str": txid, "output_index": index] }
}

extension NodeChannel {
    func clnID() throws -> String {
        let parts = id.split(separator: "x", omittingEmptySubsequences: false)
        let shortID = parts.count == 3 && parts.allSatisfy { UInt32($0) != nil }
        guard !pending, shortID || Data(hex: id)?.count == 32 else { throw WalletError.invalidRequest }
        return id
    }
}

extension NodeClient {
    func closeChannel(_ channel: NodeChannel, force: Bool, rate: Double?, destination: String?) async throws {
        guard !channel.pending else { throw WalletError.unavailable }
        try Self.validateOptions(rate: rate, address: destination)
        switch kind {
        case .lnd:
            let point = try FundingPoint(channel.point)
            var path = "/v1/channels/\(point.txid)/\(point.index)?force=\(force)&no_wait=true"
            if let rate, !force { path += "&sat_per_vbyte=\(max(1, Int(rate.rounded())))" }
            if let destination, !force { path += "&delivery_address=" + destination }
            _ = try await call(path, verb: "DELETE")
        case .cln:
            var body: JSONObject = ["id": try channel.clnID(), "unilateraltimeout": force ? 1 : 0]
            if !force {
                body["destination"] = destination
                if let rate {
                    let value = "\(Int(ceil(rate * 250)))perkw"
                    body["feerange"] = [value, value]
                }
            }
            _ = try await call("close", body)
        case .nwc: throw WalletError.unavailable
        }
    }

    func applyPolicy(_ channel: NodeChannel, baseMsat: UInt64, ppm: UInt32, delta: UInt32) async throws {
        guard !channel.pending, baseMsat <= UInt32.max, (1...1000).contains(delta) else {
            throw WalletError.invalidAmount
        }
        switch kind {
        case .lnd:
            let point = try FundingPoint(channel.point)
            let result = try await call("/v1/chanpolicy", [
                "chan_point": point.channel, "base_fee_msat": String(baseMsat),
                "fee_rate_ppm": ppm, "time_lock_delta": delta,
            ])
            guard result.rows("failed_updates").isEmpty else { throw WalletError.nodeRejected }
        case .cln:
            _ = try await call("setchannel", ["id": channel.clnID(), "feebase": baseMsat, "feeppm": ppm])
        case .nwc: throw WalletError.unavailable
        }
    }
}
