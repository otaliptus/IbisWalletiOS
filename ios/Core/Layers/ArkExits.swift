import Bark
import BitcoinDevKit
import Foundation

struct ArkExitQuote: Identifiable {
    let id = UUID()
    let inputs: [String]
    let estimate: EmergencyExitFeeEstimate
}

struct ArkClaim: Identifiable {
    let id = UUID()
    let ids: [String]
    let destination: String
    let amount: UInt64
    let fee: UInt64
    let review: TransactionReview

    init(_ claim: ExitClaimTransaction, ids: [String], destination: String, gross: UInt64) throws {
        guard claim.skippedVtxoIds.isEmpty, Set(claim.vtxoIds) == Set(ids), claim.vtxoIds.count == ids.count,
              claim.feeSats < gross, gross <= AmountUnit.maxMoney else { throw WalletError.invalidTransaction }
        let psbt = try Psbt(psbtBase64: claim.psbtBase64)
        let transaction = try TransactionReview(psbt: psbt, wallet: nil)
        guard transaction.outputs.count == 1, let payment = transaction.outputs.first,
              payment.destination == destination, payment.amount == gross - claim.feeSats,
              transaction.fee == claim.feeSats, !transaction.finalized,
              psbt.input().allSatisfy({ TransactionReview.signsAllOutputs($0.sighashType) }) else {
            throw WalletError.invalidTransaction
        }
        self.ids = ids
        self.destination = destination
        self.amount = payment.amount
        fee = claim.feeSats
        review = transaction
    }

    func finalize(_ signed: String) throws -> TransactionReview {
        let psbt = try Psbt(psbtBase64: signed)
        let result = psbt.finalize()
        let final = try TransactionReview(psbt: result.couldFinalize ? result.psbt : psbt, wallet: nil)
        guard final.finalized, final.fee == fee, final.inputs == review.inputs,
              final.txid == review.txid, final.outputs == review.outputs else { throw WalletError.signing }
        return final
    }
}

enum ArkExitFile {
    static func encode(_ plan: PresignedExits, ids: [String], tip: UInt32?, rate: UInt64) throws -> Data {
        guard plan.waves.contains(where: { !$0.packages.isEmpty }) else { throw WalletError.unavailable }
        func transaction(_ tx: ExitTransactionInfo) -> [String: String] {
            ["txid": tx.txid, "txHex": tx.txHex]
        }
        let exits: [[String: Any]] = plan.exits.map { exit in
            var item: [String: Any] = [
                "vtxoId": exit.vtxoId, "unsignedTxs": exit.unsigned.map(transaction),
                "lastWave": NSNull(), "exitedInWave": NSNull(), "totalFeeSats": NSNull()
            ]
            switch exit.status {
            case .fullySigned(let wave, let fee):
                item["status"] = "FULLY_SIGNED"
                if let wave { item["exitedInWave"] = wave }
                item["totalFeeSats"] = fee.totalFeeSats
            case .partiallySigned(let last):
                item["status"] = "PARTIALLY_SIGNED"
                item["lastWave"] = last
            case .unsigned: item["status"] = "UNSIGNED"
            }
            return item
        }
        let waves: [[String: Any]] = plan.waves.enumerated().map { index, wave in
            let packages: [[String: Any]] = wave.packages.map { pair in
                let child: [String: Any] = ["txid": pair.child.txid, "txHex": pair.child.txHex,
                                            "feeSats": pair.child.feeInfo.totalFeeSats]
                return ["vtxoId": pair.vtxoId, "exit": transaction(pair.exit), "child": child]
            }
            return ["wave": index, "inMempool": wave.inMempool.map(transaction), "packages": packages]
        }
        let file: [String: Any] = [
            "format": "ibis-ark-presigned-exit", "version": 1, "network": "bitcoin",
            "createdAtMs": Int64(Date().timeIntervalSince1970 * 1000), "chainTipHeight": tip as Any,
            "feeRateSatPerVb": rate, "vtxoIds": ids, "exits": exits, "waves": waves,
            "instructions": "Submit each exit transaction and its CPFP child together in parent-first order. Wait for each wave to confirm. Sign a new plan after wallet activity."
        ]
        return try JSONSerialization.data(withJSONObject: file, options: [.prettyPrinted, .sortedKeys])
    }
}

