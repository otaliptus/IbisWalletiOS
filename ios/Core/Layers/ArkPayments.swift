import Bark
import Foundation

struct ArkTransfer: Identifiable {
    enum Method: String {
        case ark = "Ark", bitcoin = "Bitcoin", lightning = "Lightning", offer = "BOLT 12"
        case address = "Lightning address", lnurl = "LNURL", offboard = "Offboard"
    }
    let id = UUID()
    let method: Method
    let destination: String
    let amount: UInt64
    let fee: UInt64
    let debit: UInt64
    let fixed: Bool
    let memo: String
    let expires: Date?
    let selected: [String]
}

struct ArkPaymentResult: Identifiable {
    let id: String
    let status: String
    var pending = false
}

extension ArkWallet {
    static func maximum(budget: UInt64, estimate: (UInt64) async throws -> FeeEstimate) async throws -> (UInt64, FeeEstimate) {
        guard budget > 0, budget <= AmountUnit.maxMoney else { throw WalletError.insufficientFunds }
        var best: (UInt64, FeeEstimate)?
        var low: UInt64 = 1
        var high = budget
        while low <= high {
            try Task.checkCancellation()
            let amount = low + (high - low) / 2
            if let result = try? await estimate(amount), result.grossAmountSats <= budget {
                best = (amount, result)
                low = amount + 1
            } else { high = amount - 1 }
        }
        try Task.checkCancellation()
        guard let best else { throw WalletError.insufficientFunds }
        return best
    }

    private func estimate(_ method: ArkTransfer.Method, destination: String, amount: UInt64) async throws -> FeeEstimate {
        let wallet = try active().wallet
        switch method {
        case .ark: return try await wallet.estimateArkoorPaymentFee(amountSats: amount)
        case .bitcoin: return try await wallet.estimateSendOnchainFee(address: destination, amountSats: amount)
        case .lightning, .offer, .lnurl, .address: return try await wallet.estimateLightningSendFee(amountSats: amount)
        case .offboard: throw WalletError.invalidRequest
        }
    }

    func prepare(_ recipient: Recipient, maximum: Bool, comment: String) async throws -> ArkTransfer {
        let wallet = try active().wallet
        let parsed = try PaymentRequest.parse(recipient.address)
        let request = try parsed.lightningAlternative(acceptsOffers: true) ?? parsed
        guard request.payjoin == nil, comment.utf8.count <= 639 else { throw WalletError.invalidRequest }
        let text = request.destination
        let kind: ArkTransfer.Method
        var fixed = request.amount
        // A BIP 21 amount can accompany an amountless invoice. Bark still
        // requires the amount when it is absent from the invoice itself.
        var invoiceHasAmount = false
        var memo = comment
        var expiry: Date?
        switch request.rail {
        case .ark:
            guard try await wallet.validateArkoorAddress(address: text) else { throw WalletError.invalidAddress }
            kind = .ark
        case .bitcoin:
            guard !text.lowercased().hasPrefix("sp1") else { throw WalletError.unavailable }
            kind = .bitcoin
        case .lightning:
            if text.lowercased().hasPrefix("lnbc") {
                kind = .lightning
                let decoded = try Bolt11(text)
                if let amount = decoded.amountMsat {
                    guard amount.isMultiple(of: 1000), fixed == nil || fixed == amount / 1000 else {
                        throw WalletError.invalidAmount
                    }
                    fixed = amount / 1000
                    invoiceHasAmount = true
                }
                expiry = decoded.expires
                memo = decoded.memo ?? ""
            } else if text.lowercased().hasPrefix("lno1") {
                kind = .offer
                let offer = try await wallet.parsePaymentRequest(payment: text)
                guard offer.options.contains(where: {
                    if case .offer = $0.method { return $0.errors.isEmpty }
                    return false
                }) else { throw WalletError.invalidRequest }
                if let amount = offer.amountSats {
                    guard fixed == nil || fixed == amount else { throw WalletError.invalidAmount }
                    fixed = amount
                    invoiceHasAmount = true
                }
                memo = offer.message ?? offer.label ?? ""
            } else {
                _ = try LNURL(text)
                kind = text.contains("@") ? .address : .lnurl
            }
        default: throw WalletError.invalidRequest
        }
        if let expiry, expiry <= Date() { throw WalletError.expired }
        if let fixed, maximum || (recipient.amount != nil && recipient.amount != fixed) { throw WalletError.invalidAmount }
        let budget = try await wallet.balanceSummary().spendableSats
        let sats: UInt64
        let fee: FeeEstimate
        if maximum {
            (sats, fee) = try await Self.maximum(budget: budget) { value in
                try await self.estimate(kind, destination: text, amount: value)
            }
        } else {
            guard let amount = fixed ?? recipient.amount, amount > 0, amount <= AmountUnit.maxMoney else {
                throw WalletError.invalidAmount
            }
            sats = amount
            fee = try await estimate(kind, destination: text, amount: amount)
        }
        guard fee.grossAmountSats <= budget, fee.feeSats <= fee.grossAmountSats,
              fee.grossAmountSats >= sats else { throw WalletError.insufficientFunds }
        let transfer = ArkTransfer(method: kind, destination: text, amount: sats, fee: fee.feeSats,
                                   debit: fee.grossAmountSats, fixed: invoiceHasAmount, memo: memo,
                                   expires: expiry, selected: [])
        try register(transfer.id)
        return transfer
    }

