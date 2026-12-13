import Foundation

/// Android v1 JSON envelope. The tag is appended to the ciphertext and the 12-byte IV is separate.
enum WalletBackup {
    typealias Object = [String: Any]
    private static let rounds: UInt32 = 600_000
    static let maxBytes = 16 * 1024 * 1024

    struct Contents {
        var wallets = [WalletRecord]()
        var skipped = 0
        var appSettings: Object?
        var serverSettings: BackupServers?
        var preferences: Preferences? { appSettings.map { parseSettings($0, servers: [:]) } }
        var servers: Preferences? { serverSettings?.preview }

        func merging(into profile: Profile, selected: Set<UUID>, labels: Bool, settings: Bool,
                     includeServers: Bool? = nil) throws -> Profile {
            try merging(into: profile, selected: selected, labelIDs: labels ? selected : [],
                        settings: settings, includeServers: includeServers)
        }

        func merging(into profile: Profile, selected: Set<UUID>, labelIDs: Set<UUID>,
                     settings: Bool, includeServers: Bool? = nil) throws -> Profile {
            var result = profile
            for var wallet in wallets where selected.contains(wallet.id) || labelIDs.contains(wallet.id) {
                if let i = result.wallets.firstIndex(where: { $0.matchesBackup(wallet) }) {
                    if labelIDs.contains(wallet.id) {
                        let data = try wallet.labels.export(frozen: [])
                        _ = try result.wallets[i].labels.merge(data)
                        for (rail, _) in HistoryMetadata.backupFields {
                            result.wallets[i][history: rail].merge(wallet[history: rail])
                        }
                        if let incoming = wallet.silentLedger?.labels, !incoming.isEmpty {
                            var ledger = result.wallets[i].silentLedger ?? SilentLedger()
                            for label in incoming {
                                if let existing = ledger.labels.firstIndex(where: { $0.id == label.id }) {
                                    if !ledger.labels.contains(where: {
                                        $0.id != label.id && $0.name.caseInsensitiveCompare(label.name) == .orderedSame
                                    }) {
                                        ledger.labels[existing].name = label.name
                                    }
                                } else if ledger.labels.count < SilentLedger.maxLabels,
                                          !ledger.labels.contains(where: {
                                              $0.name.caseInsensitiveCompare(label.name) == .orderedSame
                                          }) {
                                    ledger.labels.append(label)
                                    ledger.nextLabelID = max(ledger.nextLabelID ?? 0, label.id)
                                    ledger.scanHeight = nil
                                }
                            }
                            ledger.labels.sort { $0.id < $1.id }
                            result.wallets[i].silentLedger = ledger
                        }
                    }
                    continue
                }
                // Labels alone may update a known wallet, never create a wallet.
                guard selected.contains(wallet.id) else { continue }
                if !labelIDs.contains(wallet.id) { wallet.clearPortableLabels() }
                let baseName = wallet.name
                var suffix = 2
                while result.wallets.contains(where: { $0.name.caseInsensitiveCompare(wallet.name) == .orderedSame }) {
                    wallet.name = "\(baseName.prefix(90)) (\(suffix))"
                    suffix += 1
                }
                try result.add(wallet)
            }
            if settings, let appSettings { restoreSettings(appSettings, into: &result.preferences) }
            if includeServers ?? settings { serverSettings?.merge(into: &result.preferences) }
            return result
        }
    }

