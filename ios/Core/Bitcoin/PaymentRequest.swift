import BitcoinDevKit
import Foundation

enum AmountUnit: String, Codable, CaseIterable {
    case sats = "sats"
    case bitcoin = "BTC"

    static let maxMoney: UInt64 = 2_100_000_000_000_000

    /// Read decimal amounts as integers so review, signing and QR never disagree by a satoshi.
    func parse(_ input: String, allowZero: Bool = false, maximum: UInt64 = Self.maxMoney) throws -> UInt64 {
        let parts = input.trimmed.components(separatedBy: ".")
        let scale = self == .sats ? 0 : 8
        guard parts.count == 1 || (parts.count == 2 && scale != 0),
              parts[0].isASCIIDigits else { throw WalletError.invalidAmount }
        let fraction = parts.count == 2 ? parts[1] : ""
        guard fraction.count <= scale, parts.count == 1 || fraction.isASCIIDigits,
              let value = UInt64(parts[0] + fraction + String(repeating: "0", count: scale - fraction.count)),
              value <= maximum, allowZero || value > 0 else { throw WalletError.invalidAmount }
        return value
    }

    func format(_ sats: UInt64) -> String {
        if self == .sats { return String(sats) }
        let whole = sats / 100_000_000
        var fraction = String(format: "%08llu", sats % 100_000_000)
        while fraction.last == "0" { fraction.removeLast() }
        return fraction.isEmpty ? String(whole) : "\(whole).\(fraction)"
    }
}

enum PaymentRail: String, CaseIterable, Codable {
    case bitcoin = "Bitcoin"
    case liquid = "Liquid"
    case lightning = "Lightning"
    case spark = "Spark"
    case ark = "Ark"
}

struct PaymentRequest: Equatable {
    let rail: PaymentRail
    let destination: String
    var amount: UInt64?
    var label: String?
    var message: String?
    var assetID: String?
    var lightning: String?
    var offer: String?
    var payjoin: String?
    var payjoinRequired = false
    var disableOutputSubstitution = false

    /// The protocol library recognizes pj. Keep the required flag in the wallet
    /// so the standard payment fallback stays unavailable for req-pj requests.
    var protocolURI: String {
        var request = self
        request.payjoinRequired = false
        request.lightning = nil
        request.offer = nil
        request.label = nil
        request.message = nil
        return request.uri
    }

    var uri: String {
        let scheme: String
        switch rail {
        case .bitcoin: scheme = "bitcoin"
        case .liquid: scheme = "liquidnetwork"
        case .lightning: return "lightning:" + destination
        case .spark:
            if amount == nil && label == nil && message == nil { return destination }
            scheme = "spark"
        case .ark: scheme = ""
        }
        let fields: [(String, String?)] = [
            ("amount", amount.map(AmountUnit.bitcoin.format)), ("label", label), ("message", message),
            ("assetid", assetID), ("lightning", lightning), ("lno", offer),
            (payjoinRequired ? "req-pj" : "pj", payjoin),
            ("pjos", payjoin != nil && disableOutputSubstitution ? "0" : nil),
        ]
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let query = fields.compactMap { name, value -> String? in
            guard let value = value?.nonempty?.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
            return name + "=" + value
        }.joined(separator: "&")
        let prefix = scheme.isEmpty ? "" : scheme + ":"
        return prefix + destination + (query.isEmpty ? "" : "?" + query)
    }

    static func parse(_ input: String) throws -> PaymentRequest {
        let raw = input.trimmed
        guard !raw.isEmpty, raw.utf8.count <= 65_536 else { throw WalletError.invalidRequest }
        let lower = raw.lowercased()
        let text: String
        if lower.hasPrefix("lno1") || lower.hasPrefix("lightning:lno1") {
            text = try Bolt12Offer.join(raw)
        } else if raw.hasPrefix("₿") && raw.contains("@") {
            text = String(raw.dropFirst())
        } else { text = raw }
        do { return try parseRequest(text) }
        catch {
            // A malformed Bitcoin or Lightning URI must not be reinterpreted
            // as a merchant request because of the contents of its message.
            if let scheme = lower.split(separator: ":", maxSplits: 1).first, raw.contains(":"),
               !["https", "http"].contains(String(scheme)) { throw error }
            if let invoice = try MerchantQR.lnurl(for: raw) {
                return PaymentRequest(rail: .lightning, destination: invoice)
            }
            throw error
        }
    }

