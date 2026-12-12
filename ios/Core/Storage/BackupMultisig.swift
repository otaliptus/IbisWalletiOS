import Foundation

/// Derive the Android policy and signer list from the verified descriptors.
/// Never let optional display fields change the actual spending policy.
extension MultisigImport {
    var script: MultisigScript {
        guard case let .descriptors(external, _, _) = source else { return .native }
        if external.hasPrefix("tr(") { return .taproot }
        if external.hasPrefix("sh(wsh(") { return .nested }
        if external.hasPrefix("sh(") { return .legacy }
        return .native
    }

    var androidScript: String { script == .nested ? "P2SH_P2WSH" : script.rawValue }

    var addressType: AddressType {
        switch script {
        case .legacy: .legacy
        case .taproot: .taproot
        default: .segwit
        }
    }

    static func restore(_ config: WalletBackup.Object, local: String?) throws -> WalletSource {
        let external = config.string("externalDescriptor")
        let change = config.string("internalDescriptor")
        let pair = try DescriptorPair(external: external, change: change.nonempty)
        guard let internalBranch = pair.change else { throw WalletError.invalidPolicy }
        let embedded = [pair.external, internalBranch].map {
            String($0.toStringWithSecret().prefix { $0 != "#" })
        }.joined(separator: "\n")
        let signing = local ?? (embedded.contains("xprv") ? embedded : nil)
        let source = WalletSource.descriptors(external: pair.external.description,
                                              change: internalBranch.description, signingPair: signing)
        let quorum = try MultisigImport(name: nil, source: source)
        if let threshold = config["threshold"] as? Int, threshold != quorum.threshold { throw WalletError.invalidPolicy }
        if let total = config["totalCosigners"] as? Int, total != quorum.accounts.count { throw WalletError.invalidPolicy }
        if let script = config["scriptType"] as? String, script != quorum.androidScript { throw WalletError.invalidPolicy }
        if let sorted = config["isSorted"] as? Bool, quorum.script != .taproot,
           sorted != external.contains("sortedmulti(") { throw WalletError.invalidPolicy }
        // The script tree must have only the intended quorum path.
        if quorum.script == .taproot {
            guard external.hasPrefix("tr(\(MultisigScript.nums),multi_a("), !external.contains("{") else {
                throw WalletError.invalidPolicy
            }
        }
        if let keys = config["cosigners"] as? [WalletBackup.Object], !keys.isEmpty {
            let publicKeys = try keys.map { try Base58Check.xpub($0.string("xpub")) }
            let expected = quorum.accounts.map(\.xpub)
            if external.contains("sortedmulti(") {
                guard publicKeys.sorted() == expected.sorted() else { throw WalletError.invalidPolicy }
            } else if publicKeys != expected { throw WalletError.invalidPolicy }
        }
        return source
    }

    func export(keys: inout WalletBackup.Object, metadata: inout WalletBackup.Object) throws {
        guard case let .descriptors(external, change?, signing) = source else { throw WalletError.invalidPolicy }
        let cosigners = accounts.map {
            ["fingerprint": $0.fingerprint, "derivationPath": String($0.path.dropFirst(2)), "xpub": $0.xpub]
        }
        let signers = accounts.compactMap { account -> String? in
            guard let signing, signing.contains(account.origin + "xprv") else { return nil }
            return account.fingerprint
        }
        metadata["policyType"] = "MULTISIG"
        metadata["derivationPath"] = "multisig"
        metadata["masterFingerprint"] = accounts.first?.fingerprint
        metadata["multisigThreshold"] = threshold
        metadata["multisigTotalCosigners"] = accounts.count
        metadata["multisigScriptType"] = androidScript
        metadata["localCosignerFingerprint"] = signers.first
        if !signers.isEmpty { metadata["localCosignerFingerprints"] = signers }
        keys["multisigConfig"] = [
            "name": name ?? "Multisig", "externalDescriptor": external, "internalDescriptor": change,
            "threshold": threshold, "totalCosigners": accounts.count, "scriptType": androidScript,
            "isSorted": external.contains("sortedmulti("), "cosigners": cosigners,
        ] as WalletBackup.Object
        keys["extendedPublicKey"] = external
        keys["localCosignerKeyMaterial"] = signing
    }
}