    static func encode(_ profile: Profile, password: String?, includeSettings: Bool = true,
                       includeServers: Bool? = nil) throws -> Data {
        guard password?.isEmpty != true else { throw WalletError.wrongPassword }
        var body: Object = [
            "ibisFullBackup": true, "version": 1, "encrypted": password != nil,
            "exportedAt": ISO8601DateFormatter().string(from: Date()),
            "wallets": try profile.wallets.map(walletObject),
        ]
        if includeSettings { body["appSettings"] = settingsObject(profile.preferences) }
        if includeServers ?? includeSettings { body["serverSettings"] = try serverObject(profile.preferences) }
        guard let password else {
            let data = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
            guard data.count <= maxBytes else { throw WalletError.invalidFile }
            return data
        }
        let salt = try Cryptography.random(16)
        let key = try Cryptography.derive(password, salt: salt, rounds: rounds)
        let plaintext = try JSONSerialization.data(withJSONObject: body)
        let sealed = try Cryptography.seal(plaintext, with: key)
        let envelope: Object = [
            "ibisFullBackup": true, "version": 1, "encrypted": true, "salt": salt.base64EncodedString(),
            "iv": sealed.prefix(12).base64EncodedString(), "data": sealed.dropFirst(12).base64EncodedString(),
        ]
        let data = try JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys])
        guard data.count <= maxBytes else { throw WalletError.invalidFile }
        return data
    }

    /// Android counts UTF-16 code units. The encryption key depends on the
    /// exact bytes, including any combining characters entered on the keyboard.
    static func validPassword(_ password: String, confirmation: String) -> Bool {
        password.utf16.count >= 8 && password.utf8.elementsEqual(confirmation.utf8)
    }

    /// Show plaintext backups directly. An encrypted file needs a password
    /// before we can display or select any entries.
    static func preview(_ file: Data) throws -> Contents? {
        let body = try parse(file)
        if body["encrypted"] as? Bool == true { return nil }
        return try contents(body)
    }

    static func decode(_ file: Data, password: String) throws -> Contents {
        var body = try parse(file)
        if body["encrypted"] as? Bool == true {
            guard let salt = Data(base64Encoded: body.string("salt")), salt.count == 16,
                  let iv = Data(base64Encoded: body.string("iv")), iv.count == 12,
                  let cipher = Data(base64Encoded: body.string("data")), cipher.count >= 16 else {
                throw WalletError.invalidFile
            }
            let key = try Cryptography.derive(password, salt: salt, rounds: rounds)
            guard let data = try? Cryptography.open(iv + cipher, with: key) else { throw WalletError.wrongPassword }
            body = try parse(data)
        }
        return try contents(body)
    }

    private static func contents(_ body: Object) throws -> Contents {
        guard let wallets = body["wallets"] as? [Any], wallets.count <= 1000 else { throw WalletError.invalidFile }
        var result = Contents()
        for entry in wallets {
            guard let object = entry as? Object else { result.skipped += 1; continue }
            do {
                let wallet = try parseWallet(object)
                try wallet.validate()
                result.wallets.append(wallet)
            } catch { result.skipped += 1 }
        }
        result.appSettings = body["appSettings"] as? Object
        result.serverSettings = BackupServers(body)
        return result
    }

    private static func parse(_ data: Data) throws -> Object {
        guard data.count <= maxBytes,
              let object = try JSONSerialization.jsonObject(with: data) as? Object,
              object["ibisFullBackup"] as? Bool == true, object["version"] as? Int == 1 else {
            throw WalletError.invalidFile
        }
        return object
    }

    static func json<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }
}

extension WalletRecord {
    var hasPortableLabels: Bool {
        labels != WalletLabels() || historyMetadata?.isEmpty == false || silentLedger?.labels.isEmpty == false
    }

    /// Android identifies REST nodes by type and endpoint, independent of
    /// the current authorization material. Restoring labels must not rotate it.
    func matchesBackup(_ other: WalletRecord) -> Bool {
        guard source == other.source else { return false }
        guard source == .lightning else { return true }
        guard let left = node, let right = other.node, left.type == right.type else { return false }
        if left.type == .nwc { return left.nwcUri == right.nwcUri }
        return left.host.caseInsensitiveCompare(right.host) == .orderedSame && left.port == right.port
    }
}

extension Dictionary where Key == String, Value == Any {
    func string(_ key: String, _ fallback: String = "") -> String { self[key] as? String ?? fallback }
    func flag(_ key: String, _ fallback: Bool = false) -> Bool { self[key] as? Bool ?? fallback }
    func object(_ key: String) -> [String: Any] { self[key] as? [String: Any] ?? [:] }
}
