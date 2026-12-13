#if os(iOS)
import BitcoinDevKit
import LocalAuthentication
import SwiftUI
import UIKit
import UserNotifications

enum Destination: String, Hashable, CaseIterable {
    case manage = "Manage Wallets"
    case generate = "Generate Wallet"
    case restore = "Import Wallet"
    case servers = "Server Settings"
    case node = "Lightning node"
    case layers = "Layer 2 Options"
    case swap = "Swap"
    case tools = "Tools"
    case security = "Security"
    case backup = "Backup / Restore"
    case preferences = "Settings"
    case about = "About"
    case addresses = "Addresses"
    case coins = "UTXOs"
    case payjoin = "Payjoin"
    case silentPayments = "Silent Payments"
    case checksum = "Checksum Helper"
    case multisig = "Multisig"
    case signer = "Sign Transaction"
    case broadcast = "Broadcast Transaction"
    case signMessage = "Sign Message"
    case verifyMessage = "Verify Message"
    case decoder = "Decoder"
    case sweep = "Sweep Private Key"

    var icon: String {
        switch self {
        case .manage: "wallet.bifold"
        case .generate: "plus.circle"
        case .restore: "square.and.arrow.down"
        case .servers: "server.rack"
        case .node: "bolt.circle"
        case .layers: "square.3.layers.3d"
        case .swap: "arrow.left.arrow.right"
        case .tools: "wrench.and.screwdriver"
        case .security: "lock.shield"
        case .backup: "externaldrive"
        case .preferences: "gearshape"
        case .about: "info.circle"
        case .addresses: "list.bullet.rectangle"
        case .payjoin: "arrow.triangle.merge"
        case .silentPayments: "waveform.slash"
        case .coins: "bitcoinsign.circle"
        case .checksum: "checkmark.seal"
        case .multisig: "person.2"
        case .signer: "doc.badge.gearshape"
        case .broadcast: "antenna.radiowaves.left.and.right"
        case .signMessage: "signature"
        case .verifyMessage: "checkmark.message"
        case .decoder: "doc.text.magnifyingglass"
        case .sweep: "arrow.down.to.line"
        }
    }
}

enum WalletTab: String, CaseIterable {
    case receive = "Receive", balance = "Balance", send = "Send"
    var icon: String {
        switch self {
        case .receive: "arrow.down.left"
        case .balance: "wallet.bifold.fill"
        case .send: "arrow.up.right"
        }
    }
}

@MainActor
final class WalletModel: ObservableObject {
    enum Phase { case starting, calculator, locked, wallet, failure }
    struct Challenge: Identifiable {
        let id = UUID()
        let title: String
        let verify: (String) async throws -> Bool
        let accept: () -> Void
    }

    let vault: Vault
    let router = OnionRouter()
    var payjoinTasks = [UUID: Task<Void, Never>]()
    var payjoinGenerations = [UUID: UUID]()
    @Published var payjoinErrors = [UUID: WalletError]()
    var silentRetry: Task<Void, Never>?
    var silentTask: Task<Void, Never>?
    var silentHistoryTask: Task<Void, Never>?
    var silentGeneration = UUID()
    @Published var silentSupported: Bool?
    @Published var silentLabelsSupported = true
    @Published var scanProgress: Double?
    @Published var scanError: WalletError?
    var networkTask: Task<Void, Never>?
    var refreshTimer: Task<Void, Never>?
    var subscription: Task<Void, Never>?
    var subscriptionID = UUID()
    var subscribedAddresses = [String]()
    var pendingSync: Task<Void, Never>?
    var pendingBlock = false
    @Published var updateStatus = UpdateStatus.idle
    var lastVersionCheck: Date?
    var foreground = true
    var allowBackgroundWork = false
    var backgroundToken = UIBackgroundTaskIdentifier.invalid
    var disconnectTask: Task<Void, Never>?
    var networkID = UUID()
    @Published var server: BitcoinServer?
    @Published var certificateReview: ElectrumTrustRequest? {
        didSet {
            if oldValue?.id != certificateReview?.id { oldValue?.transfer?.finish(.failure(CancellationError())) }
        }
    }
    @Published var ark: ArkWallet?
    @Published var activeArkExplorer: String?
    @Published var arkState = ArkSnapshot()
    @Published var verifiedArk: ArkSessionIdentity?
    @Published var arkNeedsAttention = false
    @Published var arkBoardDeferred = false
    @Published var arkBackupFailed = false
    @Published var writingArkBackup = false
    var arkHeartbeat: Task<Void, Never>?
    var sparkWatch: SparkNetworkWatch?
    @Published var spark: SparkWallet?
    @Published var sparkState = SparkSnapshot()
    @Published var sparkAsset: String?
    @Published var nodeClient: NodeClient?
    @Published var nodeInfo: NodeInfo?
    @Published var nodeInvoice: Bolt11?
    @Published var nodeReserve: UInt64?
    @Published var liquid: LiquidWallet?
    @Published var liquidSnapshot = LiquidSnapshot()
    @Published var liquidAsset = LiquidAsset.bitcoin
    @Published var status = ConnectionStatus.offline {
        didSet {
            if status == .online && oldValue == .syncing {
                trackPayments()
                refreshMarket()
                startWalletUpdates()
            }
            if allowBackgroundWork && !status.working { finishBackgroundSync() }
            if status == .failed {
                clearMarket()
                stopWalletUpdates()
            }
        }
    }
    var marketTask: Task<Void, Never>?
    var quoteTask: Task<Void, Never>?
    var marketOptions: MarketOptions?
    var feesUpdated: ContinuousClock.Instant?
    var priceUpdated: ContinuousClock.Instant?
    @Published var feeUnavailable = false
    @Published var priceUnavailable = false
    @Published var historyUnavailable = false
    @Published var historyPrices: PriceSeries?
    @Published var fees: FeeEstimates?
    @Published var price: Double?
    @Published var spending = false
    private(set) var session: Vault.Session?
    private var saveTask: Task<Void, Never>?
    private var revision: UInt64 = 0
    @Published private(set) var committing = false
    private var backgrounded: (date: Date, uptime: TimeInterval)?
    private var pendingStart = false
    private var unlocked = Set<UUID>()
    var queuedURL: URL?
    @Published var incomingPayment: IncomingPayment?

