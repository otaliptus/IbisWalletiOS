import BitcoinDevKit
import Foundation

struct NodeWithdrawal: Identifiable {
    let id = UUID()
    let recipients: [Recipient]
    let rate: Double?
    let label: String
    let unconfirmed: Bool

    var drain: Bool { recipients.count == 1 && recipients.first?.amount == nil }

    func validate() throws {
        guard (1...250).contains(recipients.count), label.count <= 500 else { throw WalletError.invalidRequest }
        try NodeClient.validateOptions(rate: rate, address: nil)
        var scripts = Set<Data>()
        var total: UInt64 = 0
        for recipient in recipients {
            let address = try Address(address: recipient.address, network: .bitcoin)
            guard scripts.insert(address.scriptPubkey().toBytes()).inserted else { throw WalletError.invalidAddress }
            if drain { continue }
            guard let amount = recipient.amount, amount > 0, amount <= AmountUnit.maxMoney - total else {
                throw WalletError.invalidAmount
            }
            total += amount
        }
    }
}

extension NodeClient {
    func withdraw(_ plan: NodeWithdrawal) async throws -> String {
        try plan.validate()
        guard let first = plan.recipients.first else { throw WalletError.invalidRequest }
        var body = JSONObject()
        let method: String
        switch kind {
        case .nwc: throw WalletError.unavailable
        case .lnd:
            body["label"] = plan.label
            body["spend_unconfirmed"] = plan.unconfirmed
            if let rate = plan.rate, rate.rounded() != rate {
                // SendOutputs accepts exact sat/kw. It has no send_all flag.
                guard !plan.drain else { throw WalletError.invalidAmount }
                method = "/v2/wallet/send"
                body["sat_per_kw"] = String(Int(ceil(rate * 250)))
                body["min_confs"] = plan.unconfirmed ? 0 : 1
                body["outputs"] = try plan.recipients.map { recipient -> JSONObject in
                    let script = try Address(address: recipient.address, network: .bitcoin).scriptPubkey().toBytes()
                    guard let amount = recipient.amount else { throw WalletError.invalidAmount }
                    return ["value": String(amount), "pk_script": script.base64EncodedString()]
                }
            } else {
                if let rate = plan.rate { body["sat_per_vbyte"] = String(Int(rate)) }
                if plan.recipients.count == 1 {
                    method = "/v1/transactions"
                    body["addr"] = first.address
                    if let amount = first.amount { body["amount"] = String(amount) }
                    else { body["send_all"] = true }
                } else {
                    method = "/v1/transactions/many"
                    var values = [String: String]()
                    for recipient in plan.recipients { values[recipient.address] = recipient.amount.map(String.init) }
                    body["AddrToAmount"] = values
                }
            }
        case .cln:
            body["minconf"] = plan.unconfirmed ? 0 : 1
            if let rate = plan.rate { body["feerate"] = "\(Int(ceil(rate * 250)))perkw" }
            if plan.recipients.count == 1 {
                method = "withdraw"
                body["destination"] = first.address
                body["satoshi"] = first.amount.map { "\($0)sat" } ?? "all"
            } else {
                method = "multiwithdraw"
                body["outputs"] = try plan.recipients.map { recipient -> [String: String] in
                    guard let amount = recipient.amount else { throw WalletError.invalidAmount }
                    return [recipient.address: "\(amount)sat"]
                }
            }
        }
        let response: JSONObject
        do { response = try await call(method, body) }
        catch WalletError.nodeRejected { throw WalletError.nodeRejected }
        catch { throw WalletError.paymentUnknown }
        let txid = response.string("txid", (response["txids"] as? [String])?.first ?? "")
        if Data(hex: txid)?.count == 32 { return txid }
        if let bytes = response.bytes("raw_tx"), let tx = try? Transaction(transactionBytes: bytes) {
            return tx.computeTxid().description
        }
        throw WalletError.paymentUnknown
    }

    func bump(_ coin: Coin, rate: UInt64, budget: UInt64?, immediate: Bool) async throws {
        guard kind == .lnd, !coin.confirmed else { throw WalletError.unavailable }
        guard (1...10_000).contains(rate), budget.map({ $0 > 0 && $0 < coin.value }) ?? true else {
            throw WalletError.invalidAmount
        }
        var params: JSONObject = ["outpoint": try FundingPoint(coin.id).outpoint,
                                  "sat_per_vbyte": String(rate), "immediate": immediate]
        params["budget"] = budget.map(String.init)
        _ = try await call("/v2/wallet/bumpfee", params)
    }
}
