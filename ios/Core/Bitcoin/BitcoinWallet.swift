import BitcoinDevKit
import Foundation

struct Activity: Identifiable, Codable, Hashable {
    let id: String
    let rail: PaymentRail
    var delta: Int64
    var fee: UInt64?
    var timestamp: Date?
    var height: UInt32?
    var pending = false
    var failed = false
    var replaceable = false
    var outputs: [TransferOutput] = []
    var memo = ""
    var asset = "BTC"
    var bytes: Data?
    var invoice: String?
    var counterparty: String?
    var failureReason: String?
    var token: SparkToken?
    var tokenUnits: String?
    var tokenFee: String?
    // Token amounts can exceed Int64. Keep their direction separate from
    // the Bitcoin delta and retain the sign on snapshots from older builds.
    var tokenSent: Bool?
    var onchainID: String?
    var onchainOutput: UInt32?

    var sent: Bool { tokenSent ?? (delta < 0) }
    var received: Bool { tokenSent.map { !$0 } ?? (delta > 0) }
    var searchableAmount: String {
        if let token, let tokenUnits { return token.format(tokenUnits) }
        return String(delta.magnitude)
    }
}

struct WalletBalance {
    var total: UInt64 = 0
    var confirmed: UInt64 = 0
    var height: UInt32 = 0
    var coins: [Coin] = []
    var history: [Activity] = []
}

struct Recipient {
    let address: String
    /// nil means drain the remaining eligible balance. Only one drain is allowed.
    let amount: UInt64?
}

/// One instance per open Bitcoin wallet. Network requests are explicit and use a separate transport.
final class BitcoinWallet {
    let wallet: Wallet
    let source: WalletSource
    private(set) var silentLedger = SilentLedger() {
        didSet { silentRevision = UUID() }
    }
    private(set) var silentRevision = UUID()
    let descriptors: DescriptorPair
    let canSign: Bool
    let gap: UInt32
    private let memory: ChainMemory
    private let persister: Persister

    init(source: WalletSource, snapshot: ChainSnapshot? = nil, gap: UInt32 = 20, silent: SilentLedger? = nil) throws {
        guard (1...5000).contains(gap) else { throw WalletError.invalidKey }
        self.gap = gap
        self.source = source
        descriptors = try source.descriptors()
        canSign = source.canSign
        memory = try ChainMemory(snapshot: snapshot)
        persister = Persister.custom(persistence: memory)
        wallet = try descriptors.makeWallet(persister, lookahead: max(25, gap), load: snapshot != nil)
        if let silent { try attachSilentLedger(silent) }
    }

    func attachSilentLedger(_ ledger: SilentLedger) throws {
        guard ledger.coins.isEmpty || source.recovery != nil else { throw WalletError.invalidKey }
        var total: UInt64 = 0
        for item in ledger.spendable {
            guard item.amount <= AmountUnit.maxMoney - total, ScriptKind(item.script) == .p2tr,
                  let bytes = ledger.transactions[item.txid]?.bytes else { throw WalletError.invalidTransaction }
            let previous = try Transaction(transactionBytes: bytes)
            _ = try item.input(previous: previous)
            total += item.amount
            wallet.insertTxout(outpoint: try item.outpoint(), txout: item.txout)
        }
        silentLedger = ledger
    }

    func snapshot() throws -> ChainSnapshot {
        _ = try wallet.persist(persister: persister)
        return try ChainSnapshot(memory.initialize())
    }

    func coins() -> [Coin] {
        let ordinary = descriptorCoins()
        return (ordinary + silentLedger.spendable.map(\.coin)).sorted { $0.value > $1.value }
    }

    private func descriptorCoins() -> [Coin] {
        wallet.listUnspent().map { output in
            let script = output.txout.scriptPubkey
            let address = try? Address.fromScript(script: script, network: .bitcoin)
            return Coin(txid: output.outpoint.txid.description, index: output.outpoint.vout,
                        value: output.txout.value.toSat(), address: address?.description ?? "",
                        script: script.toBytes(), isChange: output.keychain == .internal,
                        confirmed: output.chainPosition.height != nil)
        }.sorted { $0.value > $1.value }
    }

    func balance() -> WalletBalance {
        let amounts = wallet.balance()
        let transactions = wallet.transactions().compactMap { item -> Activity? in
            let tx = item.transaction
            let id = tx.computeTxid()
            guard let details = wallet.txDetails(txid: id) else { return nil }
            let position = item.chainPosition
            return Activity(
                id: id.description, rail: .bitcoin, delta: details.balanceDelta, fee: details.fee?.toSat(),
                timestamp: position.timestamp.map { Date(timeIntervalSince1970: Double($0)) },
                height: position.height, pending: position.height == nil, replaceable: tx.isExplicitlyRbf(),
                outputs: tx.output().map { TransferOutput($0, wallet: wallet) }, bytes: tx.serialize())
        }.sorted { ($0.timestamp ?? .distantPast) > ($1.timestamp ?? .distantPast) }
        let balance = WalletBalance(total: amounts.total.toSat(), confirmed: amounts.confirmed.toSat(),
                                    height: wallet.latestCheckpoint().height, coins: descriptorCoins(), history: transactions)
        return silentLedger.adding(to: balance)
    }

