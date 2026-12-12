import Foundation

/// A provider can be hidden across the app without changing any individual
/// wallet's configuration, cached balances, or recovery material.
extension Preferences {
    static let providerSettings: [(rail: PaymentRail, key: String)] = [
        (.liquid, "layer2Enabled"),
        (.spark, "sparkLayer2Enabled"),
        (.ark, "arkLayer2Enabled"),
        (.lightning, "lightningNodeLayer2Enabled")
    ]

    func allows(_ rail: PaymentRail) -> Bool {
        rail == .bitcoin || hiddenProviders?.contains(rail) != true
    }

    mutating func setAvailable(_ available: Bool, for rail: PaymentRail) {
        guard rail != .bitcoin else { return }
        var hidden = hiddenProviders ?? []
        if available { hidden.remove(rail) } else { hidden.insert(rail) }
        hiddenProviders = hidden.isEmpty ? nil : hidden
    }

    func networks(for wallet: WalletRecord) -> [PaymentRail] {
        // A node's Bitcoin tab uses the node as well. A disabled node must
        // never fall through to the local wallet's Bitcoin connection.
        if wallet.source == .lightning, !allows(.lightning) { return [] }
        return wallet.rails.filter(allows)
    }
}

extension WalletRecord {
    /// Android stores a single preferred provider and older backups store
    /// individual flags. Preserve all supported choices when moving to iOS.
    mutating func restoreLayers(_ settings: WalletBackup.Object) {
        guard source.recovery?.format == .bip39 else { return }
        let preferred = settings.string("layer2Provider").uppercased()
        for rail in [PaymentRail.liquid, .spark, .ark] {
            let name = rail.rawValue
            if settings.flag(name.lowercased() + "Enabled") || preferred == name.uppercased() {
                enabled.insert(rail)
            }
        }
    }

    func writeLayers(to settings: inout WalletBackup.Object) {
        let networks = rails
        for rail in [PaymentRail.liquid, .spark, .ark] {
            settings[rail.rawValue.lowercased() + "Enabled"] = networks.contains(rail)
        }
        let priority: [PaymentRail] = [.ark, .lightning, .spark, .liquid]
        let provider = priority.first(where: networks.contains)
        settings["layer2Provider"] = provider?.rawValue.uppercased() ?? "NONE"
    }
}
