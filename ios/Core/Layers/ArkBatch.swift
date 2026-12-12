import Foundation

/// Ark submits each recipient separately. A failure can follow cosigning,
/// so a transport error does not prove that the recipient was unpaid.
struct ArkBatchInterruption {
    let completed: Int
    let total: Int
    let uncertain: Bool

    init(completed: Int, total: Int, error: Error) {
        self.completed = completed
        self.total = total
        let cause = error as? WalletError
        uncertain = cause == nil || cause == .paymentUnknown || cause == .network
    }

    var skipped: Int { max(0, total - completed - 1) }

    func remaining<T>(_ recipients: [T]) throws -> [T] {
        guard recipients.count == total, (0..<total).contains(completed) else { throw WalletError.stale }
        return Array(recipients.dropFirst(completed))
    }

    /// Keep Android's narrow allowlist. Do not retry an uncertain payment
    /// automatically or expose provider error strings in the user interface.
    static func failure(_ message: String) -> WalletError {
        let reason = message.lowercased()
        if reason.contains("insufficient") || reason.contains("not enough funds") { return .insufficientFunds }
        if reason.contains("invoice expired") || reason.contains("expired invoice") { return .expired }
        if ["amount required", "enter amount", "dust"].contains(where: reason.contains) { return .invalidAmount }
        if ["invalid address", "unsupported address", "different server", "testnet"].contains(where: reason.contains) {
            return .invalidAddress
        }
        if ["invalid invoice", "unsupported destination", "no route", "unknown delivery"].contains(where: reason.contains) {
            return .invalidRequest
        }
        return .paymentUnknown
    }
}

extension ArkTransfer {
    static func batchRecipient(_ recipient: Recipient) throws -> Recipient {
        let request = try PaymentRequest.parse(recipient.address)
        guard request.rail == .ark, request.destination.lowercased().hasPrefix("ark1") else {
            throw WalletError.arkBatchAddress
        }
        guard let value = request.amount ?? recipient.amount, (1...AmountUnit.maxMoney).contains(value),
              recipient.amount == nil || recipient.amount == value else { throw WalletError.invalidAmount }
        return Recipient(address: request.destination, amount: value)
    }
}
