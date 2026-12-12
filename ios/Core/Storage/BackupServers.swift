import Foundation

extension WalletBackup {
    static func serverObject(_ prefs: Preferences) throws -> Object {
        func list(_ servers: [ElectrumServer], activeID: String?) -> [Object] {
            servers.map { server in
                var item: Object = [
                    "id": server.id, "name": server.name, "url": server.url, "port": server.port,
                    "useSsl": server.useSsl, "useTor": server.useTor || server.onion,
                ]
                if server.id == activeID { item["isActive"] = true }
                return item
            }
        }
        return [
            "electrumServers": list(prefs.bitcoinServers, activeID: prefs.bitcoinServerID),
            "liquidServers": list(prefs.liquidServers, activeID: prefs.liquidServerID),
            "electrumServerSelectedByUser": prefs.bitcoinServer != nil,
            "liquidServerSelectedByUser": prefs.liquidServer != nil,
            "autoSwitchServer": prefs.automaticBitcoin, "liquidAutoSwitch": prefs.automaticLiquid,
            "torEnabled": prefs.tor, "liquidTorEnabled": prefs.liquidTor,
            "blockExplorer": ["source": prefs.selectedExplorer.rawValue, "customUrl": prefs.explorer],
            "feeSource": ["source": prefs.selectedFees.rawValue, "customUrl": prefs.feeURL],
            "priceSource": prefs.selectedPrice.rawValue, "priceCurrency": prefs.market.currency,
            "historicalTxFiatEnabled": prefs.historicalFiat,
            "liquidExplorer": prefs.selectedLiquidExplorer.rawValue, "liquidExplorerCustomUrl": prefs.liquidExplorer,
            "arkExplorer": prefs.selectedArkExplorer.rawValue, "arkExplorerCustomUrl": prefs.customArkExplorer,
            "arkServerAddress": prefs.arkServer, "arkEsploraAddress": prefs.arkEsplora,
            "arkEsploraAutoFallback": prefs.esploraFallback,
            "arkCustomEsploraAddress": prefs.customArkEsplora ?? "",
            "sideSwapApiSource": (prefs.swapRoute ?? .disabled).rawValue,
            "iosPayjoinServers": try json(prefs.payjoinServers ?? PayjoinServers()),
        ]
    }
}

/// Earlier Android backups placed some server fields in appSettings. Only
/// carry those known fields across, so the two import switches stay independent.
struct BackupServers {
    typealias Object = WalletBackup.Object

    private static let legacyKeys: Set<String> = [
        "electrumServers", "liquidServers", "autoSwitchServer", "liquidAutoSwitch", "torEnabled", "liquidTorEnabled",
        "arkServerAddress", "arkEsploraAddress", "arkCustomEsploraAddress", "arkEsploraAutoFallback", "sideSwapApiSource",
        "mempoolServer", "mempoolCustomUrl", "feeSource", "feeSourceCustomUrl", "liquidExplorer", "liquidExplorerCustomUrl",
        "arkExplorer", "arkExplorerCustomUrl", "priceSource", "priceCurrency", "historicalTxFiatEnabled"
    ]
    private let fields: Object
    private let bitcoin: BackupElectrum
    private let liquid: BackupElectrum

    init?(_ body: Object) {
        let options = body.object("appSettings").filter { Self.legacyKeys.contains($0.key) }
        let servers = body["serverSettings"] as? Object ?? body.filter { Self.legacyKeys.contains($0.key) }
        guard !servers.isEmpty || !options.isEmpty else { return nil }
        fields = options.merging(servers) { _, value in value }
        bitcoin = BackupElectrum(fields["electrumServers"], liquid: false)
        liquid = BackupElectrum(fields["liquidServers"], liquid: true)
    }

    var preview: Preferences {
        var prefs = Preferences()
        prefs.bitcoinServers = []
        prefs.liquidServers = []
        merge(into: &prefs)
        return prefs
    }