    @Published var phase = Phase.starting
    @Published var configuration: Vault.Configuration?
    @Published var profile = Profile() {
        didSet { revision &+= 1; Ibis.apply(profile.preferences) }
    }
    @Published var path = [Destination]()
    @Published var homeGeneration = UUID()
    @Published var tab = WalletTab.balance
    @Published var drawer = false
    // Settings survive Back navigation but never cross an unlock session.
    @Published var expandedSettings = Set<SettingsSection>()
    @Published var rail = PaymentRail.bitcoin
    @Published var balance = WalletBalance()
    /// Liquid has its own block heights. Use a saved Bitcoin tip when a
    /// different rail is open or the selected wallet has not synced yet.
    var bitcoinTip: UInt32? {
        if rail == .bitcoin, balance.height > 0 { return balance.height }
        let tips = profile.wallets.compactMap { wallet in
            wallet.watched?.tip ?? wallet.snapshot?.blocks.lazy.map(\.height).max()
        }
        return tips.filter { $0 > 0 }.max()
    }
    @Published var receiveAddress = ""
    @Published var selectedCoins = Set<String>()
    @Published var payment: PaymentRequest?
    @Published var bitcoinDraft = BitcoinSendDraft(unit: .bitcoin)
    @Published var layerDraft = LayerSendDraft()
    @Published var liquidDraft = LiquidSendDraft()
    @Published var incomingTransaction: IncomingTransaction?
    @Published var importedFile: Data?
    @Published var message: String?
    @Published var challenge: Challenge?
    @Published var busy = false
    private(set) var bitcoin: BitcoinWallet?

    var current: WalletRecord? { profile.current }
    var preferences: Preferences { profile.preferences }
    var availableRails: [PaymentRail] { current.map(preferences.networks) ?? [] }
    var lockedWallet: Bool { current.map { $0.lock != nil && !unlocked.contains($0.id) } ?? false }

