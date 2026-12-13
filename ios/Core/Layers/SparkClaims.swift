import BitcoinDevKit
import BreezSdkSpark
import Foundation

struct SparkDeposit: Codable, Equatable, Identifiable {
    let txid: String
    let vout: UInt32
    let amount: UInt64
    let mature: Bool
    let status: Status
    let refund: String?
    let requiredFee: UInt64?
    let maximumFee: UInt64?
    var id: String { "\(txid.lowercased()):\(vout)" }

    enum Status: String, Codable {
        case waiting = "Waiting for confirmations"
        case claimable = "Ready to claim"
        case declined = "Claim declined"
        case submitted = "Claim submitted"
        case claimed = "Credited"
        case refunding = "Refund pending"
        case refunded = "Refund sent"
        case dust = "Deposit too small"
        case missing = "Deposit unavailable"
    }

    init(_ info: DepositInfo) {
        txid = info.txid.lowercased()
        vout = info.vout
        amount = info.amountSats
        mature = info.isMature
        refund = info.refundTxId
        if case .fixed(let fee) = info.maxClaimFee?.onchain, fee > 0 { maximumFee = fee }
        else { maximumFee = nil }
        if case .maxDepositClaimFeeExceeded(_, _, _, let fee) = info.claimError { requiredFee = fee }
        else { requiredFee = nil }
        if case .claimed = info.instantClaimStatus { status = .claimed }
        else if case .submitted = info.instantClaimStatus { status = .submitted }
        else if case .broadcast = info.refundState { status = .refunded }
        else if info.refundState != nil || info.refundTx != nil || refund != nil { status = .refunding }
        else if case .missingUtxo = info.claimError { status = .missing }
        else if case .depositTooSmall = info.claimError { status = .dust }
        else if case .declined = info.instantClaimStatus { status = .declined }
        else { status = info.isMature ? .claimable : .waiting }
    }

    private var validOutput: Bool {
        (1...AmountUnit.maxMoney).contains(amount) && Data(hex: txid)?.count == 32
    }

    var canClaim: Bool { validOutput && [.declined, .waiting, .claimable].contains(status) }
    var canRefund: Bool { canClaim || (validOutput && status == .dust) }

    /// The SDK can settle a claim or start a refund while the user is
    /// comparing offers. Never apply that review to a different deposit state.
    func checkCurrent(in unclaimed: [DepositInfo]) throws {
        let matches = unclaimed.filter { $0.vout == vout && $0.txid.lowercased() == txid.lowercased() }
        guard matches.count == 1, SparkDeposit(matches[0]) == self else { throw WalletError.stale }
    }
}

struct SparkClaimQuote: Identifiable {
    enum Choice: Hashable { case early, standard }

    struct Terms: Identifiable {
        let id: Choice
        let credit: UInt64
        let fee: UInt64
        let required: UInt32
        let estimate: Bool
        let remaining: UInt32

        init(_ value: ClaimDepositQuote, kind: Choice, amount: UInt64, confirmations: UInt32) throws {
            // Fixed ceilings apply to this output and must leave a positive credit.
            guard value.feeSats > 0, value.feeSats < amount else { throw WalletError.invalidAmount }
            id = kind
            fee = value.feeSats
            credit = kind == .early ? value.creditAmountSats : amount - fee
            guard credit > 0, credit <= amount, credit + fee <= amount + amount / 100 else {
                throw WalletError.invalidTransaction
            }
            required = value.confirmationsRequired
            remaining = required > confirmations ? required - confirmations : 0
            estimate = value.isEstimate
        }
    }

    let id = UUID()
    let deposit: SparkDeposit
    let confirmations: UInt32
    let early: Terms?
    let automaticFeeLimit: UInt64?
    let standard: Terms

    init(deposit: SparkDeposit, response: FetchClaimDepositQuoteResponse) throws {
        guard deposit.canClaim, response.amountSats == deposit.amount else { throw WalletError.invalidTransaction }
        self.deposit = deposit
        confirmations = response.confirmations
        automaticFeeLimit = response.mature.maxFeeSats
        standard = try Terms(response.mature, kind: .standard, amount: deposit.amount, confirmations: response.confirmations)
        early = try response.instant.map {
            try Terms($0, kind: .early, amount: deposit.amount, confirmations: response.confirmations)
        }
    }

