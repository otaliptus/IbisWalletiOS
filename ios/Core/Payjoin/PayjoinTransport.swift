import Foundation
import Network
import Security

struct PayjoinEndpoint: Hashable {
    let url: URL
    let host: String
    let port: UInt16

    var onion: Bool { host.hasSuffix(".onion") }

    init(_ raw: String) throws {
        var address = raw.trimmed
        while address.hasSuffix("/") { address.removeLast() }
        guard address.utf8.count <= 2048, !address.contains("\\"),
              let url = URL(string: address, encodingInvalidCharacters: false),
              let host = url.host?.lowercased(), !host.isEmpty, !host.hasSuffix("."),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              let port = UInt16(exactly: url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)),
              port > 0 else { throw WalletError.invalidRequest }
        guard url.scheme?.lowercased() == "https" ||
                (url.scheme?.lowercased() == "http" && host.hasSuffix(".onion")) else {
            throw WalletError.invalidRequest
        }
        self.url = url
        self.host = host
        self.port = port
    }

    /// The relay only sees a CONNECT tunnel to the directory. TLS is required
    /// on the relay as well as on the inner connection to the directory.
    func tunnel() throws -> ProxyConfiguration {
        guard url.scheme?.lowercased() == "https", !onion,
              let port = NWEndpoint.Port(rawValue: port) else { throw WalletError.network }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: port)
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, host)
        var proxy = ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: tls)
        proxy.allowFailover = false
        return proxy
    }

    func verifyRelayTarget(_ target: URL) throws {
        guard target.scheme?.lowercased() == url.scheme?.lowercased(), target.host?.lowercased() == host,
              (target.port ?? (target.scheme?.lowercased() == "https" ? 443 : 80)) == Int(port),
              target.user == nil, target.password == nil, target.fragment == nil else { throw WalletError.network }
    }
}

struct PayjoinServers: Codable, Equatable {
    var directories = ["https://payjo.in", "https://lets.payjo.in"]
    var relays = ["https://pj.benalleng.com", "https://pj.bobspacebkk.com"]

    func validate() throws {
        guard (1...24).contains(directories.count), (1...24).contains(relays.count) else {
            throw WalletError.invalidRequest
        }
        for item in directories {
            let directory = try PayjoinEndpoint(item)
            guard try !compatible(with: directory.host).isEmpty else { throw WalletError.invalidRequest }
        }
    }

    func compatible(with host: String) throws -> [PayjoinEndpoint] {
        try relays.map(PayjoinEndpoint.init).filter { $0.host != host.lowercased() }
    }
}

struct PayjoinTransport {
    let relay: PayjoinEndpoint
    let route: Route

    func keys(directory: PayjoinEndpoint) async throws -> Data {
        guard directory.host != relay.host else { throw WalletError.invalidRequest }
        let url = directory.url.appending(path: ".well-known/ohttp-gateway")
        try route.validate(url)
        var request = URLRequest(url: url)
        request.setValue("application/ohttp-keys", forHTTPHeaderField: "Accept")
        let tunnel = try route.proxy == nil ? relay.tunnel() : nil
        return try await WalletHTTP(route: route).data(request, limit: 65_602, tunnel: tunnel)
    }

    func exchange(sender: Bool, events: String) async throws -> PayjoinUpdate {
        // Never repeat a previous request body, even if a network request failed.
        let exchange = try PayjoinExchange(sender: sender, events: events, relay: relay.url.absoluteString)
        let packet = exchange.packet
        try relay.verifyRelayTarget(packet.url)
        try route.validate(packet.url)
        var request = URLRequest(url: packet.url)
        request.httpMethod = "POST"
        request.httpBody = packet.body
        request.setValue(packet.contentType, forHTTPHeaderField: "Content-Type")
        let response = try await WalletHTTP(route: route).data(request, limit: 65_536)
        try Task.checkCancellation()
        return try exchange.finish(response)
    }
}
