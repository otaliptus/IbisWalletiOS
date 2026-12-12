import Foundation

struct LNURL {
    struct Details {
        let domain: String
        let callback: URL
        let minimumMsat: UInt64
        let maximumMsat: UInt64
        let description: String
        let metadata: Data
        let commentLimit: Int

        func request(amountMsat: UInt64, comment: String = "") throws -> URLRequest {
            guard (minimumMsat...maximumMsat).contains(amountMsat), comment.count <= commentLimit else {
                throw WalletError.invalidAmount
            }
            guard var components = URLComponents(url: callback, resolvingAgainstBaseURL: false) else {
                throw WalletError.invalidRequest
            }
            var items = components.queryItems ?? []
            guard !items.contains(where: { ["amount", "comment"].contains($0.name.lowercased()) }) else {
                throw WalletError.invalidRequest
            }
            items.append(URLQueryItem(name: "amount", value: String(amountMsat)))
            if !comment.isEmpty { items.append(URLQueryItem(name: "comment", value: comment)) }
            components.queryItems = items
            guard let url = components.url else { throw WalletError.invalidRequest }
            return URLRequest(url: url)
        }

        func verify(_ response: JSONObject, amountMsat: UInt64) throws -> Bolt11 {
            guard response.string("status") != "ERROR" else { throw WalletError.nodeRejected }
            let invoice = try Bolt11(response.string("pr"))
            guard invoice.amountMsat == amountMsat, invoice.descriptionHash == Cryptography.sha256(metadata),
                  invoice.expires > Date() else { throw WalletError.invalidRequest }
            return invoice
        }
    }

    let endpoint: URL

    init(_ text: String) throws {
        if text.lowercased().hasPrefix("lnurl1") {
            let (prefix, words) = try Bech32.decode(text, checksum: .original)
            guard prefix == "lnurl", let raw = String(data: try Bech32.bytes(words), encoding: .utf8),
                  let url = URL(string: raw) else { throw WalletError.invalidRequest }
            endpoint = url
        } else {
            let parts = text.lowercased().split(separator: "@", omittingEmptySubsequences: false)
            guard parts.count == 2, (1...128).contains(parts[0].count), (1...253).contains(parts[1].count),
                  parts[0].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.+".contains($0)) }),
                  ![".", ".."].contains(parts[0]),
                  parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-.".contains($0)) }),
                  let url = URL(string: "https://\(parts[1])/.well-known/lnurlp/\(parts[0])") else {
                throw WalletError.invalidRequest
            }
            endpoint = url
        }
    }

    func details(_ object: JSONObject, route: Route) throws -> Details {
        try route.validate(endpoint)
        guard object.string("tag") == "payRequest", let domain = endpoint.host,
              let callback = URL(string: object.string("callback")),
              let minimum = object.msat("minSendable"), minimum > 0,
              let maximum = object.msat("maxSendable"), maximum >= minimum else { throw WalletError.invalidRequest }
        try route.validate(callback)
        let metadata = Data(object.string("metadata").utf8)
        guard let rows = try JSONSerialization.jsonObject(with: metadata) as? [[String]],
              let description = rows.first(where: { $0.count == 2 && $0.first == "text/plain" })?.last else {
            throw WalletError.invalidRequest
        }
        let limit = Int(min(1024, object.unsigned("commentAllowed") ?? 0))
        return Details(domain: domain, callback: callback, minimumMsat: minimum, maximumMsat: maximum,
                       description: description, metadata: metadata, commentLimit: limit)
    }

    func lookup(route: Route) async throws -> Details {
        let request = URLRequest(url: endpoint)
        let response = try await WalletHTTP(route: route).data(request, limit: 500_000)
        return try details(JSON.parse(response), route: route)
    }

    static func invoice(_ details: Details, amountMsat: UInt64, comment: String, route: Route) async throws -> Bolt11 {
        let request = try details.request(amountMsat: amountMsat, comment: comment)
        let response = try await WalletHTTP(route: route).data(request, limit: 150_000)
        return try details.verify(JSON.parse(response), amountMsat: amountMsat)
    }
}
