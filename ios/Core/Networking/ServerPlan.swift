import Foundation

/// A one-pass plan prevents endless failover loops. A Tor-only or TLS-only
/// connection must never silently become a direct or plaintext connection.
struct ServerPlan {
    let servers: [ElectrumServer]
    let forceTor: Bool

    init(first: ElectrumServer, alternatives: [ElectrumServer], autoSwitch: Bool, forceTor: Bool) {
        self.forceTor = forceTor
        let requireTor = first.onion || first.useTor
        var seen = Set<String>()
        var items = [ElectrumServer]()
        for candidate in [first] + (autoSwitch ? alternatives : []) {
            guard forceTor || !requireTor || candidate.onion || candidate.useTor,
                  !first.useSsl || candidate.useSsl,
                  let endpoint = try? candidate.endpoint(),
                  seen.insert(endpoint).inserted else { continue }
            items.append(candidate)
        }
        servers = items
    }

    func usesTor(_ server: ElectrumServer) -> Bool { forceTor || server.useTor || server.onion }
}

extension Preferences {
    var automaticBitcoin: Bool {
        get { switchBitcoinServers == true }
        set { switchBitcoinServers = newValue }
    }
    var automaticLiquid: Bool {
        get { switchLiquidServers == true }
        set { switchLiquidServers = newValue }
    }

    func plan(_ first: ElectrumServer, liquid: Bool) -> ServerPlan {
        ServerPlan(first: first, alternatives: liquid ? liquidServers : bitcoinServers,
                   autoSwitch: liquid ? automaticLiquid : automaticBitcoin,
                   forceTor: liquid ? liquidTor : tor)
    }
}
