#if os(iOS)
import SwiftUI

extension WalletModel {
    var sparkKey: String {
        if let configured = preferences.sparkAPIKey.trimmed.nonempty { return configured }
        let bundled = Bundle.main.object(forInfoDictionaryKey: "IbisSparkAPIKey") as? String ?? ""
        return bundled.hasPrefix("$(") ? "" : bundled.trimmed
    }

    var sparkToken: SparkToken? {
        sparkState.tokens.first { $0.id == sparkAsset }
    }

    func chooseSparkAsset(_ id: String?) {
        sparkAsset = id
        layerDraft.use(preferences.layerUnit, tokenID: id)
        balance = sparkState.balance(token: sparkToken)
    }

    func saveSpark(_ state: SparkSnapshot, synced: Bool = false) {
        guard rail == .spark, !lockedWallet else { return }
        sparkState = state
        if sparkAsset != nil && sparkToken == nil {
            chooseSparkAsset(nil)
        } else {
            balance = state.balance(token: sparkToken)
        }
        updateWallet {
            $0.sparkSnapshot = state
            if synced {
                $0.reconcileSparkHistory(state.payments)
                if !state.partial { $0.lastSync = Date() }
            }
        }
    }

    func connectSpark(recoveringAt attempt: ContinuousClock.Instant? = nil) {
        guard let session, let current, rail == .spark, availableRails.contains(.spark), !lockedWallet, !spending, !status.working,
              let phrase = current.source.recovery, phrase.format == .bip39 else { return }
        let key = sparkKey
        guard !key.isEmpty else { report(WalletError.sparkKey); return }
        disconnect()
        let wallet = SparkWallet()
        spark = wallet
        let epoch = networkID
        status = .connecting
        networkTask = Task {
            do {
                await disconnectTask?.value
                guard networkID == epoch else { return }
                let folder = try await vault.providerDirectory(for: current.id, rail: .spark, session: session)
                guard networkID == epoch else { return }
                try await wallet.open(phrase: phrase, key: key, directory: folder)
                guard networkID == epoch else { return }
                try await wallet.observe { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.networkID == epoch, self.rail == .spark,
                              self.foreground || self.allowBackgroundWork else { return }
                        self.scheduleSync(block: false)
                    }
                }
                guard networkID == epoch else { return }
                status = .syncing
                let state = try await wallet.refresh(previous: sparkState, sync: true)
                guard networkID == epoch else { return }
                saveSpark(state, synced: true)
                let observer = SparkNetworkWatch(model: self, lastAttempt: attempt)
                sparkWatch = observer
                observer.start()
                status = .online
            } catch {
                guard networkID == epoch else { return }
                await wallet.disconnect()
                guard networkID == epoch else { return }
                spark = nil
                status = .failed
                report(SparkFailure.message(for: error, fallback: .sparkConnection))
            }
        }
    }

    func syncSpark(force: Bool = true) {
        guard let spark, status == .online, !spending, !committing else { return }
        let epoch = networkID
        status = .syncing
        networkTask = Task {
            do {
                let state = try await spark.refresh(previous: sparkState, sync: force)
                guard epoch == networkID else { return }
                saveSpark(state, synced: true)
                status = .online
                sparkWatch?.refreshed(success: !state.partial, explicit: force)
            } catch {
                guard epoch == networkID else { return }
                let problem = SparkFailure.message(for: error, fallback: .sparkConnection)
                if problem == .invalidKey {
                    disconnect()
                    report(problem)
                    return
                }
                status = .online
                if sparkWatch?.refreshed(success: false, explicit: force) == true { return }
                if force { report(problem) }
            }
        }
    }

    func sparkAmount(_ units: String, token: SparkToken?, hidden: Bool = true) -> String {
        if hidden && preferences.hidden { return "••••••" }
        if let token { return token.format(units) }
        guard let sats = UInt64(units) else { return "—" }
        return preferences.layerUnit.format(sats) + " " + preferences.layerUnit.rawValue
    }

    func sparkUnits(_ text: String, token: SparkToken?) throws -> String? {
        guard !text.trimmed.isEmpty else { return nil }
        if let token { return try String(describing: token.parse(text)) }
        return try String(preferences.layerUnit.parse(text))
    }

    func performSparkAction(epoch: UUID, _ action: @escaping (SparkWallet) async throws -> Void) {
        guard let spark, networkID == epoch, rail == .spark, !lockedWallet, !spending, status == .online else {
            report(WalletError.stale)
            return
        }
        spending = true
        Task {
            do { try await action(spark) }
            catch { if networkID == epoch { report(error as? WalletError ?? WalletError.paymentUnknown) } }
            spending = false
            if networkID == epoch { syncSpark(force: false) }
        }
    }
}
#endif
