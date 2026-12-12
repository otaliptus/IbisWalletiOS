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
