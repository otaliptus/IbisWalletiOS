import Foundation

enum SwapFunding {
    case bitcoin(TransactionReview)
    case liquid(LiquidReview)

    var inputs: [String] {
        switch self {
        case .bitcoin(let tx): tx.inputs
        case .liquid(let tx): tx.inputs
        }
    }

    var fee: UInt64? {
        switch self {
        case .bitcoin(let tx): tx.fee
        case .liquid(let tx): tx.fee
        }
    }

    var signedID: String? {
        switch self {
        case .bitcoin(let tx): tx.finalized ? tx.txid : nil
        case .liquid(let tx): tx.raw != nil ? tx.txid : nil
        }
    }

    var compactPSBT: Data? {
        guard case .bitcoin(let review) = self else { return nil }
        return review.compactPSBT
    }

    /// Keep the full PSBT in the encrypted retry record.
    var file: Data? {
        switch self {
        case .bitcoin(let tx): tx.psbt.flatMap { Data(base64Encoded: $0) }
        case .liquid(let tx): Data(base64Encoded: tx.pset)
        }
    }

    /// The order is denominated in BTC or L-BTC. Each chain must have exactly
    /// one external recipient and the separate on-chain funding fee.
    func deposited(to address: String, direction: SwapDirection) throws -> UInt64 {
        guard let fee, fee > 0 else { throw WalletError.invalidTransaction }
        let amount: UInt64
        switch (direction, self) {
        case (.pegIn, .bitcoin(let tx)):
            let sent = tx.outputs.filter { !$0.mine }
            guard sent.count == 1, let payment = sent.first, payment.destination == address else {
                throw WalletError.invalidTransaction
            }
            amount = payment.amount
        case (.pegOut, .liquid(let tx)):
            guard tx.recipients.count == 1, let payment = tx.recipients.first,
                  payment.address == address, payment.asset == LiquidAsset.bitcoin, let sats = payment.amount else {
                throw WalletError.invalidTransaction
            }
            amount = sats
        default: throw WalletError.invalidTransaction
        }
        guard amount > 0, amount < AmountUnit.maxMoney, fee <= AmountUnit.maxMoney - amount else {
            throw WalletError.invalidAmount
        }
        return amount
    }

    func verify(_ order: SideSwapOrder) throws {
        guard try deposited(to: order.depositAddress, direction: order.direction) == order.quote.amount,
              order.fundingFee == fee, order.fundingID == nil || order.fundingID == signedID else {
            throw WalletError.invalidTransaction
        }
    }
}

struct SwapReview: Identifiable {
    var order: SideSwapOrder
    var funding: SwapFunding
    let epoch: UUID
    let walletID: UUID
    let route: SideSwapRoute
    var id: String { order.id }
}

extension SideSwapOrder {
    mutating func recordProposal(_ funding: SwapFunding, rate: Double, maximum: Bool, selected: Set<String>) throws {
        let amount = try funding.deposited(to: depositAddress, direction: direction)
        guard canFund, maximum || amount == quote.amount else { throw WalletError.stale }
        if maximum { quote = try quote.terms.quote(amount: amount) }
        fundingFee = funding.fee
        fundingRate = rate
        usedMaximum = maximum
        selectedCoins = selected
    }

    mutating func reserveFunding(_ funding: SwapFunding) throws {
        try funding.verify(self)
        guard canFund, let hash = funding.signedID, let data = funding.file else { throw WalletError.stale }
        let inputs = Set(funding.inputs)
        guard !inputs.isEmpty, inputs.count == funding.inputs.count else { throw WalletError.invalidTransaction }
        fundingInputs = inputs
        fundingID = hash
        signedProposal = data
    }
}