    func offboard(destination: String, ids: [String]) async throws -> ArkTransfer {
        let wallet = try active().wallet
        let request = try PaymentRequest.parse(destination)
        guard request.rail == .bitcoin, request.amount == nil, request.payjoin == nil,
              !request.destination.lowercased().hasPrefix("sp1"), Set(ids).count == ids.count else {
            throw WalletError.invalidAddress
        }
        let address = request.destination
        let fee: FeeEstimate
        if ids.isEmpty { fee = try await wallet.estimateOffboardAllFee(address: address) }
        else { fee = try await wallet.estimateOffboardFee(address: address, vtxoIds: ids) }
        guard fee.grossAmountSats <= AmountUnit.maxMoney, fee.netAmountSats > 0,
              fee.feeSats <= fee.grossAmountSats, !fee.vtxosSpent.isEmpty else { throw WalletError.invalidAmount }
        let transfer = ArkTransfer(method: .offboard, destination: address, amount: fee.netAmountSats, fee: fee.feeSats,
                                   debit: fee.grossAmountSats, fixed: false, memo: "", expires: nil, selected: fee.vtxosSpent)
        try register(transfer.id)
        return transfer
    }

    func submit(_ plan: ArkTransfer) async throws -> ArkPaymentResult {
        let wallet = try active().wallet
        try consume(plan.id)
        if let expiry = plan.expires, expiry <= Date() { throw WalletError.expired }
        let updated: FeeEstimate
        if plan.method == .offboard {
            updated = try await wallet.estimateOffboardFee(address: plan.destination, vtxoIds: plan.selected)
            guard Set(updated.vtxosSpent) == Set(plan.selected), updated.netAmountSats >= plan.amount else {
                throw WalletError.stale
            }
        } else {
            updated = try await estimate(plan.method, destination: plan.destination, amount: plan.amount)
        }
        guard updated.feeSats <= plan.fee, updated.grossAmountSats <= plan.debit else { throw WalletError.stale }
        _ = try active()
        do {
            let ln: LightningSendStatus
            switch plan.method {
            case .ark:
                let movement = try await wallet.sendArkoorPayment(arkAddress: plan.destination, amountSats: plan.amount)
                return ArkPaymentResult(id: String(movement), status: "Payment sent")
            case .bitcoin, .offboard:
                let result: OffboardResult
                if plan.method == .offboard {
                    result = try await wallet.offboardVtxos(vtxoIds: plan.selected, bitcoinAddress: plan.destination)
                } else { result = try await wallet.sendOnchain(address: plan.destination, amountSats: plan.amount) }
                return ArkPaymentResult(id: result.txid, status: "Submitted", pending: true)
            case .lightning:
                ln = try await wallet.payLightningInvoice(invoice: plan.destination, amountSats: plan.fixed ? nil : plan.amount,
                                                          wait: true, retryForSecs: nil)
            case .offer:
                ln = try await wallet.payLightningOffer(offer: plan.destination, amountSats: plan.fixed ? nil : plan.amount,
                                                        wait: true, retryForSecs: nil)
            case .lnurl:
                ln = try await wallet.payLnurl(lnurl: plan.destination, amountSats: plan.amount,
                                               comment: plan.memo.nonempty, wait: true, retryForSecs: nil)
            case .address:
                ln = try await wallet.payLightningAddress(lightningAddress: plan.destination, amountSats: plan.amount,
                                                          comment: plan.memo.nonempty, wait: true, retryForSecs: nil)
            }
            switch ln {
            case let .paid(hash, preimage):
                guard let proof = Data(hex: preimage), proof.count == 32, Cryptography.sha256(proof).hex == hash else {
                    throw WalletError.paymentUnknown
                }
                if plan.method == .lightning, try !Bolt11(plan.destination).verify(preimage: proof) {
                    throw WalletError.paymentUnknown
                }
                return ArkPaymentResult(id: hash, status: "Payment sent")
            case .inProgress(let send):
                return ArkPaymentResult(id: send.paymentHash, status: "Pending", pending: true)
            case .unknown: throw WalletError.paymentUnknown
            }
        } catch Bark.Error.Inner(let message) {
            throw ArkBatchInterruption.failure(message)
        } catch { throw WalletError.paymentUnknown }
    }
}