    init(vault: Vault? = nil) {
        if let vault {
            self.vault = vault
            return
        }
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "-ibis-isolated-ui-tests"), args.indices.contains(index + 1),
           let id = UUID(uuidString: args[index + 1]) {
            let name = "test." + id.uuidString
            self.vault = Vault(directory: URL.temporaryDirectory.appendingPathComponent(name),
                          keys: DeviceKeychain(namespace: name))
            return
        }
        #endif
        self.vault = Vault(directory: Vault.location)
    }

    func report(_ error: Error) {
        if error is CancellationError { return }
        let problem = rail == .spark ? SparkFailure.message(for: error) : (error as? WalletError ?? .invalidRequest)
        message = tr(problem.rawValue)
    }

    func start(skipCloak: Bool = false) async {
        pendingStart = false
        do {
            let access = try await vault.configuration()
            configuration = access
            if session == nil { profile = access.appearance.lockedProfile }
            if !skipCloak, configuration?.cloak == true { phase = .calculator; return }
            if let opened = try await vault.openAutomatic() { try enter(opened) }
            else { phase = .locked }
        } catch { phase = .failure }
    }

    func enter(_ opened: Vault.Opened) throws {
        session = opened.session
        expandedSettings.removeAll()
        if session?.decoy == true {
            // In this profile the duress PIN is the only local unlock method.
            configuration?.hasPIN = true
            configuration?.hasDuress = false
            configuration?.hasWipe = false
            configuration?.autoWipe = 0
            configuration?.biometrics = false
        }
        var restored = opened.profile
        for index in restored.wallets.indices { restored.wallets[index].restoreFrozen() }
        profile = restored
        phase = .wallet
        do { try activate() }
        catch { report(error) }
        openQueuedURL()
    }

    func save() {
        guard let session else { return }
        let draft = profile
        let previous = saveTask
        saveTask = Task {
            await previous?.value
            do { try await vault.save(draft, session: session) }
            catch {
                if self.session?.id == session.id { self.report(WalletError.storage) }
            }
        }
    }

    /// Critical operations commit before the UI confirms success.
    func commit(_ updated: Profile) async throws {
        guard let session else { throw WalletError.locked }
        guard !committing else { throw WalletError.stale }
        committing = true
        defer { committing = false }
        let startingRevision = revision
        await saveTask?.value
        guard self.session?.id == session.id, revision == startingRevision else { throw WalletError.stale }
        try await vault.save(updated, session: session)
        guard self.session?.id == session.id else { throw WalletError.locked }
        // A refresh may have finished during file protection or encryption. Keep the newer
        // live state and ask the caller to retry rather than clobbering a new chain snapshot.
        guard revision == startingRevision else { save(); throw WalletError.stale }
        profile = updated
    }

    func updateWallet(_ change: (inout WalletRecord) throws -> Void) rethrows {
        guard let index = profile.wallets.firstIndex(where: { $0.id == profile.currentID }) else { return }
        try change(&profile.wallets[index])
        save()
    }

    func preference<Value>(_ path: WritableKeyPath<Preferences, Value>) -> Binding<Value> {
        Binding(get: { self.preferences[keyPath: path] }, set: {
            self.profile.preferences[keyPath: path] = $0
            self.save()
        })
    }

    func resetDrafts() {
        bitcoinDraft = BitcoinSendDraft(unit: preferences.unit)
        layerDraft = LayerSendDraft(unit: preferences.layerUnit)
        liquidDraft = LiquidSendDraft()
        selectedCoins = []
        payment = nil
    }

    func activate(rail requested: PaymentRail? = nil) throws {
        disconnect()
        bitcoin = nil
        liquid = nil
        liquidSnapshot = LiquidSnapshot()
        liquidAsset = LiquidAsset.bitcoin
        arkState = ArkSnapshot()
        arkNeedsAttention = false
        arkBoardDeferred = false
        arkBackupFailed = false
        sparkAsset = nil
        sparkState = SparkSnapshot()
        balance = WalletBalance()
        receiveAddress = ""
        resetDrafts()
        incomingPayment = nil
        incomingTransaction = nil
        importedFile = nil
        let available = availableRails
        rail = requested.flatMap { available.contains($0) ? $0 : nil } ?? available.first ?? current?.rails.first ?? .bitcoin
        guard let record = current, !lockedWallet, !available.isEmpty else { return }
        if record.source == .lightning { showNodeBalance(); return }
        if rail == .liquid { try openLiquid(record); return }
        if rail == .ark {
            arkState = record.arkSnapshot ?? ArkSnapshot()
            balance = arkState.walletBalance
            return
        }
        if rail == .spark {
            sparkState = record.sparkSnapshot ?? SparkSnapshot()
            chooseSparkAsset(nil)
            return
        }
        guard rail == .bitcoin else { throw WalletError.unavailable }
        if case .address(let address) = record.source {
            receiveAddress = address
            if let history = record.watched { balance = try history.balance(for: address) }
        } else if record.source.isBitcoin {
            let engine = try BitcoinWallet(source: record.source, snapshot: record.snapshot, gap: record.gap,
                                           silent: record.silentLedger)
            bitcoin = engine
            let entry = try engine.descriptors.external.hasWildcard()
                ? engine.freshReceive(from: record.receiveIndex, reserved: record.reservedBitcoinAddresses)
                : engine.receive(index: 0)
            receiveAddress = entry.address
            if entry.index != record.receiveIndex {
                let snapshot = try engine.snapshot()
                updateWallet { $0.receiveIndex = entry.index; $0.snapshot = snapshot }
            }
            balance = engine.balance()
        }
    }

    func setProvider(_ provider: PaymentRail, available: Bool) async throws {
        guard provider != .bitcoin, !spending, !committing else { throw WalletError.stale }
        let previouslyActive = availableRails.contains(rail)
        var updated = profile
        updated.preferences.setAvailable(available, for: provider)
        try await commit(updated)
        if availableRails.contains(rail) != previouslyActive { try activate() }
    }

    func switchRail(_ requested: PaymentRail) {
        guard let current, availableRails.contains(requested), !lockedWallet, !spending else { return }
        do {
            if current.source == .lightning {
                rail = requested
                payment = nil
                showNodeBalance()
            } else if rail != requested { try activate(rail: requested) }
            home()
        } catch { report(error) }
    }

    func choose(_ id: UUID) {
        guard !spending, profile.wallets.contains(where: { $0.id == id }) else { return }
        profile.currentID = id
        do { try activate(); save(); home() } catch { report(error) }
    }

    func add(_ wallet: WalletRecord) async throws {
        var next = profile
        try next.add(wallet)
        try await commit(next)
        try activate()
        home()
        openQueuedURL()
    }

    func home(_ tab: WalletTab = .balance) {
        drawer = false
        self.tab = tab
        path = []
        homeGeneration = UUID()
    }

    func openPayjoinSettings() {
        expandedSettings.insert(.transactions)
        navigate(.preferences)
    }

    func navigate(_ destination: Destination) {
        drawer = false
        path.append(destination)
    }

    func changeAddress(_ index: UInt32, fresh: Bool = false) {
        guard let bitcoin, !lockedWallet, let current else { return }
        do {
            let next = try fresh
                ? bitcoin.freshReceive(from: index, reserved: current.reservedBitcoinAddresses)
                : bitcoin.receive(index: index)
            let snapshot = try bitcoin.snapshot()
            updateWallet { $0.receiveIndex = next.index; $0.snapshot = snapshot }
            receiveAddress = next.address
            startWalletUpdates()
        } catch { report(error) }
    }

    func isLocked(_ wallet: WalletRecord) -> Bool {
        wallet.lock != nil && !unlocked.contains(wallet.id)
    }

    func verifyWalletPIN(_ pin: String, for record: WalletRecord) async throws -> Bool {
        guard let session, let verifier = record.lock else { return false }
        return try await vault.verifyWalletPIN(pin, walletID: record.id, expected: verifier, session: session)
    }

    func withAccess(to record: WalletRecord, perform: @escaping () -> Void) {
        guard record.lock != nil, isLocked(record) else { perform(); return }
        challenge = Challenge(title: record.name, verify: { [self] pin in
            try await self.verifyWalletPIN(pin, for: record)
        }) {
            self.unlocked.insert(record.id)
            if self.profile.currentID == record.id {
                do { try self.activate() } catch { self.report(error); return }
            }
            perform()
        }
    }

    func forgetAccess(_ id: UUID) {
        unlocked.remove(id)
        if profile.currentID == id { try? activate() }
    }

    func unlockWallet() {
        guard let record = current else { return }
        withAccess(to: record) {}
    }

    func authorize(spend: Bool = false, perform: @escaping () -> Void) {
        guard let session else { return }
        if spend, let pin = preferences.spendPin {
            challenge = Challenge(title: "Spend PIN", verify: { [vault] entered in
                try await vault.verifySpendPIN(entered, expected: pin, session: session)
            }, accept: perform)
        } else if spend ? preferences.biometricSpend : configuration?.biometrics == true {
            Task {
                let context = LAContext()
                let reason = tr(spend ? "Confirm payment" : "Unlock wallet")
                let verified = try? await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                                  localizedReason: reason)
                guard self.session?.id == session.id else { return }
                if verified == true { perform() }
                else if !spend && configuration?.hasPIN == true { ownerChallenge(session, perform) }
                else { report(WalletError.declined) }
            }
        } else if !spend && configuration?.hasPIN == true {
            ownerChallenge(session, perform)
        } else { perform() }
    }

    private func ownerChallenge(_ session: Vault.Session, _ perform: @escaping () -> Void) {
        challenge = Challenge(title: "Enter PIN", verify: { [vault] in
            try await vault.verifyOwner(session: session, pin: $0)
        }, accept: perform)
    }

    func applySecurity(_ change: Vault.Change) async throws {
        guard let session else { throw WalletError.locked }
        if case .addDuress = change {
            await saveTask?.value
            guard self.session?.id == session.id else { throw WalletError.locked }
        }
        try await vault.configure(change, session: session)
        let updated = try await vault.configuration()
        guard self.session?.id == session.id else { throw WalletError.locked }
        configuration = updated
        if case .cloak = change, UIApplication.shared.supportsAlternateIcons {
            try? await UIApplication.shared.setAlternateIconName(updated.cloak ? "Calculator" : nil)
        }
    }

    func afterErase() async {
        phase = .starting
        configuration = nil
        queuedURL = nil
        importedFile = nil
        incomingPayment = nil
        incomingTransaction = nil
        challenge = nil
        message = nil
        IbisClipboard.clear()
        let alerts = UNUserNotificationCenter.current()
        alerts.removeAllPendingNotificationRequests()
        alerts.removeAllDeliveredNotifications()
        if UIApplication.shared.alternateIconName != nil {
            try? await UIApplication.shared.setAlternateIconName(nil)
        }
        await start()
    }

    func lock() {
        guard phase == .wallet else { return }
        if configuration?.clipboardMode.clearsOnLock == true { IbisClipboard.clear() }
        phase = .starting
        updateStatus = .idle
        lastVersionCheck = nil
        disconnect()
        unlocked.removeAll()
        challenge = nil
        message = nil
        bitcoin = nil
        liquid = nil
        liquidSnapshot = LiquidSnapshot()
        arkState = ArkSnapshot()
        verifiedArk = nil
        arkNeedsAttention = false
        sparkState = SparkSnapshot()
        sparkAsset = nil
        session = nil
        incomingPayment = nil
        incomingTransaction = nil
        queuedURL = nil
        resetDrafts()
        importedFile = nil
        balance = WalletBalance()
        receiveAddress = ""
        profile = (configuration?.appearance ?? LockAppearance()).lockedProfile
        home()
        let showCalculator = configuration?.cloak == true
        Task {
            await saveTask?.value
            await disconnectTask?.value
            await vault.lock()
            if foreground && UIApplication.shared.isProtectedDataAvailable {
                await start()
            } else {
                pendingStart = true
                if showCalculator { phase = .calculator }
            }
        }
    }

    func protectedDataAvailable() {
        if pendingStart || phase == .failure || (phase == .starting && session == nil) {
            Task { await start() }
        }
    }

    func sceneChanged(_ scene: ScenePhase) {
        if scene == .background {
            foreground = false
            beginBackgroundSync()
            if !allowBackgroundWork { stopWalletUpdates() }
            if configuration?.clipboardMode.clearsInBackground == true { IbisClipboard.clear() }
            let hasAppLock = configuration?.hasPIN == true || configuration?.biometrics == true || configuration?.cloak == true
            if !hasAppLock {
                if !unlocked.isEmpty {
                    unlocked.removeAll()
                    if current?.lock != nil { try? activate() }
                }
                return
            }
            guard (configuration?.lockSeconds ?? 0) >= 0 else { return }
            backgrounded = (Date(), ProcessInfo.processInfo.systemUptime)
            if configuration?.lockSeconds == 0 { backgrounded = nil; lock() }
        } else if scene == .active {
            let resumed = !foreground
            foreground = true
            finishBackgroundSync()
            if pendingStart || phase == .failure {
                if UIApplication.shared.isProtectedDataAvailable {
                    Task { await start() }
                }
                return
            }
            if let stamp = backgrounded {
                backgrounded = nil
                let limit = Double(configuration?.lockSeconds ?? 0)
                let wall = Date().timeIntervalSince(stamp.date)
                let monotonic = ProcessInfo.processInfo.systemUptime - stamp.uptime
                if wall < 0 || wall >= limit || monotonic >= limit { lock(); return }
            }
            if resumed, phase == .wallet, status == .online {
                startWalletUpdates()
                if !spending && !committing { sync() }
            }
        }
    }

    func amount(_ value: UInt64, privateDisplay: Bool = true) -> String {
        if rail == .liquid { return assetAmount(value, asset: liquidAsset, hidden: privateDisplay) }
        let unit = rail == .bitcoin ? preferences.unit : preferences.layerUnit
        if preferences.hidden && privateDisplay { return "••••••" }
        return unit.format(value) + " " + unit.rawValue
    }

    func finishWelcome() async {
        var updated = profile
        updated.welcomed = true
        do {
            try await commit(updated)
            openQueuedURL()
        } catch { report(error) }
    }
}
#endif
