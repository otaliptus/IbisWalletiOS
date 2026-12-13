import BitcoinDevKit
import Foundation

struct NodeChain: Codable {
    var total: UInt64 = 0
    var spendable: UInt64 = 0
    var confirmed: UInt64 = 0
    var coins = [Coin]()
    var reserved = Set<String>()
    var history = [Activity]()
    var addresses = [String]()
    var minimumRate: Double?

    var balance: WalletBalance {
        WalletBalance(total: total, confirmed: confirmed, coins: coins, history: history)
    }

    mutating func add(_ coin: Coin, locked: Bool) throws {
        guard coin.value <= AmountUnit.maxMoney - total else { throw WalletError.invalidAmount }
        total += coin.value
        if coin.confirmed { confirmed += coin.value }
        if locked { reserved.insert(coin.id) }
        else { spendable += coin.value }
        coins.append(coin)
    }
}

extension NodeClient {
    func newChainAddress() async throws -> String {
        let value: String
        switch kind {
        case .lnd: value = try await call("/v1/newaddress?type=WITNESS_PUBKEY_HASH").string("address")
        case .cln: value = try await call("newaddr", ["addresstype": "bech32"]).string("bech32")
        case .nwc: throw WalletError.unavailable
        }
        return try Address(address: value, network: .bitcoin).description
    }

    func chain(previous: NodeChain?) async throws -> NodeChain {
        var state: NodeChain
        switch kind {
        case .lnd: state = try await lndChain(previous: previous)
        case .cln: state = try await clnChain(previous: previous)
        case .nwc: throw WalletError.unavailable
        }
        var dates = [String: Date]()
        for payment in previous?.history ?? [] { dates[payment.id] = payment.timestamp }
        for index in state.history.indices where state.history[index].timestamp == nil {
            state.history[index].timestamp = dates[state.history[index].id]
        }
        state.history.sort { ($0.timestamp ?? .distantPast) > ($1.timestamp ?? .distantPast) }
        let own = state.history.flatMap(\.outputs).filter(\.mine).map(\.destination)
        var seen = Set<String>()
        state.addresses = ((previous?.addresses ?? []) + state.coins.map(\.address) + own)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        return state
    }

    private func lndChain(previous: NodeChain?) async throws -> NodeChain {
        var state = NodeChain()
        async let transactions = try? call("/v1/transactions")
        async let fee = try? call("/v2/wallet/estimatefee/6")
        async let summary = try? call("/v1/balance/blockchain")
        let unspent: JSONObject?
        do { unspent = try await call("/v1/utxos?min_confs=0&max_confs=9999999") }
        catch {
            unspent = try? await call("/v2/wallet/utxos", ["min_confs": 0, "max_confs": 9_999_999], verb: "POST")
        }
        for row in unspent?.rows("utxos") ?? [] {
            let ref = row.object("outpoint")
            let id = ref.string("txid_str", ref.string("txid"))
            guard Data(hex: id)?.count == 32, let vout = ref.unsigned("output_index").flatMap(UInt32.init(exactly:)),
                  let amount = row.sats("amount_sat") else { throw WalletError.invalidTransaction }
            let coin = Coin(txid: id, index: vout, value: amount, address: row.string("address"),
                            script: row.bytes("pk_script") ?? Data(), isChange: false,
                            confirmed: (row.unsigned("confirmations") ?? 0) > 0)
            try state.add(coin, locked: row.flag("is_locked") || row.flag("is_reserved"))
        }
        let wallet = await summary
        guard unspent != nil || wallet?.sats("total_balance") != nil else { throw WalletError.nodeRejected }
        if let total = wallet?.sats("total_balance") {
            state.total = total
            state.confirmed = min(total, wallet?.sats("confirmed_balance") ?? state.confirmed)
            let locked = min(total, wallet?.sats("locked_balance") ?? 0)
            state.spendable = min(unspent == nil ? total : state.spendable, total - locked)
        }
        if let minRate = await fee?.unsigned("min_relay_fee_sat_per_kw") { state.minimumRate = Double(minRate) / 250 }
        let data = await transactions
        guard let rows = data?["transactions"] as? [JSONObject] else {
            state.history = previous?.history ?? []
            return state
        }
        state.history = rows.compactMap { row in
            let id = row.string("tx_hash")
            guard Data(hex: id)?.count == 32, let value = row.signed("amount"), value.magnitude <= AmountUnit.maxMoney
            else { return nil }
            let outputs = row.rows("output_details").compactMap { output -> TransferOutput? in
                guard let amount = output.sats("amount"), let address = output.string("address").nonempty else { return nil }
                return TransferOutput(destination: address, amount: amount, mine: output.flag("is_our_address"))
            }
            return Activity(id: id, rail: .bitcoin, delta: value, fee: row.sats("total_fees"),
                            timestamp: row.date("time_stamp"), height: row.unsigned("block_height").flatMap(UInt32.init(exactly:)),
                            pending: (row.signed("num_confirmations") ?? 0) <= 0, outputs: outputs,
                            memo: row.string("label"), bytes: Data(hex: row.string("raw_tx_hex")))
        }
        return state
    }

