import BitcoinDevKit
import Foundation

/// A sweep never stores the supplied WIF. Each address family has an independent transaction.
struct Sweep: Identifiable {
    let type: AddressType
    let address: String
    let amount: UInt64
    let fee: UInt64
    private let engine: BitcoinWallet
    private let proposal: TransactionReview
    private let rate: Double

    var id: String { address }

    static func scan(wif: String, destination: String, rate: Double, server: BitcoinServer,
                     progress: @escaping @MainActor (AddressType) -> Void) async throws -> [Self] {
        let key = try Base58Check.wif(wif)
        _ = try Address(address: destination, network: .bitcoin)
        _ = try BitcoinWallet.rate(rate)
        var results = [Self]()
        let scripts = key.compressed ? AddressType.allCases : [.legacy]
        for type in scripts {
            try Task.checkCancellation()
            await progress(type)
            let engine = try BitcoinWallet(source: .wif(wif, type))
            let address = try engine.receive(index: 0).address
            guard address != destination else { throw WalletError.invalidAddress }
            let request = try engine.wallet.startSyncWithRevealedSpks().build()
            let update = try await server.synchronize(request)
            try engine.wallet.applyUpdate(update: update)
            guard !engine.coins().isEmpty else { continue }
            results.append(try Self(engine: engine, type: type, destination: destination, rate: rate))
        }
        return results
    }

    init(engine: BitcoinWallet, type: AddressType, destination: String, rate: Double) throws {
        self.engine = engine
        self.type = type
        self.rate = rate
        address = try engine.receive(index: 0).address
        guard address != destination else { throw WalletError.invalidAddress }
        let recipient = Recipient(address: destination, amount: nil)
        let selection = Set(engine.coins().map(\.id))
        guard !selection.isEmpty else { throw WalletError.insufficientFunds }
        let review = try engine.prepare([recipient], rate: rate, selected: selection, frozen: [], policy: CoinPolicy())
        guard review.outputs.count == 1, let out = review.outputs.first, let fee = review.fee,
              !out.mine, out.destination == destination, selection == Set(review.inputs) else {
            throw WalletError.invalidTransaction
        }
        amount = out.amount
        self.fee = fee
        proposal = review
    }

    func sign() throws -> TransactionReview {
        try engine.validateSpend(proposal, frozen: [])
        let signed = try engine.sign(proposal)
        guard signed.finalized else { throw WalletError.signing }
        try signed.validateFee(rate: rate)
        return signed
    }
}

extension TransactionReview {
    /// Android's package-fee sanity check, including the relay floor for sub-sat/vB estimates.
    func validateFee(rate: Double) throws {
        _ = try BitcoinWallet.rate(rate)
        guard let fee, vsize > 0, vsize <= Self.maxBytes else {
            throw WalletError.invalidTransaction
        }
        let intended = try feePackage?.childFee(vsize: vsize, rate: rate) ?? UInt64(ceil(Double(vsize) * rate))
        let cap = max(vsize, intended) * 10
        guard fee <= cap else { throw WalletError.invalidAmount }
    }
}
