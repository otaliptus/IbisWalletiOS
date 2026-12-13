import Foundation

enum Theme: String, Codable, CaseIterable {
    case dark = "DARK"
    case amoled = "AMOLED"
}

enum Typeface: String, Codable, CaseIterable {
    case system = "SYSTEM"
    case atkinson = "ATKINSON_HYPERLEGIBLE"
    case openRunde = "OPEN_RUNDE"
}

enum DateStyle: String, Codable, CaseIterable {
    case monthFirst = "MM_DD_YY"
    case dayFirst = "DD_MM_YY"
    case long = "MONTH_DD_YYYY"
    case yearFirst = "YYYY_MM_DD"

    var pattern: String {
        switch self {
        case .monthFirst: "MM/dd/yy"
        case .dayFirst: "dd/MM/yy"
        case .long: "MMMM d, yyyy"
        case .yearFirst: "yyyy/MM/dd"
        }
    }
}

struct ElectrumServer: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var name: String
    var url: String
    var port: Int = 50002
    var useSsl = true
    var useTor = false
    var certificate: ElectrumCertificate?

    static let bitcoinDefaults = [
        Self(id: "seth", name: "SethForPrivacy (Tor)",
             url: "iuo6acfdicxhrovyqrekefh4rg2b7vgmzeeohc5cbwegawwhqpdxkgad.onion", useTor: true),
        Self(id: "bull", name: "Bull Bitcoin", url: "electrum.bullbitcoin.com"),
        Self(id: "frigate", name: "Silent Payments (Sparrow)", url: "frigate.2140.dev"),
    ]
    static let liquidDefaults = [
        Self(id: "blockstream", name: "Blockstream", url: "blockstream.info", port: 995),
        Self(id: "bullbitcoin_liquid", name: "Bull Bitcoin Liquid", url: "les.bullbitcoin.com", port: 995),
    ]

    var host: String {
        var host = url.trimmed.lowercased()
        for prefix in ["ssl://", "tcp://", "https://", "http://"] where host.hasPrefix(prefix) {
            host.removeFirst(prefix.count)
            break
        }
        if host.hasSuffix("/") { host.removeLast() }
        return host
    }

    var onion: Bool { host.hasSuffix(".onion") }

    func endpoint() throws -> String {
        guard certificate?.belongs(to: self) != false,
              (1...65535).contains(port), !host.isEmpty, host.count < 254,
              host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-.".contains($0)) }),
              host.components(separatedBy: ".").allSatisfy({ !$0.isEmpty && $0.count < 64 }) else {
            throw WalletError.network
        }
        return (useSsl ? "ssl://" : "tcp://") + host + ":\(port)"
    }
}

struct Preferences: Codable {
    var language = "en"
    var theme: Theme = .dark
    var typeface: Typeface = .system
    var dateStyle: DateStyle = .monthFirst
    var unit: AmountUnit = .bitcoin
    var layerUnit: AmountUnit = .sats
    var hidden = false
    var hiddenProviders: Set<PaymentRail>?
    var swipe = false
    var swipeSelection: SwipeMode?
    var coinPolicy = CoinPolicy()
    var bitcoinServers = ElectrumServer.bitcoinDefaults
    var liquidServers = ElectrumServer.liquidDefaults
    var bitcoinServerID: String?
    var liquidServerID: String?
    var switchBitcoinServers: Bool?
    var quickSyncBatch: UInt64?
    var switchLiquidServers: Bool?
    var tor = false
    var liquidTor = false
    var feeProvider: FeeProvider?
    var bitcoinProvider: ExplorerProvider?
    var liquidProvider: ExplorerProvider?
    var arkProvider: ExplorerProvider?
    var arkExplorer: String?
    var explorer = ""
    var liquidExplorer = ""
    var feeURL = ""
    var priceSource = ""
    var currency = "USD"
    var historicalFiat = false
    var notifications = false
    var backgroundConnectivity: Bool?
    var checkUpdates = false
    var seenVersion: String?
    var nfc = false
    var qrDensity = 200
    var qrBrightness = 1.0
    var payjoinServers: PayjoinServers?
    var payjoin = false
    var payjoinTor = false
    var swapRoute: SideSwapRoute?
    var arkRefreshBudget: ArkRefreshBudget?
    var arkServer = "https://ark.second.tech"
    var arkEsplora = "https://mempool.second.tech/api"
    var customArkEsplora: String?
    var arkEsploraFallback: Bool?
    var lastArkEsplora: String?
    var sparkAPIKey = ""
    var lockSeconds = 0
    var biometricSpend = false
    var spendPin: PINEnvelope?
    var cloak: PINEnvelope?

    var bitcoinServer: ElectrumServer? { bitcoinServers.first { $0.id == bitcoinServerID } }
    var liquidServer: ElectrumServer? { liquidServers.first { $0.id == liquidServerID } }
}

struct NodeConfiguration: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case lnd = "LND_REST"
        case cln = "CLN_REST"
        case nwc = "NWC"
    }
    var type: Kind = .lnd
    var host = ""
    var port = 8080
    var useTor = false
    var useTls = true
    var tlsCertPem = ""
    var macaroonHex = ""
    var rune = ""
    var nwcUri = ""
}