    private static func parseRequest(_ text: String) throws -> PaymentRequest {
        guard !text.isEmpty, text.utf8.count <= 65_536,
              text.rangeOfCharacter(from: .controlCharacters) == nil else { throw WalletError.invalidRequest }
        let parts = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let scheme = parts.count == 2 ? parts[0].lowercased() : ""
        var payload = String(parts.last ?? "")
        if payload.hasPrefix("//") { payload.removeFirst(2) }
        let pieces = payload.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let fields = pieces[0].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard let address = fields.first.flatMap({ $0.removingPercentEncoding }) else {
            throw WalletError.invalidRequest
        }
        var query = [String: String]()
        if fields.count == 2 {
            for item in fields[1].split(separator: "&") {
                let pair = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard let name = pair.first?.removingPercentEncoding?.lowercased(),
                      !name.isEmpty, (!name.hasPrefix("req-") || name == "req-pj"),
                      query[name] == nil else { throw WalletError.invalidRequest }
                let raw = pair.count == 2 ? String(pair[1]) : ""
                // Android's URLEncoder writes spaces as "+" and literal plus
                // signs as "%2B". Only human-readable text uses that encoding.
                let encoded = name == "label" || name == "message" ? raw.replacingOccurrences(of: "+", with: " ") : raw
                guard let value = encoded.removingPercentEncoding else { throw WalletError.invalidRequest }
                query[name] = value
            }
        }
        let lower = address.lowercased()
        let rail: PaymentRail
        switch scheme {
        case "bitcoin": rail = .bitcoin
        case "lightning": rail = .lightning
        case "spark": rail = .spark
        case "ark": rail = .ark
        case "liquid", "liquidnetwork": rail = .liquid
        case "":
            if lower.hasPrefix("ln") || address.contains("@") { rail = .lightning }
            else if lower.hasPrefix("spark1") || lower.hasPrefix("sparkinvoice") { rail = .spark }
            else if lower.hasPrefix("ark1") { rail = .ark }
            else if ["lq1", "ex1", "vj", "ct"].contains(where: lower.hasPrefix) { rail = .liquid }
            else { rail = .bitcoin }
        default: throw WalletError.invalidRequest
        }
        if rail == .spark && !(lower.hasPrefix("spark1") || lower.hasPrefix("sparkinvoice")) {
            throw WalletError.invalidAddress
        }
        let required = query["req-pj"] != nil
        var payjoin = query["req-pj"] ?? query["pj"]
        if let base = payjoin {
            guard rail == .bitcoin, !address.isEmpty, !base.isEmpty, !required || query["pj"] == nil,
                  !base.contains(where: \.isWhitespace), base.rangeOfCharacter(from: .controlCharacters) == nil,
                  ["0", "1"].contains(query["pjos"] ?? "1") else { throw WalletError.invalidRequest }
            if pieces.count == 2 {
                guard !base.contains("#"), !pieces[1].contains("#") else { throw WalletError.invalidRequest }
                payjoin = base + "#" + pieces[1]
            }
        } else if query["pjos"] != nil || pieces.count == 2 {
            throw WalletError.invalidRequest
        }
        guard query["offer"] == nil || query["lno"] == nil else { throw WalletError.invalidRequest }
        let offer = try (query["lno"] ?? query["offer"]).map { raw in
            let value = try Bolt12Offer.join(raw)
            guard rail == .bitcoin, value.lowercased().hasPrefix("lno1") else { throw WalletError.invalidRequest }
            return value
        }
        let assetID = query["assetid"]?.lowercased()
        if let assetID {
            guard rail == .liquid, assetID.utf8.count == 64, Data(hex: assetID)?.count == 32 else {
                throw WalletError.invalidRequest
            }
        }
        if rail == .liquid { try LiquidAsset.requireMainnet(address) }
        let amount = try query["amount"].map {
            try AmountUnit.bitcoin.parse($0, maximum: LiquidAsset.maximum(assetID))
        }
        if rail == .bitcoin, lower.hasPrefix("sp1") {
            guard payjoin == nil else { throw WalletError.invalidRequest }
            _ = try SilentAddress(address, curve: Curve())
        }
        if rail == .bitcoin, !lower.hasPrefix("sp1") {
            if address.isEmpty, let invoice = offer ?? query["lightning"]?.nonempty {
                guard !invoice.contains(where: \.isWhitespace), invoice.rangeOfCharacter(from: .controlCharacters) == nil,
                      !invoice.contains("?"), !invoice.contains("#") else { throw WalletError.invalidRequest }
                let fixed: UInt64?
                if invoice.lowercased().hasPrefix("lno1") {
                    let decoded = try Bolt12Offer(invoice)
                    guard decoded.supportsBitcoin else { throw WalletError.invalidRequest }
                    fixed = decoded.currency == nil ? decoded.amount : nil
                } else {
                    fixed = try Bolt11(invoice).amountMsat
                }
                if let amount, let fixed {
                    guard amount <= AmountUnit.maxMoney, amount * 1000 == fixed else { throw WalletError.invalidAmount }
                }
                let sats = fixed.flatMap { $0.isMultiple(of: 1000) ? $0 / 1000 : nil }
                return PaymentRequest(rail: .lightning, destination: invoice, amount: amount ?? sats,
                                      label: query["label"], message: query["message"])
            }
            guard (try? Address(address: address, network: .bitcoin)) != nil else { throw WalletError.invalidAddress }
        }
        guard !address.isEmpty, !address.contains(where: \.isWhitespace),
              address.rangeOfCharacter(from: .controlCharacters) == nil else { throw WalletError.invalidAddress }
        return PaymentRequest(rail: rail, destination: address, amount: amount, label: query["label"],
                              message: query["message"], assetID: assetID, lightning: query["lightning"],
                              offer: offer,
                              payjoin: payjoin, payjoinRequired: required, disableOutputSubstitution: query["pjos"] == "0")
    }
}
