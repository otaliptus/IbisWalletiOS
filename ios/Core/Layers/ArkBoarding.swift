import Bark
import BitcoinDevKit
import Foundation

struct ArkBoardQuote: Identifiable {
    let id = UUID()
    let funding: BoardFundingInfo?
    let transaction: TransactionReview?
    let amount: UInt64
    let fee: UInt64
    let net: UInt64
    let drain: Bool
    var keyIndex: UInt32?

    /// Bark 0.9.1 only retains the signing material for the legacy funding address
    /// across the FFI boundary. Use Android's expiry margin for that protocol.
    static func expiry(tip: UInt32, lifetime: UInt32) -> UInt32? {
        guard tip > 0, lifetime > 0 else { return nil }
        let offset = lifetime > 448 ? 432 : (lifetime > 16 ? lifetime - 16 : 1)
        guard tip <= UInt32.max - offset else { return nil }
        return tip + offset
    }

    static func fundingAmount(_ review: TransactionReview, to destination: String) throws -> UInt64 {
        let sent = review.outputs.filter { !$0.mine }
        guard sent.count == 1, let payment = sent.first, payment.destination == destination,
              payment.amount > 0, review.fee != nil else { throw WalletError.invalidTransaction }
        return payment.amount
    }
}

/// Keep the exact signed transaction across a failed broadcast. Retry never
/// derives a fresh destination or registers a second funding transaction.
struct ArkBoardRegistration: Codable {
    let txid: String
    let raw: Data
    let amount: UInt64
    let fundingAddress: String
    let expiry: UInt32

    init(signed: TransactionReview, funding: BoardFundingInfo) throws {
        guard signed.finalized, let raw = signed.raw else { throw WalletError.signing }
        amount = try ArkBoardQuote.fundingAmount(signed, to: funding.address)
        txid = signed.txid
        self.raw = raw
        fundingAddress = funding.address
        expiry = funding.expiryHeight
    }

    func transaction() throws -> Transaction {
        let transaction = try Transaction(transactionBytes: raw)
        guard transaction.computeTxid().description == txid else { throw WalletError.invalidTransaction }
        return transaction
    }
}

extension ArkWallet {
    func prepareBoard(record: WalletRecord, amount: UInt64?, rate: Double, selected: Set<String>,
                      policy: CoinPolicy, fromDeposit: Bool) async throws -> ArkBoardQuote {
        let session = try active()
        guard record.arkBoardTransaction == nil else { throw WalletError.stale }
        try record.requireSettledExits()
        let state = record.arkSnapshot ?? ArkSnapshot()
        let gross: UInt64
        var funding: BoardFundingInfo?
        var keyIndex: UInt32?
        var transaction: TransactionReview?
        if fromDeposit {
            guard let chain = session.onchain else { throw WalletError.unavailable }
            let confirmed = try await chain.balance().confirmedSats
            guard (amount ?? confirmed) <= confirmed else { throw WalletError.insufficientFunds }
            gross = amount ?? confirmed
        } else {
            let engine = try BitcoinWallet(source: record.source, snapshot: record.snapshot, gap: record.gap,
                                           silent: record.silentLedger)
            guard engine.canSign else { throw WalletError.unavailable }
            let expiry: UInt32
            if let height = ArkBoardQuote.expiry(tip: state.tip, lifetime: state.lifetime) { expiry = height }
            else { expiry = try await session.wallet.boardFundingAddress(expiryHeight: nil).expiryHeight }
            let index = try await session.wallet.newAddressWithIndex().index
            keyIndex = index
            let destination = try await session.wallet.legacyBoardFundingAddress(keypairIndex: index, expiryHeight: expiry)
            guard destination.expiryHeight == expiry else { throw WalletError.stale }
            var boardPolicy = policy
            boardPolicy.replaceByFee = false
            let review = try engine.prepare([Recipient(address: destination.address, amount: amount)], rate: rate,
                                            selected: selected, frozen: record.unavailableCoins, policy: boardPolicy)
            gross = try ArkBoardQuote.fundingAmount(review, to: destination.address)
            funding = destination
            transaction = review
        }
        guard gross > 0, gross >= state.boardMinimum, gross <= AmountUnit.maxMoney else { throw WalletError.invalidAmount }
        let fee = try await session.wallet.estimateBoardFee(amountSats: gross)
        guard fee.feeSats < gross, fee.netAmountSats > 0, fee.netAmountSats <= gross else { throw WalletError.invalidAmount }
        let proposal = ArkBoardQuote(funding: funding, transaction: transaction, amount: gross, fee: fee.feeSats,
                                     net: fee.netAmountSats, drain: amount == nil, keyIndex: keyIndex)
        try register(proposal.id)
        return proposal
    }

