import BreezSdkSpark
import Foundation

/// Token amounts use 128-bit base units. Decimal rendering and input stay exact
/// even for quantities that cannot fit into a Bitcoin balance.
struct SparkToken: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let ticker: String
    let decimals: UInt32
    var units: String
    var issuer: String
    var freezable: Bool

    static func validate(_ identifier: String) throws -> String {
        let id = identifier.trimmed.lowercased()
        guard (10...200).contains(id.count), id.hasPrefix("btkn1"),
              id.dropFirst(5).allSatisfy({ "qpzry9x8gf2tvdw0s3jn54khce6mua7l".contains($0) }) else {
            throw WalletError.invalidAddress
        }
        return id
    }

    static func number(_ digits: String, allowZero: Bool = false) throws -> U128 {
        guard digits.utf8.count <= 39, digits.isASCIIDigits, let number = U128(digits),
              number <= U128("340282366920938463463374607431768211455") ?? 0,
              allowZero || number > 0 else { throw WalletError.invalidAmount }
        return number
    }

    func parse(_ text: String) throws -> U128 {
        let parts = text.trimmed.replacingOccurrences(of: ",", with: ".").components(separatedBy: ".")
        guard decimals <= 38, parts.count < 3, parts.allSatisfy({ $0.isASCIIDigits }) else {
            throw WalletError.invalidAmount
        }
        let fraction = parts.count == 2 ? parts[1] : ""
        guard fraction.count <= Int(decimals), parts[0].count <= 39 else { throw WalletError.invalidAmount }
        let digits = parts[0] + fraction + String(repeating: "0", count: Int(decimals) - fraction.count)
        return try Self.number(String(digits.drop(while: { $0 == "0" })))
    }

    func format(_ raw: String) -> String {
        guard raw.isASCIIDigits, decimals <= 38 else { return "—" }
        let places = Int(decimals)
        let padded = String(repeating: "0", count: max(0, places + 1 - raw.count)) + raw
        var fraction = String(padded.suffix(places))
        while fraction.last == "0" { fraction.removeLast() }
        return String(padded.dropLast(places)) + (fraction.isEmpty ? "" : "." + fraction) + " " + ticker
    }

    init(metadata: TokenMetadata, balance: U128) {
        id = metadata.identifier
        name = metadata.name
        ticker = metadata.ticker
        decimals = metadata.decimals
        issuer = metadata.issuerPublicKey
        freezable = metadata.isFreezable
        units = String(describing: balance)
    }

    init(payment: PaymentTokenMetadata) {
        id = payment.identifier
        name = payment.name
        ticker = payment.ticker
        decimals = payment.decimals
        issuer = payment.issuerPublicKey
        freezable = payment.isFreezable
        units = "0"
    }
}

enum SparkReceiveKind: String, CaseIterable {
    case address = "Spark address"
    case invoice = "Spark invoice"
    case lightning = "Lightning invoice"
    case bitcoin = "Bitcoin address"
}

struct SparkReceipt: Codable {
    let request: String
    let fee: String
    let expiry: Date?
}

struct SparkSnapshot: Codable {
    var identity = ""
    var available: UInt64 = 0
    var recoverable: UInt64 = 0
    var tokens = [SparkToken]()
    var deposits = [SparkDeposit]()
    var payments = [Activity]()
    var historyUpdated: Date?
    var addresses = [String]()
    var lightning: SparkReceipt?
    var partial = false

    func balance(token: SparkToken?) -> WalletBalance {
        let amount = token == nil ? available : 0
        return WalletBalance(total: amount, confirmed: amount, history: payments.filter { $0.asset == (token?.id ?? "BTC") })
    }

    static func activity(_ payment: Payment) throws -> Activity {
        let sending = payment.paymentType == .send
        let date = Date(timeIntervalSince1970: TimeInterval(payment.timestamp))
        var transaction = Activity(id: payment.id, rail: .spark, delta: 0, timestamp: date,
                                   pending: payment.status == .pending, failed: payment.status == .failed)
        let rawAmount = String(describing: payment.amount)
        let rawFee = String(describing: payment.fees)
        if case let .token(metadata, hash, _, details, _) = payment.details {
            let token = SparkToken(payment: metadata)
            transaction.asset = token.id
            transaction.token = token
            transaction.tokenUnits = rawAmount
            transaction.tokenFee = rawFee
            transaction.tokenSent = sending
            transaction.memo = details?.description ?? token.name
            transaction.invoice = details?.invoice
            transaction.counterparty = hash
            return transaction
        }
        guard payment.method != .token, let amount = UInt64(rawAmount), amount <= AmountUnit.maxMoney,
              let fee = UInt64(rawFee), fee <= AmountUnit.maxMoney else { throw WalletError.invalidAmount }
        transaction.delta = sending ? -Int64(amount) : Int64(amount)
        transaction.fee = fee
        switch payment.details {
        case let .lightning(description, invoice, key, _, _, _, _, _):
            transaction.memo = description ?? "Lightning"
            transaction.invoice = invoice
            transaction.counterparty = key
        case let .spark(invoice, _, _):
            transaction.memo = invoice?.description ?? "Spark"
            transaction.invoice = invoice?.invoice
        case let .withdraw(id, vout, address):
            transaction.memo = "Bitcoin withdrawal"
            transaction.onchainOutput = vout
            transaction.onchainID = id
            transaction.counterparty = id
            transaction.outputs = [TransferOutput(destination: address, amount: amount, mine: false)]
        case let .deposit(id, vout):
            transaction.memo = "Bitcoin deposit"
            transaction.onchainOutput = vout
            transaction.onchainID = id
            transaction.counterparty = id
        default: break
        }
        return transaction
    }
}
