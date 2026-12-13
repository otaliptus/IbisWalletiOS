#if os(iOS)
import SwiftUI

extension WalletModel {
    var hasVerifiedArk: Bool {
        guard let current, rail == .ark, !lockedWallet, let verifiedArk else { return false }
        return verifiedArk == ArkSessionIdentity(current, state: arkState)
    }

    func saveArk(_ state: ArkSnapshot, synced: Bool = false) {
        guard rail == .ark, !lockedWallet else { return }
        if synced, let current { verifiedArk = ArkSessionIdentity(current, state: state) }
        arkState = state
        balance = state.walletBalance
        updateWallet {
            $0.arkSnapshot = state
            $0.arkGeneratedHere = nil
            if synced, state.exitSafety?.unknown == false { $0.arkExitRegistrationPending = nil }
            $0.recordArkKey(state.index)
            $0.recordArkFunding(state.boards.map(\.id))
            if synced { $0.lastSync = Date() }
        }
    }

    /// Critical checkpoints are written to the open profile before the next SDK call.
    func commitArk(_ wallet: ArkWallet, update: (inout WalletRecord) -> Void) async throws {
        var next = profile
        guard wallet === ark, rail == .ark, !lockedWallet,
              let index = next.wallets.firstIndex(where: { $0.id == next.currentID }) else { throw WalletError.stale }
        update(&next.wallets[index])
        try await commit(next)
        guard wallet === ark, current?.id == next.currentID else { throw WalletError.stale }
    }