    private func checkBoard(_ quote: ArkBoardQuote) async throws -> Handles {
        try consume(quote.id)
        try await requireSettledExits()
        let session = try active()
        let live = try await session.wallet.estimateBoardFee(amountSats: quote.amount)
        guard live.feeSats <= quote.fee, live.netAmountSats >= quote.net else { throw WalletError.stale }
        return try active()
    }

    func boardDeposit(_ quote: ArkBoardQuote) async throws -> String {
        let session = try await checkBoard(quote)
        guard let chain = session.onchain, quote.funding == nil, quote.transaction == nil else { throw WalletError.stale }
        let balance = try await chain.balance()
        guard quote.amount <= balance.confirmedSats else { throw WalletError.insufficientFunds }
        _ = try active()
        if quote.drain {
            guard quote.amount == balance.totalSats else { throw WalletError.stale }
            return try await session.wallet.boardAll(expiryHeight: nil).txid
        }
        return try await session.wallet.boardAmount(amountSats: quote.amount, expiryHeight: nil).txid
    }

    func registerBoard(_ quote: ArkBoardQuote, record: WalletRecord) async throws -> (ArkBoardRegistration, ChainSnapshot) {
        let session = try await checkBoard(quote)
        guard let funding = quote.funding, let proposal = quote.transaction, record.arkBoardTransaction == nil,
              funding.expiryHeight > (record.arkSnapshot?.tip ?? 0) else { throw WalletError.stale }
        let engine = try BitcoinWallet(source: record.source, snapshot: record.snapshot, gap: record.gap,
                                           silent: record.silentLedger)
        try engine.validateSpend(proposal, frozen: record.unavailableCoins)
        let signed = try engine.sign(proposal)
        try engine.validateSpend(signed, frozen: record.unavailableCoins)
        let registration = try ArkBoardRegistration(signed: signed, funding: funding)
        guard let psbt = signed.psbt, registration.amount == quote.amount else { throw WalletError.invalidTransaction }
        // Persist revealed change indices before the transaction can leave this device.
        for output in signed.outputs where output.mine {
            let address = try Address(address: output.destination, network: .bitcoin)
            if let derivation = engine.wallet.derivationOfSpk(spk: address.scriptPubkey()) {
                _ = engine.wallet.revealAddressesTo(keychain: derivation.keychain, index: derivation.index)
            }
        }
        let snapshot = try engine.snapshot()
        _ = try active()
        let pending: PendingBoard
        do { pending = try await session.wallet.boardPsbt(psbtBase64: psbt, funding: funding) }
        catch { throw WalletError.paymentUnknown }
        guard pending.txid == signed.txid else { throw WalletError.invalidTransaction }
        return (registration, snapshot)
    }

    func broadcastBoard(_ registration: ArkBoardRegistration,
                        record: WalletRecord) async throws -> (ChainSnapshot, SilentLedger) {
        let session = try active()
        guard record.arkBoardTransaction?.txid == registration.txid,
              (record.arkSnapshot?.tip ?? 0) < registration.expiry else { throw WalletError.stale }
        let transaction = try registration.transaction()
        let engine = try BitcoinWallet(source: record.source, snapshot: record.snapshot, gap: record.gap,
                                           silent: record.silentLedger)
        let inputs = Set(transaction.input().map { $0.previousOutput.identifier })
        guard inputs.isDisjoint(with: record.unavailableCoins(except: .ark(registration.txid))),
              inputs.isSubset(of: Set(engine.coins().map(\.id))) else {
            throw WalletError.stale
        }
        let pending = try await session.wallet.pendingBoards().contains { $0.txid == registration.txid }
        guard try active().wallet === session.wallet else { throw WalletError.stale }
        _ = try await publish(registration.raw, ifPending: pending)
        engine.recordBroadcast(transaction)
        return try (engine.snapshot(), engine.silentLedger)
    }

    func withdrawDeposit(destination: String, amount: UInt64, rate: UInt64) async throws -> String {
        let request = try PaymentRequest.parse(destination)
        guard let chain = try active().onchain, request.rail == .bitcoin, request.payjoin == nil,
              request.amount == nil || request.amount == amount, (1...100_000).contains(rate),
              amount > 0, amount < AmountUnit.maxMoney, try await chain.balance().confirmedSats > amount else {
            throw WalletError.invalidRequest
        }
        _ = try Address(address: request.destination, network: .bitcoin)
        _ = try active()
        do { return try await chain.send(address: request.destination, amountSats: amount, feeRateSatPerVb: rate) }
        catch { throw WalletError.paymentUnknown }
    }
}
