import BitcoinDevKit
import BreezSdkSpark
import Foundation

enum SparkSpeed: String, CaseIterable {
    case slow = "Slow", medium = "Medium", fast = "Fast"

    var sdk: OnchainConfirmationSpeed {
        switch self {
        case .slow: .slow
        case .medium: .medium
        case .fast: .fast
        }
    }

    func cost(_ quote: SendOnchainFeeQuote) throws -> UInt64 {
        let fees: SendOnchainSpeedFeeQuote
        switch self {
        case .slow: fees = quote.speedSlow
        case .medium: fees = quote.speedMedium
        case .fast: fees = quote.speedFast
        }
        let (sum, overflow) = fees.userFeeSat.addingReportingOverflow(fees.l1BroadcastFeeSat)
        guard !overflow, sum <= AmountUnit.maxMoney else { throw WalletError.invalidAmount }
        return sum
    }
}

struct SparkRecipient: Identifiable {
    let id = UUID()
    let destination: String
    let amount: String?
    var drain = false
}

struct SparkReview: Identifiable {
    let id = UUID()
    let recipients: [SparkRecipient]
    let token: SparkToken?
    let fee: String
    let method: String
    let expires: Date?
    let operation: Operation
    var speeds: [SparkSpeed: UInt64] = [:]
    var memo = ""
    var totalDebit: String?

    enum Operation {
        case standard(PrepareSendPaymentResponse, SendPaymentOptions?)
        case lnurl(PrepareLnurlPayResponse)
        case batch([SparkReview])
    }

    static func net(gross: U128, fee: U128, drain: Bool) throws -> String {
        guard gross > 0, fee >= 0, !drain || gross > fee else { throw WalletError.insufficientFunds }
        return String(describing: drain ? gross - fee : gross)
    }
}

