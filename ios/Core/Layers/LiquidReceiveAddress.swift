import Foundation

struct LiquidReceiveAddress: Equatable {
    let index: UInt32
    let address: String

    static let indexLimit: UInt32 = 1_000_000

    /// A sparse history does not consume every lower index. Spent outputs
    /// still count. Skip known labels and swap payouts before showing a QR.
    static func firstUnused(from start: UInt32 = 0, used: Set<UInt32>, reserved: Set<String>,
                            derive: (UInt32) throws -> String) throws -> Self {
        var index = start
        var attempts = 0
        while index < indexLimit && attempts < 10_000 {
            try Task.checkCancellation()
            if !used.contains(index) {
                let address = try derive(index)
                if !reserved.contains(key(address)) { return Self(index: index, address: address) }
                attempts += 1
            }
            index += 1
        }
        throw WalletError.invalidAddress
    }

    /// Liquid mainnet Bech32 and Blech32 can be all uppercase. Base58 is
    /// case-sensitive and must keep the original spelling.
    static func key(_ address: String) -> String {
        let value = address.trimmed
        let prefix = value.prefix(3).lowercased()
        return prefix == "lq1" || prefix == "ex1" ? value.lowercased() : value
    }
}

extension WalletRecord {
    var reservedLiquidAddresses: Set<String> {
        var reserved = Set<String>()
        for (address, label) in labels[.liquid].addresses where !label.trimmed.isEmpty {
            reserved.insert(LiquidReceiveAddress.key(address))
        }
        for order in swaps ?? [] where order.direction == .pegIn && !order.discarded {
            reserved.insert(LiquidReceiveAddress.key(order.destination))
        }
        return reserved
    }

    var liquidIndex: UInt32 { layerIndices[PaymentRail.liquid.rawValue] ?? 0 }

    /// Moving back to a gap must not reduce the next full scan's coverage.
    var liquidScanThrough: UInt32 { max(liquidIndex, layerIndices["Liquid.highest"] ?? 0) }

    mutating func rememberLiquidAddress(_ index: UInt32) {
        layerIndices["Liquid.highest"] = max(liquidScanThrough, index)
        layerIndices[PaymentRail.liquid.rawValue] = index
    }
}
