import Bark
import Foundation

extension ArkWallet {
    /// Resume the SDK's durable scan before retrying individual VTXOs. The two
    /// operations share locks and cannot run at the same time.
    func recover(_ ids: [String]) async throws -> ArkRecovery {
        let wallet = try active().wallet
        try await wallet.syncPendingRecovery()
        if let pending = try await wallet.pendingRecovery() {
            let progress = ArkRecovery(pending, issue: .pending)
            recovery = progress
            return progress
        }
        recovery?.updatePending(nil)
        let requested = ArkRecovery.unique(ids.isEmpty ? recovery?.retryIDs ?? [] : ids)
        guard !requested.isEmpty else {
            guard let recovery else { throw WalletError.unavailable }
            return recovery
        }
        guard requested.count <= 5_000, requested.allSatisfy({ $0.utf8.count <= 128 }) else {
            throw WalletError.invalidRequest
        }
        let result = try await wallet.recoverVtxos(vtxoIds: requested, gapLimit: recoveryGap)
        _ = try active()
        let combined = recovery?.merging(result, retried: requested) ?? ArkRecovery(result)
        recovery = combined
        verifyImport = !result.recovered.vtxoIds.isEmpty
        return combined
    }

    /// A manual rescan creates an independent Bark database in the protected
    /// wallet directory. The active database, on-chain wallet and exits stay put.
    func rescan(phrase: RecoveryPhrase, directory: URL, history: ArkKeyHistory) async throws -> ArkRecovery {
        let live = try active()
        guard try await live.wallet.pendingRecovery() == nil else { return try await recover([]) }
        let credentials = try ArkCredentials(phrase)
        let scratch = directory.appending(component: "mailbox-" + UUID().uuidString)
        try ArkDatabase.createPrivateDirectory(scratch)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let args = WalletOpenArgs(runDaemon: false, datadir: scratch.path, onchain: nil,
                                  createIfNotExists: true, createWithoutServer: false, skipRecovery: false)
        var config = live.endpoints.config
        config.vtxoKeyGapLimit = history.recoveryGap
        let scan = try await Bark.Wallet.open(network: .bitcoin, mnemonicOrSeed: credentials.mnemonicOrSeed,
                                              config: config, args: args)
        _ = try active()
        _ = try ArkKeyHistory.verify(fingerprint: scan.fingerprint(), bound: live.fingerprint)
        guard let report = scan.recoveryReport(),
              let server = await scan.arkInfo(), let connected = await live.wallet.arkInfo(),
              server.network == .bitcoin, connected.serverPubkey == server.serverPubkey else {
            throw WalletError.arkMailbox
        }

        let alreadyHeld = Set(try await live.wallet.vtxos().map(\.id))
        let wanted = Set(report.recovered.vtxoIds).subtracting(alreadyHeld)
        if !wanted.isEmpty {
            var encoded: [String] = []
            for id in wanted.sorted() {
                _ = try active()
                encoded.append(try await scan.vtxoEncoded(vtxoId: id))
            }
            _ = try active()
            let options = ImportVtxoArgs(gapLimit: history.recoveryGap, skipStatusCheck: false, allowPartial: true)
            _ = try await live.wallet.importVtxos(encodedVtxos: encoded, args: options)
        }
        _ = try active()
        let held = Set(try await live.wallet.vtxos().map(\.id))
        var result = ArkRecovery(report, rescanned: Date())
        result.checkRescan(held: held)
        _ = try active()
        recoveryGap = history.recoveryGap
        recovery = result
        return result
    }
}
