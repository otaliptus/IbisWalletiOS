import Foundation

extension WalletRecord {
    /// Keep the reviewed constraints together when signing is interrupted.
    /// The individual fields retain compatibility with existing encrypted profiles.
    mutating func saveSigningDraft(_ review: TransactionReview?) {
        pendingPSBT = review?.psbt
        pendingReplacement = review?.replacing
        pendingPreviousFee = review?.previousFee
        pendingFeePackage = review?.feePackage
        pendingRate = review?.requestedRate
        pendingSilent = review?.knowsRecipients == true ? review?.silentRecipients : nil
    }

    /// Persist before broadcast. A retry or an interrupted submission must
    /// retain the distinction between ordinary Taproot and a silent payment.
    mutating func recordDestinations(_ review: TransactionReview) throws -> Bool {
        guard review.finalized, review.knowsRecipients else { return false }
        let external = Set(review.outputs.filter { !$0.mine && $0.destination.hasPrefix("bc1p") }.map(\.destination))
        guard !external.isEmpty else { return false }
        guard Set(review.silentRecipients.keys).isSubset(of: external) else { throw WalletError.invalidTransaction }
        if let existing = silentRecipients?[review.txid] {
            guard existing == review.silentRecipients else { throw WalletError.invalidTransaction }
            return false
        }
        if silentRecipients == nil { silentRecipients = [:] }
        silentRecipients?[review.txid] = review.silentRecipients
        return true
    }

    func resumeSigning(in engine: BitcoinWallet) throws -> TransactionReview {
        guard let pendingPSBT else { throw WalletError.stale }
        var review = try TransactionReview.decode(Data(pendingPSBT.utf8), wallet: engine.wallet)
        review.replacing = pendingReplacement
        review.previousFee = pendingPreviousFee
        review.feePackage = pendingFeePackage
        review.requestedRate = pendingRate
        review.silentRecipients = pendingSilent ?? [:]
        review.knowsRecipients = pendingSilent != nil
        try engine.validateSpend(review, frozen: unavailableCoins)
        return review
    }
}
