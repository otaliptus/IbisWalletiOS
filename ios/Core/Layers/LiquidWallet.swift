#if os(iOS)
import Foundation
import LiquidWalletKit

/// Android stores both chains' frozen coins as lowercase txid:vout.
/// LWK's outpoint display format may include an Elements network prefix.
private extension LiquidWalletKit.OutPoint {
    var walletReference: String { "\(txid().description.lowercased()):\(vout())" }
}

/// LWK reads and writes this in-memory store. A snapshot travels through the same authenticated
/// save path as the Bitcoin wallet instead of persisting an unprotected descriptor database.
private final class LiquidStore: ForeignStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data]

    init(_ values: [String: Data]) { self.values = values }
    func get(key: String) throws -> Data? { lock.withLock { values[key] } }
    func put(key: String, value: Data) throws { lock.withLock { values[key] = value } }
    func remove(key: String) throws { lock.withLock { values[key] = nil } }
    func snapshot() -> [String: Data] { lock.withLock { values } }
}

actor LiquidWallet {
    private let network = LiquidWalletKit.Network.mainnet()
    private let wallet: Wollet
    private let store: LiquidStore
    private let gap: UInt32
    private let phrase: RecoveryPhrase?
    private var client: LiquidWalletKit.ElectrumClient?
    private var tunnel: ElectrumTunnel?
    private var peer: (settings: ElectrumServer, route: Route)?
    private var generation = UUID()
    private var height: UInt32 = 0

    static func validate(_ text: String) throws -> WolletDescriptor {
        guard text.utf8.count <= 65_536 else { throw WalletError.invalidKey }
        let descriptor = try WolletDescriptor(descriptor: text)
        guard descriptor.isMainnet() else { throw WalletError.invalidKey }
        return descriptor
    }

    init(record: WalletRecord) throws {
        let descriptor: WolletDescriptor
        switch record.source {
        case .liquid(let external):
            descriptor = try Self.validate(external)
            phrase = nil
        case .mnemonic(let recovery, _, _) where recovery.format == .bip39:
            phrase = recovery
            if recovery.passphrase.isEmpty {
                descriptor = try Signer(mnemonic: Mnemonic(s: recovery.words), network: network).wpkhSlip77Descriptor()
            } else {
                descriptor = try Self.validate(LiquidAsset.passphraseDescriptor(recovery))
            }
        default: throw WalletError.unavailable
        }
        let storage = LiquidStore(record.liquidStore ?? [:])
        store = storage
        gap = min(5000, max(1, record.liquidGap ?? record.gap))
        wallet = try Wollet.withCustomStore(network: network, descriptor: descriptor, store: ForeignStoreLink(store: storage))
    }

    func connect(_ server: ElectrumServer, route: Route) async throws {
        let endpoint = try server.endpoint()
        guard route.proxy != nil || (!server.onion && !server.useTor) else { throw WalletError.network }
        disconnect()
        let session = generation
        let probe = ElectrumWatch(settings: server, route: route, genesis: network.genesisHash(), hashes: [])
        try await probe.verifyNetwork()
        try Task.checkCancellation()
        guard session == generation else { throw CancellationError() }
        do {
            let url: String
            if route.proxy != nil || server.useSsl {
                let bridge = try ElectrumTunnel(server: server, route: route)
                tunnel = bridge
                let port = try await bridge.start()
                guard session == generation else { throw CancellationError() }
                url = "tcp://127.0.0.1:\(port)"
            } else { url = endpoint }
            try Task.checkCancellation()
            let client = try LiquidWalletKit.ElectrumClient.fromUrl(electrumUrl: url)
            try client.ping()
            height = try client.tip().height()
            self.client = client
            peer = (server, route)
        } catch {
            disconnect()
            throw error
        }
    }

    /// The confidential address is converted locally to its script. Only the
    /// Electrum script hash is sent to the already verified Liquid endpoint.
    func watch(addresses: [String]) throws -> ElectrumWatch {
        guard let peer else { throw WalletError.offline }
        let hashes = try addresses.prefix(64).map { value -> String in
            let address = try LiquidWalletKit.Address(s: value)
            guard address.network().isMainnet() else { throw WalletError.invalidAddress }
            return Data(Cryptography.sha256(address.scriptPubkey().bytes()).reversed()).hex
        }
        return ElectrumWatch(settings: peer.settings, route: peer.route, genesis: network.genesisHash(), hashes: hashes)
    }

    func disconnect() {
        generation = UUID()
        peer = nil
        client = nil
        tunnel?.close()
        tunnel = nil
    }

    func sync(index: UInt32, reserved: Set<String> = []) throws -> LiquidSnapshot {
        guard let client else { throw WalletError.offline }
        guard index < LiquidReceiveAddress.indexLimit else { throw WalletError.invalidAddress }
        height = try client.tip().height()
        var target = max(index, try wallet.address(index: nil).index()) + gap - 1
        while true {
            try Task.checkCancellation()
            guard target < 1_005_000 else { throw WalletError.invalidAddress }
            if let update = try client.fullScanToIndex(wollet: wallet, index: target) {
                try wallet.applyUpdate(update: update)
            }
            let last = try wallet.txos().map { $0.wildcardIndex() }.max()
            guard let last, last < 1_000_000, last + gap > target else { break }
            target = last + gap
        }
        let fresh = try receivingAddress(reserved: reserved)
        return try snapshot(index: fresh.index)
    }

    func receivingAddress(from start: UInt32 = 0, reserved: Set<String>) throws -> LiquidReceiveAddress {
        let used = Set(try wallet.txos().compactMap { item in
            item.extInt() == .external ? item.wildcardIndex() : nil
        })
        return try LiquidReceiveAddress.firstUnused(from: start, used: used, reserved: reserved, derive: address)
    }

    func initialSnapshot(preferred: UInt32, reserved: Set<String>) throws -> LiquidSnapshot {
        let fresh = try receivingAddress(from: preferred, reserved: reserved)
        return try snapshot(index: fresh.index)
    }

    func address(_ index: UInt32) throws -> String {
        guard index < LiquidReceiveAddress.indexLimit else { throw WalletError.invalidAddress }
        return try wallet.address(index: index).address().description
    }

    func addresses(group: WalletAddressGroup, count: Int? = nil, asset: String, revealed: UInt32 = 0) throws -> [AddressEntry] {
        try LiquidAddressBook(wallet: wallet).rows(group: group, count: count, asset: asset, gap: gap, revealed: revealed)
    }

    func snapshot(index: UInt32) throws -> LiquidSnapshot {
        let descriptor = try wallet.descriptor().description
        let address = try address(index)
        let coins = try wallet.utxos().map { item in
            LiquidCoin(id: item.outpoint().walletReference, asset: item.unblinded().asset(), amount: item.unblinded().value(),
                       address: item.address().description, confirmed: item.height() != nil, index: item.wildcardIndex(),
                       change: item.extInt() == .internal)
        }
        var history = [Activity]()
        for payment in try wallet.transactions() {
            for (asset, amount) in payment.balance() {
                let timestamp = payment.timestamp().map { Date(timeIntervalSince1970: TimeInterval($0)) }
                let tx = payment.tx()
                history.append(Activity(id: payment.txid().description, rail: .liquid, delta: amount, fee: payment.fee(),
                                        timestamp: timestamp, height: payment.height(), pending: payment.height() == nil,
                                        memo: payment.type(), asset: asset, bytes: tx.bytes()))
            }
        }
        return try LiquidSnapshot(descriptor: descriptor, address: address, index: index, height: height,
                                  coins: coins, assets: wallet.balance(), history: history, store: store.snapshot())
    }

    func prepare(_ recipients: [LiquidRecipient], rate: Double, selected: Set<String>,
                 frozen: Set<String>, confirmedOnly: Bool) throws -> LiquidReview {
        guard (1...250).contains(recipients.count), (0.1...25).contains(rate) else { throw WalletError.invalidAmount }
        let builder = network.txBuilder()
        let available = try wallet.utxos()
        let spendable = available.filter {
            let id = $0.outpoint().walletReference
            return !frozen.contains(id) && (!confirmedOnly || $0.height() != nil) &&
                (selected.isEmpty || selected.contains(id))
        }
        guard !spendable.isEmpty, selected.isEmpty || selected.count == spendable.count else {
            throw WalletError.coinSelection
        }
        if spendable.count != available.count || !selected.isEmpty {
            try builder.setWalletUtxos(utxos: spendable.map { $0.outpoint() })
        }
        for item in recipients {
            let destination = try LiquidWalletKit.Address(s: item.address)
            guard destination.network().isMainnet(), Data(hex: item.asset)?.count == 32 else { throw WalletError.invalidAddress }
            if let amount = item.amount {
                guard amount > 0 else { throw WalletError.invalidAmount }
                if !destination.isBlinded() {
                    try builder.addExplicitRecipient(address: destination, satoshi: amount, asset: item.asset)
                } else if item.asset == LiquidAsset.bitcoin {
                    try builder.addLbtcRecipient(address: destination, satoshi: amount)
                } else { try builder.addRecipient(address: destination, satoshi: amount, asset: item.asset) }
            } else {
                guard item.asset == LiquidAsset.bitcoin, recipients.count == 1 else { throw WalletError.invalidAmount }
                try builder.drainLbtcWallet()
                if destination.isBlinded() { try builder.drainLbtcTo(address: destination) }
                else { try builder.drainLbtcToExplicit(address: destination) }
            }
        }
        try builder.feeRate(rate: Float(rate * 1000))
        let pset = try builder.finish(wollet: wallet)
        let result = try inspect(pset)
        let allowed = Set(spendable.map { $0.outpoint().walletReference })
        guard Set(result.inputs).isSubset(of: allowed) else { throw WalletError.stale }
        // Match outputs individually so duplicate recipients cannot share a single output.
        var outputs = pset.outputs()
        for recipient in recipients {
            let script = try LiquidWalletKit.Address(s: recipient.address).scriptPubkey().bytes()
            guard let index = outputs.firstIndex(where: { output in
                output.scriptPubkey().bytes() == script && output.asset() == recipient.asset &&
                    (recipient.amount == nil || output.amount() == recipient.amount)
            }) else { throw WalletError.invalidTransaction }
            outputs.remove(at: index)
        }
        return result
    }

    func decode(_ file: Data) throws -> LiquidReview {
        let document = try TransactionFile(file)
        guard document.kind == .pset else { throw WalletError.invalidTransaction }
        let pset = try Pset(base64: document.bytes.base64EncodedString())
        let review = try inspect(pset)
        // Restoring a saved, signed proposal must preserve the option to broadcast it.
        guard (try? wallet.finalize(pset: pset)) != nil else { return review }
        return try finalize(pset, against: review)
    }

    private func inspect(_ pset: Pset, signed: LiquidWalletKit.Transaction? = nil) throws -> LiquidReview {
        let details = try wallet.psetDetails(pset: pset)
        let inputs = pset.inputs()
        let references = inputs.map {
            LiquidWalletKit.OutPoint.fromParts(txid: $0.previousTxid(), vout: $0.previousVout()).walletReference
        }
        guard !details.hasNonDefaultSighash(), !inputs.isEmpty, Set(references).count == references.count,
              inputs.allSatisfy({ $0.issuance() == nil }) else { throw WalletError.invalidTransaction }
        let payment = details.balance()
        let recipients = try payment.recipients().map { item -> LiquidRecipient in
            guard let address = item.address(), let asset = item.asset(), let amount = item.value(), amount > 0 else {
                throw WalletError.invalidTransaction
            }
            return LiquidRecipient(address: address.description, asset: asset, amount: amount)
        }
        let outputs = details.outputs()
        let fees = outputs.filter { $0.isFee() }
        guard !outputs.isEmpty, fees.count == 1, fees.first?.asset() == LiquidAsset.bitcoin,
              fees.first?.satoshi() == payment.fee(), payment.fee() > 0,
              outputs.contains(where: { !$0.isFee() }),
              outputs.filter({ !$0.isFee() && !$0.isOwned() }).count == recipients.count,
              outputs.allSatisfy({ $0.isFullyConfidential() || $0.isFullyExplicit() }) else {
            throw WalletError.invalidTransaction
        }
        let unsigned = try pset.extractTx()
        guard payment.fee() <= UInt64(unsigned.discountVsize() + UInt32(inputs.count) * 110) * 25 else {
            throw WalletError.invalidAmount
        }
        let identifier = try pset.uniqueId().description
        return LiquidReview(identifier: identifier, pset: pset.description, fee: payment.fee(), recipients: recipients,
                            inputs: references, raw: signed?.bytes(), txid: signed?.txid().description)
    }

    func sign(_ review: LiquidReview, frozen: Set<String>) throws -> LiquidReview {
        guard let phrase else { throw WalletError.unavailable }
        guard frozen.isDisjoint(with: review.inputs) else { throw WalletError.stale }
        let pset = try Pset(base64: review.pset)
        let signed: Pset
        if phrase.passphrase.isEmpty {
            let signer = try Signer(mnemonic: Mnemonic(s: phrase.words), network: network)
            signed = try signer.sign(pset: pset)
        } else {
            signed = try Pset(base64: ElementsSigner.sign(review.pset, transaction: pset.extractTx().bytes(), phrase: phrase))
        }
        return try finalize(signed, against: review)
    }

    func combine(_ file: Data, with review: LiquidReview) throws -> LiquidReview {
        let imported = try decode(file)
        guard imported.identifier == review.identifier else { throw WalletError.invalidTransaction }
        let original = try Pset(base64: review.pset)
        let combined = try original.combine(other: Pset(base64: imported.pset))
        return try finalize(combined, against: review)
    }

    private func finalize(_ signed: Pset, against review: LiquidReview) throws -> LiquidReview {
        let finalized = try wallet.finalize(pset: signed)
        let tx = try finalized.extractTx()
        let result = try inspect(signed, signed: tx)
        guard result.identifier == review.identifier, result.fee == review.fee,
              result.inputs == review.inputs, result.recipients == review.recipients,
              tx.fee(policyAsset: LiquidAsset.bitcoin) == result.fee else { throw WalletError.invalidTransaction }
        return result
    }

    func broadcast(_ review: LiquidReview, frozen: Set<String>) throws -> String {
        guard let client, let bytes = review.raw else { throw WalletError.offline }
        let transaction = try LiquidWalletKit.Transaction.fromBytes(bytes: bytes)
        let available = try Set(wallet.utxos().map { $0.outpoint().walletReference })
        guard transaction.txid().description == review.txid, frozen.isDisjoint(with: review.inputs),
              Set(review.inputs).isSubset(of: available) else { throw WalletError.stale }
        let previous = try transaction.inputs().map { input -> TxOut in
            let outpoint = input.outpoint()
            let outputs = try wallet.transaction(txid: outpoint.txid()).tx().outputs()
            guard Int(outpoint.vout()) < outputs.count else { throw WalletError.invalidTransaction }
            return outputs[Int(outpoint.vout())]
        }
        try transaction.verifyTxAmtProofs(utxos: previous)
        let id = try client.broadcast(tx: transaction)
        guard id.description == review.txid else { throw WalletError.invalidTransaction }
        try? record(transaction: bytes)
        return id.description
    }

    /// Optimistically reflect an accepted transaction until the next Electrum scan.
    func record(transaction bytes: Data) throws {
        let transaction = try LiquidWalletKit.Transaction.fromBytes(bytes: bytes)
        try wallet.applyTransaction(tx: transaction)
    }
}
#endif
