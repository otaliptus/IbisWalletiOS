import BitcoinDevKit
import Foundation

extension WalletBackup {
    private static let labelFields: [(PaymentRail, String, String)] = [
        (.bitcoin, "addresses", "transactions"), (.liquid, "liquidAddresses", "liquidTransactions"),
        (.spark, "sparkAddresses", "sparkTransactions"), (.ark, "arkAddresses", "arkMovements"),
        (.lightning, "lnNodeAddresses", "lnNodeLabels"),
    ]

    static func parseWallet(_ entry: Object) throws -> WalletRecord {
        let metadata = entry.object("wallet")
        let keys = entry.object("keyMaterial")
        let settings = entry.object("walletSettings")
        let rawType = metadata.string("addressType").trimmed.uppercased().nonempty ?? AddressType.segwit.rawValue
        let network = metadata.string("network").trimmed.uppercased().nonempty ?? "BITCOIN"
        guard let type = AddressType(rawValue: rawType), network == "BITCOIN" else { throw WalletError.invalidKey }
        let path = metadata.string("derivationPath").trimmed
        let kind = metadata.string("walletKind", "BITCOIN")
        func material(_ name: String) -> String? {
            let value = keys.string(name).trimmed
            return value == "null" ? nil : value.nonempty
        }
        let source: WalletSource
        var node: NodeConfiguration?
        let keyFields = ["mnemonic", "privateKey", "extendedPrivateKey", "extendedPublicKey", "watchAddress"]
        let hasBitcoinKeys = keyFields.contains { material($0) != nil } || keys["multisigConfig"] is Object
        // The Liquid descriptor is authoritative only for a standalone
        // watch-only entry. Seed wallets derive it again through LWK.
        if kind == "LIGHTNING_NODE" {
            guard !hasBitcoinKeys else { throw WalletError.invalidKey }
            source = .lightning
            let config = entry.object("lightningNodeConfig")
            let raw = config.string("type")
            guard let backend = NodeConfiguration.Kind(rawValue: raw == "LND_GRPC" ? "LND_REST" : raw) else {
                throw WalletError.invalidKey
            }
            // Android backups before useTls inferred the transport from the
            // certificate. A saved exception never bypasses the connection review.
            let certificate = config.string("tlsCertPem").trimmed
            let legacyTLS = !certificate.isEmpty || !config.flag("allowInsecureTls", true)
            let useTLS = config.flag("useTls", legacyTLS)
            node = try NodeConfiguration(
                type: backend, host: config.string("host"),
                port: config["port"] as? Int ?? backend.defaultPort, useTor: config.flag("useTor"),
                useTls: useTLS, tlsCertPem: useTLS ? certificate : "",
                macaroonHex: config.string("macaroonHex"), rune: config.string("clnRune"),
                nwcUri: config.string("nwcUri")
            ).normalized()
        } else if !hasBitcoinKeys && (kind == "LIQUID_WATCH_ONLY" || settings.flag("liquidWatchOnly")) {
            source = .liquid(settings.string("liquidDescriptor"))
        } else if let config = keys["multisigConfig"] as? Object {
            source = try MultisigImport.restore(config, local: keys.string("localCosignerKeyMaterial").nonempty)
        } else if let phrase = material("mnemonic") {
            let seedFormat = metadata.string("seedFormat").trimmed.uppercased().nonempty ?? "BIP39"
            guard let format = SeedFormat(rawValue: seedFormat) else {
                throw WalletError.invalidSeed
            }
            let recovery = try RecoveryPhrase(phrase, passphrase: keys.string("passphrase"), format: format)
            source = try .fromWords(recovery, type: type, customPath: path)
        } else if let key = material("privateKey") {
            source = .wif(key, type)
        } else {
            // Legacy Android stored some private accounts under extendedPublicKey.
            // A cached address must not turn a signing wallet into a watch wallet.
            let extended = material("extendedPrivateKey") ?? material("extendedPublicKey")
            let bare = extended?.split(separator: "]").last.map(String.init) ?? ""
            if !WalletSource.isPrivateAccount(bare), let address = material("watchAddress") {
                source = .address(address)
            } else if let extended, extended.contains("(") {
                source = try DescriptorPair.imported(extended)
            } else if let extended {
                source = try ImportedAccount(extended, preferred: type, fingerprint: metadata.string("masterFingerprint"),
                                             path: path).source
            } else { throw WalletError.invalidKey }
        }
        let name = WalletLabels.sanitize(metadata.string("name")) ?? "Restored Wallet"
        var wallet = WalletRecord(name: name, source: source)
        wallet.node = node
        if node != nil { wallet.nodeNeedsReview = true }
        if let height = metadata["birthdayHeight"] as? UInt32, height > 0 { wallet.birthday = height }
        let gap = metadata["gapLimit"] as? Int ?? settings["liquidGapLimit"] as? Int ?? 20
        wallet.gap = UInt32(min(5000, max(1, gap)))
        wallet.receiveIndex = settings["iosReceiveIndex"] as? UInt32 ?? 0
        wallet.accountIndices = (settings["iosAccountIndices"] as? [String: UInt32])?.filter {
            $0.key.utf8.count <= 256 && $0.value < 1_000_000
        }
        if let liquid = settings["liquidGapLimit"] as? Int {
            wallet.liquidGap = UInt32(min(5000, max(1, liquid)))
        }
        wallet.layerIndices = settings["iosLayerIndices"] as? [String: UInt32] ?? [:]
        if let rawMillis = metadata["createdAt"] as? Double, rawMillis.isFinite {
            let clamped = min(max(rawMillis, -8_640_000_000_000_000), 8_640_000_000_000_000)
            wallet.created = Date(timeIntervalSince1970: clamped / 1000)
        }
        let frozen = settings["frozenUtxos"] as? [String] ?? []
        wallet.restoreFrozen(frozen + (settings["liquidFrozenUtxos"] as? [String] ?? []))
        wallet.restoreLayers(settings)
        wallet.recordArkKey(settings["arkMaxRevealedKeyIndex"] as? UInt32)
        wallet.recordArkFunding(settings["arkFundingTxids"] as? [String] ?? [])
        try restoreSilentPayments(settings, into: &wallet)
        let labels = entry.object("labels")
        func cleanLabels(_ field: String) -> [String: String] {
            labels.object(field).compactMapValues { ($0 as? String).flatMap(WalletLabels.sanitize) }
        }
        for (rail, addresses, transactions) in labelFields {
            wallet.labels[rail].addresses = cleanLabels(addresses)
            wallet.labels[rail].transactions = cleanLabels(transactions)
        }
        if kind == "LIGHTNING_NODE" {
            wallet.labels[.bitcoin].transactions.merge(cleanLabels("lnNodeOnchainLabels")) { _, rhs in rhs }
        }
        for (rail, key) in HistoryMetadata.backupFields {
            wallet[history: rail] = HistoryMetadata.parse(entry.object(key), rail: rail)
        }
        let extras = portableExtras(entry)
        if !extras.isEmpty { wallet.androidExtras = try JSONSerialization.data(withJSONObject: extras) }
        return wallet
    }

