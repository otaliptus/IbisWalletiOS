import BreezSdkSpark
import Foundation

/// A Spark error can contain an entire gRPC response, metadata or an HTML
/// page. Never forward provider text to the UI or put it in wallet history.
enum SparkFailure {
    static func message(for error: Error, fallback: WalletError = .sparkRequest) -> WalletError {
        if let local = error as? WalletError { return local }
        guard let sdk = error as? SdkError else { return fallback }
        switch sdk {
        case .InsufficientFunds, .InsufficientCpfpFunds: return .insufficientFunds
        case .StorageError: return .storage
        case .MissingUtxo: return .stale
        case .DepositTooSmall: return .sparkDepositTooSmall
        case let .NetworkError(detail), let .ChainServiceError(detail):
            return classify(detail, fallback: .sparkConnection)
        case let .InvalidInput(detail), let .LnurlError(detail):
            return classify(detail, fallback: .invalidRequest)
        case let .SparkError(detail), let .Generic(detail):
            return classify(detail, fallback: fallback)
        default: return fallback
        }
    }

    /// After submission a timeout is not proof of failure. Only explicit
    /// local validation rejections are safe to present as a declined send.
    static func submission(_ error: Error) -> WalletError {
        guard let sdk = error as? SdkError else { return .paymentUnknown }
        switch sdk {
        case .InsufficientFunds, .InvalidInput: return message(for: sdk)
        default: return .paymentUnknown
        }
    }

    static func sync(_ error: SyncError) -> WalletError {
        switch error {
        case .network(let detail): return classify(detail, fallback: .sparkConnection)
        case .generic(let detail): return classify(detail, fallback: .sparkRequest)
        }
    }

    private static func classify(_ detail: String, fallback: WalletError) -> WalletError {
        let text = detail.prefix(4096).lowercased()
        func contains(_ terms: [String]) -> Bool { terms.contains(where: text.contains) }
        if contains(["cloudfront", "block access from your country", "not available in your country",
                     "403 error", ">403 ", "http status - 403", "status code - 403"]) ||
            (text.contains("geo") && text.contains("block")) {
            return .sparkUnavailable
        }
        if contains(["<html", "<!doctype", "<body", "metadatamap", "application/grpc", "content-type",
                     "permissiondenied", "permission denied", "unauthenticated", "deadline exceeded",
                     "unavailable", "connection error", "connection reset", "connection refused", "timed out",
                     "timeout", "network error", "network is unreachable", "failed to connect",
                     "unable to resolve", "unknownhost", "broken pipe", "sslhandshake", "tls handshake", "certificate"]) {
            return .sparkConnection
        }
        if contains(["send to self", "sending to self", "to yourself", "self-payment",
                     "self payment", "selfpayment", "self_payment", "own identity"]) {
            return .sparkSelfPayment
        }
        if contains(["insufficient funds", "insufficient balance", "not enough funds"]) { return .insufficientFunds }
        if contains(["below minimum", "below the minimum", "amount too small"]) { return .sparkBelowMinimum }
        return fallback
    }
}