    var options: [Terms] { [early, standard].compactMap { $0 } }
    var preferred: Choice { early?.remaining == 0 ? .early : .standard }

    func request(for choice: Choice) throws -> ClaimDepositRequest {
        guard let terms = options.first(where: { $0.id == choice }) else { throw WalletError.stale }
        let ceiling = MaxFee(onchain: .fixed(amount: terms.fee))
        return ClaimDepositRequest(txid: deposit.txid, vout: deposit.vout, maxFee: ceiling)
    }
}

/// Keep only the most recent review per outpoint. Both alternatives share
/// the same single-use approval and a refund supersedes both of them.
struct SparkClaimBook {
    private var current = [String: UUID]()

    mutating func record(_ quote: SparkClaimQuote) { current[quote.deposit.id] = quote.id }
    mutating func invalidate(_ deposit: SparkDeposit) { current[deposit.id] = nil }

    mutating func consume(_ quote: SparkClaimQuote, choice: SparkClaimQuote.Choice) throws -> ClaimDepositRequest {
        guard current[quote.deposit.id] == quote.id else { throw WalletError.stale }
        let request = try quote.request(for: choice)
        invalidate(quote.deposit)
        return request
    }
}

enum SparkClaimResult: Equatable {
    case credited
    case submitted
    case higherFee(UInt64)
    case waiting
    case declined

    init(_ outcome: ClaimDepositOutcome) {
        switch outcome {
        case .settled: self = .credited
        case .submitted: self = .submitted
        case .deferred(let reason):
            switch reason {
            case .maxFeeExceeded(let required, _): self = .higherFee(required)
            case .noEarlyClaimAvailable: self = .waiting
            case .providerDeclined: self = .declined
            }
        }
    }
}

extension SparkWallet {
    private func checkCurrent(_ deposit: SparkDeposit) async throws {
        let pending = try await active().listUnclaimedDeposits(request: ListUnclaimedDepositsRequest())
        _ = try active()
        try deposit.checkCurrent(in: pending.deposits)
    }

    func quote(_ deposit: SparkDeposit) async throws -> SparkClaimQuote {
        guard deposit.canClaim else { throw WalletError.stale }
        depositReviews.invalidate(deposit)
        try await checkCurrent(deposit)
        let request = FetchClaimDepositQuoteRequest(txid: deposit.txid, vout: deposit.vout)
        let response = try await active().fetchClaimDepositQuote(request: request)
        _ = try active()
        let review = try SparkClaimQuote(deposit: deposit, response: response)
        depositReviews.record(review)
        return review
    }

    func claim(_ review: SparkClaimQuote, choice: SparkClaimQuote.Choice) async throws -> SparkClaimResult {
        try await checkCurrent(review.deposit)
        let request = try depositReviews.consume(review, choice: choice)
        do {
            let result = try await active().claimDeposit(request: request)
            return SparkClaimResult(result.outcome)
        } catch SdkError.DepositClaimInProgress {
            return .submitted
        }
    }

    func refund(_ deposit: SparkDeposit, address: String, rate: UInt64) async throws -> String {
        guard (1...10_000).contains(rate), deposit.canRefund else { throw WalletError.invalidAmount }
        let parsed = try PaymentRequest.parse(address)
        guard parsed.rail == .bitcoin, parsed.amount == nil, parsed.payjoin == nil else {
            throw WalletError.invalidAddress
        }
        let destination = try Address(address: parsed.destination, network: .bitcoin)
        let request = RefundDepositRequest(txid: deposit.txid, vout: deposit.vout,
                                           destinationAddress: destination.description, fee: .rate(satPerVbyte: rate))
        try await checkCurrent(deposit)
        depositReviews.invalidate(deposit)
        let result = try await active().refundDeposit(request: request)
        guard Data(hex: result.txId)?.count == 32 else { throw WalletError.paymentUnknown }
        return result.txId
    }
}
