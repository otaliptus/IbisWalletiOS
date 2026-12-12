import Foundation

/// A backup identifies servers by endpoint. IDs and certificate approvals
/// belong to the receiving installation.
struct BackupElectrum {
    private struct Entry {
        let server: ElectrumServer
        let active: Bool
    }

    private let entries: [Entry]

    init(_ list: Any?, liquid: Bool) {
        entries = (list as? [Any] ?? []).compactMap { value in
            guard let item = value as? WalletBackup.Object else { return nil }
            let key = item.string("id").trimmed
            let name = WalletLabels.sanitize(item.string("name")) ?? ""
            var server = ElectrumServer(
                id: (1...128).contains(key.utf8.count) ? key : UUID().uuidString,
                name: name, url: item.string("url"),
                port: item["port"] as? Int ?? (liquid ? 995 : 50001),
                useSsl: item.flag("useSsl", liquid), useTor: item.flag("useTor")
            )
            guard (try? server.endpoint()) != nil else { return nil }
            server.useTor = server.useTor || server.onion
            // Android skips direct plaintext Bitcoin servers on restore.
            guard liquid || server.useSsl || server.useTor else { return nil }
            return Entry(server: server, active: item.flag("isActive"))
        }
    }

    func merge(into servers: inout [ElectrumServer], activeID: inout String?) {
        func endpoint(_ server: ElectrumServer) -> String { "\(server.host):\(server.port)" }
        var indices = [String: Int]()
        for (index, item) in servers.enumerated() { indices[endpoint(item)] = index }
        var ids = Set(servers.map(\.id))

        for entry in entries {
            var server = entry.server
            let key = endpoint(server)
            if let index = indices[key] {
                let local = servers[index]
                // A portable file cannot remove a local TLS pin, or turn a
                // Tor-only connection into a direct connection.
                guard !local.useSsl || server.useSsl else { continue }
                server.id = local.id
                server.certificate = local.certificate
                server.useTor = local.useTor || server.useTor
                if server.name.isEmpty { server.name = local.name }
                servers[index] = server
            } else {
                if ids.contains(server.id) { server.id = UUID().uuidString }
                ids.insert(server.id)
                indices[key] = servers.count
                servers.append(server)
            }
            if entry.active { activeID = server.id }
        }
    }
}
