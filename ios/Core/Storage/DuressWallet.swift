import Foundation

/// Only the information entered in the setup flow can cross into a new profile.
/// Never copy the owner's history, provider credentials or connection defaults.
struct DuressWallet {
    private let name: String
    private let source: WalletSource
    private let gap: UInt32
    private let birthday: UInt32?

    init(_ wallet: WalletRecord) {
        name = wallet.name
        source = wallet.source
        gap = wallet.gap
        birthday = wallet.birthday
    }

    func profile(for owner: Profile) throws -> Profile {
        guard owner.current != nil else { throw WalletError.walletRequired }
        guard source.isBitcoin else { throw WalletError.invalidKey }
        let record = WalletRecord(name: name, source: source, gap: gap, birthday: birthday)
        var profile = Profile()
        profile.welcomed = true
        profile.preferences.language = owner.preferences.language
        profile.preferences.typeface = owner.preferences.typeface
        profile.preferences.theme = owner.preferences.theme
        profile.preferences.dateStyle = owner.preferences.dateStyle
        try profile.add(record)
        let first = try source.firstReceivingAddress()
        for other in owner.wallets where other.source.isBitcoin {
            if source == other.source || (source.recovery != nil && source.recovery == other.source.recovery) {
                throw WalletError.duplicate
            }
            guard try other.source.firstReceivingAddress() != first else { throw WalletError.duplicate }
        }
        return profile
    }
}

private extension WalletSource {
    func firstReceivingAddress() throws -> String {
        if case .address(let address) = self { return address }
        return try BitcoinWallet(source: self, snapshot: nil, gap: 1).receive(index: 0).address
    }
}
