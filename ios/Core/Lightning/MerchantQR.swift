import Foundation

/// Android's MoneyBadgerMerchantQr converts a supported merchant payload to
/// an LNURL-pay request. Decoding the QR never contacts the bridge.
enum MerchantQR {
    static let base = "https://cryptoqr.net/.well-known/lnurlp/"
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    static func lnurl(for input: String) throws -> String? {
        let value = input.trimmed
        guard !value.isEmpty, value.utf8.count <= 65_536,
              value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let url: String
        if value.lowercased().hasPrefix(base) {
            guard value.count > base.count, !value.contains(where: \.isWhitespace),
                  let components = URLComponents(string: value), components.host?.lowercased() == "cryptoqr.net",
                  components.query == nil, components.fragment == nil else { return nil }
            url = value
        } else {
            guard let code = identifier(value),
                  let encoded = code.addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
            url = base + encoded
        }
        let length = 12 + (url.utf8.count * 8 + 4) / 5
        guard length <= 1_023 else { return nil }
        return try Bech32.encode("lnurl", words: Bech32.words(Data(url.utf8)), checksum: .original)
    }

    private static func identifier(_ value: String) -> String? {
        let lower = value.lowercased()
        let providers = ["za.co.electrum.picknpay", "za.co.ecentric", "wigroup.co", "yoyogroup.co",
                         "zapper.com", "payat.io", "paynow.netcash.co.za", "paynow.sagepay.co.za"]
        func match(_ expression: String) -> String? {
            guard let range = value.range(of: expression, options: [.regularExpression, .caseInsensitive]) else {
                return nil
            }
            return String(value[range])
        }
        if providers.contains(where: lower.contains) || match(#"[0-9]\.zap\.pe"#) != nil { return value }
        if let reference = match(#"SK-[0-9]+-[0-9]{23}"#) { return reference }
        if lower.contains("transactionjunction.co.za") { return value }
        if let parking = match(#"CRSTPC-[0-9]+(?:-[0-9]+){4}"#) { return parking }
        // Only accept a complete Pay@ reference. A substring of a PSBT or
        // unrelated URL may incidentally have slashes at these positions.
        if match(#"^.{2}/.{4}/.{20}$"#) != nil { return value }
        if lower.contains("scantopay.io") || lower.contains("snapscan") { return value }
        if value.utf8.count == 10 && value.isASCIIDigits { return value }
        return nil
    }
}
