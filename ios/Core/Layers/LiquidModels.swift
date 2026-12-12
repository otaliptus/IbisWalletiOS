import Foundation
#if os(iOS)
import LiquidWalletKit
#endif

enum LiquidAsset {
    static let bitcoin = "6f0279e9ed041c3d710a9f57d0c02928416460c4b722ae3457a11eec381c526d"
    static let tether = "ce091c998b83c78bb71a632313ba3760f1763d9cfcffae02258ffa9865a37bd2"

    static func requireMainnet(_ address: String) throws {
        #if os(iOS)
        guard let parsed = try? LiquidWalletKit.Address(s: address), parsed.network().isMainnet() else {
            throw WalletError.invalidAddress
        }
        #else
        // LWK is available only in the iOS target.
        let lower = address.lowercased()
        guard !["ert1", "el1", "tex1", "tlq1"].contains(where: lower.hasPrefix) else {
            throw WalletError.invalidAddress
        }
        #endif
    }

    /// The Android app uses eight decimals for both USDt and assets without
    /// registry information. A non-policy asset has its own issuance supply.
    static func unit(_ id: String, bitcoinUnit: AmountUnit) -> AmountUnit {
        id == bitcoin ? bitcoinUnit : .bitcoin
    }

    static func maximum(_ id: String?) -> UInt64 {
        guard let id, id != bitcoin else { return AmountUnit.maxMoney }
        return UInt64(Int64.max)
    }

    static func symbol(_ id: String) -> String {
        switch id {
        case bitcoin: "L-BTC"
        case tether: "USDt"
        default: String(id.prefix(8)) + "…"
        }
    }

    /// Keep Android's passphrase-specific SLIP77 derivation separate from LWK's default signer.
    static func passphraseDescriptor(_ phrase: RecoveryPhrase) throws -> String {
        guard phrase.format == .bip39 else { throw WalletError.invalidSeed }
        let blinding = try Cryptography.hmac512(key: "Symmetric key seed", data: phrase.seed()).prefix(32).hex
        let key = try phrase.account(path: "m/84'/1776'/0'")
        return "ct(slip77(\(blinding)),elwpkh([\(key.fingerprint)/84h/1776h/0h]\(key.xpub)/<0;1>/*))"
    }
}

struct LiquidCoin: Codable, Identifiable {
    let id: String
    let asset: String
    let amount: UInt64
    let address: String
    let confirmed: Bool
    let index: UInt32
    let change: Bool
}

struct LiquidSnapshot {
    let id = UUID()
    var descriptor = ""
    var address = ""
    var index: UInt32 = 0
    var height: UInt32 = 0
    var coins = [LiquidCoin]()
    var assets = [String: UInt64]()
    var history = [Activity]()
    var store = [String: Data]()

    func balance(asset: String) -> WalletBalance {
        let confirmed = coins.filter { $0.asset == asset && $0.confirmed }.reduce(UInt64.zero) { $0 + $1.amount }
        return WalletBalance(total: assets[asset] ?? 0, confirmed: confirmed, height: height,
                             history: history.filter { $0.asset == asset })
    }
}

struct LiquidRecipient: Equatable {
    let address: String
    let asset: String
    let amount: UInt64?
}

struct LiquidReview: Identifiable {
    let id = UUID()
    let identifier: String
    let pset: String
    let fee: UInt64
    let recipients: [LiquidRecipient]
    let inputs: [String]
    let raw: Data?
    let txid: String?
}
