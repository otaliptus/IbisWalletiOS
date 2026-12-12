import BitcoinDevKit
import Foundation

/// A transport timeout leaves the submission uncertain. Only specific
/// Electrum responses identify a duplicate transaction or obsolete inputs.
enum BitcoinBroadcastRejection {
    case knownTransaction, staleInputs, other

    init(_ error: ElectrumError) {
        switch error {
        case let .Protocol(message), let .Message(message), let .Bitcoin(message),
             let .InvalidResponse(message), let .Json(message):
            self.init(message)
        default:
            self = .other
        }
    }

    init(_ reason: String) {
        let text = reason.lowercased()
        if text.contains("missingorspent") || text.contains("bad-txns-inputs") ||
            (text.contains("sendrawtransaction") && text.contains("-25")) {
            self = .staleInputs
            return
        }
        let known = [
            "txn-already-known", "already known", "already in block chain", "already in blockchain",
            "already in mempool", "already have transaction", "txn-already-in-mempool",
            "duplicate transaction", "duplicate tx",
        ]
        self = known.contains(where: text.contains) ? .knownTransaction : .other
    }
}
