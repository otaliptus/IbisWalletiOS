#if os(iOS)
import SwiftUI

extension WalletModel {
    func stopSilentScan() {
        silentGeneration = UUID()
        silentHistoryTask?.cancel()
        silentHistoryTask = nil
        silentRetry?.cancel()
        silentRetry = nil
        silentTask?.cancel()
        silentTask = nil
        scanProgress = nil
        scanError = nil
    }

    var silentEndpoint: String? {
        guard let server else { return nil }
        return try? SilentScanner.approvalID(settings: server.settings, tor: server.route.proxy != nil)
    }

    func restartSilentScan() {
        stopSilentScan()
        guard rail == .bitcoin, !lockedWallet, let record = current,
              let phrase = record.source.recovery, let bitcoin, let server,
              let endpoint = silentEndpoint else { return }
        let ledger = bitcoin.silentLedger
        guard ledger.enabled, ledger.approvedServer == endpoint else { return }

        let tip = balance.height >= SilentLedger.activation ? balance.height : nil
        let generation = silentGeneration
        scanProgress = 0
        silentTask = Task { [weak self] in
            defer {
                if self?.silentGeneration == generation {
                    self?.silentRetry?.cancel()
                    self?.silentRetry = nil
                    self?.silentTask = nil
                    self?.scanProgress = nil
                }
            }
            do {
                try Task.checkCancellation()
                let scanner = try SilentScanner(server: server, receiver: SilentReceiver(phrase: phrase),
                                                start: ledger.startHeight(birthday: record.birthday, tip: tip), ledger: ledger)
                try await scanner.run(tip: tip, onLabels: { [weak self] supported in
                    guard let self, self.silentGeneration == generation else { return }
                    self.silentSupported = true
                    self.silentLabelsSupported = supported
                }) { [weak self] update in
                    guard let self else { throw CancellationError() }
                    try await self.applySilentUpdate(update, scanner: scanner, generation: generation, engine: bitcoin)
                    if update.progress == 1, generation == self.silentGeneration, !bitcoin.silentLedger.pending.isEmpty {
                        self.scheduleSilentRetry(update.retry, scanner: scanner, generation: generation, engine: bitcoin)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                if self?.silentGeneration == generation {
                    self?.scanError = error as? WalletError ?? .network
                    if self?.scanError == .silentUnsupported { self?.silentSupported = false }
                }
            }
        }
    }

    func refreshSilentHistory() {
        guard silentHistoryTask == nil, !lockedWallet, let engine = bitcoin, let server,
              let phrase = current?.source.recovery, let endpoint = silentEndpoint else { return }
        let ledger = engine.silentLedger
        guard ledger.approvedServer == endpoint, !ledger.coins.isEmpty || !ledger.pending.isEmpty else { return }
        let generation = silentGeneration
        let revision = engine.silentRevision
        silentHistoryTask = Task { [weak self] in
            defer { if self?.silentGeneration == generation { self?.silentHistoryTask = nil } }
            do {
                let scanner = try SilentScanner(server: server, receiver: SilentReceiver(phrase: phrase),
                                                start: ledger.startHeight(birthday: nil), ledger: ledger)
                let updated = try await scanner.refreshKnownOutputs()
                guard let self, !Task.isCancelled, self.silentGeneration == generation, self.bitcoin === engine,
                      engine.silentRevision == revision, !self.lockedWallet, updated != ledger else { return }
                try engine.attachSilentLedger(updated)
                self.balance = engine.balance()
                self.updateWallet { $0.silentLedger = updated }
                self.reconcileSelectedCoins()
                self.trackPayments()
            } catch {
                // Retry history on the next sync without restarting a live scan.
            }
        }
    }

    private func scheduleSilentRetry(_ retry: SilentUpdate, scanner: SilentScanner, generation: UUID,
                                     engine: BitcoinWallet) {
        guard silentRetry == nil else { return }
        silentRetry = Task { [weak self] in
            defer { if self?.silentGeneration == generation { self?.silentRetry = nil } }
            var delay = 30
            while !Task.isCancelled, self?.silentGeneration == generation, !engine.silentLedger.pending.isEmpty {
                do {
                    try await Task.sleep(for: .seconds(delay))
                    guard let self, self.silentGeneration == generation, !engine.silentLedger.pending.isEmpty else { return }
                    try await self.applySilentUpdate(retry, scanner: scanner, generation: generation, engine: engine)
                } catch is CancellationError { return }
                catch { /* Retry temporary lookup failures while the subscription is active. */ }
                delay = min(delay * 2, 900)
            }
        }
    }

    private func applySilentUpdate(_ update: SilentUpdate, scanner: SilentScanner,
                                   generation: UUID, engine: BitcoinWallet) async throws {
        while generation == silentGeneration && bitcoin === engine && !lockedWallet {
            try Task.checkCancellation()
            let revision = engine.silentRevision
            let state = try await scanner.process(update, prior: engine.silentLedger, tip: balance.height)
            guard generation == silentGeneration, bitcoin === engine, !lockedWallet else { return }
            // A broadcast can reserve a coin while its history is being fetched.
            // Reconcile against that newer reservation before updating the balance.
            guard engine.silentRevision == revision else { continue }
            try engine.attachSilentLedger(state)
            balance = engine.balance()
            updateWallet { $0.silentLedger = state }
            reconcileSelectedCoins()
            if update.progress == 1 { trackPayments() }
            scanProgress = update.progress
            return
        }
        throw CancellationError()
    }

    /// Changing the start for an inactive wallet is an offline preference.
    /// It never opens a connection or implicitly approves a scan server.
    func setSilentStart(_ selection: SilentScanStart, for id: UUID, tip: UInt32?) async throws {
        guard !spending, let index = profile.wallets.firstIndex(where: { $0.id == id }),
              !isLocked(profile.wallets[index]), profile.wallets[index].source.recovery != nil else {
            throw WalletError.stale
        }
        if current?.id == id, bitcoin != nil {
            try await updateSilentLedger { try $0.chooseStart(selection, tip: tip) }
        } else {
            var next = profile
            var ledger = next.wallets[index].silentLedger ?? SilentLedger()
            try ledger.chooseStart(selection, tip: tip)
            next.wallets[index].silentLedger = ledger
            try await commit(next)
        }
    }

    func updateSilentLedger(_ change: (inout SilentLedger) throws -> Void) async throws {
        guard let bitcoin, !lockedWallet, let current, !spending else { throw WalletError.stale }
        var state = bitcoin.silentLedger
        try change(&state)
        var next = profile
        guard let i = next.wallets.firstIndex(where: { $0.id == current.id }) else { throw WalletError.stale }
        next.wallets[i].silentLedger = state
        stopSilentScan()
        do { try await commit(next) }
        catch {
            if self.bitcoin === bitcoin { restartSilentScan() }
            throw error
        }
        guard self.bitcoin === bitcoin else { throw WalletError.stale }
        try bitcoin.attachSilentLedger(state)
        balance = bitcoin.balance()
        reconcileSelectedCoins()
        restartSilentScan()
    }
}
#endif