extension SparkWallet {
    func prepare(_ recipients: [SparkRecipient], token: SparkToken?, speed: SparkSpeed) async throws -> SparkReview {
        guard (1...250).contains(recipients.count), let first = recipients.first else { throw WalletError.invalidAmount }
        let session = try active()
        if recipients.count > 1 {
            var items = [SparkReview]()
            for recipient in recipients {
                let request = try PaymentRequest.parse(recipient.destination)
                guard !recipient.drain, request.rail == .spark, request.lightning == nil else {
                    throw WalletError.sparkBatchAddress
                }
                let item = try await prepare([recipient], token: token, speed: speed)
                items.append(item)
            }
            let state = try await session.getInfo(request: GetInfoRequest(ensureSynced: false))
            let available: U128
            if let token { available = state.tokenBalances[token.id]?.balance ?? 0 }
            else { available = try SparkToken.number(String(state.balanceSats), allowZero: true) }
            let result = try SparkReview.batch(items, available: available)
            try register(result.id)
            return result
        }
        let original = try PaymentRequest.parse(first.destination)
        let request = try original.lightningAlternative(acceptsOffers: false) ?? original
        guard request.payjoin == nil, !first.drain || request.amount == nil else { throw WalletError.invalidRequest }
        let input = request.destination
        let parsed = try await session.parse(input: input)
        var amount = try first.amount.map { try SparkToken.number($0) }
        if let specified = request.amount {
            let number = try SparkToken.number(String(specified))
            guard token == nil, amount == nil || amount == number else { throw WalletError.invalidAmount }
            amount = number
        }
        if first.drain {
            let state = try await session.getInfo(request: GetInfoRequest(ensureSynced: false))
            if let token { amount = state.tokenBalances[token.id]?.balance }
            else { amount = try SparkToken.number(String(state.balanceSats)) }
            guard let amount, amount > 0 else { throw WalletError.insufficientFunds }
        }
        var fixed: U128?
        var expires: Date?
        var lnurl: LnurlPayRequestDetails?
        var memo = ""
        switch parsed {
        case .sparkAddress(let details):
            guard details.network == .bitcoin else { throw WalletError.invalidAddress }
        case .sparkInvoice(let invoice):
            guard invoice.network == .bitcoin, token?.id == invoice.tokenIdentifier else { throw WalletError.invalidAddress }
            fixed = invoice.amount
            memo = invoice.description ?? ""
            expires = invoice.expiryTime.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        case .bitcoinAddress(let details):
            guard details.network == .bitcoin, token == nil else { throw WalletError.invalidAddress }
            _ = try Address(address: details.address, network: .bitcoin)
        case .bolt11Invoice:
            guard token == nil else { throw WalletError.invalidAmount }
            let invoice = try Bolt11(input)
            if let msat = invoice.amountMsat {
                guard msat.isMultiple(of: 1000) else { throw WalletError.invalidAmount }
                fixed = try SparkToken.number(String(msat / 1000))
            }
            memo = invoice.memo ?? ""
            expires = invoice.expires
        case .lightningAddress(let details): lnurl = details.payRequest
        case .lnurlPay(let details): lnurl = details
        default: throw WalletError.invalidRequest
        }
        if let expires, expires <= Date() { throw WalletError.expired }
        if let fixed, first.drain || (amount != nil && amount != fixed) { throw WalletError.invalidAmount }
        guard let gross = fixed ?? amount, gross > 0 else { throw WalletError.invalidAmount }
        if token == nil { _ = try AmountUnit.sats.parse(String(describing: gross)) }
        let policy: FeePolicy = first.drain ? .feesIncluded : .feesExcluded
        if let lnurl {
            guard token == nil else { throw WalletError.invalidAmount }
            let params = PrepareLnurlPayRequest(amount: gross, payRequest: lnurl,
                                                validateSuccessActionUrl: true, feePolicy: policy)
            let quote = try await session.prepareLnurlPay(request: params)
            let fee = try SparkToken.number(String(quote.feeSats), allowZero: true)
            let amount = try SparkReview.net(gross: gross, fee: fee, drain: first.drain)
            let invoice = try Bolt11(quote.invoiceDetails.invoice.bolt11)
            guard invoice.descriptionHash == Cryptography.sha256(Data(lnurl.metadataStr.utf8)),
                  invoice.amountMsat == UInt64(amount).map({ $0 * 1000 }), quote.feePolicy == policy else {
                throw WalletError.invalidRequest
            }
            let destination = SparkRecipient(destination: input, amount: amount, drain: first.drain)
            let result = SparkReview(recipients: [destination], token: nil, fee: String(quote.feeSats),
                                     method: "LNURL", expires: invoice.expires, operation: .lnurl(quote),
                                     memo: lnurl.domain)
            try register(result.id)
            return result
        }
        let params = PrepareSendPaymentRequest(paymentRequest: .input(input: input),
                                               amount: fixed == nil ? gross : nil, tokenIdentifier: token?.id, feePolicy: policy)
        let quote = try await session.prepareSendPayment(request: params)
        guard quote.amount == gross, quote.tokenIdentifier == token?.id, quote.feePolicy == policy else {
            throw WalletError.invalidTransaction
        }
        var quotes = [SparkSpeed: UInt64]()
        var options: SendPaymentOptions?
        let fee: U128
        let description: String
        var canonicalDestination = input
        switch quote.paymentMethod {
        case let .bitcoinAddress(address, fees):
            let expectedAddress = try Address(address: input, network: .bitcoin)
            let supplied = try Address(address: address.address, network: .bitcoin).scriptPubkey()
            guard supplied.toBytes() == expectedAddress.scriptPubkey().toBytes(), token == nil else {
                throw WalletError.invalidTransaction
            }
            canonicalDestination = expectedAddress.description
            for item in SparkSpeed.allCases { quotes[item] = try item.cost(fees) }
            fee = try SparkToken.number(String(speed.cost(fees)), allowZero: true)
            description = "Bitcoin"
            options = .bitcoinAddress(confirmationSpeed: speed.sdk)
            expires = Date(timeIntervalSince1970: TimeInterval(fees.expiresAt))
        case let .bolt11Invoice(details, _, sats):
            guard details.invoice.bolt11.lowercased() == input.lowercased(), token == nil else {
                throw WalletError.invalidTransaction
            }
            fee = try SparkToken.number(String(sats), allowZero: true)
            description = "Lightning"
            options = .bolt11Invoice(preferSpark: false, completionTimeoutSecs: 10)
        case let .sparkAddress(address, cost, identifier):
            guard address == input, identifier == token?.id else { throw WalletError.invalidTransaction }
            fee = cost
            description = "Spark"
        case let .sparkInvoice(details, cost, identifier):
            guard details.invoice == input, identifier == token?.id else { throw WalletError.invalidTransaction }
            fee = cost
            description = "Spark invoice"
        case .crossChainAddress: throw WalletError.unavailable
        }
        let net = try SparkReview.net(gross: gross, fee: fee, drain: first.drain)
        let recipient = SparkRecipient(destination: canonicalDestination, amount: net, drain: first.drain)
        let result = SparkReview(recipients: [recipient], token: token, fee: String(describing: fee), method: description,
                                 expires: expires, operation: .standard(quote, options), speeds: quotes, memo: memo)
        try register(result.id)
        return result
    }

    func submit(_ review: SparkReview) async throws -> [Activity] {
        let session = try active()
        try consume(review.id)
        if let expires = review.expires, expires <= Date() { throw WalletError.expired }
        try await checkFunding(review)
        let key = review.id.uuidString
        let results: [Payment]
        switch review.operation {
        case let .standard(original, options):
            let response = try await refreshedWithdrawal(review, original: original)
            _ = try active()
            let request = SendPaymentRequest(prepareResponse: response, options: options, idempotencyKey: key)
            do { results = [try await session.sendPayment(request: request).payment] }
            catch { throw SparkFailure.submission(error) }
        case .lnurl(let response):
            let request = LnurlPayRequest(prepareResponse: response, idempotencyKey: key)
            do { results = [try await session.lnurlPay(request: request).payment] }
            catch { throw SparkFailure.submission(error) }
        case .batch: throw WalletError.invalidRequest
        }
        guard !results.isEmpty, results.allSatisfy({ $0.paymentType == .send }) else { throw WalletError.paymentUnknown }
        return try results.map(SparkSnapshot.activity)
    }
}
