import Foundation

enum SideSwapRoute: String, CaseIterable, Codable {
    case disabled = "SIDESWAP_DISABLED"
    case direct = "SIDESWAP_CLEARNET"
    case tor = "SIDESWAP_TOR"

    var title: String {
        switch self {
        case .disabled: "Disabled"
        case .direct: "Direct"
        case .tor: "Tor"
        }
    }
}

enum SwapDirection: String, CaseIterable, Codable {
    case pegIn = "BTC_TO_LBTC"
    case pegOut = "LBTC_TO_BTC"

    var title: String { self == .pegIn ? "BTC → L-BTC" : "L-BTC → BTC" }
    var funding: PaymentRail { self == .pegIn ? .bitcoin : .liquid }
    var payout: PaymentRail { self == .pegIn ? .liquid : .bitcoin }
    var subscription: String { self == .pegIn ? "PegIn" : "PegOut" }
}

struct SideSwapTerms: Codable, Equatable {
    let direction: SwapDirection
    let minimum: UInt64
    let hotBalance: UInt64?
    let percent: Double
    let bitcoinRate: Double
    let liquidRate: Double
    let payoutSize: UInt64
    let fetched: Date

    init(direction: SwapDirection, status: JSONObject, values: JSONObject, now: Date = Date()) throws {
        self.direction = direction
        fetched = now
        let minKey = direction == .pegIn ? "min_peg_in_amount" : "min_peg_out_amount"
        let feeKey = direction == .pegIn ? "server_fee_percent_peg_in" : "server_fee_percent_peg_out"
        let dynamic = values[direction.subscription + "MinAmount"] as? JSONObject
        let balance = values[direction.subscription + "WalletBalance"] as? JSONObject
        let liveMinimum = dynamic?.sats("min_amount") ?? 0
        guard let minimum = liveMinimum > 0 ? liveMinimum : status.sats(minKey), minimum > 0,
              let percent = JSON.value(status[feeKey]).flatMap(Double.init), (0..<100).contains(percent) else {
            throw WalletError.invalidRequest
        }
        self.minimum = minimum
        self.percent = percent
        hotBalance = balance?.sats("available")
        let bitcoin = status.rows("bitcoin_fee_rates").first
        bitcoinRate = JSON.value(bitcoin?["value"]).flatMap(Double.init) ?? 1
        let elements = JSON.value(status["elements_fee_rate"]).flatMap(Double.init) ?? 0.1
        guard elements.isFinite, (0.001...100_000).contains(bitcoinRate) else { throw WalletError.invalidAmount }
        // Older responses use BTC per kvB. Android accepts both representations.
        liquidRate = min(25, max(0.1, elements < 0.001 ? elements * 100_000 : elements))
        payoutSize = direction == .pegIn ? 2860 : status.unsigned("peg_out_bitcoin_tx_vsize") ?? 141
        guard (1...1_000_000).contains(payoutSize) else { throw WalletError.invalidAmount }
    }

    var suggestedFundingRate: Double { direction == .pegIn ? bitcoinRate : liquidRate }

    func quote(amount: UInt64) throws -> SideSwapQuote {
        guard amount >= minimum, amount <= AmountUnit.maxMoney else { throw WalletError.invalidAmount }
        let service = UInt64(Double(amount) * percent / 100)
        let rate = direction == .pegIn ? liquidRate : bitcoinRate
        let miner = max(1, UInt64(ceil(Double(payoutSize) * rate)))
        guard service < amount, miner < amount - service else { throw WalletError.invalidAmount }
        return SideSwapQuote(terms: self, amount: amount, service: service, payoutFee: miner,
                             credit: amount - service - miner)
    }
}

struct SideSwapQuote: Codable, Equatable {
    let terms: SideSwapTerms
    let amount: UInt64
    let service: UInt64
    let payoutFee: UInt64
    let credit: UInt64

    var direction: SwapDirection { terms.direction }
    var withinHotBalance: Bool? { terms.hotBalance.map { amount <= $0 } }
}

struct SideSwapDeposit: Codable, Identifiable, Equatable {
    let txid: String
    let index: UInt32
    let amount: UInt64
    let payout: UInt64?
    let payoutID: String?
    let state: String
    let confirmations: UInt64?
    let required: UInt64?
    var id: String { "\(txid):\(index)" }
    var finished: Bool { state == "Done" || state == "InsufficientAmount" }

    init(_ object: JSONObject) throws {
        txid = object.string("tx_hash")
        state = object.string("tx_state")
        guard Data(hex: txid)?.count == 32, let amount = object.sats("amount"),
              let output = object.unsigned("vout"), let index = UInt32(exactly: output),
              !state.isEmpty else { throw WalletError.invalidRequest }
        self.amount = amount
        self.index = index
        payout = object.sats("payout")
        payoutID = object.string("payout_txid").nonempty
        confirmations = object.unsigned("detected_confs")
        required = object.unsigned("total_confs")
        if let payoutID, Data(hex: payoutID)?.count != 32 { throw WalletError.invalidRequest }
        if state == "Done", payoutID == nil || payout == nil { throw WalletError.invalidRequest }
    }
}

struct SideSwapOrder: Identifiable, Codable, Equatable {
    let id: String
    var quote: SideSwapQuote
    let depositAddress: String
    let destination: String
    let created: Date
    var deposits: [SideSwapDeposit] = []
    var fundingID: String?
    var signedProposal: Data?
    /// Actual signed inputs, including coins added by automatic selection.
    var fundingInputs: Set<String>?
    var label: String?
    var usedMaximum: Bool?
    var selectedCoins: Set<String>?
    var fundingRate: Double?
    var fundingFee: UInt64?
    var broadcastAt: Date?
    var lastChecked: Date?
    var discarded = false

    var direction: SwapDirection { quote.direction }
    var canFund: Bool { !discarded && deposits.isEmpty && fundingID == nil }
    var completed: Bool {
        guard !deposits.isEmpty, deposits.allSatisfy(\.finished) else { return false }
        if let fundingID { return deposits.contains(where: { $0.txid == fundingID }) }
        return true
    }

    init(response: JSONObject, quote: SideSwapQuote, destination: String) throws {
        let identifier = response.string("order_id")
        let address = response.string("peg_addr")
        guard !identifier.isEmpty, identifier.utf8.count <= 256, !address.isEmpty,
              address.utf8.count < 1024, !destination.isEmpty else { throw WalletError.invalidRequest }
        self.id = identifier
        self.quote = quote
        self.depositAddress = address
        self.destination = destination
        if let milliseconds = response.unsigned("created_at"), milliseconds < 253_402_300_800_000 {
            created = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        } else { created = Date() }
    }

    /// An order may have several deposits. Preserve the vout and never let a
    /// status update replace the reviewed funding or payout destination.
    mutating func update(_ status: JSONObject) throws {
        guard status.string("order_id") == id,
              status["peg_in"] as? Bool == (direction == .pegIn),
              status.string("addr") == depositAddress, status.string("addr_recv") == destination,
              let list = status["list"] as? [JSONObject], list.count <= 5000 else {
            throw WalletError.invalidRequest
        }
        let payments = try list.map(SideSwapDeposit.init)
        guard Set(payments.map(\.id)).count == payments.count else { throw WalletError.invalidRequest }
        if fundingID == nil, !deposits.isEmpty, payments.isEmpty { throw WalletError.stale }
        deposits = payments
        lastChecked = Date()
    }
}
