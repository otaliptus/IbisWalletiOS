import Foundation

/// A node session owns exactly one endpoint. A caller never supplies another host or headers.
struct NodeClient {
    let kind: NodeConfiguration.Kind
    let route: Route
    private let send: (String, String, JSONObject) async throws -> JSONObject

    init(configuration: NodeConfiguration, route: Route) throws {
        let config = try configuration.normalized()
        guard !config.needsTor || route.proxy != nil else { throw WalletError.network }
        kind = config.type
        self.route = route
        if config.type == .nwc {
            let client = try NostrWalletConnect(connection: NWCConnection(config.nwcUri), route: route)
            send = { _, method, params in try await client.call(method, params: params) }
        } else {
            let base = try config.baseURL()
            try route.validate(base)
            let http = try WalletHTTP(route: route, certificate: config.pinnedCertificate())
            send = { verb, path, body in
                let request = try Self.request(config, base: base, verb: verb, path: path, body: body)
                let classic = config.type == .lnd && path == "/v1/channels/transactions"
                let response = try await http.response(request, limit: 16_000_000, includeErrors: classic)
                let bytes = response.body
                if classic {
                    // A missing REST method is the only safe reason to send
                    // the same invoice to Router. Never retry a lost response.
                    let grpc = try? JSON.parse(bytes)
                    let code = grpc?.unsigned("code") ?? grpc?.object("error").unsigned("code")
                    if response.status == 404 || response.status == 501 || code == 12 {
                        throw LNDMethodUnavailable()
                    }
                    guard (200...299).contains(response.status) else { throw WalletError.network }
                }
                if bytes.isEmpty { return [:] }
                // lnd's streaming REST responses contain newline-delimited objects.
                let object: JSONObject
                if let value = try? JSON.parse(bytes) { object = value }
                else if config.type == .lnd, let line = bytes.split(separator: 10).last {
                    object = try JSON.parse(Data(line))
                } else { throw WalletError.invalidRequest }
                if object["error"] != nil && !(object["error"] is NSNull) { throw WalletError.nodeRejected }
                return object["result"] as? JSONObject ?? object
            }
        }
    }

    /// Provides a transport seam for deterministic provider tests without any network access.
    init(kind: NodeConfiguration.Kind, send: @escaping (String, String, JSONObject) async throws -> JSONObject) {
        self.kind = kind
        self.route = .direct
        self.send = send
    }

    static func request(_ config: NodeConfiguration, base: URL, verb: String, path: String, body: JSONObject) throws -> URLRequest {
        let relative = config.type == .cln ? "/v1/" + path : path
        guard relative.hasPrefix("/v1/") || relative.hasPrefix("/v2/"),
              let url = URL(string: base.absoluteString + relative),
              url.scheme == base.scheme, url.host == base.host, url.port == base.port else { throw WalletError.invalidRequest }
        var request = URLRequest(url: url)
        request.httpMethod = verb
        request.timeoutInterval = 110
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if config.type == .cln {
            request.setValue(config.rune, forHTTPHeaderField: "Rune")
        } else {
            request.setValue(config.macaroonHex, forHTTPHeaderField: "Grpc-Metadata-macaroon")
        }
        if verb == "POST" {
            request.httpBody = try JSON.encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    func call(_ method: String, _ body: JSONObject = [:], verb: String? = nil) async throws -> JSONObject {
        try Task.checkCancellation()
        return try await send(verb ?? (kind == .lnd && body.isEmpty ? "GET" : "POST"), method, body)
    }

    func info() async throws -> NodeInfo {
        let method: String
        switch kind {
        case .lnd: method = "/v1/getinfo"
        case .cln: method = "getinfo"
        case .nwc: method = "get_info"
        }
        let data = try await call(method)
        let chain = data.rows("chains").first?.string("network") ?? data.string("network")
        guard !data.flag("testnet"), ["", "mainnet", "bitcoin", "main"].contains(chain.lowercased()) else {
            throw WalletError.invalidRequest
        }
        let id = data.string("identity_pubkey", data.string("id", data.string("pubkey")))
        guard kind == .nwc || Data(hex: id)?.count == 33 else { throw WalletError.invalidRequest }
        let synced = data.flag("synced_to_chain", true) && data["warning_bitcoind_sync"] == nil &&
            data["warning_lightningd_sync"] == nil
        let height = UInt32(clamping: data.unsigned("block_height") ?? data.unsigned("blockheight") ?? 0)
        return NodeInfo(alias: data.string("alias").nonempty ?? kind.name, id: id, version: data.string("version"),
                        height: height, synced: synced, methods: data["methods"] as? [String] ?? [])
    }
}

struct NodeInfo {
    let alias: String
    let id: String
    let version: String
    let height: UInt32
    let synced: Bool
    let methods: [String]
}
