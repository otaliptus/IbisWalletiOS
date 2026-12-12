import Bark
import Foundation

struct ArkCoin: Codable, Identifiable, Hashable {
    let id: String
    let amount: UInt64
    let expiry: UInt32
    let kind: String
    let depth: UInt32
    let registered: Bool
    let state: String
    let spendable: Bool
    let manuallyLocked: Bool

    init(_ item: Vtxo) {
        id = item.id
        amount = item.amountSats
        expiry = item.expiryHeight
        kind = item.kind
        depth = item.exitDepth
        registered = item.registered
        spendable = item.state == .spendable
        switch item.state {
        case .spendable: state = "Spendable"; manuallyLocked = false
        case .locked(let holder): state = holder == nil ? "Frozen" : "In use"; manuallyLocked = holder == nil
        case .spent: state = "Spent"; manuallyLocked = false
        case .exited: state = "Exited"; manuallyLocked = false
        }
    }
}

struct ArkRound: Identifiable, Codable {
    let id: UInt32
    let state: String
    let height: UInt32?
    let pending: Bool

    init(_ round: RoundState) {
        id = round.id
        pending = round.ongoing
        height = round.scheduledHeight
        switch round.state {
        case .delegatedPending: state = "Delegated"
        case .pending: state = "Pending"
        case .ongoing: state = "In progress"
        case .awaitingConfirmations: state = "Waiting for confirmations"
        case .failed: state = "Failed"
        case .canceled: state = "Cancelled"
        }
    }
}

struct ArkBoard: Identifiable, Codable {
    let id: String
    let amount: UInt64
    let vtxo: String
    let movement: UInt32
}

struct ArkInvoice: Identifiable, Codable {
    let id: String
    let invoice: String
    let amount: UInt64
    let fee: UInt64
    let expiry: Date
    var settled = false
}

struct ArkSnapshot: Codable {
    var server = ""
    var serverKey = ""
    var seedFingerprint: String?
    var balance: UInt64 = 0
    var available: UInt64 = 0
    var pending: UInt64 = 0
    var needsRefresh: UInt64 = 0
    var boardMinimum: UInt64 = 0
    var boardConfirmations: UInt32 = 0
    var lifetime: UInt32 = 0
    var tip: UInt32 = 0
    var firstExpiry: UInt32?
    var nextRefresh: UInt32?
    var address = ""
    var index: UInt32?
    var addresses: [String] = []
    var bitcoinAddress = ""
    var onchain: UInt64?
    var confirmed: UInt64 = 0
    var coins = [ArkCoin]()
    var due = [String]()
    var rounds = [ArkRound]()
    var history = [Activity]()
    var movements: [ArkMovement]?
    var boards = [ArkBoard]()
    var invoice: ArkInvoice?
    var recovery: ArkRecovery?
    var partial = false
    var exiting: UInt64 = 0
    var exitSafety: ArkExitSafety?
    var forfeitSends = [String]()
    var exits = [ArkExitStatus]()

    var autoRefreshCoins: [ArkCoin] {
        let eligible = coins.filter(\.spendable)
        if !due.isEmpty {
            let ids = Set(due)
            return eligible.filter { ids.contains($0.id) }
        }
        guard let firstExpiry, let nextRefresh, tip > 0,
              needsRefresh > 0 || nextRefresh <= tip || nextRefresh - tip <= 72 else { return [] }
        return eligible.filter { $0.expiry == firstExpiry }
    }

    var walletBalance: WalletBalance {
        WalletBalance(total: balance, confirmed: available, height: tip, history: history)
    }

    /// The SDK uses the earliest VTXO to define the refresh window. Keep
    /// that same window for a selection with a different expiry.
    func scheduledHeight(for selected: [ArkCoin]) -> UInt32? {
        guard let nextRefresh, nextRefresh > 0, let firstExpiry, firstExpiry > nextRefresh, tip > 0,
              let expiry = selected.map(\.expiry).min(), expiry > firstExpiry - nextRefresh else { return nil }
        let height = expiry - (firstExpiry - nextRefresh)
        return height > tip && height < expiry ? height : nil
    }

    static func movement(_ item: ArkMovement) -> Activity {
        let state = item.status.lowercased()
        let failed = ["failed", "canceled", "cancelled"].contains(state)
        let pending = !failed && item.completedAt == nil && !["finished", "success", "successful", "completed"].contains(state)
        let rawDate = item.completedAt ?? item.createdAt
        let date = (try? Date(rawDate, strategy: .iso8601)) ??
            (try? Date(rawDate, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        let amount = pending || failed ? item.intendedBalanceSats : item.effectiveBalanceSats
        let target = item.sentToAddresses.first ?? item.receivedOnAddresses.first ?? item.paymentHash
        let kind = item.subsystemKind.replacingOccurrences(of: "_", with: " ").capitalized
        return Activity(id: String(item.id), rail: .ark, delta: amount, fee: item.offchainFeeSats, timestamp: date,
                        pending: pending, failed: failed, memo: kind.nonempty ?? item.subsystemName,
                        invoice: item.lightningInvoice ?? item.lightningOffer, counterparty: target)
    }
}

struct ArkRefreshBudget: Codable {
    static let perRefresh: UInt64 = 5000
    static let perDay: UInt64 = 25_000
    var lastDay: Date?
    var spent: UInt64 = 0
    var lastFailure = false

    func canAttempt(at now: Date = Date()) -> Bool {
        guard let lastDay else { return true }
        return now.timeIntervalSince(lastDay) >= (lastFailure ? 120 : 900)
    }

    mutating func reserve(_ fee: UInt64, now: Date = Date()) throws {
        if let day = lastDay, now < day { throw WalletError.stale }
        if let day = lastDay,
           floor(now.timeIntervalSince1970 / 86_400) != floor(day.timeIntervalSince1970 / 86_400) { spent = 0 }
        guard spent < Self.perDay, fee <= Self.perRefresh, spent <= Self.perDay - fee else { throw WalletError.invalidAmount }
        spent += fee
        lastDay = now
    }
}

struct ArkExitStatus: Identifiable, Codable {
    let id: String
    let status: String
    let claimable: Bool
    let complete: Bool
    var height: UInt32?
    var txid: String?
    var packages = [String]()

    init(_ details: Bark.ExitTransactionStatus) {
        id = details.vtxoId
        switch details.state {
        case .start: status = "Starting"
        case .processing: status = "In progress"
        case .awaitingDelta(_, _, let target): status = "Timelocked"; height = target
        case .claimable: status = "Claimable"
        case .claimInProgress(_, _, let hash): status = "Claim submitted"; txid = hash
        case .claimed(_, let hash, _): status = "Claimed"; txid = hash
        case .vtxoAlreadySpent: status = "Already spent"
        case .vtxoSwept: status = "Swept"
        case .canceled: status = "Cancelled"
        }
        if case .claimable = details.state { claimable = true } else { claimable = false }
        switch details.state {
        case .claimed, .vtxoAlreadySpent, .vtxoSwept, .canceled: complete = true
        default: complete = false
        }
        packages = details.transactions.map(\.exitTxid)
    }
}
