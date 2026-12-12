import Foundation

extension WalletBackup {
    /// Only portable app options are allow-listed. Device secrets and server choices are separate.
    static func settingsObject(_ prefs: Preferences) -> Object {
        var result: Object = [
            "swipeMode": prefs.swipeMode.rawValue,
            "psbtQrDensity": prefs.density.rawValue,
            "psbtQrBrightness": prefs.qrBrightness,
            "layer1Denomination": prefs.unit.rawValue.uppercased(),
            "layer2Denomination": prefs.layerUnit.rawValue.uppercased(),
            "appLocale": prefs.language, "balanceDateFormat": prefs.dateStyle.rawValue,
            "themeMode": prefs.theme.rawValue, "typeface": prefs.typeface.rawValue,
            "spendUnconfirmed": !prefs.coinPolicy.confirmedOnly, "rbfEnabled": prefs.coinPolicy.replaceByFee,
            "consolidateChange": prefs.coinPolicy.consolidateChange,
            "requireCoinControl": prefs.coinPolicy.requireSelection, "dustMaxSats": prefs.coinPolicy.dustLimit,
            "dustProtectionEnabled": prefs.coinPolicy.dustProtection,
            "payjoinEnabled": prefs.payjoin, "payjoinTorEnabled": prefs.payjoinTor,
            "nfcEnabled": prefs.nfc, "privacyMode": prefs.hidden,
            "foregroundConnectivityEnabled": prefs.keepConnection,
            "walletNotificationsEnabled": prefs.notifications, "appUpdateCheckEnabled": prefs.checkUpdates,
        ]
        for (rail, key) in Preferences.providerSettings { result[key] = prefs.allows(rail) }
        return result
    }

    static func parseSettings(_ options: Object, servers: Object) -> Preferences {
        var result = Preferences()
        restoreSettings(options, into: &result)
        BackupServers(["serverSettings": servers, "appSettings": options])?.merge(into: &result)
        return result
    }

    /// Apply only the portable options that are actually present. Keep the
    /// device's authentication, background execution and permission choices.
    static func restoreSettings(_ options: Object, into prefs: inout Preferences) {
        for (rail, key) in Preferences.providerSettings {
            if let value = options[key] as? Bool { prefs.setAvailable(value, for: rail) }
        }
        let legacy = options.object("iosSettings")
        if let swipe = SwipeMode(rawValue: options.string("swipeMode")) { prefs.swipeMode = swipe }
        else if let value = legacy["swipe"] as? Bool { prefs.swipeMode = value ? .tabs : .disabled }
        if let density = QRDensity(rawValue: options.string("psbtQrDensity")) { prefs.density = density }
        else if let value = legacy["qrDensity"] as? Int { prefs.qrDensity = value }
        if let value = options["psbtQrBrightness"] as? Double ?? legacy["qrBrightness"] as? Double {
            prefs.qrBrightness = max(0.2, min(value, 1))
        }
        if let value = options.string("appLocale").nonempty { prefs.language = WalletLanguage(stored: value).rawValue }
        if let value = Theme(rawValue: options.string("themeMode")) { prefs.theme = value }
        if let value = DateStyle(rawValue: options.string("balanceDateFormat")) { prefs.dateStyle = value }
        if let value = Typeface(rawValue: options.string("typeface")) { prefs.typeface = value }
        func unit(_ key: String) -> AmountUnit? {
            AmountUnit.allCases.first { $0.rawValue.caseInsensitiveCompare(options.string(key)) == .orderedSame }
        }
        if let value = unit("layer1Denomination") { prefs.unit = value }
        if let value = unit("layer2Denomination") { prefs.layerUnit = value }
        if let value = options["spendUnconfirmed"] as? Bool { prefs.coinPolicy.confirmedOnly = !value }
        if let value = options["rbfEnabled"] as? Bool { prefs.coinPolicy.replaceByFee = value }
        if let value = options["consolidateChange"] as? Bool { prefs.coinPolicy.consolidateChange = value }
        if let value = options["requireCoinControl"] as? Bool { prefs.coinPolicy.requireSelection = value }
        if let value = options["dustProtectionEnabled"] as? Bool { prefs.coinPolicy.dustProtection = value }
        if let value = options["dustMaxSats"] as? Int64 {
            let range = CoinPolicy.dustRange
            prefs.coinPolicy.dustLimit = min(range.upperBound, max(range.lowerBound, UInt64(clamping: value)))
        }
        if let value = options["payjoinEnabled"] as? Bool { prefs.payjoin = value }
        if let value = options["payjoinTorEnabled"] as? Bool { prefs.payjoinTor = value }
        if let value = options["nfcEnabled"] as? Bool { prefs.nfc = value }
        if let value = options["privacyMode"] as? Bool { prefs.hidden = value }
    }
}