struct WalletRecord: Identifiable, Codable {
    var id = UUID()
    var name: String
    var source: WalletSource
    var created = Date()
    var gap: UInt32 = 20
    var birthday: UInt32?
    var receiveIndex: UInt32 = 0
    var accountIndices: [String: UInt32]?
    var snapshot: ChainSnapshot?
    var watched: AddressHistory?
    var liquidStore: [String: Data]?
    var liquidGap: UInt32?
    private(set) var frozenLiquid: Set<String>? // Early iOS profiles
    var pendingPSET: String?
    var frozen = Set<String>()
    var labels = WalletLabels()
    var hiddenTransactions = Set<String>()
    var removedHistory: [String: Set<String>]?
    var alerts: WalletAlerts?
    var lock: PINEnvelope?
    var enabled = Set<PaymentRail>()
    var swaps: [SideSwapOrder]?
    var arkSnapshot: ArkSnapshot?
    /// Local hint used only before the first Ark connection. Never restored from a backup.
    var arkGeneratedHere: Bool?
    var arkMaxKeyIndex: UInt32?
    var arkFundingIDs: Set<String>?
    var arkGeneration: UUID?
    var arkRollback: ArkRollback?
    var arkSidecars: [String: Data]?
    var arkBackupFolder: Data?
    var arkBackupState: ArkBackupState?
    var autoBackupArk: Bool?
    var autoRefreshArk: Bool?
    var autoBoardArk: ArkAutoBoard?
    var arkExitBackup: Data?
    var arkExitRegistrationPending: Bool?
    var arkSignedClaim: Data?
    var arkBoardTransaction: ArkBoardRegistration?
    var pendingSparkDeposit: PendingSparkDeposit?
    var sparkBatch: SparkBatchProgress?
    var sparkExit: SparkExitPlan?
    var sparkSnapshot: SparkSnapshot?
    var node: NodeConfiguration?
    var nodeNeedsReview: Bool?
    var nodeChain: NodeChain?
    var nodeReceiveAddress: String?
    var pendingPSBT: String?
    var pendingReplacement: String?
    var pendingPreviousFee: UInt64?
    var pendingFeePackage: FeePackage?
    var pendingRate: Double?
    var payjoins: [PayjoinSession]?
    var payjoinSeenInputs: Set<String>?
    var silentLedger: SilentLedger?
    var pendingSilent: [String: String]?
    var silentRecipients: [String: [String: String]]?
    var layerIndices = [String: UInt32]()
    var lastSync: Date?
    var historyMetadata: [String: HistoryMetadata]?
    var androidExtras: Data?
    var otherHistory = [Activity]()
    var otherBalances = [String: UInt64]()

    /// Android has a shared freeze list. Merge both early iOS lists on load.
    mutating func restoreFrozen(_ references: [String] = []) {
        let combined = frozen.union(frozenLiquid ?? []).union(references)
        frozen = Set(combined.compactMap { raw -> String? in
            var value = raw.trimmed.lowercased()
            if value.hasPrefix("[elements]") { value.removeFirst("[elements]".count) }
            let pair = value.components(separatedBy: ":")
            guard pair.count == 2, pair[0].utf8.count == 64, Data(hex: pair[0])?.count == 32,
                  let index = UInt32(pair[1]) else { return nil }
            return "\(pair[0]):\(index)"
        })
        frozenLiquid = nil
    }

    var rails: [PaymentRail] {
        switch source {
        case .lightning: return node?.type == .nwc ? [.lightning] : [.lightning, .bitcoin]
        case .liquid: return [.liquid]
        default:
            guard source.recovery?.format == .bip39 else { return [.bitcoin] }
            return [.bitcoin] + [.liquid, .spark, .ark].filter(enabled.contains)
        }
    }

    var kind: String {
        switch source {
        case .mnemonic(_, let type, _), .wif(_, let type): type.title
        case .extendedKey, .address: source.canSign ? "Extended private key" : "Watch-only"
        case .descriptors(let external, _, let signingPair):
            external.contains("multi") ? "Multisig" : (signingPair == nil ? "Watch-only" : "Descriptor")
        case .liquid: "Liquid"
        case .lightning: "Lightning"
        }
    }

    func validate() throws {
        guard !name.trimmed.isEmpty, name.count <= 100 else { throw WalletError.invalidName }
        guard (1...5000).contains(gap), receiveIndex < 1_000_000,
              liquidScanThrough < LiquidReceiveAddress.indexLimit else { throw WalletError.invalidKey }
        switch source {
        case .lightning:
            guard let node else { throw WalletError.invalidKey }
            _ = try node.normalized()
            _ = try node.pinnedCertificate()
        case .liquid(let descriptor):
            guard descriptor.hasPrefix("ct(") else { throw WalletError.invalidKey }
            #if os(iOS)
            _ = try LiquidWallet.validate(descriptor)
            #endif
        case .address(let address):
            let request = try PaymentRequest.parse(address)
            guard request.rail == .bitcoin, request.destination == address, !address.lowercased().hasPrefix("sp1")
            else { throw WalletError.invalidAddress }
        default:
            let engine = try BitcoinWallet(source: source, snapshot: snapshot, gap: gap)
            _ = try engine.receive(index: receiveIndex)
        }
    }
}

struct Profile: Codable {
    var welcomed = false
    var preferences = Preferences()
    var wallets: [WalletRecord] = []
    var currentID: UUID?

    var current: WalletRecord? { wallets.first { $0.id == currentID } }

    mutating func add(_ wallet: WalletRecord) throws {
        try wallet.validate()
        guard !wallets.contains(where: {
            $0.id == wallet.id || $0.name.caseInsensitiveCompare(wallet.name) == .orderedSame ||
            ($0.source == wallet.source && $0.node == wallet.node)
        }) else { throw WalletError.duplicate }
        wallets.append(wallet)
        currentID = wallet.id
    }

    mutating func remove(_ id: UUID) throws {
        guard let index = wallets.firstIndex(where: { $0.id == id }) else { throw WalletError.stale }
        try wallets[index].requireSettledExits()
        wallets.remove(at: index)
        if id == currentID { currentID = wallets.first?.id }
    }
}