    func merge(into prefs: inout Preferences) {
        bitcoin.merge(into: &prefs.bitcoinServers, activeID: &prefs.bitcoinServerID)
        liquid.merge(into: &prefs.liquidServers, activeID: &prefs.liquidServerID)
        if let value = fields["autoSwitchServer"] as? Bool { prefs.automaticBitcoin = value }
        if let value = fields["liquidAutoSwitch"] as? Bool { prefs.automaticLiquid = value }
        if let value = fields["torEnabled"] as? Bool { prefs.tor = value }
        if let value = fields["liquidTorEnabled"] as? Bool { prefs.liquidTor = value }
        if let route = SideSwapRoute(rawValue: fields.string("sideSwapApiSource")) { prefs.swapRoute = route }
        if let values = fields["iosPayjoinServers"] as? Object,
           let directories = values["directories"] as? [String], let relays = values["relays"] as? [String] {
            let custom = PayjoinServers(directories: directories, relays: relays)
            if (try? custom.validate()) != nil { prefs.payjoinServers = custom }
        }
        restoreArk(into: &prefs)
        restoreServices(into: &prefs)
    }

    private func restoreArk(into prefs: inout Preferences) {
        if let value = baseURL(fields.string("arkCustomEsploraAddress")) { prefs.customArkEsplora = value }
        var candidate = prefs
        if let server = fields.string("arkServerAddress").nonempty { candidate.arkServer = server }
        if let explorer = fields.string("arkEsploraAddress").nonempty { candidate.arkEsplora = explorer }
        // Keep the installed pair if the file mixes networks or contains
        // an invalid URL. Never combine one invalid half with a new endpoint.
        guard let plan = try? ArkEsploraPlan(candidate) else { return }
        if plan.server != prefs.arkServer || plan.preferred.absoluteString != prefs.arkEsplora {
            prefs.lastArkEsplora = nil
            prefs.arkServer = plan.server
            prefs.arkEsplora = plan.preferred.absoluteString
            prefs.arkEsploraFallback = nil
        }
        if let value = fields["arkEsploraAutoFallback"] as? Bool { prefs.esploraFallback = value }
        if ArkEsploraProvider.match(prefs.arkEsplora) == .custom { prefs.customArkEsplora = prefs.arkEsplora }
    }

    private func baseURL(_ text: String) -> String? {
        guard text.utf8.count <= 4096 else { return nil }
        return try? ServiceHost.base(text).absoluteString
    }

    private func restoreServices(into prefs: inout Preferences) {
        let explorer = fields.object("blockExplorer")
        let fees = fields.object("feeSource")
        let feeSource = fees.string("source", fields.string("feeSource"))
        if let url = baseURL(fees.string("customUrl", fields.string("feeSourceCustomUrl"))) { prefs.feeURL = url }
        if let provider = FeeProvider(rawValue: feeSource), provider != .custom || !prefs.feeURL.isEmpty {
            prefs.selectedFees = provider
        }
        if let url = baseURL(explorer.string("customUrl", fields.string("mempoolCustomUrl"))) { prefs.explorer = url }
        if let url = baseURL(fields.string("liquidExplorerCustomUrl")) { prefs.liquidExplorer = url }
        if let url = baseURL(fields.string("arkExplorerCustomUrl")) { prefs.customArkExplorer = url }
        let source = explorer.string("source", fields.string("mempoolServer"))
        if let item = ExplorerProvider(rawValue: source), item.rail == .bitcoin,
           item != .bitcoinCustom || !prefs.explorer.isEmpty { prefs.selectedExplorer = item }
        if let item = ExplorerProvider(rawValue: fields.string("liquidExplorer")), item.rail == .liquid,
           item != .liquidCustom || !prefs.liquidExplorer.isEmpty { prefs.selectedLiquidExplorer = item }
        if let item = ExplorerProvider(rawValue: fields.string("arkExplorer")), item.rail == .ark,
           item != .arkCustom || !prefs.customArkExplorer.isEmpty { prefs.selectedArkExplorer = item }
        if let currency = fields.string("priceCurrency").nonempty { prefs.currency = currency }
        if let price = fields.string("priceSource").nonempty { prefs.selectedPrice = PriceProvider(setting: price) }
        if let history = fields["historicalTxFiatEnabled"] as? Bool {
            prefs.historicalFiat = prefs.selectedPrice.supportsHistory && history
        }
    }
}
