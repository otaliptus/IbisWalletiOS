import Foundation
import Security

extension NodeConfiguration.Kind {
    var name: String {
        switch self {
        case .lnd: "LND"
        case .cln: "Core Lightning"
        case .nwc: "Nostr Wallet Connect"
        }
    }

    var defaultPort: Int { self == .cln ? 3010 : 8080 }
}

struct NWCConnection {
    let peer: Data
    let secret: Data
    let relays: [URL]
    let lightningAddress: String?

    init(_ raw: String) throws {
        var uri = raw.removingWhitespace
        if uri.lowercased().hasPrefix("lightning:") { uri.removeFirst(10) }
        if !uri.contains("://") { uri = "nostr+walletconnect://" + uri }
        guard uri.utf8.count <= 65_536, let parts = URLComponents(string: uri),
              ["nostr+walletconnect", "nostrwalletconnect"].contains(parts.scheme?.lowercased() ?? ""),
              parts.port == nil, parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.path.isEmpty, let host = parts.host else { throw WalletError.invalidRequest }
        let items = parts.queryItems ?? []
        let secrets = items.filter { $0.name == "secret" }.compactMap(\.value)
        guard secrets.count == 1, let secret = Data(hex: secrets[0]), secret.count == 32,
              let peer = Data(hex: host), peer.count == 32 else { throw WalletError.invalidKey }
        let curve = try Curve()
        _ = try curve.publicKey(secret)
        _ = try curve.point(Data([2]) + peer)
        let relays: [URL] = try items.filter { $0.name == "relay" }.map { item in
            guard let text = item.value, let url = URL(string: text),
                  let host = url.host?.lowercased(), !host.isEmpty, !host.hasSuffix("."),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "wss" || (scheme == "ws" && host.hasSuffix(".onion")),
                  url.user == nil, url.password == nil, url.fragment == nil else {
                throw WalletError.invalidRequest
            }
            return url
        }
        guard (1...16).contains(relays.count) else { throw WalletError.invalidRequest }
        self.relays = relays
        self.secret = secret
        self.peer = peer
        lightningAddress = items.first { $0.name == "lud16" }?.value?.nonempty
    }
}

extension NodeConfiguration {
    var needsTor: Bool {
        if type == .nwc {
            return useTor || (try? NWCConnection(nwcUri).relays.contains {
                $0.host?.lowercased().hasSuffix(".onion") == true
            }) == true
        }
        return useTor || host.lowercased().hasSuffix(".onion")
    }

