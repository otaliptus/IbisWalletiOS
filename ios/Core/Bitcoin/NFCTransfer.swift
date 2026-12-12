import Foundation

/// A Foundation-only representation keeps Android's NDEF format testable without a reader.
struct TagRecord: Equatable {
    enum Format: UInt8 { case wellKnown = 1, absoluteURI = 3, external = 4 }
    let format: Format
    let type: String
    let payload: Data
}

enum NFCTransfer {
    static let maxBytes = 7500

    enum Content: Equatable {
        case psbt(Data)
        case transaction(Data)
        case request(String)
    }

    struct Receipt: Equatable {
        let content: Content
        let verified: Bool
        var data: Data {
            switch content {
            case .psbt(let value), .transaction(let value): value
            case .request(let text): Data(text.utf8)
            }
        }
    }

    static func records(for content: Content) throws -> [TagRecord] {
        switch content {
        case .request(let text):
            guard !text.trimmed.isEmpty, text.utf8.count <= maxBytes else { throw WalletError.invalidRequest }
            return [textRecord(text)]
        case .psbt(let data):
            guard data.starts(with: TransactionReview.psbtMagic) else { throw WalletError.invalidTransaction }
            return try binary(data, type: "bitcoin.org:psbt", label: "Partly signed PSBT")
        case .transaction(let data):
            guard let transaction = try? TransactionReview.decode(data), transaction.finalized,
                  transaction.raw == data else { throw WalletError.invalidTransaction }
            return try binary(data, type: "bitcoin.org:txn", label: "Signed Transaction")
        }
    }

    private static func binary(_ data: Data, type: String, label: String) throws -> [TagRecord] {
        guard (1...maxBytes).contains(data.count) else { throw WalletError.invalidFile }
        return [
            textRecord(label),
            TagRecord(format: .external, type: "bitcoin.org:sha256", payload: Cryptography.sha256(data)),
            TagRecord(format: .external, type: type, payload: data)
        ]
    }

    private static func textRecord(_ text: String) -> TagRecord {
        TagRecord(format: .wellKnown, type: "T", payload: Data([2, 0x65, 0x6e]) + Data(text.utf8))
    }

    static func parse(_ records: [TagRecord]) throws -> Receipt {
        guard (1...256).contains(records.count) else { throw WalletError.invalidFile }
        var pending: Data?
        var psbt: (Data, Data?)?
        var transaction: (Data, Data?)?
        var text: String?
        var uri: String?
        for record in records {
            guard record.payload.count <= 65_536 else { throw WalletError.invalidFile }
            switch (record.format, record.type.lowercased()) {
            case (.external, "bitcoin.org:sha256"):
                guard record.payload.count == 32 else { throw WalletError.invalidFile }
                pending = record.payload
            case (.external, "bitcoin.org:psbt"):
                if psbt == nil { psbt = (record.payload, pending) }
                pending = nil
            case (.external, "bitcoin.org:txn"):
                if transaction == nil { transaction = (record.payload, pending) }
                pending = nil
            case (.wellKnown, "t"):
                if text == nil { text = decodeText(record.payload) }
            case (.wellKnown, "u"):
                if record.payload.first == 0, uri == nil {
                    uri = String(data: record.payload.dropFirst(), encoding: .utf8)?.trimmed.nonempty
                }
                pending = nil
            case (.absoluteURI, _):
                if uri == nil { uri = record.type.trimmed.nonempty }
                pending = nil
            default: pending = nil
            }
        }
        if let (bytes, checksum) = psbt ?? transaction {
            guard !bytes.isEmpty else { throw WalletError.invalidFile }
            if let checksum, checksum != Cryptography.sha256(bytes) { throw WalletError.nfcChecksum }
            if psbt != nil {
                guard bytes.starts(with: TransactionReview.psbtMagic) else { throw WalletError.invalidTransaction }
                return Receipt(content: .psbt(bytes), verified: checksum != nil)
            }
            return Receipt(content: .transaction(bytes), verified: checksum != nil)
        }
        if let value = uri ?? text { return Receipt(content: .request(value), verified: false) }
        throw WalletError.invalidFile
    }

    private static func decodeText(_ data: Data) -> String? {
        guard let flags = data.first else { return nil }
        let start = 1 + Int(flags & 0x3f)
        guard start < data.count else { return nil }
        return String(data: data.dropFirst(start), encoding: flags & 0x80 == 0 ? .utf8 : .utf16)?.trimmed.nonempty
    }
}
