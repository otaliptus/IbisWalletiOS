import BitcoinDevKit
import Foundation

/// A coordinator can provide one branch, both branches in either order,
/// or a BIP 389 descriptor. Compare the full policy before rebuilding it.
struct MultisigDescriptor {
    enum Branch { case receive, change, both }
    let script: MultisigScript
    let sorted: Bool
    let threshold: Int
    let accounts: [AccountKey]
    let branch: Branch

    init(_ raw: String) throws {
        // Android rebuilds checksums after normalizing pasted whitespace
        // and SLIP-132 versions. Every key still has its own Base58Check.
        let parts = raw.split(separator: "#", omittingEmptySubsequences: false)
        guard parts.count == 1 || (parts.count == 2 && String(parts[1]).trimmed.count == 8) else {
            throw WalletError.invalidPolicy
        }
        let text = parts[0].filter { !$0.isWhitespace }
        let wrappers: [(String, String, MultisigScript)] = [
            ("sh(wsh(", "))", .nested),
            ("wsh(", ")", .native),
            ("sh(", ")", .legacy),
            ("tr(\(MultisigScript.nums),", ")", .taproot),
        ]
        guard let (prefix, suffix, script) = wrappers.first(where: { text.hasPrefix($0.0) && text.hasSuffix($0.1) })
        else { throw WalletError.invalidPolicy }
        let policy = text.dropFirst(prefix.count).dropLast(suffix.count)
        let function = script == .taproot ? "multi_a(" : policy.hasPrefix("sortedmulti(") ? "sortedmulti(" : "multi("
        guard policy.hasPrefix(function), policy.hasSuffix(")") else { throw WalletError.invalidPolicy }
        let fields = policy.dropFirst(function.count).dropLast().split(separator: ",", omittingEmptySubsequences: false)
        guard (3...16).contains(fields.count), let required = Int(fields[0]), (1..<fields.count).contains(required)
        else { throw WalletError.invalidPolicy }

        var keys = [AccountKey]()
        var commonBranch: Branch?
        for field in fields.dropFirst() {
            guard let end = field.firstIndex(of: "]") else { throw WalletError.invalidKey }
            let keyEnd = field[end...].firstIndex(of: "/") ?? field.endIndex
            let branch: Branch
            switch field[keyEnd...] {
            case "/0/*": branch = .receive
            case "/1/*": branch = .change
            case "/<0;1>/*", "/<1;0>/*", "": branch = .both
            default: throw WalletError.invalidPolicy
            }
            guard commonBranch == nil || commonBranch == branch else { throw WalletError.invalidPolicy }
            commonBranch = branch
            keys.append(try MultisigImport.originKey(String(field[..<keyEnd])))
        }
        guard let commonBranch, Set(keys.map(\.xpub)).count == keys.count else { throw WalletError.invalidPolicy }
        self.script = script
        sorted = function == "sortedmulti("
        threshold = required
        accounts = keys
        branch = commonBranch
    }

    private var identities: [String] {
        let keys = accounts.map { $0.origin + $0.xpub }
        return sorted ? keys.sorted() : keys
    }

    func matches(_ other: Self) -> Bool {
        script == other.script && sorted == other.sorted && threshold == other.threshold && identities == other.identities
    }

    /// An offline signer may have no local UTXOs. Use the cosigner origins
    /// only to decide whether to display this wallet's signature counter.
    func matchesOrigins(in inputs: [Input]) -> Bool {
        let expected = Set(accounts.map { $0.fingerprint.lowercased() })
        return inputs.contains { input in
            let keys = input.bip32Derivation.values.map(\.fingerprint)
            let taproot = input.tapKeyOrigins.values.map(\.keySource.fingerprint)
            return expected.isSubset(of: (keys + taproot).map { $0.lowercased() })
        }
    }
}

extension MultisigImport {
    static func descriptor(_ input: String, name: String? = nil, signers: [RecoveryPhrase],
                           firstAddress: String? = nil) throws -> Self {
        let lines = input.split(whereSeparator: \.isNewline).map { String($0).trimmed }.filter { !$0.isEmpty }
        guard (1...2).contains(lines.count) else { throw WalletError.invalidPolicy }
        let branches = try lines.map(MultisigDescriptor.init)
        let receiving = branches.first(where: { $0.branch == .receive }) ?? branches[0]
        guard branches.allSatisfy(receiving.matches),
              branches.count == 1 || branches[0].branch != branches[1].branch || branches[0].branch == .both else {
            throw WalletError.invalidPolicy
        }
        let source = try receiving.script.source(threshold: receiving.threshold, accounts: receiving.accounts,
                                                 sorted: receiving.sorted, signers: signers)
        return try Self(name: name, source: source, expectedAddress: firstAddress)
    }
}