extension ArkWallet {
    func quoteExit(ids: [String], rate: UInt64) async throws -> ArkExitQuote {
        let wallet = try active().wallet
        guard !ids.isEmpty, Set(ids).count == ids.count, (1...100_000).contains(rate) else {
            throw WalletError.coinSelection
        }
        let estimate = try await wallet.estimateEmergencyExitFee(vtxoIds: ids, feeRateSatPerVb: rate,
                                                                 destination: nil, feeMargin: nil)
        let quote = ArkExitQuote(inputs: ids, estimate: estimate)
        try register(quote.id)
        return quote
    }

    func startExit(_ quote: ArkExitQuote) async throws {
        try consume(quote.id)
        let wallet = try active().wallet
        let live = try await wallet.estimateEmergencyExitFee(vtxoIds: quote.inputs,
                                                             feeRateSatPerVb: quote.estimate.feeRateSatPerVb,
                                                             destination: nil, feeMargin: nil)
        guard live.fundable, live.totalFeeSats <= quote.estimate.totalFeeSats else { throw WalletError.stale }
        _ = try active()
        try await wallet.startExitForVtxos(vtxoIds: quote.inputs)
    }

    func presign(ids: [String], rate: UInt64, tip: UInt32?) async throws -> Data {
        guard !ids.isEmpty, (1...100_000).contains(rate) else { throw WalletError.invalidRequest }
        let plan = try await active().wallet.presignEmergencyExit(vtxoIds: ids, feeRateSatPerVb: rate)
        return try ArkExitFile.encode(plan, ids: ids, tip: tip, rate: rate)
    }

    func progressExits(rate: UInt64) async throws {
        guard (1...100_000).contains(rate) else { throw WalletError.invalidAmount }
        let statuses = try await active().wallet.progressExits(feeRateSatPerVb: rate)
        if statuses.contains(where: { $0.error != nil }) { throw WalletError.paymentUnknown }
    }

    func cancelExit(_ id: String) async throws {
        guard try await active().wallet.cancelExit(vtxoId: id).canceled else { throw WalletError.stale }
    }

    func allowFailedSendExit(_ hash: String) async throws {
        let wallet = try active().wallet
        guard try await wallet.stuckFailedLightningSends().contains(where: { $0.paymentHash == hash }) else {
            throw WalletError.stale
        }
        try await wallet.allowLightningSendToExit(paymentHash: hash)
    }

    func quoteClaim(ids: [String], destination: String, rate: UInt64) async throws -> ArkClaim {
        let wallet = try active().wallet
        let request = try PaymentRequest.parse(destination)
        guard request.rail == .bitcoin, request.amount == nil, request.payjoin == nil,
              !ids.isEmpty, (1...100_000).contains(rate), Set(ids).count == ids.count else {
            throw WalletError.invalidRequest
        }
        _ = try Address(address: request.destination, network: .bitcoin)
        let selected = Set(ids)
        let exits = try await wallet.listClaimableExits().filter { selected.contains($0.vtxoId) && $0.isClaimable }
        guard Set(exits.map(\.vtxoId)) == selected else { throw WalletError.stale }
        let total = try exits.reduce(UInt64(0)) { sum, exit in
            guard exit.amountSats <= AmountUnit.maxMoney - sum else { throw WalletError.invalidAmount }
            return sum + exit.amountSats
        }
        let pending = try await wallet.drainExits(vtxoIds: ids, drainAll: false, address: request.destination,
                                                  feeRateSatPerVb: rate)
        let review = try ArkClaim(pending, ids: ids, destination: request.destination, gross: total)
        try register(review.id)
        return review
    }

    func signClaim(_ claim: ArkClaim) async throws -> TransactionReview {
        try consume(claim.id)
        let wallet = try active().wallet
        let exits = try await wallet.listClaimableExits().filter(\.isClaimable).map(\.vtxoId)
        guard Set(claim.ids).isSubset(of: Set(exits)), let psbt = claim.review.psbt else { throw WalletError.stale }
        _ = try active()
        return try await claim.finalize(wallet.signExitClaimInputs(psbtBase64: psbt))
    }

    func broadcastClaim(_ raw: Data) async throws -> String {
        try await publish(raw)
    }
}
