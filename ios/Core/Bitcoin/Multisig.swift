import BitcoinDevKit
import Foundation

enum MultisigScript: String, CaseIterable, Codable {
    case native = "P2WSH"
    case nested = "P2SH-P2WSH"
    case legacy = "P2SH"
    case taproot = "P2TR"

    static let nums = "50929b74c1a04954b78b4b6035e97a5e078a5a0f28ec96d547bfee9ace803ac0"

    func path(account: Int = 0) -> String {
        if self == .taproot { return "m/87'/0'/\(account)'" }
        let branch = self == .native ? 2 : self == .nested ? 1 : 0
        return "m/48'/0'/\(account)'/\(branch)'"
    }

    func wrap(_ policy: String) -> String {
        switch self {
        case .native: "wsh(\(policy))"
        case .nested: "sh(wsh(\(policy)))"
        case .legacy: "sh(\(policy))"
        case .taproot: "tr(\(Self.nums),\(policy))"
        }
    }

    func source(threshold: Int, accounts: [AccountKey], sorted: Bool,
                signers: [RecoveryPhrase]) throws -> WalletSource {
        guard (2...15).contains(accounts.count), (1...accounts.count).contains(threshold),
              Set(accounts.map(\.xpub)).count == accounts.count,
              accounts.allSatisfy({ !$0.origin.isEmpty }) else { throw WalletError.invalidPolicy }
        let function = self == .taproot ? "multi_a" : sorted ? "sortedmulti" : "multi"
        func branch(_ i: Int) -> String {
            let keys = accounts.map { "\($0.origin)\($0.xpub)/\(i)/*" }.joined(separator: ",")
            return wrap("\(function)(\(threshold),\(keys))")
        }
        return try DescriptorPair(external: branch(0), change: branch(1)).source(signers: signers)
    }
}

extension DescriptorPair {
    fileprivate func source(signers: [RecoveryPhrase]) throws -> WalletSource {
        let signed = try signers.reduce(self) { try $0.addingSigner($1) }
        let material = [signed.external, signed.change].compactMap { $0 }.map {
            String($0.toStringWithSecret().prefix { $0 != "#" })
        }.joined(separator: "\n")
        return .descriptors(external: external.description, change: change?.description,
                            signingPair: signers.isEmpty ? nil : material)
    }

    /// Match the full cosigner xpub at the recorded origin before substituting the private account key.
    func addingSigner(_ phrase: RecoveryPhrase) throws -> Self {
        func signable(_ descriptor: Descriptor) throws -> String {
            let text = String(descriptor.toStringWithSecret().prefix(while: { $0 != "#" }))
            let pattern = #"\[([a-fA-F0-9]{8})([0-9/'h]*)\](xpub[1-9A-HJ-NP-Za-km-z]+)"#
            let regex = try NSRegularExpression(pattern: pattern)
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let fields = (1...3).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
                guard fields.count == 3 else { continue }
                let account = try phrase.account(path: "m" + fields[1])
                guard account.fingerprint == fields[0].lowercased(), account.xpub == fields[2],
                      let secret = account.xprv else { continue }
                return text.replacingOccurrences(of: fields[2], with: secret)
            }
            throw WalletError.invalidKey
        }
        return try Self(external: signable(external), change: change.map(signable))
    }

    static func imported(_ text: String, signers: [RecoveryPhrase] = []) throws -> WalletSource {
        let lines = text.split(whereSeparator: \.isNewline).map { String($0).trimmed }.filter { !$0.isEmpty }
        guard let first = lines.first, lines.count <= 2 else { throw WalletError.invalidPolicy }
        let pair = try Self(external: first, change: lines.count == 2 ? lines[1] : nil)
        for branch in [pair.external, pair.change].compactMap({ $0 }) {
            // Import private material only through an explicit signing source.
            guard branch.toStringWithSecret() == branch.description else { throw WalletError.invalidPolicy }
            let descriptor = branch.description
            if descriptor.hasPrefix("tr("), descriptor.contains(","),
               !(descriptor.hasPrefix("tr(\(MultisigScript.nums),multi_a(") &&
                 !descriptor.contains("{") && !descriptor.contains("}")) {
                throw WalletError.invalidPolicy
            }
        }
        let complete = try pair.completingBranches()
        let source = try complete.source(signers: signers)
        _ = try source.descriptors().makeWallet(Persister.newInMemory())
        return source
    }
}
