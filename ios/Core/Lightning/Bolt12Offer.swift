import Foundation

/// Offline BOLT 12 offer inspection. An offer is unsigned. The sending provider
/// must still fetch and validate a signed invoice before a payment can proceed.
struct Bolt12Offer {
    let encoded: String
    let description: String?
    let issuer: String?
    let issuerID: Data?
    let amount: UInt64?
    let currency: String?
    let quantity: UInt64?
    let expiry: Date?
    let blindedPaths: Int
    let supportsBitcoin: Bool

    init(_ raw: String) throws {
        let compact = try Self.join(raw)
        let bytes = try Bech32.uncheckedPayload(compact, prefix: "lno")
        var reader = BitcoinEncoding.Reader(bytes)
        var fields = [UInt64: Data]()
        var previous: UInt64 = 0
        while !reader.isEmpty {
            let tag = try reader.bigSize()
            let length = try reader.bigSize()
            guard tag > previous, length <= UInt64(reader.remaining),
                  (1...79).contains(tag) || (1_000_000_000...1_999_999_999).contains(tag) else {
                throw WalletError.invalidRequest
            }
            previous = tag
            let field = try reader.take(Int(length))
            if tag.isMultiple(of: 2) {
                guard tag <= 22 else { throw WalletError.invalidRequest }
                fields[tag] = field
            }
        }

        if let chains = fields[2] {
            guard !chains.isEmpty, chains.count.isMultiple(of: 32) else { throw WalletError.invalidRequest }
            supportsBitcoin = stride(from: 0, to: chains.count, by: 32).contains { offset in
                Data(chains[offset..<(offset + 32)].reversed()).hex == BitcoinServer.mainnetGenesis
            }
        } else { supportsBitcoin = true }
        if let features = fields[12] {
            guard features.first != 0, !features.contains(where: { $0 & 0x55 != 0 }) else {
                throw WalletError.invalidRequest
            }
        }
        let curve = try Curve()
        issuerID = fields[22]
        if let issuerID {
            guard issuerID.count == 33 else { throw WalletError.invalidRequest }
            _ = try curve.point(issuerID)
        }
        blindedPaths = try fields[16].map { try Self.paths($0, curve: curve) } ?? 0
        guard blindedPaths > 0 || issuerID != nil else { throw WalletError.invalidRequest }
        description = try fields[10].map(Self.utf8)
        issuer = try fields[18].map(Self.utf8)
        quantity = try fields[20].map(Self.integer)
        amount = try fields[8].map(Self.integer)
        currency = try fields[6].map(Self.utf8)
        if let currency {
            guard amount != nil, currency.utf8.count == 3,
                  currency.utf8.allSatisfy({ (65...90).contains($0) }) else { throw WalletError.invalidRequest }
        }
        if let amount {
            guard amount > 0, description != nil else { throw WalletError.invalidRequest }
        }
        expiry = try fields[14].map { Date(timeIntervalSince1970: TimeInterval(try Self.integer($0))) }
        encoded = compact.lowercased()
    }

    /// The separator may have whitespace after it, never before or at either end.
    static func join(_ raw: String) throws -> String {
        guard raw.utf8.count <= 65_536 else { throw WalletError.invalidRequest }
        let parts = raw.split(separator: "+", omittingEmptySubsequences: false)
        var result = ""
        for (index, item) in parts.enumerated() {
            let value = index == 0 ? item : item.drop(while: \.isWhitespace)
            guard !value.isEmpty, !value.contains(where: \.isWhitespace) else { throw WalletError.invalidRequest }
            result += value
        }
        return result
    }

    private static func utf8(_ data: Data) throws -> String {
        guard let value = String(data: data, encoding: .utf8) else { throw WalletError.invalidRequest }
        return value
    }

    private static func integer(_ data: Data) throws -> UInt64 {
        guard data.count <= 8, data.first != 0 else { throw WalletError.invalidRequest }
        return data.reduce(0) { ($0 << 8) | UInt64($1) }
    }

    private static func paths(_ bytes: Data, curve: Curve) throws -> Int {
        var reader = BitcoinEncoding.Reader(bytes)
        var count = 0
        while !reader.isEmpty {
            let first = try reader.next()
            switch first {
            case 0, 1: _ = try reader.take(8) // Channel ID and direction.
            case 2, 3: _ = try curve.point(Data([first]) + reader.take(32))
            default: throw WalletError.invalidRequest
            }
            _ = try curve.point(reader.take(33))
            let hops = try reader.next()
            guard hops > 0 else { throw WalletError.invalidRequest }
            for _ in 0..<hops {
                _ = try curve.point(reader.take(33))
                let length = try reader.take(2).reduce(0) { ($0 << 8) | Int($1) }
                _ = try reader.take(length)
            }
            count += 1
        }
        guard count > 0 else { throw WalletError.invalidRequest }
        return count
    }
}

private extension BitcoinEncoding.Reader {
    /// Lightning BigSize uses network byte order, unlike Bitcoin CompactSize.
    mutating func bigSize() throws -> UInt64 {
        let first = try next()
        guard first >= 253 else { return UInt64(first) }
        let size = first == 253 ? 2 : first == 254 ? 4 : 8
        let integer = try take(size).reduce(UInt64.zero) { ($0 << 8) | UInt64($1) }
        guard BitcoinEncoding.compact(integer).first == first else { throw WalletError.invalidRequest }
        return integer
    }
}
