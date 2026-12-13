import Foundation

extension DescriptorPair {
    /// Android accepts either branch in a single descriptor. Only synthesize
    /// the companion branch when the file did not specify the pair itself.
    func completingBranches() throws -> DescriptorPair {
        guard change == nil else { return self }
        let body = String(external.description.prefix { $0 != "#" })
        if body.contains("/0/*") {
            return try DescriptorPair(external: body, change: body.replacingOccurrences(of: "/0/*", with: "/1/*"))
        }
        if body.contains("/1/*") {
            return try DescriptorPair(external: body.replacingOccurrences(of: "/1/*", with: "/0/*"), change: body)
        }
        // A bare account inside pkh, wpkh, sh(wpkh) or tr is shorthand for
        // both branches. A fixed key or a nonstandard wildcard stays literal.
        guard let key = singleKey, !key.contains("*"), let bare = key.split(separator: "]").last,
              (try? Base58Check.xpub(String(bare))) != nil else { return self }
        return try DescriptorPair(external: body.replacingOccurrences(of: key, with: key + "/0/*"),
                                  change: body.replacingOccurrences(of: key, with: key + "/1/*"))
    }

    var singleType: AddressType? {
        let body = external.description
        if body.hasPrefix("wpkh(") { return .segwit }
        if body.hasPrefix("sh(wpkh(") { return .nested }
        if body.hasPrefix("pkh(") { return .legacy }
        if body.hasPrefix("tr("), !body.contains(",") { return .taproot }
        return nil
    }

    private var singleKey: String? {
        guard let singleType else { return nil }
        let template = singleType.descriptor("@").split(separator: "@")
        let body = external.description.prefix { $0 != "#" }
        return String(body.dropFirst(template[0].count).dropLast(template[1].count))
    }

    /// Android reads a single descriptor in extendedPublicKey. Two newline-
    /// separated descriptors only worked when importing into iOS again.
    func portableDescriptor() throws -> String {
        guard change != nil else { return external.description }
        let body = String(external.description.prefix { $0 != "#" })
        let reversed = body.contains("/1/*")
        let text = body.replacingOccurrences(of: reversed ? "/1/*" : "/0/*",
                                             with: reversed ? "/<1;0>/*" : "/<0;1>/*")
        return try DescriptorChecksum.checked(text)
    }

    /// Fallback for valid signed single-sig descriptors whose branch or origin
    /// layout cannot be flattened into a single Android extendedPrivateKey.
    func portableSignedDescriptor() throws -> String {
        let secret = external.toStringWithSecret()
        guard change != nil else { return secret }
        let body = String(secret.prefix { $0 != "#" })
        let reversed = body.contains("/1/*")
        let text = body.replacingOccurrences(of: reversed ? "/1/*" : "/0/*",
                                             with: reversed ? "/<1;0>/*" : "/<0;1>/*")
        return try DescriptorChecksum.checked(text)
    }

    /// A signed ordinary descriptor can be exported using Android's explicit
    /// private-account field only if recreating it preserves both scripts.
    func portableAccount() throws -> ImportedAccount {
        guard let type = singleType, let publicKey = singleKey, publicKey.hasSuffix("/0/*"),
              let start = external.toStringWithSecret().range(of: "xprv") else { throw WalletError.invalidPolicy }
        let secret = external.toStringWithSecret()[start.lowerBound...].prefix { $0 != "/" }
        let origin = publicKey.prefix { $0 != "x" }
        let account = try ImportedAccount(String(origin) + secret, preferred: type)
        let pair = try account.source.descriptors()
        guard pair.external.description == external.description, pair.change?.description == change?.description else {
            throw WalletError.invalidPolicy
        }
        return account
    }
}
