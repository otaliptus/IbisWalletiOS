import Foundation

/// Parse a complete coordinator export without inferring a different quorum when a key is missing.
struct MultisigImport {
    typealias Object = [String: Any]
    let name: String?
    let source: WalletSource
    let accounts: [AccountKey]
    let threshold: Int

    init(name: String?, source: WalletSource, expectedAddress: String? = nil) throws {
        let pair = try source.descriptors()
        let descriptor = pair.external.description
        let function = try Self.groups(#"(?:sorted)?multi(?:_a)?\((\d+),"#, in: descriptor)
        guard function.count == 1, let threshold = Int(function[0][0]),
              !descriptor.contains("sortedmulti_a"), pair.change != nil else { throw WalletError.invalidPolicy }
        let keys = try Self.origins(descriptor)
        let total = descriptor.components(separatedBy: "xpub").count - 1
        guard keys.count == total, (2...15).contains(total), (1...total).contains(threshold),
              Set(keys.map(\.xpub)).count == total else { throw WalletError.invalidPolicy }
        if let expectedAddress {
            let first = try pair.external.deriveAddress(index: 0, network: .bitcoin)
            guard first.description == expectedAddress else { throw WalletError.invalidAddress }
        }
        self.name = name
        self.source = source
        self.accounts = keys
        self.threshold = threshold
    }

    static func parse(_ raw: String, signers: [RecoveryPhrase] = []) throws -> Self {
        let text = raw.trimmed
        guard !text.isEmpty, text.utf8.count <= 512_000, !text.lowercased().contains("sortedmulti_a(") else {
            throw WalletError.invalidPolicy
        }
        let lines = text.split(whereSeparator: \.isNewline).map { String($0).trimmed }.filter { !$0.isEmpty }
        if text.hasPrefix("{") {
            guard let json = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object else {
                throw WalletError.invalidPolicy
            }
            return try fromJSON(json, signers: signers)
        }
        if lines.first?.uppercased() == "BSMS 1.0", lines.count >= 2, lines[1].contains("multi") {
            guard (2...4).contains(lines.count) else { throw WalletError.invalidPolicy }
            var template = lines[1]
            if template.contains("/**") {
                guard lines.count >= 3 else { throw WalletError.invalidPolicy }
                let paths = lines[2].split(separator: ",").map { String($0).trimmed }
                guard paths.sorted() == ["/0/*", "/1/*"] else { throw WalletError.invalidPolicy }
                template = String(template.prefix { $0 != "#" }).replacingOccurrences(of: "/**", with: "/<0;1>/*")
            }
            return try descriptor(template, signers: signers, firstAddress: lines.count > 3 ? lines[3] : nil)
        }
        if text.contains("multi(") || text.contains("multi_a(") {
            return try descriptor(text, signers: signers)
        }
        func field(_ key: String) -> String? {
            lines.first { $0.lowercased().hasPrefix(key.lowercased() + ":") }.map {
                String($0.dropFirst(key.count + 1)).trimmed
            }
        }
        guard let quorum = try policy(field("Policy") ?? text) else { throw WalletError.invalidPolicy }
        let script = try scriptType(field("Format"))
        var currentPath = script.path()
        var keys = [AccountKey]()
        for line in lines where !line.hasPrefix("#") {
            let lower = line.lowercased()
            if lower.hasPrefix("derivation:") {
                let value = String(line.dropFirst("derivation:".count)).trimmed
                if !value.isEmpty { currentPath = value }
                continue
            }
            if line.hasPrefix("[") || (try? groups(#"^[0-9a-fA-F]{8}\s*[:=]\s*[xyzYZ]pub"#, in: line))?.isEmpty == false {
                keys.append(try account(line, fallbackPath: currentPath))
            }
        }
        guard keys.count == quorum.total else { throw WalletError.invalidPolicy }
        let source = try script.source(threshold: quorum.required, accounts: keys, sorted: true, signers: signers)
        return try Self(name: field("Name"), source: source)
    }

    static func originKey(_ value: String) throws -> AccountKey {
        let pattern = #"^\[\s*([0-9a-fA-F]{8})\s*/\s*((?:m/)?[0-9/'hH ]+)\]\s*([xyzYZ]pub[1-9A-HJ-NP-Za-km-z]+)$"#
        guard let fields = try groups(pattern, in: value).first else { throw WalletError.invalidKey }
        return try .watch(fields[2], fingerprint: fields[0], path: fields[1])
    }

    static func account(_ line: String, fallbackPath: String) throws -> AccountKey {
        let value = line.trimmed
        if value.hasPrefix("[") { return try originKey(value) }
        let match = try groups(#"^([0-9a-fA-F]{8})\s*[:=]\s*([xyzYZ]pub[1-9A-HJ-NP-Za-km-z]+)$"#, in: value)
        guard let key = match.first else { throw WalletError.invalidKey }
        return try .watch(key[1], fingerprint: key[0], path: fallbackPath)
    }

    private static func fromJSON(_ json: Object, signers: [RecoveryPhrase]) throws -> Self {
        func first(_ object: Object, _ fields: String...) -> String? {
            fields.compactMap { (object[$0] as? String)?.trimmed.nonempty }.first
        }
        let name = first(json, "name", "label")
        if let receive = first(json, "recv_descriptor", "receive_descriptor", "external_descriptor", "descriptor") {
            let change = first(json, "change_descriptor", "internal_descriptor")
            let pair = [receive, change].compactMap { $0 }.joined(separator: "\n")
            return try descriptor(pair, name: name, signers: signers)
        }
        let keys = ["extendedPublicKeys", "keys", "keystores", "cosigners"].compactMap { json[$0] as? [Object] }.first
        guard let keys, (2...15).contains(keys.count) else { throw WalletError.invalidPolicy }
        let quorum = json["quorum"] as? Object
        let parsed = try policy(first(json, "policy", "Policy") ?? "")
        let threshold = quorum?["requiredSigners"] as? Int ?? quorum?["required"] as? Int
            ?? json["threshold"] as? Int ?? parsed?.required
        let total = quorum?["totalSigners"] as? Int ?? quorum?["total"] as? Int ?? parsed?.total
        guard let threshold, total == nil || total == keys.count, quorum == nil || total != nil else {
            throw WalletError.invalidPolicy
        }
        let script = try scriptType(first(json, "addressType", "scriptType", "script_type", "format"))
        let policyType = first(json, "policyType", "policy_type")?.lowercased()
        let sorted = json["sorted"] as? Bool ?? policyType.map { !$0.contains("unsorted") && $0.contains("sorted") } ?? true
        let accounts = try keys.map { entry -> AccountKey in
            guard let key = first(entry, "xpub", "extendedPublicKey", "bip32Xpub", "ExtPubKey") else {
                throw WalletError.invalidKey
            }
            let fingerprint = first(entry, "xfp", "fingerprint", "masterFingerprint", "master_fingerprint", "MasterFingerprint")
            let path = first(entry, "bip32Path", "path", "derivationPath", "derivation") ?? script.path()
            return try .watch(key, fingerprint: fingerprint ?? "00000000", path: path)
        }
        let source = try script.source(threshold: threshold, accounts: accounts, sorted: sorted, signers: signers)
        return try Self(name: name, source: source)
    }

    private static func scriptType(_ text: String?) throws -> MultisigScript {
        let value = text?.uppercased().replacingOccurrences(of: "_", with: "-") ?? "P2WSH"
        if value.contains("P2TR") || value.contains("TAPROOT") { return .taproot }
        if (value.contains("P2SH") && (value.contains("P2WSH") || value.contains("WSH"))) || value.contains("NESTED") {
            return .nested
        }
        if value.contains("P2SH") || value.contains("LEGACY") { return .legacy }
        if value.contains("P2WSH") || value.contains("NATIVE") { return .native }
        throw WalletError.invalidPolicy
    }

    private static func policy(_ text: String) throws -> (required: Int, total: Int)? {
        let matches = try groups(#"(\d{1,2})\s*(?:of|/)\s*(\d{1,2})"#, in: text.lowercased())
        guard let values = matches.first, let required = Int(values[0]), let total = Int(values[1]) else { return nil }
        return (required, total)
    }

    private static func origins(_ text: String) throws -> [AccountKey] {
        let pattern = #"\[\s*([0-9a-fA-F]{8})/([0-9/'h]+)\]\s*([xyzYZ]pub[1-9A-HJ-NP-Za-km-z]+)"#
        return try groups(pattern, in: text).map { try .watch($0[2], fingerprint: $0[0], path: $0[1]) }
    }

    private static func groups(_ pattern: String, in text: String) throws -> [[String]] {
        let expression = try NSRegularExpression(pattern: pattern)
        return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (1..<match.numberOfRanges).map { (text as NSString).substring(with: match.range(at: $0)) }
        }
    }
}
