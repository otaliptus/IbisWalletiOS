import BitcoinDevKit
import Foundation

extension AccountKey: CustomStringConvertible, CustomDebugStringConvertible {
    var description: String { "AccountKey(\(fingerprint), \(path))" }
    var debugDescription: String { description }
}

extension MultisigImport {
    func matchingKey(for phrase: RecoveryPhrase) throws -> AccountKey {
        // Several slots can share a fingerprint. Always check the account
        // key derived at the individual slot's path as well.
        let root = try SeedPhrase.root(seed: phrase.seed())
        let fingerprint = root.asPublic().masterFingerprint()
        for account in accounts where account.fingerprint == fingerprint {
            let derived = try root.derive(path: DerivationPath(path: account.path))
            let xpub = derived.asPublic().description.split(separator: "]").last
            guard xpub == Substring(account.xpub) else { continue }
            var key = account
            key.xprv = derived.description.split(separator: "]").last.map(String.init)
            guard key.xprv?.hasPrefix("xprv") == true else { throw WalletError.invalidKey }
            return key
        }
        throw WalletError.invalidKey
    }

    /// One phrase or origin-prefixed account xprv per line. Validate the
    /// entire batch before changing the displayed signer list.
    func localSigners(_ input: String, passphrase: String = "") throws -> [AccountKey] {
        let lines = input.split(whereSeparator: \.isNewline).map { String($0).trimmed }.filter { !$0.isEmpty }
        guard !lines.isEmpty, lines.count <= 15, input.utf8.count <= 16_384 else { throw WalletError.invalidKey }
        var keys = [AccountKey]()
        var seen = Set<String>()
        for line in lines {
            let key: AccountKey
            if line.hasPrefix("[") {
                guard let end = line.firstIndex(of: "]") else { throw WalletError.invalidKey }
                let fields = line[..<end].dropFirst().split(separator: "/", maxSplits: 1)
                guard fields.count == 2, fields[0].count == 8 else { throw WalletError.invalidKey }
                let origin = try AccountKey.canonicalPath(String(fields[1]))
                let secret = String(line[line.index(after: end)...])
                guard secret.hasPrefix("xprv") else { throw WalletError.invalidKey }
                let decoded = try DescriptorSecretKey.fromString(privateKey: secret)
                let publicKey = decoded.asPublic().description
                guard var match = accounts.first(where: {
                    $0.fingerprint == fields[0].lowercased() && $0.path == origin && $0.xpub == publicKey
                }) else { throw WalletError.invalidKey }
                match.xprv = secret
                key = match
            } else {
                let words = line.isASCIIDigits ? try SeedPhrase.fromQR(line) : line
                key = try matchingKey(for: RecoveryPhrase(words, passphrase: passphrase))
            }
            if seen.insert(key.xpub).inserted { keys.append(key) }
        }
        return keys
    }

    func attaching(_ keys: [AccountKey]) throws -> WalletSource {
        if keys.isEmpty { return source }
        guard case let .descriptors(external, change?, nil) = source,
              Set(keys.map(\.xpub)).count == keys.count else { throw WalletError.invalidPolicy }
        var signing = [external, change].map { String($0.prefix { $0 != "#" }) }.joined(separator: "\n")
        for key in keys {
            guard let secret = key.xprv, accounts.contains(where: {
                $0.fingerprint == key.fingerprint && $0.path == key.path && $0.xpub == key.xpub
            }) else { throw WalletError.invalidKey }
            signing = signing.replacingOccurrences(of: key.xpub, with: secret)
        }
        let result = WalletSource.descriptors(external: external, change: change, signingPair: signing)
        // BDK must recover both original public descriptors from the signed pair.
        _ = try result.descriptors()
        return result
    }
}
