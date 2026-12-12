import BitcoinDevKit
import BreezSdkSpark
import Foundation

/// A Spark SDK handle belongs to a single wallet and connection generation.
/// A late connect must release the native database before another session starts.
actor SparkWallet {
    private var sdk: BreezSdk?
    private var listenerID: String?
    private var initialSyncComplete = false
    private var opening: Task<BreezSdk, Error>?
    private var closed = false
    private var pending = Set<UUID>()
    var depositReviews = SparkClaimBook()

    static func configuration(apiKey: String) throws -> BreezSdkSpark.Config {
        guard !apiKey.trimmed.isEmpty else { throw WalletError.sparkKey }
        var config = BreezSdkSpark.defaultConfig(network: .mainnet)
        config.apiKey = apiKey.trimmed
        config.privateEnabledDefault = true
        config.maxDepositClaimFee = MaxFee(onchain: .networkRecommended(leewaySatPerVbyte: 1), proportionalPpm: 1000)
        config.exitChainAutoFetchEnabled = true
        return config
    }

    func open(phrase: RecoveryPhrase, key: String, directory: URL) async throws {
        guard !closed, sdk == nil, opening == nil, phrase.format == .bip39 else { throw WalletError.unavailable }
        let request = try ConnectRequest(config: Self.configuration(apiKey: key),
                                         seed: .mnemonic(mnemonic: phrase.words, passphrase: phrase.passphrase),
                                         storageDir: directory.path)
        let task = Task { try await BreezSdkSpark.connect(request: request) }
        opening = task
        defer { opening = nil }
        let session = try await task.value
        guard !closed else { throw WalletError.cancelled }
        sdk = session
    }

    func observe(_ changed: @escaping @Sendable () -> Void) async throws {
        let session = try active()
        guard listenerID == nil else { return }
        let id = await session.addEventListener(listener: SparkEvents(changed: changed))
        guard !closed else {
            _ = await session.removeEventListener(id: id)
            throw WalletError.cancelled
        }
        listenerID = id
    }

    func disconnect() async {
        guard !closed else { return }
        closed = true
        pending.removeAll()
        depositReviews = SparkClaimBook()
        let current = sdk
        sdk = nil
        if let current {
            if let listenerID { _ = await current.removeEventListener(id: listenerID) }
            listenerID = nil
            try? await current.disconnect()
        } else if let task = opening, let late = try? await task.value {
            try? await late.disconnect()
        }
    }

    func active() throws -> BreezSdk {
        try Task.checkCancellation()
        guard !closed, let sdk else { throw WalletError.offline }
        return sdk
    }

    func register(_ id: UUID) throws {
        guard !closed else { throw WalletError.offline }
        pending.insert(id)
    }

    func consume(_ id: UUID) throws {
        guard pending.remove(id) != nil else { throw WalletError.stale }
    }

    /// A returned response can contain a sync error even if the SDK did not throw.
    func synchronize() async throws {
        initialSyncComplete = false
        let result = try await active().syncWallet(request: SyncWalletRequest())
        _ = try active()
        if let error = result.lastSyncError { throw SparkFailure.sync(error) }
    }

    func refresh(previous: SparkSnapshot, sync: Bool) async throws -> SparkSnapshot {
        let session = try active()
        let full = sync || !initialSyncComplete
        if full { try await synchronize() }
        let info = try await session.getInfo(request: GetInfoRequest(ensureSynced: false))
        guard !info.identityPubkey.isEmpty, previous.identity.isEmpty ||
                info.identityPubkey.caseInsensitiveCompare(previous.identity) == .orderedSame else {
            throw WalletError.invalidKey
        }
        initialSyncComplete = info.lastSyncError == nil
        guard info.balanceSats <= AmountUnit.maxMoney, info.recoverableFundsSats <= AmountUnit.maxMoney else {
            throw WalletError.invalidAmount
        }
        var result = previous
        result.identity = info.identityPubkey
        result.available = info.balanceSats
        result.recoverable = info.recoverableFundsSats
        result.partial = info.lastSyncError != nil
        var tokens = info.tokenBalances.values.map { SparkToken(metadata: $0.tokenMetadata, balance: $0.balance) }
        for var known in previous.tokens where !tokens.contains(where: { $0.id == known.id }) {
            known.units = "0"
            tokens.append(known)
        }
        result.tokens = tokens.sorted { $0.ticker.localizedCaseInsensitiveCompare($1.ticker) == .orderedAscending }
        do {
            let started = Date()
            result.payments = try await SparkHistory.load(previous: previous, full: full, now: started) { offset, limit, from in
                let request = ListPaymentsRequest(fromTimestamp: from, offset: offset, limit: limit, sortAscending: false)
                let response = try await session.listPayments(request: request)
                return try response.payments.map(SparkSnapshot.activity)
            }
            result.historyUpdated = started
        } catch { result.partial = true }
        do {
            let pending = try await session.listUnclaimedDeposits(request: ListUnclaimedDepositsRequest())
            result.deposits = pending.deposits.map(SparkDeposit.init).filter {
                $0.status != .claimed && !$0.wasCredited(in: result.payments)
            }
        } catch { result.partial = true }
        if let receipt = result.lightning,
           (receipt.expiry ?? .distantPast) <= Date() || receipt.isPaid(in: result.payments) {
            result.lightning = nil
        }
        _ = try active()
        return result
    }

    func token(_ identifier: String) async throws -> SparkToken {
        let id = try SparkToken.validate(identifier)
        let response = try await active().getTokensMetadata(request: GetTokensMetadataRequest(tokenIdentifiers: [id]))
        guard let token = response.tokensMetadata.first(where: { $0.identifier == id }), token.decimals <= 38 else {
            throw WalletError.invalidAddress
        }
        return SparkToken(metadata: token, balance: 0)
    }

    func receive(kind: SparkReceiveKind, amount: String?, token: SparkToken?, memo: String) async throws -> SparkReceipt {
        let session = try active()
        let units = try amount.map { try SparkToken.number($0) }
        let method: ReceivePaymentMethod
        guard memo.utf8.count <= 639 else { throw WalletError.invalidRequest }
        switch kind {
        case .address: method = .sparkAddress
        case .invoice:
            method = .sparkInvoice(amount: units, tokenIdentifier: token?.id, expiryTime: nil,
                                   description: memo.trimmed.nonempty, senderPublicKey: nil)
        case .bitcoin:
            guard token == nil else { throw WalletError.invalidAmount }
            method = .bitcoinAddress(newAddress: true)
        case .lightning:
            guard token == nil else { throw WalletError.invalidAmount }
            let sats = try amount.map { try AmountUnit.sats.parse($0) }
            method = .bolt11Invoice(description: memo, amountSats: sats, expirySecs: 3600, paymentHash: nil,
                                    receiverIdentityPublicKey: nil, preimage: nil)
        }
        let response = try await session.receivePayment(request: ReceivePaymentRequest(paymentMethod: method))
        let fee = String(describing: response.fee)
        var text = response.paymentRequest
        var expires: Date?
        switch kind {
        case .lightning:
            let invoice = try Bolt11(text)
            guard invoice.amountMsat == amount.flatMap(UInt64.init).map({ $0 * 1000 }) else {
                throw WalletError.invalidRequest
            }
            expires = invoice.expires
        case .bitcoin:
            let parsed = try PaymentRequest.parse(text)
            guard parsed.rail == .bitcoin else { throw WalletError.invalidAddress }
            text = try Address(address: parsed.destination, network: .bitcoin).description
        case .invoice:
            guard case .sparkInvoice(let invoice) = try await session.parse(input: text),
                  invoice.network == .bitcoin, invoice.tokenIdentifier == token?.id, invoice.amount == units else {
                throw WalletError.invalidRequest
            }
            expires = invoice.expiryTime.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        case .address:
            guard case .sparkAddress(let address) = try await session.parse(input: text), address.network == .bitcoin else {
                throw WalletError.invalidAddress
            }
        }
        return SparkReceipt(request: text, fee: fee, expiry: expires)
    }
}