    static func parse(_ raw: String) throws -> NodeConfiguration {
        guard raw.utf8.count <= 131_072 else { throw WalletError.invalidRequest }
        var uri = raw.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\"'\u{feff}"))
        if !uri.contains("://"), let bytes = base64URL(uri), let decoded = String(data: bytes, encoding: .utf8) {
            uri = decoded.trimmed
        }
        if !uri.contains("://"), uri.contains("%"), let decoded = uri.removingPercentEncoding { uri = decoded }
        if uri.hasPrefix("{"), let object = try JSONSerialization.jsonObject(with: Data(uri.utf8)) as? [String: Any] {
            if let nested = ["url", "connectionUrl", "uri", "lndconnect", "clnrest", "nwcUri"]
                .compactMap({ object.string($0).nonempty }).first {
                uri = nested
            } else {
                let rune = object.string("rune", object.string("clnRune"))
                let type: Kind = rune.isEmpty ? .lnd : .cln
                let port = (object["port"] as? Int) ?? Int(object.string("port")) ?? type.defaultPort
                let tls = object.string("protocol").lowercased() != "http" && object.flag("useTls", true)
                let config = NodeConfiguration(type: type, host: object.string("host"), port: port,
                                               useTor: object.flag("useTor"), useTls: tls,
                                               tlsCertPem: object.string("certs", object.string("cert")),
                                               macaroonHex: object.string("macaroon", object.string("macaroonHex")),
                                               rune: rune)
                return try config.normalized()
            }
        }
        for prefix in ["zeusln:", "ibis:", "lightning:"] where uri.lowercased().hasPrefix(prefix) {
            uri.removeFirst(prefix.count)
        }
        uri = uri.replacingOccurrences(of: "&amp;", with: "&").removingWhitespace
        if !uri.contains("://") {
            if uri.contains("secret=") { uri = "nostr+walletconnect://" + uri }
            else if uri.contains("rune=") { uri = "clnrest+https://" + uri }
            else if uri.contains("macaroon=") { uri = "lndconnect://" + uri }
        }
        guard let parts = URLComponents(string: uri), let scheme = parts.scheme?.lowercased(),
              let host = parts.host, parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/" else { throw WalletError.invalidRequest }
        if scheme == "nostr+walletconnect" || scheme == "nostrwalletconnect" {
            return try NodeConfiguration(type: .nwc, nwcUri: uri).normalized()
        }
        var query = [String: String]()
        for item in parts.queryItems ?? [] {
            let name = item.name.lowercased()
            guard query[name] == nil else { throw WalletError.invalidRequest }
            query[name] = item.value ?? ""
        }
        let cert = query["cert"] ?? query["certs"] ?? query["cacert"] ?? query["ca"] ?? ""
        let tls = scheme != "clnrest+http" && scheme != "http" && query["disabletls"] == nil
        let type: Kind
        switch scheme {
        case "lndconnect": type = .lnd
        case "clnrest+https", "clnrest+http", "clnrest", "cln": type = .cln
        case "http", "https": type = query["rune"] == nil ? .lnd : .cln
        default: throw WalletError.invalidRequest
        }
        let macaroon = query["macaroon"] ?? query["macaroonhex"] ?? query["admin_macaroon"] ?? ""
        let rune = query["rune"] ?? query["adminrune"] ?? query["admin_rune"] ?? query["token"] ?? ""
        return try NodeConfiguration(type: type, host: host, port: parts.port ?? type.defaultPort,
                                     useTls: tls, tlsCertPem: cert, macaroonHex: macaroon, rune: rune).normalized()
    }

    func normalized() throws -> NodeConfiguration {
        if type == .nwc {
            _ = try NWCConnection(nwcUri)
            return NodeConfiguration(type: .nwc, useTor: needsTor, nwcUri: nwcUri.trimmed)
        }
        var copy = self
        copy.host = host.trimmed.lowercased()
        copy.useTor = copy.needsTor
        _ = try copy.baseURL()
        switch type {
        case .lnd:
            let text = macaroonHex.removingWhitespace
            guard let data = Data(hex: text) ?? Self.base64URL(text), (1...65_536).contains(data.count) else {
                throw WalletError.invalidKey
            }
            copy.macaroonHex = data.hex
            copy.rune = ""
        case .cln:
            guard (1...65_536).contains(rune.utf8.count), rune.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw WalletError.invalidKey
            }
            copy.macaroonHex = ""
        case .nwc: break
        }
        copy.nwcUri = ""
        return copy
    }

    func baseURL() throws -> URL {
        guard !host.isEmpty, !host.hasSuffix("."), host.utf8.count < 256, (1...65535).contains(port),
              host.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\@?#%").union(.whitespacesAndNewlines)) == nil
        else { throw WalletError.invalidAddress }
        let stripped = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        guard !stripped.isEmpty, !stripped.hasSuffix(".") else { throw WalletError.invalidAddress }
        let name = stripped.contains(":") ? "[\(stripped)]" : stripped
        guard let url = URL(string: "\(useTls ? "https" : "http")://\(name):\(port)"),
              let parsed = url.host?.lowercased(),
              parsed == stripped.lowercased() || parsed == name.lowercased(),
              url.port == port else { throw WalletError.invalidAddress }
        return url
    }

    func pinnedCertificate() throws -> Data? {
        guard var value = tlsCertPem.nonempty else { return nil }
        guard useTls else { throw WalletError.invalidKey }
        if let bytes = Self.base64URL(value) {
            if SecCertificateCreateWithData(nil, bytes as CFData) != nil { return bytes }
            if let text = String(data: bytes, encoding: .utf8) { value = text }
        }
        let start = "-----BEGIN CERTIFICATE-----"
        let end = "-----END CERTIFICATE-----"
        guard let pem = value.components(separatedBy: start).dropFirst().first?.components(separatedBy: end).first,
              let bytes = Data(base64Encoded: pem.removingWhitespace),
              SecCertificateCreateWithData(nil, bytes as CFData) != nil else { throw WalletError.invalidKey }
        return bytes
    }

    private static func base64URL(_ text: String) -> Data? {
        var encoded = text.removingWhitespace.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        return Data(base64Encoded: encoded)
    }
}