    static func rate(_ satsPerVByte: Double) throws -> FeeRate {
        guard satsPerVByte.isFinite, (0.1...100_000).contains(satsPerVByte) else { throw WalletError.invalidAmount }
        return .fromSatPerKwu(satKwu: UInt64(ceil(satsPerVByte * 250)))
    }

    func prepareStandard(_ recipients: [Recipient], rate: Double, selected: Set<String>,
                 frozen: Set<String>, policy: CoinPolicy) throws -> TransactionReview {
        guard (1...250).contains(recipients.count) else { throw WalletError.invalidRequest }
        let feeRate = try Self.rate(rate)
        let allowed = try policy.eligible(coins(), frozen: frozen, selected: selected, feeRate: rate)
        guard !allowed.isEmpty else { throw WalletError.insufficientFunds }
        let identifiers = Set(allowed.map(\.id))
        let outputs = wallet.listUnspent().map(\.outpoint)
        let sequence: UInt32 = policy.replaceByFee ? 0xfffffffd : 0xfffffffe
        var drain = false
        var total: UInt64 = 0
        var targets = [(Script, UInt64?)]()
        for recipient in recipients {
            guard let address = try? Address(address: recipient.address, network: .bitcoin) else {
                throw WalletError.invalidAddress
            }
            let script = address.scriptPubkey()
            if let value = recipient.amount {
                guard value > 0, value <= AmountUnit.maxMoney - total else { throw WalletError.invalidAmount }
                total += value
                targets.append((script, value))
            } else {
                guard !drain else { throw WalletError.invalidAmount }
                drain = true
                targets.append((script, nil))
            }
        }
        func makeBuilder(silentIDs: Set<String>) throws -> TxBuilder {
            var builder = TxBuilder().feeRate(feeRate: feeRate).setExactSequence(nsequence: sequence)
            if selected.isEmpty {
                builder = builder.unspendable(unspendable: outputs.filter { !identifiers.contains($0.identifier) })
            } else {
                builder = builder.addUtxos(outpoints: outputs.filter { selected.contains($0.identifier) }).manuallySelectedOnly()
            }
            builder = try addingSilentInputs(to: builder, ids: silentIDs, sequence: sequence)
            for (script, value) in targets {
                if let value {
                    builder = builder.addRecipient(script: script, amount: .fromSat(satoshi: value))
                } else {
                    if selected.isEmpty { builder = builder.drainWallet() }
                    builder = builder.drainTo(script: script)
                }
            }
            return builder
        }

        let preferChange = policy.consolidateChange && selected.isEmpty && allowed.contains(where: \.isChange)
        let psbt: Psbt
        if !selected.isEmpty {
            psbt = try finish(try makeBuilder(silentIDs: selected.intersection(identifiers)), preferChange: false)
        } else if drain {
            if preferChange {
                let silentChange = Set(silentLedger.spendable.filter { $0.label == 0 && identifiers.contains($0.id) }.map(\.id))
                do {
                    psbt = try makeBuilder(silentIDs: silentChange).changePolicy(changePolicy: .onlyChange).finish(wallet: wallet)
                } catch CreateTxError.InsufficientFunds, CreateTxError.NoUtxosSelected, CreateTxError.CoinSelection {
                    psbt = try finish(try makeBuilder(silentIDs: identifiers), preferChange: false)
                } catch CreateTxError.OutputBelowDustLimit { throw WalletError.invalidAmount }
                catch { throw WalletError.invalidTransaction }
            } else {
                psbt = try finish(try makeBuilder(silentIDs: identifiers), preferChange: false)
            }
        } else {
            // In automatic selection, avoid forcing foreign Silent Payment UTXOs
            // into spends that descriptor coins can cover on their own.
            let silentPool = silentLedger.spendable
                .filter { identifiers.contains($0.id) }
                .sorted { $0.amount > $1.amount }
            let hasDescriptorCoins = outputs.contains { identifiers.contains($0.identifier) }
            var built: Psbt?
            if hasDescriptorCoins {
                do { built = try finish(try makeBuilder(silentIDs: []), preferChange: preferChange) }
                catch WalletError.insufficientFunds {}
            }
            if built == nil {
                var chosen = Set<String>()
                var lastError: Error = WalletError.insufficientFunds
                for coin in silentPool {
                    chosen.insert(coin.id)
                    do {
                        built = try finish(try makeBuilder(silentIDs: chosen), preferChange: preferChange)
                        break
                    } catch let error as WalletError where error == .insufficientFunds {
                        lastError = error
                    }
                }
                guard let built else { throw lastError }
                psbt = built
            } else {
                psbt = built!
            }
        }
        var review = try TransactionReview(psbt: psbt, wallet: wallet)
        review.requestedRate = rate
        review.knowsRecipients = true
        guard Set(review.inputs).isSubset(of: identifiers), review.fee != nil else { throw WalletError.stale }
        return review
    }

