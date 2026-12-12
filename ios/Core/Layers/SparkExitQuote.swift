import BreezSdkSpark
import Foundation

/// CPFP and fan-out fees are paid by the selected Bitcoin coins. Only
/// cooperative, refund and sweep fees reduce the value arriving from Spark.
struct SparkExitQuote: Identifiable {
    enum FundingRule: Equatable {
        case none
        case single
        case perBranch(Int)

        var inputCount: Int {
            switch self {
            case .none: 0
            case .single: 1
            case .perBranch(let count): count
            }
        }

        func accepts(_ count: Int) -> Bool {
            switch self {
            case .none: count == 0
            case .single: count == 1
            case .perBranch(let minimum): count >= minimum
            }
        }
    }

    let id = UUID()
    let prepared: PrepareRecoverFundsResponse
    let funding: [Coin]
    let walletID: UUID
    let rule: FundingRule
    let required: UInt64
    let arrival: UInt64
    let leafValue: UInt64
    let fullBalance: UInt64?

    init(prepared: PrepareRecoverFundsResponse, funding: [Coin], walletID: UUID, fullBalance: UInt64? = nil) throws {
        self.prepared = prepared
        self.walletID = walletID
        self.fullBalance = fullBalance
        let amount = prepared.recoverableValueSats
        let fee = prepared.totalFeeSats
        let leafIDs = prepared.leaves.map(\.leafId)
        guard amount <= AmountUnit.maxMoney, fee <= AmountUnit.maxMoney, prepared.feeRateSatPerVbyte > 0,
              !leafIDs.contains(where: { $0.trimmed.isEmpty }), Set(leafIDs).count == leafIDs.count else {
            throw WalletError.invalidTransaction
        }
        leafValue = try Self.sum(prepared.leaves.map(\.valueSats))
        let deductions = try Self.sum([prepared.cooperativeFeeSats, prepared.refundFeeSats, prepared.sweepFeeSats])
        let total = try Self.sum([deductions, prepared.cpfpFeeSats, prepared.fanoutFeeSats])
        guard total == fee, leafValue == amount else { throw WalletError.invalidTransaction }
        arrival = amount > deductions ? amount - deductions : 0
        guard let fees = prepared.funding else {
            rule = .none
            required = 0
            self.funding = []
            return
        }

        // With less than 10% margin use one funding output per branch,
        // avoiding a separate fan-out transaction. At 10% use a single coin.
        self.funding = funding
        if amount <= fee || (amount - fee) * 10 < amount {
            guard !fees.perBranch.isEmpty else { throw WalletError.invalidTransaction }
            rule = .perBranch(fees.perBranch.count)
            required = try Self.sum(fees.perBranch.map(\.fundingSats))
        } else {
            rule = .single
            required = fees.singleUtxoSats
        }
        guard required > 0, required <= AmountUnit.maxMoney else { throw WalletError.invalidAmount }
    }

    private static func sum(_ values: [UInt64]) throws -> UInt64 {
        try values.reduce(0) { total, value in
            guard value <= AmountUnit.maxMoney - total else { throw WalletError.invalidAmount }
            return total + value
        }
    }

    var economic: Bool {
        !prepared.leaves.isEmpty && prepared.recoverableValueSats > prepared.totalFeeSats && arrival > 0
    }

    var fundingReady: Bool {
        guard rule.accepts(funding.count),
              Set(funding.map(\.id)).count == funding.count,
              funding.allSatisfy({ $0.confirmed && $0.value > 0 && $0.sparkWeight != nil }),
              let total = try? Self.sum(funding.map(\.value)) else { return false }
        guard total >= required else { return false }
        if case .perBranch = rule, let fees = prepared.funding {
            // Each branch must fit in a distinct input, even if a single large
            // input could cover the entire total. Size, not SDK order, matters.
            let costs = fees.perBranch.map(\.fundingSats).sorted(by: >)
            let values = funding.map(\.value).sorted(by: >)
            return zip(values, costs).allSatisfy { $0 >= $1 }
        }
        return true
    }

    var missingBalance: UInt64? {
        guard let fullBalance, fullBalance > leafValue, fullBalance <= AmountUnit.maxMoney else { return nil }
        let gap = fullBalance - leafValue
        return gap > 1_000 && gap * 100 / fullBalance > 1 ? gap : nil
    }

    var onChainSteps: Int {
        let state = prepared.exitChainState
        return state.confirmedNodes.count + state.refunds.count
    }

    var hasUnverifiedSteps: Bool {
        let state = prepared.exitChainState
        return !state.unverifiedNodeIds.isEmpty || !state.unverifiableConfirmedNodeIds.isEmpty
    }

    func validate(in record: WalletRecord) throws {
        guard walletID == record.id else { throw WalletError.stale }
        guard economic, fundingReady else { throw WalletError.insufficientFunds }
        guard rule != .none else { return }
        let state = try Self.coins(record)
        guard funding.allSatisfy(state.contains) else { throw WalletError.stale }
    }

    /// Cooperative leaves can fail individually. Any successful leaf must
    /// still have the amount and recovery method shown at approval.
    func validateResult(_ response: RecoverFundsResponse) throws {
        let quoted = Dictionary(uniqueKeysWithValues: prepared.leaves.map { ($0.leafId, $0) })
        let ids = response.leaves.map(\.leafId)
        guard response.destination == prepared.destination, response.feeRateSatPerVbyte == prepared.feeRateSatPerVbyte,
              response.totalFeeSats <= prepared.totalFeeSats, !response.transactions.isEmpty,
              response.recoverableValueSats <= prepared.recoverableValueSats,
              Set(ids).count == ids.count, Set(ids + response.failed.map(\.leafId)) == Set(quoted.keys),
              response.leaves.allSatisfy({ quoted[$0.leafId] == $0 }) else {
            throw WalletError.invalidTransaction
        }
    }

    static func coins(_ record: WalletRecord) throws -> [Coin] {
        let engine = try BitcoinWallet(source: record.source, snapshot: record.snapshot, gap: record.gap)
        let unavailable = record.unavailableCoins(except: record.sparkExit.map { .sparkExit($0.id) })
        return engine.balance().coins.filter {
            $0.confirmed && !unavailable.contains($0.id) && $0.sparkWeight != nil
        }
    }
}
