import BitcoinDevKit
import Foundation

enum WalletAddressGroup: String, CaseIterable {
    case receive = "Receive"
    case change = "Change"
    case used = "Used"
}

struct AddressEntry: Identifiable, Hashable {
    let address: String
    let index: UInt32
    let change: Bool
    let transactionCount: Int
    let balance: UInt64
    var silent = false
    var holdsOtherAssets = false

    var used: Bool { transactionCount > 0 }
    var id: String { address }

    static func fundedFirst(_ a: Self, _ b: Self) -> Bool {
        let funded = a.balance > 0 || a.holdsOtherAssets
        if funded != (b.balance > 0 || b.holdsOtherAssets) { return funded }
        if a.balance != b.balance { return a.balance > b.balance }
        return a.index > b.index
    }
}

/// Search the entire known address book. Pagination only limits how many
/// unfiltered rows SwiftUI displays, never which addresses a query can find.
struct AddressBrowser {
    static let pageSize = 20
    var query = ""
    private(set) var limit = pageSize

    mutating func expand(_ group: WalletAddressGroup) {
        limit = group == .used ? .max : limit + Self.pageSize
    }

    func results(_ entries: [AddressEntry], labels: [String: String]) -> [AddressEntry] {
        let term = query.trimmed
        guard !term.isEmpty else { return Array(entries.prefix(limit)) }
        let silent = term.lowercased() == "sp" || term.localizedCaseInsensitiveContains("silent")
        return entries.filter { row in
            row.address.localizedCaseInsensitiveContains(term) ||
            labels[row.address]?.localizedCaseInsensitiveContains(term) == true ||
            "#\(row.index)" == term || (silent && row.silent)
        }
    }

    /// Include every revealed index and a gap after the highest used index.
    /// Android peeks at least 100 unused Bitcoin or 60 unused Liquid addresses.
    static func unusedCount(used: Set<UInt32>, revealed: UInt32?, gap: UInt32, minimum: Int) -> Int {
        let usedEnd = used.max().map { Int($0) + 1 } ?? 0
        let revealedEnd = revealed.map { Int($0) + 1 } ?? 0
        return max(minimum, max(usedEnd + Int(gap), revealedEnd) - used.count)
    }
}

/// Aggregate the descriptor wallet's own outputs once per query. Spent
/// outputs keep an address in Used even when its balance has reached zero.
struct BitcoinAddressBook {
    private struct Activity {
        var transactions = Set<String>()
        var balance: UInt64 = 0
    }

    private let wallet: Wallet
    private let wildcard: Bool
    private let hasChange: Bool
    private let gap: UInt32
    private let silent: SilentLedger
    private var receive = [UInt32: Activity]()
    private var change = [UInt32: Activity]()

    init(_ engine: BitcoinWallet) {
        wallet = engine.wallet
        wildcard = engine.descriptors.external.hasWildcard()
        hasChange = engine.descriptors.change != nil
        gap = engine.gap
        silent = engine.silentLedger
        for output in wallet.listOutput() {
            let index = output.derivationIndex
            let amount = output.isSpent ? 0 : output.txout.value.toSat()
            let id = output.outpoint.txid.description
            if output.keychain == .internal {
                change[index, default: Activity()].transactions.insert(id)
                change[index, default: Activity()].balance += amount
            } else {
                receive[index, default: Activity()].transactions.insert(id)
                receive[index, default: Activity()].balance += amount
            }
        }
    }

    func entry(index: UInt32, isChange: Bool = false) -> AddressEntry {
        let chain: KeychainKind = isChange ? .internal : .external
        let stats = isChange ? change[index] : receive[index]
        let address = wallet.peekAddress(keychain: chain, index: index).address.description
        return AddressEntry(address: address, index: index, change: isChange,
                            transactionCount: stats?.transactions.count ?? 0, balance: stats?.balance ?? 0)
    }

