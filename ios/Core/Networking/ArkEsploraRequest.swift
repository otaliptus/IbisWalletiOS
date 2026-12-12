import Foundation

/// One HTTP request from the local Bark SDK. Never forward a client-supplied
/// host, connection header, credentials, or redirect to another origin.
struct ArkEsploraRequest {
    static let maxHeader = 16 * 1024
    static let maxBody = 8 * 1024 * 1024
    private static let separator = Data([13, 10, 13, 10])

    let request: URLRequest

    /// A nil result means the header or body needs another chunk.
    init?(_ bytes: Data, prefix: String, upstream: URL) throws {
        guard let split = bytes.range(of: Self.separator) else {
            guard bytes.count <= Self.maxHeader else { throw WalletError.invalidRequest }
            return nil
        }
        let header = bytes[..<split.lowerBound]
        guard header.count <= Self.maxHeader,
              let text = String(data: header, encoding: .ascii) else { throw WalletError.invalidRequest }
        let lines = text.components(separatedBy: "\r\n")
        let start = lines[0].components(separatedBy: " ")
        guard start.count == 3, ["HTTP/1.1", "HTTP/1.0"].contains(start[2]),
              ["GET", "POST"].contains(start[0]), start[1].hasPrefix(prefix + "/") else {
            throw WalletError.invalidRequest
        }
        let suffix = String(start[1].dropFirst(prefix.count))
        guard !suffix.contains(".."), !suffix.contains("//"), !suffix.contains("\\"),
              !suffix.contains("#"), !suffix.contains("%"),
              let url = URL(string: upstream.absoluteString + suffix, encodingInvalidCharacters: false),
              url.scheme == upstream.scheme, url.host == upstream.host, url.port == upstream.port else {
            throw WalletError.invalidRequest
        }
        var length: Int?
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { throw WalletError.invalidRequest }
            switch parts[0].lowercased() {
            case "content-length":
                guard length == nil, let size = Int(String(parts[1]).trimmed),
                      (0...Self.maxBody).contains(size) else { throw WalletError.invalidRequest }
                length = size
            case "transfer-encoding", "upgrade", "expect": throw WalletError.invalidRequest
            default: break
            }
        }
        let size = length ?? 0
        let body = bytes[split.upperBound...]
        guard body.count <= size else { throw WalletError.invalidRequest }
        guard body.count == size else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = start[0]
        request.setValue("ibis-wallet/5.0", forHTTPHeaderField: "User-Agent")
        if start[0] == "POST" {
            let path = suffix.split(separator: "?", maxSplits: 1).first
            guard size > 0, path == "/tx" || path == "/txs/package" else { throw WalletError.invalidRequest }
            request.setValue(path == "/tx" ? "text/plain" : "application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(body)
        } else if size != 0 { throw WalletError.invalidRequest }
        self.request = request
    }
}
