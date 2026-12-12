import Foundation

/// A mainnet invoice decoded locally before the user authorizes a payment.
/// Keep the exact millisatoshi amount through review, fee calculation and settlement.
struct Bolt11: Equatable {
    let encoded: String
    let amountMsat: UInt64?
    let created: Date
    let expires: Date
    let hash: Data
    let payee: Data
    let memo: String?
    let descriptionHash: Data?

    init(_ text: String) throws {
        let invoice = text.trimmed
        let (prefix, words) = try Bech32.decode(invoice, checksum: .original)
        guard prefix.hasPrefix("lnbc"), words.count >= 111 else { throw WalletError.invalidRequest }
        let fields = words.dropLast(104)
        let signature = try Bech32.bytes(Array(words.suffix(104)))
        let message = try Data(prefix.utf8) + Bech32.bytes(Array(fields), pad: true)
        let digest = Cryptography.sha256(message)
        let curve = try Curve()
        let recovered = try curve.recover(Data(signature.prefix(64)), recID: Int32(signature[64]), digest: digest)
        var tags = [UInt8: [UInt8]]()
        var remainder = fields.dropFirst(7)
        while !remainder.isEmpty {
            guard remainder.count >= 3, let tag = remainder.popFirst(),
                  let high = remainder.popFirst(), let low = remainder.popFirst() else {
                throw WalletError.invalidRequest
            }
            let length = Int(high) * 32 + Int(low)
            guard remainder.count >= length else { throw WalletError.invalidRequest }
            // Route hints and fallbacks may repeat. Never accept ambiguous payment fields.
            if [1, 6, 13, 16, 19, 23].contains(tag) {
                guard tags[tag] == nil else { throw WalletError.invalidRequest }
                tags[tag] = Array(remainder.prefix(length))
            }
            remainder = remainder.dropFirst(length)
        }
        guard let payment = tags[1], payment.count == 52,
              (tags[13] != nil) != (tags[23] != nil) else { throw WalletError.invalidRequest }
        if let pubkey = tags[19] {
            guard try Bech32.bytes(pubkey) == recovered,
                  try curve.verifyCompact(Data(signature.prefix(64)), digest: digest, key: recovered) else {
                throw WalletError.invalidRequest
            }
        }
        if let secret = tags[16] {
            guard try Bech32.bytes(secret).count == 32 else { throw WalletError.invalidRequest }
        }
        encoded = invoice.lowercased()
        amountMsat = try Self.amount(String(prefix.dropFirst(4)))
        hash = try Bech32.bytes(payment)
        payee = recovered
        created = Date(timeIntervalSince1970: TimeInterval(try Self.integer(Array(fields.prefix(7)))))
        let duration = try tags[6].map(Self.integer) ?? 3600
        expires = created.addingTimeInterval(TimeInterval(duration))
        memo = try tags[13].map {
            guard let text = String(data: try Bech32.bytes($0), encoding: .utf8) else { throw WalletError.invalidRequest }
            return text
        }
        descriptionHash = try tags[23].map {
            let hash = try Bech32.bytes($0)
            guard hash.count == 32 else { throw WalletError.invalidRequest }
            return hash
        }
    }

    private static func integer(_ words: [UInt8]) throws -> UInt64 {
        guard words.count <= 12 else { throw WalletError.invalidRequest }
        return words.reduce(UInt64.zero) { ($0 << 5) | UInt64($1) }
    }

    static func amount(_ text: String) throws -> UInt64? {
        guard let suffix = text.last else { return nil }
        let scale: UInt64
        let digits: String
        switch suffix {
        case "m": scale = 100_000_000; digits = String(text.dropLast())
        case "u": scale = 100_000; digits = String(text.dropLast())
        case "n": scale = 100; digits = String(text.dropLast())
        case "p":
            guard text.hasSuffix("0p") else { throw WalletError.invalidAmount }
            scale = 1
            digits = String(text.dropLast(2))
        default: scale = 100_000_000_000; digits = text
        }
        guard digits.isASCIIDigits, let number = UInt64(digits), number > 0,
              number <= AmountUnit.maxMoney * 1000 / scale else { throw WalletError.invalidAmount }
        return number * scale
    }

    func amountToPay(_ requestedMsat: UInt64?, now: Date = Date()) throws -> UInt64 {
        guard now < expires else { throw WalletError.expired }
        guard let payment = amountMsat ?? requestedMsat, payment > 0, payment <= AmountUnit.maxMoney * 1000,
              requestedMsat == nil || payment == requestedMsat else { throw WalletError.invalidAmount }
        return payment
    }

    func verify(preimage: Data) -> Bool {
        preimage.count == 32 && Cryptography.sha256(preimage) == hash
    }
}
