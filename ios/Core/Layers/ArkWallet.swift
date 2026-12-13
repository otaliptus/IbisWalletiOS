import Bark
import Foundation

struct ArkCredentials {
    let mnemonicOrSeed: String
    let onchainWords: String?

    init(_ phrase: RecoveryPhrase) throws {
        guard phrase.format == .bip39 else { throw WalletError.invalidSeed }
        if phrase.passphrase.isEmpty {
            mnemonicOrSeed = phrase.words
            onchainWords = phrase.words
        } else {
            // Bark's on-chain initializer accepts words only. Opening it without
            // the passphrase would derive a different wallet.
            mnemonicOrSeed = try phrase.seed().hex
            onchainWords = nil
        }
    }
}

struct ArkEndpoints: Equatable {
    let server: String
    let explorer: String

    init(server: String, explorer: String) throws {
        self.server = try Self.checked(server)
        self.explorer = try Self.checked(explorer)
    }

    private static func checked(_ input: String) throws -> String {
        var normalized = input.trimmed
        while normalized.hasSuffix("/") { normalized.removeLast() }
        guard let url = URL(string: normalized), url.query == nil, !normalized.contains("\\"),
              normalized.utf8.count < 4096 else { throw WalletError.invalidAddress }
        try Route.direct.validate(url)
        return normalized
    }

    var config: Bark.Config {
        Bark.Config(serverAddress: server, esploraAddress: explorer, bitcoindAddress: nil,
                    bitcoindCookiefile: nil, bitcoindUser: nil, bitcoindPass: nil,
                    vtxoRefreshExpiryThreshold: nil, vtxoExitMargin: nil, autoRefreshStrategy: .disabled,
                    boardLifetime: nil, htlcRecvClaimDelta: nil, fallbackFeeRate: nil,
                    roundTxRequiredConfirmations: nil, daemonSyncIntervalSecs: nil,
                    offboardRequiredConfirmations: nil, daemonManualSync: true, lightningReceiveClaimRetries: nil,
                    userAgent: "ibis-wallet/5.0", vtxoKeyGapLimit: nil)
    }
}

