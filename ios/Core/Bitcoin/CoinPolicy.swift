import Foundation

struct Coin: Codable, Identifiable, Hashable {
    let txid: String
    let index: UInt32
    let value: UInt64
    let address: String
    let script: Data
    let isChange: Bool
    let confirmed: Bool
    var id: String { "\(txid):\(index)" }
}

enum ScriptKind {
    case p2pkh, p2sh, p2wpkh, p2wsh, p2tr, unknown

    init(_ script: Data) {
        switch script.count {
        case 25 where script.starts(with: [0x76, 0xa9, 20]) && script.suffix(2) == Data([0x88, 0xac]): self = .p2pkh
        case 23 where script.starts(with: [0xa9, 20]) && script.last == 0x87: self = .p2sh
        case 22 where script.starts(with: [0, 20]): self = .p2wpkh
        case 34 where script.starts(with: [0, 32]): self = .p2wsh
        case 34 where script.starts(with: [0x51, 32]): self = .p2tr
        default: self = .unknown
        }
    }

    var relayFloor: UInt64 {
        switch self {
        case .p2pkh, .unknown: 546
        case .p2sh: 540
        case .p2wpkh: 294
        case .p2wsh, .p2tr: 330
        }
    }

    var inputSize: Double {
        switch self {
        case .p2wpkh, .p2wsh: 68
        case .p2tr: 57.5
        default: 148
        }
    }
}

struct CoinPolicy: Codable, Equatable {
    static let dustPresets: [UInt64] = [500, 1000]
    static let dustRange: ClosedRange<UInt64> = 1...10_000

    static func customDustLimit(_ value: String) -> UInt64? {
        let digits = value.trimmed
        guard digits.isASCIIDigits, let amount = UInt64(digits), dustRange.contains(amount) else { return nil }
        return amount
    }

    var dustProtection = true
    var dustLimit: UInt64 = 1000
    var requireSelection = false
    var replaceByFee = true
    var confirmedOnly = false
    private var preferChange: Bool?

    var consolidateChange: Bool {
        get { preferChange == true }
        set { preferChange = newValue }
    }

    func suspectedDust(_ coin: Coin, feeRate: Double?, inputSize: Double? = nil) -> Bool {
        guard !coin.isChange, coin.value > 0, coin.value <= dustLimit else { return false }
        let script = ScriptKind(coin.script)
        let rate = feeRate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 5
        let size = inputSize.flatMap { $0 > 0 ? $0 : nil } ?? script.inputSize
        return coin.value < script.relayFloor || Double(coin.value) < ceil(size * max(3, rate))
    }

    func eligible(_ coins: [Coin], frozen: Set<String>, selected: Set<String>,
                  feeRate: Double, inputSize: Double? = nil) throws -> [Coin] {
        if selected.isEmpty && requireSelection { throw WalletError.coinSelection }
        let available = coins.filter { !frozen.contains($0.id) && (!confirmedOnly || $0.confirmed) }
        if selected.isEmpty {
            return available.filter { !dustProtection || !suspectedDust($0, feeRate: feeRate, inputSize: inputSize) }
        }
        let manual = available.filter { selected.contains($0.id) }
        guard Set(manual.map(\.id)) == selected else { throw WalletError.stale }
        return manual
    }
}
