import Foundation

struct NodeLiquidity {
    let local: UInt64
    let remote: UInt64?
}

extension NodeClient {
    func liquidity() async throws -> NodeLiquidity {
        switch kind {
        case .lnd:
            let response = try await call("/v1/balance/channels")
            guard let local = response.object("local_balance").sats("sat") ?? response.sats("balance") else {
                throw WalletError.invalidRequest
            }
            return NodeLiquidity(local: local, remote: response.object("remote_balance").sats("sat") ?? response.sats("remote_balance"))
        case .cln:
            let funds = try await call("listfunds")
            var local: UInt64 = 0
            var remote: UInt64 = 0
            for channel in funds.rows("channels") where ["", "CHANNELD_NORMAL"].contains(channel.string("state")) {
                guard let ours = channel.msat("our_amount_msat"), let total = channel.msat("amount_msat"),
                      total >= ours, total / 1000 <= AmountUnit.maxMoney - local - remote else {
                    throw WalletError.invalidRequest
                }
                local += ours / 1000
                remote += (total - ours) / 1000
            }
            return NodeLiquidity(local: local, remote: remote)
        case .nwc:
            guard let balance = try await call("get_balance").msat("balance") else { throw WalletError.invalidRequest }
            return NodeLiquidity(local: balance / 1000, remote: nil)
        }
    }

    func history(limit: Int = 100) async throws -> [Activity] {
        let count = min(max(1, limit), 1000)
        var entries = [Activity]()
        switch kind {
        case .nwc:
            let result = try await call("list_transactions", ["limit": count])
            entries = result.rows("transactions").compactMap {
                Self.payment($0, incoming: $0.string("type") == "incoming", kind: .nwc)
            }
        case .cln, .lnd:
            let payments = kind == .cln ? "listpays" : "/v1/payments?include_incomplete=true&max_payments=\(count)&reversed=true"
            let invoices = kind == .cln ? "listinvoices" : "/v1/invoices?num_max_invoices=\(count)&reversed=true"
            async let sent = try? call(payments)
            async let received = try? call(invoices)
            let (outgoing, incoming) = await (sent, received)
            guard outgoing != nil || incoming != nil else { throw WalletError.network }
            entries = (outgoing?.rows(kind == .lnd ? "payments" : "pays") ?? []).compactMap {
                Self.payment($0, incoming: false, kind: kind)
            }
            entries += (incoming?.rows("invoices") ?? []).compactMap { Self.payment($0, incoming: true, kind: kind) }
        }
        let sorted = entries.sorted { ($0.timestamp ?? .distantPast) > ($1.timestamp ?? .distantPast) }
        var seen = Set<String>()
        return Array(sorted.filter { seen.insert($0.id).inserted }.prefix(count))
    }

    private static func payment(_ raw: JSONObject, incoming: Bool, kind: NodeConfiguration.Kind) -> Activity? {
        let invoice = raw.string("invoice", raw.string("payment_request", raw.string("bolt11", raw.string("bolt12"))))
        let hash = raw.bytes("payment_hash") ?? raw.bytes("r_hash")
        guard let id = hash?.hex ?? invoice.nonempty.map({ Cryptography.sha256(Data($0.utf8)).hex }) else { return nil }
        let state = raw.string("status", raw.string("state")).lowercased()
        let paid = raw.flag("settled") || ["paid", "succeeded", "complete", "settled"].contains(state)
        if incoming && !paid && kind != .nwc { return nil }
        let amount: UInt64
        let date: Date?
        let fee: UInt64
        switch kind {
        case .lnd:
            let value = raw.sats("value_sat") ?? raw.sats("value") ?? 0
            amount = incoming ? raw.sats("amt_paid_sat") ?? value : value
            date = raw.date("settle_date") ?? raw.date("creation_date")
            fee = raw.sats("fee_sat") ?? raw.sats("fee") ?? 0
        case .cln:
            let received = raw.msat("amount_received_msat") ?? raw.msat("amount_msat") ?? 0
            let sent = raw.msat("amount_sent_msat") ?? received
            amount = received / 1000
            fee = sent > received ? (sent - received) / 1000 : 0
            date = raw.date("paid_at") ?? raw.date("completed_at") ?? raw.date("created_at")
        case .nwc:
            amount = (raw.msat("amount") ?? raw.msat("amount_msat") ?? 0) / 1000
            fee = (raw.msat("fees_paid") ?? raw.msat("fee_msat") ?? 0) / 1000
            date = raw.date("settled_at") ?? raw.date("created_at")
        }
        let failed = ["failed", "expired", "canceled", "cancelled"].contains(state)
        let memo = raw.string("memo", raw.string("description"))
        let pending = !paid && !failed && !(kind == .nwc && state.isEmpty)
        return Activity(id: id, rail: .lightning, delta: incoming ? Int64(amount) : -Int64(amount),
                        fee: fee, timestamp: date, pending: pending, failed: failed,
                        memo: memo, invoice: invoice.nonempty, counterparty: raw.string("destination").nonempty,
                        failureReason: failed ? raw.string("failure_reason").nonempty : nil)
    }
}
