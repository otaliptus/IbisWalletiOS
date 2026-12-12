import Foundation
import Network
import Tor

struct Route: Equatable, Sendable {
    let proxy: String?
    static let direct = Route(proxy: nil)

    func proxyConfiguration() throws -> ProxyConfiguration? {
        guard let proxy else { return nil }
        let parts = proxy.split(separator: ":")
        guard parts.count == 2, let port = UInt16(parts[1]), let endpointPort = NWEndpoint.Port(rawValue: port) else {
            throw WalletError.network
        }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(String(parts[0])), port: endpointPort)
        var configuration = ProxyConfiguration(socksv5Proxy: endpoint)
        configuration.allowFailover = false
        return configuration
    }

    func sessionConfiguration() throws -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = proxy == nil ? 30 : 90
        config.timeoutIntervalForResource = 180
        if let socks = try proxyConfiguration() { config.proxyConfigurations = [socks] }
        return config
    }

    func validate(_ url: URL, websocket: Bool = false) throws {
        guard let host = url.host?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil,
              url.fragment == nil, url.port.map({ (1...65535).contains($0) }) ?? true else {
            throw WalletError.network
        }
        let onion = host.hasSuffix(".onion")
        if onion && proxy == nil { throw WalletError.network }
        let secure = websocket ? "wss" : "https"
        let plain = websocket ? "ws" : "http"
        guard url.scheme?.lowercased() == secure ||
                (url.scheme?.lowercased() == plain && (onion || ["localhost", "127.0.0.1", "::1"].contains(host))) else {
            throw WalletError.network
        }
    }
}

/// A Tor request never falls back to the device's direct connection.
actor OnionRouter {
    private var client: TorClient?
    private var bootstrap: Task<Route, Error>?

    func route(tor: Bool) async throws -> Route {
        guard tor else { return .direct }
        if let bootstrap { return try await bootstrap.value }
        let client = TorClient()
        self.client = client
        let start = Task<Route, Error> {
            try await client.start()
            try await client.waitUntilBootstrapped(timeout: .seconds(120))
            try Task.checkCancellation()
            guard let endpoint = await client.socksEndpoint else { throw WalletError.network }
            return Route(proxy: "\(endpoint.host):\(endpoint.port)")
        }
        bootstrap = start
        do { return try await start.value }
        catch {
            if self.client === client { await stop() }
            throw WalletError.network
        }
    }

    func stop() async {
        let old = client
        bootstrap?.cancel()
        bootstrap = nil
        client = nil
        await old?.stop()
    }
}

/// Per-request ephemeral sessions keep node credentials and recipient metadata out of shared caches.
final class WalletHTTP: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let route: Route
    private let certificate: Data?

    init(route: Route, certificate: Data? = nil) {
        self.route = route
        self.certificate = certificate
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let certificate else { completionHandler(.performDefaultHandling, nil); return }
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first, SecCertificateCopyData(leaf) as Data == certificate else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func data(_ request: URLRequest, limit: Int = 4_000_000, tunnel: ProxyConfiguration? = nil) async throws -> Data {
        try await response(request, limit: limit, tunnel: tunnel).body
    }

    /// The Esplora adapter must preserve a missing transaction (HTTP 404)
    /// separately from transport failures. Other callers require a 2xx reply.
    func response(_ request: URLRequest, limit: Int, tunnel: ProxyConfiguration? = nil,
                  includeErrors: Bool = false) async throws -> (status: Int, type: String?, body: Data) {
        guard let url = request.url else { throw WalletError.network }
        try route.validate(url)
        let configuration = try route.sessionConfiguration()
        if let tunnel {
            guard route.proxy == nil, !tunnel.allowFailover else { throw WalletError.network }
            configuration.proxyConfigurations = [tunnel]
        }
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, response.expectedContentLength <= limit,
              (200...299).contains(http.statusCode) || (includeErrors && (400...599).contains(http.statusCode))
        else { throw WalletError.network }
        var result = Data()
        for try await byte in bytes {
            guard result.count < limit else { throw WalletError.network }
            result.append(byte)
        }
        return (http.statusCode, http.mimeType, result)
    }

    func get(_ text: String) async throws -> Data {
        guard let url = URL(string: text) else { throw WalletError.network }
        return try await data(URLRequest(url: url))
    }
}
