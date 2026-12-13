import BitcoinDevKit
import BreezSdkSpark
import Foundation

extension SparkReview {
    /// A fixed send may use part of a larger balance. Max is bound to the
    /// entire reviewed debit, including the fee. Check both balance directions.
    func checkFunding(available: U128, now: Date = Date()) throws {
        if let expires, expires <= now { throw WalletError.expired }
        var debit = try SparkToken.number(fee, allowZero: true)
        for recipient in recipients {
            guard let amount = recipient.amount else { throw WalletError.invalidAmount }
            debit += try SparkToken.number(amount)
        }
        guard !recipients.isEmpty, debit <= available else { throw WalletError.insufficientFunds }
        if recipients.contains(where: \.drain) {
            guard recipients.count == 1, debit == available else { throw WalletError.stale }
        }
    }

    /// The SDK binds a Bitcoin Max withdrawal to a particular fee quote.
    /// A refreshed quote can have a new ID, but must honor the reviewed terms.
    func validateWithdrawal(_ fresh: PrepareSendPaymentResponse, now: Date = Date()) throws {
        guard case let .standard(original, .bitcoinAddress(confirmation)) = operation,
              let speed = SparkSpeed.allCases.first(where: { $0.sdk == confirmation }),
              let target = recipients.first, target.drain, recipients.count == 1,
              original.feePolicy == .feesIncluded, fresh.feePolicy == .feesIncluded,
              fresh.amount == original.amount, fresh.tokenIdentifier == nil,
              case let .bitcoinAddress(address, quote) = fresh.paymentMethod,
              address.network == .bitcoin,
              let freshTarget = try? Address(address: address.address, network: .bitcoin).description,
              let expectedTarget = try? Address(address: target.destination, network: .bitcoin).description,
              freshTarget == expectedTarget,
              String(try speed.cost(quote)) == fee else { throw WalletError.stale }
        guard TimeInterval(quote.expiresAt) > now.timeIntervalSince1970 else { throw WalletError.expired }
        try checkFunding(available: fresh.amount, now: now)
    }
}

extension SparkWallet {
    func checkFunding(_ review: SparkReview) async throws {
        let state = try await active().getInfo(request: GetInfoRequest(ensureSynced: false))
        _ = try active()
        let available: U128
        if let token = review.token { available = state.tokenBalances[token.id]?.balance ?? 0 }
        else { available = try SparkToken.number(String(state.balanceSats), allowZero: true) }
        try review.checkFunding(available: available)
    }

    func refreshedWithdrawal(_ review: SparkReview, original: PrepareSendPaymentResponse) async throws -> PrepareSendPaymentResponse {
        guard case .bitcoinAddress = original.paymentMethod, let recipient = review.recipients.first,
              recipient.drain else { return original }
        let request = PrepareSendPaymentRequest(paymentRequest: .input(input: recipient.destination),
                                                amount: original.amount, tokenIdentifier: nil, feePolicy: .feesIncluded)
        let fresh = try await active().prepareSendPayment(request: request)
        _ = try active()
        try review.validateWithdrawal(fresh)
        return fresh
    }
}
