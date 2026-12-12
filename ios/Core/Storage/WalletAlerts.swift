import Foundation

/// A missing entry means this rail has not completed an initial sync yet.
/// Merge IDs rather than replacing them when a transaction drops out temporarily.
struct WalletAlerts: Codable, Equatable {
    private var seen = [String: Set<String>]()

    mutating func incoming(_ history: [Activity], rail: PaymentRail) -> Set<String> {
        let key = rail.rawValue
        let previous = seen[key]
        let current = history.filter { $0.rail == rail && !$0.failed && !$0.id.isEmpty }
        let ids = Set(current.map(\.id))
        seen[key, default: []].formUnion(ids)
        guard let previous else { return [] }
        return Set(current.filter(\.received).map(\.id)).subtracting(previous)
    }
}

extension Preferences {
    var keepConnection: Bool {
        get { backgroundConnectivity == true }
        set { backgroundConnectivity = newValue }
    }
}
