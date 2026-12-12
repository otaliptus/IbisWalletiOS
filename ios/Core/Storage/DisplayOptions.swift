import Foundation

enum SwipeMode: String, CaseIterable, Codable {
    case disabled = "DISABLED"
    case tabs = "SEND_RECEIVE"
    case wallets = "WALLETS"
    case layers = "LAYERS"

    var title: String {
        switch self {
        case .disabled: "Disabled"
        case .tabs: "Send and receive"
        case .wallets: "Wallets"
        case .layers: "Layers"
        }
    }
}

enum QRDensity: String, CaseIterable {
    case low = "LOW", medium = "MEDIUM", high = "HIGH"

    var delay: Int {
        switch self {
        case .low: 300
        case .medium: 340
        case .high: 380
        }
    }

    /// Retain the old integer preference so existing encrypted profiles stay readable.
    var size: Int {
        switch self {
        case .low: 120
        case .medium: 200
        case .high: 300
        }
    }

    func fragmentLength(count: Int, liquid: Bool) -> Int {
        let lengths: [Int]
        switch (self, liquid) {
        case (.low, false): lengths = [180, 220, 240, 280]
        case (.medium, false): lengths = [220, 280, 320, 360]
        case (.high, false): lengths = [280, 340, 400, 440]
        case (.low, true): lengths = [100, 120, 140, 180]
        case (.medium, true): lengths = [140, 180, 220, 240]
        case (.high, true): lengths = [180, 220, 260, 300]
        }
        switch count {
        case ..<2000: return lengths[0]
        case ..<6000: return lengths[1]
        case ..<12000: return lengths[2]
        default: return lengths[3]
        }
    }
}

extension Preferences {
    var swipeMode: SwipeMode {
        get { swipeSelection ?? (swipe ? .tabs : .disabled) }
        set { swipeSelection = newValue; swipe = newValue != .disabled }
    }

    var density: QRDensity {
        get { QRDensity.allCases.first { $0.size == qrDensity } ?? .medium }
        set { qrDensity = newValue.size }
    }
}
