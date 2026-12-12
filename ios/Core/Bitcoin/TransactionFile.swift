import Foundation
#if os(iOS)
import LiquidWalletKit
#endif

/// File extensions are hints for the system picker. The decoded payload
/// selects the wallet and review screen, even for text or renamed files.
struct TransactionFile {
    enum Kind: String { case psbt = "PSBT", pset = "PSET", transaction = "Raw transaction" }

    let kind: Kind
    let bytes: Data
    static let psetMagic = Data([0x70, 0x73, 0x65, 0x74, 0xff])

    init(_ data: Data) throws {
        guard !data.isEmpty, data.count <= TransactionReview.maxBytes * 2 else { throw WalletError.invalidFile }
        if data.allSatisfy({ (32...126).contains($0) || [9, 10, 13].contains($0) }) {
            let text = String(decoding: data, as: UTF8.self).removingWhitespace
            guard !text.isEmpty, let decoded = Data(hex: text) ?? Data(base64Encoded: text) else {
                throw WalletError.invalidFile
            }
            bytes = decoded
        } else {
            bytes = data
        }
        guard !bytes.isEmpty, bytes.count <= TransactionReview.maxBytes else { throw WalletError.invalidFile }
        if bytes.starts(with: TransactionReview.psbtMagic) { kind = .psbt }
        else if bytes.starts(with: Self.psetMagic) { kind = .pset }
        else { kind = .transaction }
    }

    /// Check the document before presenting an option that can switch rails.
    /// The receiving screen performs a second, wallet-specific review.
    @discardableResult
    func validate() throws -> TransactionReview? {
        switch kind {
        case .psbt, .transaction:
            return try TransactionReview.decode(bytes)
        case .pset:
            #if os(iOS)
            let pset = try Pset(base64: bytes.base64EncodedString())
            guard !pset.inputs().isEmpty, !pset.outputs().isEmpty else { throw WalletError.invalidTransaction }
            _ = try pset.uniqueId()
            return nil
            #else
            throw WalletError.unavailable
            #endif
        }
    }
}
