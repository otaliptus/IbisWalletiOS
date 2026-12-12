import Foundation

/// Match the transport hints in Android's Electrum QR parser. A port number
/// alone does not say whether a server speaks TLS.
struct ServerInput: Equatable {
    let host: String
    let port: Int?
    let tls: Bool?

    init(_ raw: String) {
        var text = raw.trimmed
        var hint: Bool?
        let schemes: [(String, Bool?)] = [
            ("ssl://", true), ("tcp://", false), ("https://", true), ("http://", false), ("electrum://", nil)
        ]
        for (scheme, transport) in schemes where text.lowercased().hasPrefix(scheme) {
            hint = transport
            text.removeFirst(scheme.count)
            break
        }
        while text.last == "/" { text.removeLast() }
        let suffix = text.suffix(2).lowercased()
        if suffix == ":s" || suffix == ":t" {
            if hint == nil { hint = suffix == ":s" }
            text.removeLast(2)
        }
        tls = hint
        if let colon = text.lastIndex(of: ":"), colon != text.startIndex,
           let value = Int(text[text.index(after: colon)...]), (1...65_535).contains(value) {
            host = String(text[..<colon])
            port = value
        } else {
            host = text
            port = nil
        }
    }

    func applying(to current: ElectrumServer) throws -> ElectrumServer {
        var server = current
        server.url = host
        if let port { server.port = port }
        if let tls { server.useSsl = tls }
        if server.onion { server.useTor = true }
        if server.certificate?.belongs(to: server) != true { server.certificate = nil }
        _ = try server.endpoint()
        return server
    }
}
