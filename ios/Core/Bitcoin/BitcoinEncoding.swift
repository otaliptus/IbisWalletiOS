import Foundation

enum BitcoinEncoding {
    static func little<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    static func compact(_ value: UInt64) -> Data {
        switch value {
        case 0...252: Data([UInt8(value)])
        case 253...0xffff: Data([253]) + little(UInt16(value))
        case 0x10000...0xffffffff: Data([254]) + little(UInt32(value))
        default: Data([255]) + little(value)
        }
    }

    static func sized(_ data: Data) -> Data { compact(UInt64(data.count)) + data }
    static func doubleSHA(_ data: Data) -> Data { Cryptography.sha256(Cryptography.sha256(data)) }
    static func hash160(_ data: Data) -> Data { ripemd160(Cryptography.sha256(data)) }

    private static func ripemd160(_ data: Data) -> Data {
        @inline(__always) func rotl(_ x: UInt32, _ n: UInt32) -> UInt32 { (x << n) | (x >> (32 - n)) }
        let r1 = [0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15, 7,4,13,1,10,6,15,3,12,0,9,5,2,14,11,8,
                  3,10,14,4,9,15,8,1,2,7,0,6,13,11,5,12, 1,9,11,10,0,8,12,4,13,3,7,15,14,5,6,2,
                  4,0,5,9,7,12,2,10,14,1,3,8,11,6,15,13]
        let r2 = [5,14,7,0,9,2,11,4,13,6,15,8,1,10,3,12, 6,11,3,7,0,13,5,10,14,15,8,12,4,9,1,2,
                  15,5,1,3,7,14,6,9,11,8,12,2,10,0,4,13, 8,6,4,1,3,11,15,0,5,12,2,13,9,7,10,14,
                  12,15,10,4,1,5,8,7,6,2,13,14,0,3,9,11]
        let s1: [UInt32] = [11,14,15,12,5,8,7,9,11,13,14,15,6,7,9,8, 7,6,8,13,11,9,7,15,7,12,15,9,11,7,13,12,
                            11,13,6,7,14,9,13,15,14,8,13,6,5,12,7,5, 11,12,14,15,14,15,9,8,9,14,5,6,8,6,5,12,
                            9,15,5,11,6,8,13,12,5,12,13,14,11,8,5,6]
        let s2: [UInt32] = [8,9,9,11,13,15,15,5,7,7,8,11,14,14,12,6, 9,13,15,7,12,8,9,11,7,7,12,7,6,15,13,11,
                            9,7,15,11,8,6,6,14,12,13,5,14,13,13,7,5, 15,5,8,11,14,14,6,14,6,9,12,9,12,5,15,8,
                            8,5,12,9,12,5,14,6,8,13,6,5,15,13,11,11]
        var message = data
        let bitLength = UInt64(data.count) * 8
        message.append(0x80)
        while message.count % 64 != 56 { message.append(0) }
        message.append(little(bitLength))

        var h0: UInt32 = 0x67452301, h1: UInt32 = 0xefcdab89, h2: UInt32 = 0x98badcfe
        var h3: UInt32 = 0x10325476, h4: UInt32 = 0xc3d2e1f0
        var x = [UInt32](repeating: 0, count: 16)
        for chunk in stride(from: 0, to: message.count, by: 64) {
            for i in 0..<16 {
                let o = chunk + i * 4
                x[i] = UInt32(message[o]) | (UInt32(message[o + 1]) << 8)
                    | (UInt32(message[o + 2]) << 16) | (UInt32(message[o + 3]) << 24)
            }
            var a1 = h0, b1 = h1, c1 = h2, d1 = h3, e1 = h4
            var a2 = h0, b2 = h1, c2 = h2, d2 = h3, e2 = h4
            for j in 0..<80 {
                let f1: UInt32, k1: UInt32, f2: UInt32, k2: UInt32
                switch j / 16 {
                case 0:
                    f1 = b1 ^ c1 ^ d1; k1 = 0x00000000
                    f2 = b2 ^ (c2 | ~d2); k2 = 0x50a28be6
                case 1:
                    f1 = (b1 & c1) | (~b1 & d1); k1 = 0x5a827999
                    f2 = (b2 & d2) | (c2 & ~d2); k2 = 0x5c4dd124
                case 2:
                    f1 = (b1 | ~c1) ^ d1; k1 = 0x6ed9eba1
                    f2 = (b2 | ~c2) ^ d2; k2 = 0x6d703ef3
                case 3:
                    f1 = (b1 & d1) | (c1 & ~d1); k1 = 0x8f1bbcdc
                    f2 = (b2 & c2) | (~b2 & d2); k2 = 0x7a6d76e9
                default:
                    f1 = b1 ^ (c1 | ~d1); k1 = 0xa953fd4e
                    f2 = b2 ^ c2 ^ d2; k2 = 0x00000000
                }
                let t1 = rotl(a1 &+ f1 &+ x[r1[j]] &+ k1, s1[j]) &+ e1
                a1 = e1; e1 = d1; d1 = rotl(c1, 10); c1 = b1; b1 = t1
                let t2 = rotl(a2 &+ f2 &+ x[r2[j]] &+ k2, s2[j]) &+ e2
                a2 = e2; e2 = d2; d2 = rotl(c2, 10); c2 = b2; b2 = t2
            }
            let t = h1 &+ c1 &+ d2
            h1 = h2 &+ d1 &+ e2
            h2 = h3 &+ e1 &+ a2
            h3 = h4 &+ a1 &+ b2
            h4 = h0 &+ b1 &+ c2
            h0 = t
        }
        return [h0, h1, h2, h3, h4].reduce(into: Data()) { $0.append(little($1)) }
    }

    static func tagged(_ tag: String, _ bytes: Data) -> Data {
        let hash = Cryptography.sha256(Data(tag.utf8))
        return Cryptography.sha256(hash + hash + bytes)
    }

    /// CompactSize and variable-length fields with canonical lengths and bounded reads.
    struct Reader {
        private var rest: Data
        init(_ bytes: Data) { rest = bytes }
        var isEmpty: Bool { rest.isEmpty }
        var remaining: Int { rest.count }

        mutating func take(_ count: Int) throws -> Data {
            guard count >= 0, rest.count >= count else { throw WalletError.invalidFile }
            defer { rest.removeFirst(count) }
            return Data(rest.prefix(count))
        }

        mutating func next() throws -> UInt8 {
            guard let byte = rest.popFirst() else { throw WalletError.invalidFile }
            return byte
        }

        mutating func compact() throws -> UInt64 {
            let first = try next()
            guard first >= 253 else { return UInt64(first) }
            let length = first == 253 ? 2 : first == 254 ? 4 : 8
            let bytes = try take(length)
            let value = bytes.reversed().reduce(UInt64.zero) { ($0 << 8) | UInt64($1) }
            guard BitcoinEncoding.compact(value).first == first else { throw WalletError.invalidFile }
            return value
        }

        mutating func sized(maximum: Int) throws -> Data {
            let count = try compact()
            guard count <= UInt64(maximum) else { throw WalletError.invalidFile }
            return try take(Int(count))
        }
    }
}
