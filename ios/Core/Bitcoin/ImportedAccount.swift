import Foundation

/// A hardware wallet may embed its origin in the key, supply it as metadata,
/// or export an account with no fingerprint. Preserve the account depth.
struct ImportedAccount {
    let key: String
    let type: AddressType
    let fingerprint: String
    let path: String

    init(_ raw: String, preferred: AddressType, fingerprint: String = "", path: String? = nil,
         inferType: Bool = false) throws {
        var bare = raw.trimmed
        var master = fingerprint.trimmed
        var origin = path?.trimmed.nonempty
        if bare.hasPrefix("[") {
            guard let end = bare.firstIndex(of: "]") else { throw WalletError.invalidKey }
            let parts = bare[..<end].dropFirst().split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            guard let first = parts.first, first.utf8.count == 8 else { throw WalletError.invalidKey }
            master = String(first)
            if parts.count == 2 {
                guard !parts[1].isEmpty else { throw WalletError.invalidKey }
                if origin == nil { origin = "m/" + parts[1] }
            }
            bare = String(bare[bare.index(after: end)...]).trimmed
        }
        // Reject SLIP-132 multisig keys (Ypub/Zpub/Yprv/Zprv) from single-sig import.
        guard !["Ypub", "Zpub", "Yprv", "Zprv"].contains(where: bare.hasPrefix) else { throw WalletError.invalidKey }
        let version: AddressType? = bare.hasPrefix("z") ? .segwit : bare.hasPrefix("y") ? .nested : nil
        let normalized = try origin.map { try AccountKey.originPath($0, key: bare) }
        let purpose = normalized?.split(separator: "/").dropFirst().first?.filter { $0 != "'" }
        let standard = AddressType.allCases.first { String($0.purpose) == purpose }
        type = inferType ? standard ?? version ?? preferred : preferred
        // A declared script, SLIP-132 version and standard purpose must all
        // agree. Never silently derive a different account to make a key fit.
        guard version == nil || type == version, standard == nil || type == standard else {
            throw WalletError.invalidKey
        }
        self.fingerprint = master.lowercased()
        self.path = normalized ?? type.path
        key = WalletSource.isPrivateAccount(bare) ? bare : try Base58Check.xpub(bare)
        _ = try source.descriptors()
    }

    var source: WalletSource { .extendedKey(key, type, fingerprint: fingerprint, path: path) }
    var decoded: WalletImport { .account(key, type, fingerprint: fingerprint, path: path) }
}
