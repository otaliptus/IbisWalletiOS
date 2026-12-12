import Foundation
import URKit

/// BCR-2020-007 represents both BIP32 keys and concrete public keys.
/// Only a Bitcoin mainnet public account belongs in the watch-only importer.
struct URPublicKey {
    let identity: String
    let children: String?
    var expression: String { identity + (children ?? "/0/*") }

    init(_ value: CBOR, fingerprint: UInt32? = nil) throws {
        let map = try value.urMap(tags: [303, 40303])
        for flag in [1, 2] where map.get(flag) != nil {
            guard case .simple(.false) = map.get(flag) else { throw WalletError.invalidKey }
        }
        guard case .bytes(let key) = map.get(3), key.count == 33, key.first == 2 || key.first == 3,
              case .bytes(let chainCode) = map.get(4), chainCode.count == 32 else { throw WalletError.invalidKey }
        _ = try Curve().point(key)
        if let info = map.get(5) {
            let coin = try info.urMap(tags: [305, 40305])
            guard try coin.urNumber(1) ?? 0 == 0, try coin.urNumber(2) ?? 0 == 0 else {
                throw WalletError.invalidKey
            }
        }

        let origin = try map.get(6).map { try URKeyOrigin($0) }
        let source = origin?.source ?? fingerprint
        if let source, let fingerprint, source != fingerprint { throw WalletError.invalidKey }
        let prefix = source.map { "[" + String(format: "%08x", $0) + (origin?.path ?? "") + "]" } ?? ""
        let depth = origin?.depth ?? 0
        let child = origin?.child ?? 0
        let parent = try map.urNumber(8) ?? (depth == 1 ? source : nil) ?? 0
        guard depth != 0 || parent == 0, depth != 1 || source == nil || parent == source else {
            throw WalletError.invalidKey
        }
        var encoded = Data([0x04, 0x88, 0xb2, 0x1e, depth])
        for component in [parent, child] {
            withUnsafeBytes(of: component.bigEndian) { encoded.append(contentsOf: $0) }
        }
        encoded += chainCode + key
        let publicKey = Base58Check.encode(encoded)
        _ = try Base58Check.xpub(publicKey)
        identity = prefix + publicKey
        children = try map.get(7).map { try Self.suffix($0) }
    }

    /// The wallet needs either a receive branch or the standard receive/change
    /// pair. Never turn a restriction to another branch into an unrestricted key.
    private static func suffix(_ value: CBOR) throws -> String {
        let path = try value.urMap(tags: [304, 40304])
        guard case .array(let components) = path.get(1) else { throw WalletError.invalidKey }
        switch components {
        case [.unsigned(0), .false, .array([]), .false]: return "/0/*"
        case [.array([.unsigned(0), .false, .unsigned(1), .false]), .array([]), .false]:
            return "/<0;1>/*"
        case [.array([.unsigned(0), .unsigned(1)]), .false, .array([]), .false]:
            return "/<0;1>/*"
        case [.array([]), .false]: return "/*"
        default: throw WalletError.invalidKey
        }
    }
}

private struct URKeyOrigin {
    let source: UInt32?
    let depth: UInt8
    let child: UInt32
    let path: String

    init(_ value: CBOR) throws {
        let map = try value.urMap(tags: [304, 40304])
        guard case .array(let components) = map.get(1), components.count <= 32,
              components.count.isMultiple(of: 2) else { throw WalletError.invalidKey }
        source = try map.urNumber(2)
        let levels = UInt32(components.count / 2)
        guard let explicitDepth = UInt8(exactly: try map.urNumber(3) ?? levels),
              explicitDepth >= levels, !components.isEmpty || source != nil else { throw WalletError.invalidKey }
        depth = explicitDepth
        var path = ""
        var last: UInt32 = 0
        for position in stride(from: 0, to: components.count, by: 2) {
            guard case .unsigned(let number) = components[position], number < 0x80000000,
                  case .simple(let flag) = components[position + 1], flag == .true || flag == .false else {
                throw WalletError.invalidKey
            }
            if position == 2, number != 0, case .unsigned(let purpose) = components[0],
               [44, 48, 49, 84, 86, 87].contains(purpose) { throw WalletError.invalidKey }
            last = UInt32(number) | (flag == .true ? 0x80000000 : 0)
            path += "/\(number)" + (flag == .true ? "'" : "")
        }
        self.path = path
        child = last
    }
}

extension CBOR {
    func urMap(tags: Set<UInt64>) throws -> DCBOR.Map {
        if case .map(let fields) = self { return fields }
        if case .tagged(let tag, .map(let fields)) = self, tags.contains(tag.value) { return fields }
        throw WalletError.invalidKey
    }
}

extension DCBOR.Map {
    func urNumber(_ key: Int) throws -> UInt32? {
        guard let field = get(key) else { return nil }
        guard case .unsigned(let value) = field, let number = UInt32(exactly: value) else {
            throw WalletError.invalidKey
        }
        return number
    }
}
