import Foundation

/// A manually chosen start survives an offline restart and an interrupted
/// backfill. Only a completed scan turns it into a resume checkpoint.
enum SilentScanStart: Equatable {
    case resume
    case tip
    case custom(String)
    case activation

    static let overlap: UInt32 = 100

    func resolve(tip: UInt32?) throws -> UInt32? {
        let minimum = SilentLedger.activation
        let height: UInt32
        switch self {
        case .resume: return nil
        case .activation: height = minimum
        case .tip:
            guard let tip else { throw WalletError.offline }
            height = tip
        case .custom(let text):
            guard let value = Int32(text.trimmed), value > 0 else { throw WalletError.invalidAmount }
            height = UInt32(value)
        }
        guard height >= minimum, tip.map({ height <= $0 }) ?? true else { throw WalletError.invalidAmount }
        return height
    }

    /// Frigate delivers live and mempool updates after the initial history.
    /// Request the last 100 blocks first, then extend the subscription back
    /// to the full starting block. Only the latter can advance the checkpoint.
    static func recentStart(beforeFullScanFrom start: UInt32, tip: UInt32?) -> UInt32? {
        guard let tip, tip > overlap else { return nil }
        let recent = max(SilentLedger.activation, tip - overlap)
        return recent > start ? recent : nil
    }
}

extension SilentLedger {
    mutating func chooseStart(_ selection: SilentScanStart, tip: UInt32?) throws {
        if let height = try selection.resolve(tip: tip) {
            requestedStart = height
            scanHeight = nil
        }
    }

    func startHeight(birthday: UInt32?, tip: UInt32? = nil) -> UInt32 {
        let overlap = SilentScanStart.overlap
        let height: UInt32
        if let requestedStart {
            height = max(Self.activation, requestedStart > overlap ? requestedStart - overlap : 0)
        } else if let scanHeight, scanHeight > Self.activation + overlap {
            height = scanHeight - overlap
        } else {
            height = max(Self.activation, birthday ?? 0)
        }
        if let tip, tip >= Self.activation { return min(height, tip) }
        return height
    }

    mutating func completeScan(through tip: UInt32) {
        guard tip >= Self.activation else { return }
        scanHeight = max(scanHeight ?? 0, tip)
        requestedStart = nil
    }
}
