import Foundation

/// Edit PSBT input maps without re-encoding the transaction or losing fields
/// unknown to the signer, including vendor-specific keys.
enum PSBTEncoding {
    struct Field {
        let key: Data
        let value: Data

        func matches(_ type: UInt8) -> Bool { key.count == 1 && key.first == type }
    }

    /// The coordinator keeps its full copy. Only a signer export can omit a
    /// previous transaction when its spent output is already in the same map.
    static func compactExport(_ bytes: Data, inputs: Int, outputs: Int) throws -> Data {
        try editInputs(bytes, inputs: inputs, outputs: outputs) { _, fields in
            if fields.contains(where: { $0.matches(0x01) }) {
                fields.removeAll { $0.matches(0x00) }
            }
        }
    }

    static func editInputs(_ bytes: Data, inputs: Int, outputs: Int,
                           edit: (Int, inout [Field]) throws -> Void) throws -> Data {
        guard bytes.count <= TransactionReview.maxBytes, inputs > 0, outputs > 0,
              inputs <= bytes.count, outputs <= bytes.count else { throw WalletError.invalidTransaction }
        var reader = BitcoinEncoding.Reader(bytes)
        let magic = try reader.take(TransactionReview.psbtMagic.count)
        guard magic == TransactionReview.psbtMagic else { throw WalletError.invalidTransaction }
        var result = magic
        for map in 0..<(1 + inputs + outputs) {
            var fields: [Field] = []
            while true {
                let key = try reader.sized(maximum: TransactionReview.maxBytes)
                if key.isEmpty { break }
                let value = try reader.sized(maximum: TransactionReview.maxBytes)
                fields.append(Field(key: key, value: value))
            }
            if map > 0 && map <= inputs { try edit(map - 1, &fields) }
            for field in fields {
                result += BitcoinEncoding.sized(field.key)
                result += BitcoinEncoding.sized(field.value)
            }
            result.append(0)
        }
        guard reader.isEmpty else { throw WalletError.invalidTransaction }
        return result
    }
}