actor ArkWallet {
    struct Handles {
        let wallet: Bark.Wallet
        let onchain: OnchainWallet?
        let endpoints: ArkEndpoints
        let fingerprint: String
        let initialRecovery: ArkRecovery?
    }

    private var handles: Handles?
    private var explorerRelay: ArkEsploraRelay?
    private var opening: Task<Handles, Swift.Error>?
    private var closing = false
    private var proposals = Set<UUID>()
    var recovery: ArkRecovery?
    var verifyImport = false
    var recoveryGap: UInt32 = 1_024

    func open(phrase: RecoveryPhrase, endpoints: ArkEndpoints, directory: URL, birthday: UInt32?,
              history: ArkKeyHistory, relay: ArkEsploraRelay? = nil) async throws {
        guard !closing, handles == nil, opening == nil else {
            relay?.close()
            throw WalletError.unavailable
        }
        explorerRelay = relay
        let credentials: ArkCredentials
        do { credentials = try ArkCredentials(phrase) }
        catch {
            explorerRelay?.close()
            explorerRelay = nil
            throw error
        }
        let task = Task<Handles, Swift.Error> {
            let onchain: OnchainWallet?
            let config = endpoints.config
            if let words = credentials.onchainWords {
                let folder = directory.appending(path: "onchain", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let wallet = try await OnchainWallet.default(network: .bitcoin, mnemonic: words, config: config, datadir: folder.path)
                let marker = folder.appendingPathComponent("scanned")
                if !FileManager.default.fileExists(atPath: marker.path) {
                    _ = try await wallet.initialScan(birthdayHeight: birthday)
                    try Data("1".utf8).write(to: marker, options: .atomic)
                }
                onchain = wallet
            } else { onchain = nil }
            try Task.checkCancellation()
            let folder = directory.appending(path: "wallet", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let db = folder.appendingPathComponent("db.sqlite")
            let existing = FileManager.default.fileExists(atPath: db.path)
            // Bark resumes checkpointed recovery on sync. Reopening an existing
            // database must never create a second scan or replace the database.
            let scan = history.shouldScan(existing: existing)
            let args = WalletOpenArgs(runDaemon: true, datadir: folder.path, onchain: onchain,
                                      createIfNotExists: !existing, createWithoutServer: false, skipRecovery: !scan)
            let wallet = try await Bark.Wallet.open(network: .bitcoin, mnemonicOrSeed: credentials.mnemonicOrSeed,
                                                     config: config, args: args)
            do {
                let fingerprint = try ArkKeyHistory.verify(fingerprint: wallet.fingerprint(), bound: history.fingerprint)
                let restored = folder.appendingPathComponent("receive-keys-restored")
                if !existing || !FileManager.default.fileExists(atPath: restored.path) {
                    try await history.rebuild(
                        mint: { try await wallet.newAddressWithIndex().index },
                        peek: { try await wallet.peekAddress(index: $0) }
                    )
                    try Data("1".utf8).write(to: restored, options: .atomic)
                }
                let initial = ArkRecovery.opened(wallet.recoveryStatus(), expected: scan, prior: history.recovery)
                return Handles(wallet: wallet, onchain: onchain, endpoints: endpoints,
                               fingerprint: fingerprint, initialRecovery: initial)
            } catch {
                try? await wallet.stopDaemonWait()
                throw error
            }
        }
        opening = task
        defer { opening = nil }
        let result: Handles
        do {
            result = try await task.value
            guard !closing else { throw WalletError.cancelled }
        } catch {
            explorerRelay?.close()
            explorerRelay = nil
            throw error
        }
        handles = result
        recovery = result.initialRecovery
        recoveryGap = history.recoveryGap
        verifyImport = result.wallet.recoveryReport() != nil
    }

    func active() throws -> Handles {
        try Task.checkCancellation()
        guard !closing, let handles else { throw WalletError.offline }
        return handles
    }

    func disconnect() async {
        guard !closing else { return }
        closing = true
        explorerRelay?.close()
        explorerRelay = nil
        proposals.removeAll()
        let current = handles
        handles = nil
        if let current { try? await current.wallet.stopDaemonWait() }
        else if let task = opening {
            task.cancel()
            if let opened = try? await task.value { try? await opened.wallet.stopDaemonWait() }
        }
    }

    func register(_ id: UUID) throws {
        _ = try active()
        proposals.insert(id)
    }

    func consume(_ id: UUID) throws {
        guard proposals.remove(id) != nil else { throw WalletError.stale }
    }

    func refresh(previous: ArkSnapshot, sync: Bool) async throws -> ArkSnapshot {
        let session = try active()
        let wallet = session.wallet
        var state = previous
        state.seedFingerprint = try ArkKeyHistory.verify(fingerprint: session.fingerprint, bound: previous.seedFingerprint)
        state.partial = false
        if sync {
            try await wallet.sync()
            try Task.checkCancellation()
            if let onchain = session.onchain {
                do { _ = try await onchain.sync() } catch { state.partial = true }
            }
            do { try await wallet.syncPendingBoards() } catch { state.partial = true }
            if (try? await wallet.hasPendingExits()) == true { try? await wallet.syncExits() }
            try? await wallet.progressPendingRounds()
            _ = try? await wallet.tryClaimAllLightningReceives(wait: false)
        }
        if let info = await wallet.arkInfo() {
            guard info.network == .bitcoin, state.serverKey.isEmpty || state.serverKey == info.serverPubkey else {
                throw WalletError.invalidKey
            }
            state.server = session.endpoints.server
            state.serverKey = info.serverPubkey
            state.boardMinimum = info.minBoardAmountSats
            state.boardConfirmations = info.requiredBoardConfirmations
            state.lifetime = info.vtxoLifetime
        } else { state.partial = true }
        let balance = try await wallet.balanceSummary()
        guard balance.totalSats <= AmountUnit.maxMoney, balance.spendableSats <= balance.totalSats else {
            throw WalletError.invalidAmount
        }
        state.balance = balance.totalSats
        state.available = balance.spendableSats
        state.pending = balance.pendingSats
        state.needsRefresh = balance.needsRefreshSats
        state.coins = try await wallet.vtxos().map(ArkCoin.init).sorted { $0.expiry < $1.expiry }
        let movements = try await wallet.history().map(ArkMovement.init)
        state.setMovements(movements, previous: previous.movements ?? [])
        state.firstExpiry = try? await wallet.getFirstExpiringVtxoBlockheight()
        state.nextRefresh = try? await wallet.getNextRequiredRefreshBlockheight()
        state.due = (try? await wallet.getVtxosToRefresh().map(\.id)) ?? []
        state.rounds = (try? await wallet.pendingRoundStates().map(ArkRound.init)) ?? previous.rounds
        do {
            state.boards = try await wallet.pendingBoards().map {
                ArkBoard(id: $0.txid, amount: $0.amountSats, vtxo: $0.vtxoId, movement: $0.movementId)
            }
        } catch { state.partial = true }
        do {
            state.exiting = try await wallet.pendingExitsTotalSats()
            state.exits = try await wallet.listAllExits(includeHistory: false, includeTransactions: true)
                .map(ArkExitStatus.init)
            state.exitSafety = try await exitSafety()
        } catch {
            state.exitSafety = .unavailable
            state.partial = true
        }
        state.forfeitSends = (try? await wallet.stuckFailedLightningSends().map(\.paymentHash)) ?? []
        if recovery?.issue == .pending {
            do {
                let pending = try await wallet.pendingRecovery()
                recovery?.updatePending(pending)
            }
            catch { state.partial = true }
        }
        if verifyImport || recovery?.issue == .notApplied {
            recovery?.checkImport(hasLiveFunds: state.balance > 0 || state.pending > 0 || !state.coins.isEmpty)
            verifyImport = false
        }
        state.recovery = recovery
        if let onchain = session.onchain {
            if let summary = try? await onchain.balance() {
                state.onchain = summary.totalSats
                state.confirmed = summary.confirmedSats
            } else { state.partial = true }
            state.tip = (try? await onchain.tipHeight()) ?? 0
        } else {
            state.onchain = nil
            state.confirmed = 0
            let url = session.endpoints.explorer + "/blocks/tip/height"
            if let data = try? await WalletHTTP(route: .direct).get(url),
               let height = UInt32(String(decoding: data, as: UTF8.self).trimmed) { state.tip = height }
        }
        let usedAddresses = Set(movements.flatMap(\.receivedOnAddresses))
        if let index = state.index, !state.address.isEmpty {
            let derived = try await wallet.peekAddress(index: index)
            if usedAddresses.contains(state.address) || derived != state.address {
                state.address = ""
                state.index = nil
            }
        }
        if state.address.isEmpty || state.index == nil {
            let next = try await wallet.newAddressWithIndex()
            state.address = next.address
            state.index = next.index
            if !state.addresses.contains(next.address) { state.addresses.insert(next.address, at: 0) }
        }
        if let invoice = state.invoice, !invoice.settled {
            if (try? await wallet.isInvoicePaid(paymentHash: invoice.id)) == true { state.invoice?.settled = true }
        }
        _ = try active()
        return state
    }

    func address() async throws -> AddressWithIndex { try await active().wallet.newAddressWithIndex() }

    func depositAddress() async throws -> String {
        guard let chain = try active().onchain else { throw WalletError.unavailable }
        let value = try await chain.newAddress()
        let request = try PaymentRequest.parse(value)
        guard request.rail == .bitcoin else { throw WalletError.invalidAddress }
        return request.destination
    }

    func invoice(amount: UInt64, memo: String, index: UInt32, address: String) async throws -> ArkInvoice {
        let wallet = try active().wallet
        guard amount > 0, amount <= AmountUnit.maxMoney, memo.utf8.count <= 639,
              try await wallet.peekAddress(index: index) == address else { throw WalletError.invalidRequest }
        let fees = try await wallet.estimateLightningReceiveFee(amountSats: amount)
        let request = try await wallet.bolt11InvoiceForAddress(amountSats: amount, claimDestination: address,
                                                               description: memo.trimmed.nonempty, token: nil, expirySecs: nil)
        let check = try Bolt11(request.invoice)
        guard request.amountSats == amount, check.amountMsat == amount * 1000, request.paymentHash == check.hash.hex,
              check.expires > Date() else { throw WalletError.invalidRequest }
        return ArkInvoice(id: request.paymentHash, invoice: request.invoice, amount: amount, fee: fees.feeSats, expiry: check.expires)
    }

    func cancelInvoice(_ hash: String) async throws {
        try await active().wallet.cancelLightningReceive(paymentHash: hash)
    }

    func setFrozen(_ coin: ArkCoin, frozen: Bool) async throws {
        let wallet = try active().wallet
        let current = try await ArkCoin(wallet.getVtxoById(vtxoId: coin.id))
        guard current == coin else { throw WalletError.stale }
        if frozen, coin.spendable { try await wallet.lockVtxos(vtxoIds: [coin.id], holder: nil) }
        else if !frozen, coin.manuallyLocked { try await wallet.unlockVtxos(vtxoIds: [coin.id], expectedHolder: nil) }
        else { throw WalletError.unavailable }
    }
}