    func rows(group: WalletAddressGroup, count: Int? = nil) throws -> [AddressEntry] {
        if let count, !(1...5000).contains(count) { throw WalletError.invalidAmount }
        var result = [AddressEntry]()
        switch group {
        case .used:
            for isChange in [false, true] {
                let activity = isChange ? change : receive
                for index in activity.keys.sorted() {
                    try Task.checkCancellation()
                    result.append(entry(index: index, isChange: isChange))
                }
            }
            result += try silentRows()
            result.sort(by: AddressEntry.fundedFirst)
            if let count { return Array(result.prefix(count)) }
        case .receive, .change:
            let isChange = group == .change
            if isChange && !hasChange { return [] }
            let activity = isChange ? change : receive
            let target = count ?? AddressBrowser.unusedCount(
                used: Set(activity.keys), revealed: wallet.derivationIndex(keychain: isChange ? .internal : .external),
                gap: gap, minimum: 100)
            let limit: UInt32 = wildcard ? 1_000_000 : 1
            for index in 0..<limit where activity[index] == nil {
                try Task.checkCancellation()
                result.append(entry(index: index, isChange: isChange))
                if result.count == target { break }
            }
        }
        return result
    }

    private func silentRows() throws -> [AddressEntry] {
        let grouped = Dictionary(grouping: silent.coins.values, by: \.script)
        var rows = [AddressEntry]()
        for script in grouped.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            try Task.checkCancellation()
            guard let coins = grouped[script], let address = coins.first?.coin.address, !address.isEmpty else { continue }
            let balance = coins.filter(\.available).reduce(UInt64(0)) { $0 + $1.amount }
            rows.append(AddressEntry(address: address, index: UInt32(rows.count), change: false,
                                     transactionCount: coins.count, balance: balance, silent: true))
        }
        return rows
    }

    func fresh(from start: UInt32, reserved: Set<String>) throws -> AddressEntry {
        let limit: UInt32 = wildcard ? 1_000_000 : 1
        guard start < limit else { throw WalletError.invalidAddress }
        var attempts = 0
        for index in start..<limit where receive[index] == nil {
            try Task.checkCancellation()
            let candidate = entry(index: index)
            if !reserved.contains(candidate.address) { return candidate }
            attempts += 1
            if attempts >= 10_000 { break }
        }
        throw WalletError.invalidAddress
    }
}

extension BitcoinWallet {
    func addressPage(group: WalletAddressGroup, count: Int? = nil) async throws -> [AddressEntry] {
        try Task.checkCancellation()
        return try BitcoinAddressBook(self).rows(group: group, count: count)
    }

    /// A preview never advances the BDK derivation index. Reveal only the
    /// chosen receive address once it is about to be used.
    func freshReceive(from index: UInt32, reserved: Set<String>) throws -> AddressEntry {
        let result = try BitcoinAddressBook(self).fresh(from: index, reserved: reserved)
        try revealReceiveAddress(result.index)
        return result
    }

    func receive(index: UInt32) throws -> AddressEntry {
        try revealReceiveAddress(index)
        return BitcoinAddressBook(self).entry(index: index)
    }

    private func revealReceiveAddress(_ index: UInt32) throws {
        guard index < 1_000_000, index == 0 || descriptors.external.hasWildcard() else {
            throw WalletError.invalidAddress
        }
        let current = wallet.derivationIndex(keychain: .external)
        if current == nil || index > (current ?? 0) {
            _ = wallet.revealAddressesTo(keychain: .external, index: index)
        }
    }
}

extension WalletRecord {
    /// Labels reserve addresses for their intended purpose without making
    /// them appear in the on-chain history. Honor outstanding payouts too.
    var reservedBitcoinAddresses: Set<String> {
        var result = Set<String>()
        for (address, label) in labels[.bitcoin].addresses where !label.trimmed.isEmpty {
            result.insert(address.lowercased().hasPrefix("bc1") ? address.lowercased() : address)
        }
        for order in swaps ?? [] where order.direction == .pegOut && !order.discarded {
            result.insert(order.destination)
        }
        for invitation in payjoins ?? [] where !invitation.sender && invitation.active {
            if let request = try? PaymentRequest.parse(invitation.uri) { result.insert(request.destination) }
        }
        return result
    }
}
