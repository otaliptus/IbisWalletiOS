#if os(iOS)
import BitcoinDevKit
import SwiftUI

enum ConnectionStatus: String {
    case offline = "Offline", tor = "Connecting to Tor", connecting = "Connecting"
    case online = "Connected", syncing = "Syncing", failed = "Connection failed"

    var active: Bool { self == .online || self == .syncing }
    var working: Bool { self == .connecting || self == .tor || self == .syncing }
}

extension WalletModel {
    func disconnect() {
        networkID = UUID()
        certificateReview = nil
        stopWalletUpdates()
        stopPayjoins()
        stopSilentScan()
        silentSupported = nil
        silentLabelsSupported = true
        networkTask?.cancel()
        networkTask = nil
        let previous = server
        let previousLiquid = liquid
        arkHeartbeat?.cancel()
        arkHeartbeat = nil
        activeArkExplorer = nil
        let previousArk = ark
        ark = nil
        sparkWatch?.cancel()
        sparkWatch = nil
        let previousSpark = spark
        spark = nil
        nodeClient = nil
        nodeInfo = nil
        nodeInvoice = nil
        nodeReserve = nil
        server = nil
        status = .offline
        clearMarket()
        let pending = disconnectTask
        disconnectTask = Task {
            await pending?.value
            await previous?.disconnect()
            await previousLiquid?.disconnect()
            await previousSpark?.disconnect()
            await previousArk?.disconnect()
            await router.stop()
        }
    }

    func sync(full: Bool = false) {
        if rail == .ark { syncArk(); return }
        if rail == .spark { syncSpark(); return }
        if isRemoteNode { syncNode(); return }
        if rail == .liquid { syncLiquid(); return }
        guard server != nil, status == .online, !spending, !committing else { return }
        status = .syncing
        let epoch = networkID
        networkTask = Task {
            do {
                try await refresh(epoch: epoch, full: full)
                guard epoch == networkID else { return }
                status = .online
                if bitcoin != nil { resumePayjoins() }
            }
            catch {
                guard epoch == networkID else { return }
                syncFailed()
            }
        }
    }

    func refresh(epoch: UUID, full: Bool) async throws {
        guard let backend = server else { throw WalletError.offline }
        status = .syncing
        if let bitcoin {
            let plan = ElectrumSync(full: full, savedBatch: preferences.quickSyncBatch)
            let update: Update
            do {
                update = try await plan.read {
                    guard epoch == networkID, self.bitcoin === bitcoin else { throw CancellationError() }
                    if full {
                        let scan = try bitcoin.wallet.startFullScan().build()
                        return try await backend.scan(scan, gap: bitcoin.gap)
                    }
                    let request = try bitcoin.wallet.startSyncWithRevealedSpks().build()
                    return try await backend.synchronize(request, batchSize: plan.quickBatch)
                }
            } catch let error as URLError where error.code == .timedOut && !full {
                guard epoch == networkID, self.bitcoin === bitcoin else { return }
                profile.preferences.quickSyncBatch = plan.reducedBatch
                save()
                throw error
            }
            guard epoch == networkID, self.bitcoin === bitcoin else { return }
            try bitcoin.wallet.applyUpdate(update: update)
            if preferences.quickSyncBatch != nil { profile.preferences.quickSyncBatch = nil }
            try refreshBitcoin(bitcoin)
            if silentTask == nil { restartSilentScan() }
            refreshSilentHistory()
        } else if let record = current, case .address(let address) = record.source, !lockedWallet {
            let history = try await backend.watch(address, previous: record.watched)
            guard epoch == networkID, current?.id == record.id, !lockedWallet else { return }
            balance = try history.balance(for: address)
            updateWallet { $0.watched = history; $0.lastSync = Date() }
        }
    }

    func refreshBitcoin(_ engine: BitcoinWallet) throws {
        let latest = engine.balance()
        let currentIndex = current?.receiveIndex ?? 0
        let address: AddressEntry
        if engine.descriptors.external.hasWildcard() {
            address = try engine.freshReceive(from: currentIndex, reserved: current?.reservedBitcoinAddresses ?? [])
        } else {
            address = try engine.receive(index: 0)
        }
        let index = address.index
        receiveAddress = address.address
        balance = latest
        let state = try engine.snapshot()
        updateWallet {
            $0.snapshot = state
            $0.receiveIndex = index
            $0.lastSync = Date()
            $0.reconcilePayjoins(latest.history)
            if !spending { $0.reconcileFunding(latest.history, on: .bitcoin) }
            $0.silentLedger = engine.silentLedger
        }
        reconcileSelectedCoins()
    }

    func broadcast(_ review: TransactionReview, manual: Bool = false) async throws -> String {
        guard !spending else { throw WalletError.stale }
        spending = true
        defer { spending = false }
        return try await submitBitcoin(review, manual: manual)
    }

    func submitBitcoin(_ review: TransactionReview, manual: Bool = false,
                       swap: SideSwapOrder? = nil) async throws -> String {
        guard spending, let server, status == .online else { throw WalletError.offline }
        guard let raw = review.raw, review.finalized else { throw WalletError.invalidTransaction }
        let tx = try Transaction(transactionBytes: raw)
        guard tx.computeTxid().description == review.txid else { throw WalletError.invalidTransaction }
        guard !lockedWallet else { throw WalletError.locked }
        if !manual {
            guard let current, let bitcoin else { throw WalletError.stale }
            if let swap {
                guard swap.direction.funding == .bitcoin, swap.fundingID == review.txid,
                      current.swaps?.contains(swap) == true else { throw WalletError.stale }
            }
            try bitcoin.validateSpend(review, frozen: current.unavailableCoins(except: swap.map { .swap($0.id) }))
        } else if let current, !current.unavailableCoins.isDisjoint(with: review.inputs) {
            throw WalletError.stale
        }
        let epoch = networkID
        if !manual && swap == nil {
            var draft = profile
            guard let index = draft.wallets.firstIndex(where: { $0.id == draft.currentID }) else { throw WalletError.stale }
            if try draft.wallets[index].recordDestinations(review) {
                try await commit(draft)
                guard epoch == networkID, let bitcoin, let current, !lockedWallet else { throw WalletError.cancelled }
                try bitcoin.validateSpend(review, frozen: current.unavailableCoins)
            }
        }
        let id: String
        do {
            id = try await server.broadcast(tx)
        } catch WalletError.spentInputs {
            guard epoch == networkID else { throw WalletError.cancelled }
            scheduleSync(block: true)
            throw WalletError.spentInputs
        }
        guard epoch == networkID else { throw WalletError.cancelled }
        if let bitcoin {
            bitcoin.recordBroadcast(tx, replacing: review.replacing)
            try refreshBitcoin(bitcoin)
        }
        selectedCoins = []
        payment = nil
        if !manual && swap == nil {
            bitcoinDraft = BitcoinSendDraft(unit: preferences.unit)
            updateWallet {
                $0.saveSigningDraft(nil)
                if let original = review.replacing ?? review.feePackage?.parent,
                   let label = $0.labels[.bitcoin].transactions[original] {
                    $0.labels[.bitcoin].transactions[id] = label
                }
            }
        }
        return id
    }
}
#endif