    private func clnChain(previous: NodeChain?) async throws -> NodeChain {
        var state = NodeChain()
        async let transactions = try? call("listtransactions")
        async let fee = try? call("feerates", ["style": "perkw"])
        let funds = try await call("listfunds", ["spent": true])
        var owned = [String: Coin]()
        for output in funds.rows("outputs") {
            let id = output.string("txid")
            let index = output.unsigned("output") ?? output.unsigned("vout")
            guard Data(hex: id)?.count == 32, let index = index.flatMap(UInt32.init(exactly:)),
                  let value = output.msat("amount_msat") else { throw WalletError.invalidTransaction }
            let coin = Coin(txid: id, index: index, value: value / 1000, address: output.string("address"),
                            script: output.bytes("scriptpubkey") ?? Data(), isChange: false,
                            confirmed: output.string("status") == "confirmed" || (output.unsigned("blockheight") ?? 0) > 0)
            owned[coin.id] = coin
            if ["confirmed", "unconfirmed"].contains(output.string("status")) {
                try state.add(coin, locked: output.flag("reserved") || output.flag("is_coinbase") && !coin.confirmed)
            }
        }
        if let rate = await fee?.object("perkw").unsigned("min_acceptable") { state.minimumRate = Double(rate) / 250 }
        let data = await transactions
        guard let rows = data?["transactions"] as? [JSONObject] else {
            state.history = previous?.history ?? []
            return state
        }
        for row in rows {
            let id = row.string("hash", row.string("txid"))
            guard Data(hex: id)?.count == 32 else { continue }
            let inputs = row.rows("inputs")
            var debit: UInt64 = 0
            var credit: UInt64 = 0
            var outputTotal: UInt64 = 0
            var allMine = !inputs.isEmpty
            var outputs = [TransferOutput]()
            for input in inputs {
                let key = input.string("txid", input.string("tx_hash"))
                let index = input.unsigned("index") ?? input.unsigned("vout") ?? input.unsigned("output")
                guard let index, let coin = owned["\(key):\(index)"] else { allMine = false; continue }
                guard coin.value <= AmountUnit.maxMoney - debit else { throw WalletError.invalidTransaction }
                debit += coin.value
            }
            for (position, output) in row.rows("outputs").enumerated() {
                let index = output.unsigned("index") ?? output.unsigned("output") ?? UInt64(position)
                let coin = owned["\(id):\(index)"]
                let value = coin?.value ?? (output.msat("amount_msat") ?? 0) / 1000
                guard value <= AmountUnit.maxMoney - outputTotal else { throw WalletError.invalidTransaction }
                outputTotal += value
                if coin != nil { credit += value }
                var address = coin?.address ?? output.string("address")
                if address.isEmpty, let script = output.bytes("scriptpubkey") {
                    address = (try? Address.fromScript(script: Script(rawOutputScript: script), network: .bitcoin).description)
                        ?? script.hex
                }
                outputs.append(TransferOutput(destination: address, amount: value, mine: coin != nil))
            }
            guard credit > 0 || debit > 0 else { continue }
            let height = row.unsigned("blockheight").flatMap(UInt32.init(exactly:))
            let timestamp = row.date("created_at") ?? row.date("timestamp") ?? row.date("blocktime")
            let fee = allMine && debit >= outputTotal && outputTotal > 0 ? debit - outputTotal : nil
            state.history.append(Activity(id: id, rail: .bitcoin, delta: Int64(credit) - Int64(debit), fee: fee,
                                          timestamp: timestamp, height: height, pending: (height ?? 0) == 0,
                                          outputs: outputs, bytes: row.bytes("rawtx")))
        }
        return state
    }
}
