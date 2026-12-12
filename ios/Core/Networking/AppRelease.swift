import Foundation

/// iOS marketing versions contain numeric components. Ignore prereleases, build
/// metadata for comparison, and tags for other platforms in the shared repository.
struct ReleaseVersion: Comparable {
    private let parts: [UInt32]

    init?(_ raw: String) {
        guard !raw.isEmpty, raw.count <= 80,
              raw.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".+-".contains($0)) }) else { return nil }
        var text = raw.lowercased()
        if text.hasPrefix("ios-") { text.removeFirst(4) }
        if text.hasPrefix("v") { text.removeFirst() }
        let pieces = text.split(separator: "+", omittingEmptySubsequences: false)
        guard pieces.count <= 2, !pieces.contains(where: \.isEmpty), let core = pieces.first else { return nil }
        let numbers = core.split(separator: ".", omittingEmptySubsequences: false)
        let parsed = numbers.compactMap { UInt32($0) }
        guard (1...4).contains(parsed.count), numbers.count == parsed.count else { return nil }
        parts = parsed + Array(repeating: 0, count: 4 - parsed.count)
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }
}

struct AppRelease: Equatable {
    let tag: String
    let notes: String
    let page: URL
    let version: ReleaseVersion

    static var installed: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    static func fetch(route: Route) async throws -> AppRelease? {
        let path = "https://api.github.com/repos/aeonBTC/IbisWallet/releases"
        guard let url = URL(string: path) else { throw WalletError.network }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("IbisWallet-UpdateCheck", forHTTPHeaderField: "User-Agent")
        let data = try await WalletHTTP(route: route).data(request)
        return try latest(from: data, installed: installed)
    }

    static func latest(from data: Data, installed: String) throws -> AppRelease? {
        guard let current = ReleaseVersion(installed),
              let entries = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let base = URL(string: "https://github.com/aeonBTC/IbisWallet/releases/tag") else {
            throw WalletError.invalidFile
        }
        let choices = entries.compactMap { item -> AppRelease? in
            let tag = item.string("tag_name").trimmed
            let assets = item["assets"] as? [[String: Any]] ?? []
            let ios = tag.lowercased().hasPrefix("ios-") || assets.contains { $0.string("name").lowercased().hasSuffix(".ipa") }
            guard ios, !item.flag("draft"), !item.flag("prerelease"),
                  let version = ReleaseVersion(tag), version > current else { return nil }
            let notes = item.string("body").replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\0", with: "").trimmed
            return AppRelease(tag: tag, notes: String(notes.prefix(8000)),
                              page: base.appending(component: tag), version: version)
        }
        return choices.max { $0.version < $1.version }
    }
}
