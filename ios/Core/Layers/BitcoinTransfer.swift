import BitcoinDevKit
import Foundation

/// A provider withdrawal can use a fresh local address or an explicitly
/// supplied Bitcoin address. Never accept a silent payment or Payjoin URI here.
struct BitcoinTransferTarget {
    let walletID: UUID
    let address: String
    let index: UInt32?

    init(record: WalletRecord, custom: String?, amount: UInt64?) throws {
        walletID = record.id
        if let custom {
            let request = try PaymentRequest.parse(custom)
            guard request.rail == .bitcoin, request.payjoin == nil,
                  request.amount == nil || request.amount == amount else { throw WalletError.invalidRequest }
            address = try Address(address: request.destination, network: .bitcoin).description
            index = nil
            return
        }
        let engine = try record.transferWallet()
        let entry = try engine.freshReceive(from: record.receiveIndex, reserved: record.reservedBitcoinAddresses)
        guard entry.index < 999_999 else { throw WalletError.invalidAddress }
        address = entry.address
        index = entry.index
    }

    /// Check the derivation again after review and save both the reveal and
    /// the next receive index before requesting an irreversible withdrawal.
    func reserve(in record: inout WalletRecord) throws {
        guard record.id == walletID else { throw WalletError.stale }
        guard let index else { return }
        guard record.receiveIndex <= index else { throw WalletError.stale }
        let engine = try record.transferWallet()
        let result = try engine.receive(index: index)
        let reserved = record.reservedBitcoinAddresses
        guard !result.used, address == result.address, !reserved.contains(address) else { throw WalletError.stale }
        let next = try engine.freshReceive(from: index + 1, reserved: reserved)
        record.receiveIndex = next.index
        record.snapshot = try engine.snapshot()
    }
}

extension WalletRecord {
    func transferWallet() throws -> BitcoinWallet {
        guard source.recovery?.format == .bip39 else { throw WalletError.unavailable }
        return try BitcoinWallet(source: source, snapshot: snapshot, gap: gap, silent: silentLedger)
    }

    mutating func recordTransfer(_ id: String, on rail: PaymentRail, label: String?) {
        guard !id.isEmpty, !hiddenIDs(on: rail).contains(id) else { return }
        self[history: rail].transactionSources[id] = .transfer
        if let value = label?.trimmed.nonempty { labels[rail].transactions[id] = value }
    }
}

/// A deposit from this wallet's Bitcoin account to a freshly requested Spark
/// address. The reviewed PSBT binds the selected inputs, destination and fee.
struct SparkFunding {
    let walletID: UUID
    let address: String
    let personal: Bool
    let review: TransactionReview
    let amount: UInt64
    let server: ElectrumServer

    init(record: WalletRecord, address: String, personal: Bool, amount: UInt64?, rate: Double,
         selected: Set<String>, policy: CoinPolicy, server: ElectrumServer) throws {
        guard record.pendingSparkDeposit == nil else { throw WalletError.stale }
        let engine = try record.transferWallet()
        let target = try BitcoinTransferTarget(record: record, custom: address, amount: amount)
        let destination = target.address
        let proposal = try engine.prepare([Recipient(address: destination, amount: amount)], rate: rate,
                                          selected: selected, frozen: record.unavailableCoins, policy: policy)
        let recipient = try Self.recipient(proposal, address: destination)
        guard amount == nil || recipient.amount == amount, proposal.fee != nil else {
            throw WalletError.invalidTransaction
        }
        self.walletID = record.id
        self.address = destination
        self.personal = personal
        self.review = proposal
        self.amount = recipient.amount
        self.server = server
    }

    private static func recipient(_ review: TransactionReview, address: String) throws -> TransferOutput {
        let external = review.outputs.filter { !$0.mine }
        guard external.count == 1, let recipient = external.first, recipient.destination == address,
              recipient.amount > 0 else { throw WalletError.invalidTransaction }
        return recipient
    }

    func sign(in record: inout WalletRecord, label: String?) throws -> PendingSparkDeposit {
        guard record.id == walletID, record.pendingSparkDeposit == nil else { throw WalletError.stale }
        let engine = try record.transferWallet()
        try engine.validateSpend(review, frozen: record.unavailableCoins)
        let signed = try engine.sign(review)
        try engine.validateSpend(signed, frozen: record.unavailableCoins)
        guard signed.finalized, let raw = signed.raw, let fee = signed.fee, signed.fee == review.fee,
              signed.inputs == review.inputs, signed.outputs == review.outputs,
              try Self.recipient(signed, address: address).amount == amount else { throw WalletError.invalidTransaction }
        for output in signed.outputs where output.mine {
            let script = try Address(address: output.destination, network: .bitcoin).scriptPubkey()
            guard let derivation = engine.wallet.derivationOfSpk(spk: script) else { throw WalletError.invalidTransaction }
            _ = engine.wallet.revealAddressesTo(keychain: derivation.keychain, index: derivation.index)
        }
        let pending = PendingSparkDeposit(txid: signed.txid, raw: raw, inputs: Set(signed.inputs), amount: amount,
                                          fee: fee, address: address, personal: personal, label: label?.trimmed.nonempty)
        record.snapshot = try engine.snapshot()
        record.pendingSparkDeposit = pending
        return pending
    }
}

struct PendingSparkDeposit: Codable, Equatable {
    let txid: String
    let raw: Data
    let inputs: Set<String>
    let amount: UInt64
    let fee: UInt64
    let address: String
    let personal: Bool
    let label: String?

    func transaction(for record: WalletRecord) throws -> Transaction {
        let unavailable = record.unavailableCoins(except: .spark(txid))
        guard record.pendingSparkDeposit == self, inputs.isDisjoint(with: unavailable) else { throw WalletError.stale }
        let engine = try record.transferWallet()
        let tx = try Transaction(transactionBytes: raw)
        let review = try TransactionReview(transaction: tx, wallet: engine.wallet)
        let external = review.outputs.filter { !$0.mine }
        guard review.txid == txid, review.finalized, Set(review.inputs) == inputs,
              external.count == 1, external.first?.destination == address, external.first?.amount == amount,
              review.fee == nil || review.fee == fee else { throw WalletError.invalidTransaction }
        try engine.validateSpend(review, frozen: unavailable)
        return tx
    }
}

extension WalletRecord {
    mutating func finishSparkDeposit(_ deposit: PendingSparkDeposit) throws {
        let tx = try deposit.transaction(for: self)
        let engine = try transferWallet()
        engine.recordBroadcast(tx)
        snapshot = try engine.snapshot()
        silentLedger = engine.silentLedger
        settleSparkDeposit(deposit)
    }

    mutating func settleSparkDeposit(_ deposit: PendingSparkDeposit) {
        guard pendingSparkDeposit == deposit else { return }
        recordTransfer(deposit.txid, on: .bitcoin, label: deposit.label)
        if deposit.personal { self[history: .spark].depositAddresses[deposit.txid] = deposit.address }
        pendingSparkDeposit = nil
    }
}