    /// Retain the Android fields still needed to reconcile imported silent
    /// payments. Live provider addresses, pending deposits, embedded databases
    /// and other unknown data must not be copied through a portable backup.
    private static func portableExtras(_ entry: Object) -> Object {
        let keys = ["silentPaymentDestinations", "silentPaymentUtxos", "silentPaymentKnownNonSp"]
        let pending = entry.object("walletSettings").filter { keys.contains($0.key) }
        var result: Object = [:]
        if !pending.isEmpty { result["walletSettings"] = pending }
        if let address = entry.string("lightningAddress").nonempty { result["lightningAddress"] = address }
        return result
    }

    static func walletObject(_ wallet: WalletRecord) throws -> Object {
        var entry = Object()
        if let extras = wallet.androidExtras {
            entry = portableExtras(try JSONSerialization.jsonObject(with: extras) as? Object ?? [:])
        }
        for (rail, field) in HistoryMetadata.backupFields {
            let history = wallet[history: rail]
            if history != HistoryMetadata() { entry[field] = try json(history) }
        }
        let createdMs = wallet.created.timeIntervalSince1970 * 1000
        let safeCreatedMs = createdMs.isFinite
            ? Int64(min(max(createdMs, -8_640_000_000_000_000), 8_640_000_000_000_000))
            : 0
        var metadata: Object = [
            "name": wallet.name, "network": "BITCOIN", "walletKind": "BITCOIN",
            "createdAt": safeCreatedMs,
            "isWatchOnly": !wallet.source.canSign, "isLocked": false,
            "gapLimit": wallet.gap, "policyType": "SINGLE_SIG", "seedFormat": "BIP39",
        ]
        metadata["birthdayHeight"] = wallet.birthday
        var keys = Object()
        var settings = entry.object("walletSettings")
        var addressType = AddressType.segwit
        switch wallet.source {
        case let .mnemonic(phrase, type, path):
            addressType = type
            metadata["seedFormat"] = phrase.format.rawValue
            metadata["derivationPath"] = AccountKey.androidPath(for: path)
            metadata["masterFingerprint"] = try phrase.account(path: path).fingerprint
            keys["mnemonic"] = phrase.words
            keys["passphrase"] = phrase.passphrase.nonempty
        case let .extendedKey(key, type, fingerprint, path):
            addressType = type
            metadata["masterFingerprint"] = fingerprint.nonempty
            metadata["derivationPath"] = path
            keys[wallet.source.canSign ? "extendedPrivateKey" : "extendedPublicKey"] = key
        case .address(let address):
            // Android previews the metadata before it imports the watched script.
            let script = try Address(address: address, network: .bitcoin).scriptPubkey().toBytes()
            switch ScriptKind(script) {
            case .p2pkh: addressType = .legacy
            case .p2sh: addressType = .nested
            case .p2tr: addressType = .taproot
            case .p2wpkh, .p2wsh, .unknown: addressType = .segwit
            }
            metadata["derivationPath"] = "single"
            keys["watchAddress"] = address
        case let .wif(key, type):
            addressType = type
            metadata["derivationPath"] = "single"
            keys["privateKey"] = key
        case .lightning:
            metadata["walletKind"] = "LIGHTNING_NODE"
            metadata["derivationPath"] = "lightning_node"
            if let node = wallet.node {
                var raw = try json(node) as? Object ?? [:]
                raw["clnRune"] = raw.removeValue(forKey: "rune")
                raw["restoreNeedsConfirm"] = true
                entry["lightningNodeConfig"] = raw
            }
        case .liquid(let descriptor):
            metadata["walletKind"] = "LIQUID_WATCH_ONLY"
            metadata["derivationPath"] = "liquid_ct"
            settings["liquidWatchOnly"] = true
            settings["liquidDescriptor"] = descriptor
            settings["liquidGapLimit"] = wallet.gap
        case let .descriptors(external, _, signing):
            if external.contains("multi") {
                let policy = try MultisigImport(name: wallet.name, source: wallet.source)
                addressType = policy.addressType
                try policy.export(keys: &keys, metadata: &metadata)
            } else {
                let pair = try wallet.source.descriptors()
                addressType = pair.singleType ?? .segwit
                if signing != nil {
                    if let account = try? pair.portableAccount() {
                        metadata["masterFingerprint"] = account.fingerprint
                        metadata["derivationPath"] = account.path
                        keys["extendedPrivateKey"] = account.key
                    } else {
                        keys["extendedPrivateKey"] = try pair.portableSignedDescriptor()
                    }
                } else {
                    keys["extendedPublicKey"] = try pair.portableDescriptor()
                }
            }
        }
        metadata["addressType"] = addressType.rawValue
        if metadata["derivationPath"] == nil { metadata["derivationPath"] = addressType.path }
        settings["iosReceiveIndex"] = wallet.receiveIndex
        settings["iosAccountIndices"] = wallet.accountIndices
        settings["iosLayerIndices"] = wallet.layerIndices
        if case .liquid = wallet.source {}
        else if let gap = wallet.liquidGap { settings["liquidGapLimit"] = gap }
        settings["liquidFrozenUtxos"] = nil
        wallet.writeLayers(to: &settings)
        settings["frozenUtxos"] = wallet.frozen.sorted()
        settings["arkMaxRevealedKeyIndex"] = ArkKeyHistory(record: wallet).highest
        settings["arkFundingTxids"] = wallet.arkFundingIDs?.sorted()
        try exportSilentPayments(wallet, into: &settings)
        var labels = Object()
        for (rail, addressKey, txKey) in labelFields {
            labels[addressKey] = wallet.labels[rail].addresses
            labels[txKey] = wallet.labels[rail].transactions
        }
        if wallet.source == .lightning {
            labels["lnNodeOnchainLabels"] = wallet.labels[.bitcoin].transactions
        }
        entry["wallet"] = metadata
        entry["keyMaterial"] = keys
        entry["walletSettings"] = settings
        entry["labels"] = labels
        return entry
    }
}