    func connectArk() {
        guard let session, let current, rail == .ark, availableRails.contains(.ark), !lockedWallet, !spending, !status.working,
              let phrase = current.source.recovery, phrase.format == .bip39 else { return }
        let plan: ArkEsploraPlan
        do { plan = try ArkEsploraPlan(preferences) }
        catch { report(error); return }
        disconnect()
        let wallet = ArkWallet()
        ark = wallet
        let epoch = networkID
        status = plan.onion ? .tor : .connecting
        networkTask = Task {
            var startedRelay: ArkEsploraRelay?
            do {
                await disconnectTask?.value
                guard networkID == epoch else { return }
                let route = try await router.route(tor: plan.onion)
                guard networkID == epoch else { return }
                status = .connecting
                let selected = try await plan.select(probe: ArkEsploraPlan.reachable)
                guard networkID == epoch else { return }
                let folder = try await vault.arkDirectory(for: current, session: session)
                guard networkID == epoch else { return }
                let relay = try plan.onion ? ArkEsploraRelay(upstream: selected, route: route) : nil
                startedRelay = relay
                let base = try await relay?.start() ?? selected.absoluteString
                guard networkID == epoch else { relay?.close(); return }
                let endpoints = try ArkEndpoints(server: plan.server, explorer: base)
                startedRelay = nil
                try await wallet.open(phrase: phrase, endpoints: endpoints, directory: folder, birthday: current.birthday,
                                      history: ArkKeyHistory(record: current), relay: relay)
                guard networkID == epoch else { return }
                activeArkExplorer = selected.absoluteString
                if !plan.onion { profile.preferences.lastArkEsplora = selected.absoluteString }
                status = .syncing
                try await refreshArk(wallet, force: true)
                guard networkID == epoch else { return }
                status = .online
                arkHeartbeat = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(60)) } catch { return }
                        guard let self, self.networkID == epoch else { return }
                        self.syncArk()
                    }
                }
            } catch {
                startedRelay?.close()
                guard networkID == epoch else { return }
                await wallet.disconnect()
                await router.stop()
                guard networkID == epoch else { return }
                ark = nil
                activeArkExplorer = nil
                status = .failed
                report(error as? WalletError ?? WalletError.network)
            }
        }
    }

    func syncArk(force: Bool = true) {
        guard let ark, status == .online, !spending, !committing else { return }
        let epoch = networkID
        status = .syncing
        networkTask = Task {
            defer { if epoch == networkID { status = .online } }
            do { try await refreshArk(ark, force: force) }
            catch { if epoch == networkID { report(error as? WalletError ?? WalletError.network) } }
        }
    }

    private func refreshArk(_ wallet: ArkWallet, force: Bool) async throws {
        let state = try await wallet.refresh(previous: arkState, sync: force)
        guard wallet === ark else { return }
        saveArk(state, synced: true)
        guard !state.partial, state.recovery?.complete != false else { return }
        if force {
            await automaticallyBoard(wallet)
            guard wallet === ark else { return }
            if !arkState.partial { try await automaticallyRenew(wallet, state: arkState) }
        }
        if wallet === ark, current?.autoBackupArk == true, !writingArkBackup {
            do { try await writeArkSnapshot(force: false) }
            catch { if wallet === ark { arkBackupFailed = true } }
        }
    }

    private func automaticallyRenew(_ wallet: ArkWallet, state: ArkSnapshot) async throws {
        arkNeedsAttention = false
        guard current?.autoRefreshArk == true, !spending, !state.autoRefreshCoins.isEmpty else { return }
        guard preferences.spendPin == nil, !preferences.biometricSpend else { arkNeedsAttention = true; return }
        var budget = preferences.arkRefreshBudget ?? ArkRefreshBudget()
        guard budget.canAttempt() else { return }
        let coins = state.autoRefreshCoins
        let scheduled = state.scheduledHeight(for: coins)
        do {
            let quote = try await wallet.quoteRefresh(coins, height: scheduled, delegated: true)
            guard wallet === ark, current?.autoRefreshArk == true, !spending,
                  preferences.spendPin == nil, !preferences.biometricSpend else { return }
            try budget.reserve(quote.fee)
            var next = profile
            next.preferences.arkRefreshBudget = budget
            try await commit(next)
            guard wallet === ark, !spending, current?.autoRefreshArk == true else { return }
            spending = true
            defer { spending = false }
            do {
                _ = try await wallet.renew(quote)
                guard wallet === ark else { return }
                profile.preferences.arkRefreshBudget?.lastFailure = false
                save()
            } catch {
                guard wallet === ark else { return }
                profile.preferences.arkRefreshBudget?.lastFailure = true
                save()
                throw error
            }
            let updated = try await wallet.refresh(previous: arkState, sync: false)
            if wallet === ark { saveArk(updated, synced: true) }
        } catch {
            if wallet === ark { arkNeedsAttention = true }
        }
    }

    func performArkAction(epoch: UUID, _ action: @escaping (ArkWallet) async throws -> Void) {
        guard let ark, networkID == epoch, rail == .ark, !lockedWallet, !spending, status == .online else {
            report(WalletError.stale)
            return
        }
        spending = true
        Task {
            do { try await action(ark) }
            catch { if networkID == epoch { report(error as? WalletError ?? WalletError.network) } }
            spending = false
            if networkID == epoch { syncArk(force: false) }
        }
    }

    func rescanArkMailbox(epoch: UUID) {
        guard let session, let record = current, let phrase = record.source.recovery else { return }
        performArkAction(epoch: epoch) { [self] wallet in
            let folder = try await vault.arkDirectory(for: record, session: session)
            guard wallet === ark else { throw WalletError.stale }
            let report = try await wallet.rescan(phrase: phrase, directory: folder, history: ArkKeyHistory(record: record))
            guard wallet === ark else { throw WalletError.stale }
            var next = arkState
            next.recovery = report
            saveArk(next)
        }
    }

    func boardBitcoin(_ quote: ArkBoardQuote, wallet: ArkWallet, label: String? = nil) async throws -> String {
        if quote.funding == nil {
            let txid = try await wallet.boardDeposit(quote)
            guard wallet === ark else { throw WalletError.stale }
            updateWallet { $0.recordArkFunding([txid]) }
            return txid
        }
        guard let current, wallet === ark else { throw WalletError.stale }
        let (registration, snapshot) = try await wallet.registerBoard(quote, record: current)
        try await commitArk(wallet) {
            $0.snapshot = snapshot
            $0.arkBoardTransaction = registration
            $0.recordArkKey(quote.keyIndex)
            $0.recordArkFunding([registration.txid])
            $0.recordTransfer(registration.txid, on: .bitcoin, label: label)
        }
        return try await retryBoard(registration, wallet: wallet)
    }

    func retryBoard(_ registration: ArkBoardRegistration, wallet: ArkWallet) async throws -> String {
        guard let current, wallet === ark else { throw WalletError.stale }
        let (snapshot, ledger) = try await wallet.broadcastBoard(registration, record: current)
        try await commitArk(wallet) {
            $0.snapshot = snapshot
            $0.silentLedger = ledger
            $0.arkBoardTransaction = nil
        }
        return registration.txid
    }

    func sendClaim(_ claim: ArkClaim?, wallet: ArkWallet) async throws -> String {
        if let claim {
            guard current?.arkSignedClaim == nil, let raw = try await wallet.signClaim(claim).raw else {
                throw WalletError.stale
            }
            try await commitArk(wallet) { $0.arkSignedClaim = raw }
        }
        guard wallet === ark, let pending = current?.arkSignedClaim else { throw WalletError.stale }
        let txid = try await wallet.broadcastClaim(pending)
        try await commitArk(wallet) { $0.arkSignedClaim = nil }
        return txid
    }
}
#endif