    func addingSilentInputs(to builder: TxBuilder, ids: Set<String>, sequence: UInt32) throws -> TxBuilder {
        var result = builder
        for payment in silentLedger.spendable where ids.contains(payment.id) {
            guard let raw = silentLedger.transactions[payment.txid]?.bytes else { throw WalletError.stale }
            let previous = try Transaction(transactionBytes: raw)
            // BDK expects witness-only satisfaction weight (P2TR key-path: 1 + 1 + 64 = 66 wu),
            // and adds the 164 wu base TxIn header itself.
            result = try result.addForeignUtxoWithSequence(outpoint: payment.outpoint(),
                                                           psbtInput: payment.input(previous: previous),
                                                           satisfactionWeight: 66, sequence: sequence)
        }
        return result
    }

    /// Manual coin control always wins. Automatic selection only widens to receive
    /// outputs when the change outputs cannot cover the payment and its fee.
    private func finish(_ builder: TxBuilder, preferChange: Bool) throws -> Psbt {
        if preferChange {
            do {
                return try builder.changePolicy(changePolicy: .onlyChange).finish(wallet: wallet)
            } catch CreateTxError.InsufficientFunds, CreateTxError.NoUtxosSelected, CreateTxError.CoinSelection {
                // Retry using the original builder, which retains the frozen and dust filters.
            } catch CreateTxError.OutputBelowDustLimit { throw WalletError.invalidAmount }
            catch { throw WalletError.invalidTransaction }
        }
        do { return try builder.finish(wallet: wallet) }
        catch CreateTxError.InsufficientFunds, CreateTxError.NoUtxosSelected, CreateTxError.CoinSelection { throw WalletError.insufficientFunds }
        catch CreateTxError.OutputBelowDustLimit { throw WalletError.invalidAmount }
        catch { throw WalletError.invalidTransaction }
    }

    /// Re-evaluate the exact reviewed inputs after sync, external signing or a wallet switch.
    /// Only a live, unconfirmed parent can make its already-spent inputs eligible for RBF.
    func validateSpend(_ review: TransactionReview, frozen: Set<String>) throws {
        let inputs = Set(review.inputs)
        if review.finalized, let rate = review.requestedRate { try review.validateFee(rate: rate) }
        guard !inputs.isEmpty, frozen.isDisjoint(with: inputs) else { throw WalletError.stale }
        var allowed = Set(coins().map(\.id))
        if let package = review.feePackage {
            let required = coins().filter { $0.txid == package.parent }
            guard review.replacing == nil, !required.isEmpty,
                  required.allSatisfy({ !$0.confirmed && inputs.contains($0.id) }),
                  try feePackage(for: package.parent) == package else { throw WalletError.stale }
        }
        if let original = review.replacing {
            let txid = try Txid.fromString(hex: original)
            guard let parent = wallet.txDetails(txid: txid), parent.chainPosition.height == nil,
                  parent.balanceDelta < 0, let oldFee = parent.fee?.toSat(),
                  let fee = review.fee, fee > oldFee else { throw WalletError.stale }
            let previous = Set(parent.tx.input().map { $0.previousOutput.identifier })
            guard previous.isSubset(of: inputs) else { throw WalletError.stale }
            allowed.formUnion(previous)
        }
        guard inputs.isSubset(of: allowed) else { throw WalletError.stale }
        let tx: Transaction
        if let raw = review.raw { tx = try Transaction(transactionBytes: raw) }
        else if let psbt = review.psbt { tx = try Psbt(psbtBase64: psbt).extractTx() }
        else { throw WalletError.invalidTransaction }
        guard try wallet.calculateFee(tx: tx).toSat() == review.fee else { throw WalletError.stale }
    }

    func sign(_ review: TransactionReview) throws -> TransactionReview {
        guard canSign else { throw WalletError.unavailable }
        if review.inputs.contains(where: { silentLedger.coins[$0] != nil }) { return try signSilent(review) }
        return try review.sign(using: wallet)
    }

    func spendsSilentInput(_ txid: String) -> Bool {
        silentLedger.coins.values.contains { $0.spentBy == txid }
    }

    func recordBroadcast(_ transaction: Transaction, replacing: String? = nil, at date: Date = Date()) {
        if let replacing {
            if let id = try? Txid.fromString(hex: replacing) {
                wallet.applyEvictedTxs(evictedTxs: [EvictedTx(txid: id, evictedAt: UInt64(date.timeIntervalSince1970))])
            }
            silentLedger.evict(replacing)
        }
        if !silentLedger.coins.isEmpty {
            let fee = try? wallet.calculateFee(tx: transaction).toSat()
            silentLedger.record(transaction, height: nil, date: date, fee: fee)
        }
        wallet.applyUnconfirmedTxs(unconfirmedTxs: [UnconfirmedTx(tx: transaction, lastSeen: UInt64(date.timeIntervalSince1970))])
    }
}
