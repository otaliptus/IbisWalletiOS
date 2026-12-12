import Foundation

struct LNDMethodUnavailable: Error {}

struct LightningPayment: Identifiable {
    let id = UUID()
    let invoice: String
    let amountMsat: UInt64
    let openAmount: Bool
    let hash: Data
    let memo: String
    let payee: String
    let expires: Date
    let origin: String?
    var feeBasisPoints: UInt64 = 500

    /// Fee limits follow the backend's units. Keep the approved amount in
    /// millisatoshis and round only the budget, never the invoice.
    func maxFeeMsat(for backend: NodeConfiguration.Kind) -> UInt64 {
        let rate = min(feeBasisPoints, 10_000)
        let amount = min(amountMsat, AmountUnit.maxMoney * 1000)
        let sats = (amount + 999) / 1000
        // At even one basis point, larger inputs already hit the cap.
        let scaled = min(sats, 1_000_000_000) * rate
        switch backend {
        case .lnd: return min((scaled + 9_999) / 10_000, 100_000) * 1000
        case .cln: return min((scaled + 9) / 10, 100_000_000)
        case .nwc:
            let fee = amount / 10_000 * rate + (amount % 10_000 * rate) / 10_000
            return rate == 0 ? 0 : max(fee, 1)
        }
    }

    static func format(_ msat: UInt64) -> String {
        var fraction = String(format: "%03llu", msat % 1000)
        while fraction.last == "0" { fraction.removeLast() }
        return "\(msat / 1000)" + (fraction.isEmpty ? "" : "." + fraction) + " sats"
    }
}

struct LightningReceipt {
    let hash: String
    let preimage: Data
    let feeMsat: UInt64?
}

extension NodeClient {
    func createInvoice(amount: UInt64?, memo: String) async throws -> Bolt11 {
        guard amount.map({ $0 > 0 && $0 <= AmountUnit.maxMoney }) ?? true, memo.utf8.count <= 639 else {
            throw WalletError.invalidAmount
        }
        let response: JSONObject
        let text: String
        switch kind {
        case .lnd:
            var body: JSONObject = ["expiry": "3600", "memo": memo]
            if let amount { body["value"] = String(amount) }
            response = try await call("/v1/invoices", body)
            text = response.string("payment_request")
        case .cln:
            var body: JSONObject = ["expiry": 3600, "label": "ibis-\(UUID().uuidString)", "description": memo,
                                    "amount_msat": "any"]
            if let amount { body["amount_msat"] = amount * 1000 }
            response = try await call("invoice", body)
            text = response.string("bolt11")
        case .nwc:
            var body: JSONObject = ["expiry": 3600, "description": memo]
            if let amount { body["amount"] = amount * 1000 }
            response = try await call("make_invoice", body)
            text = response.string("invoice")
        }
        let invoice = try Bolt11(text)
        let hash = response.bytes("payment_hash") ?? response.bytes("r_hash")
        guard invoice.amountMsat == amount.map({ $0 * 1000 }), invoice.expires > Date(),
              hash == nil || hash == invoice.hash else { throw WalletError.invalidRequest }
        return invoice
    }

    /// Match Android's node send screen. Other backends such as Ark and
    /// Spark can use open-amount BOLT 11 invoices independently.
    func review(_ destination: String, sats: UInt64?, comment: String = "") async throws -> LightningPayment {
        try await prepare(destination, sats: sats, comment: comment, requireFixedInvoice: true)
    }

    func prepare(_ destination: String, sats: UInt64?, comment: String = "",
                 requireFixedInvoice: Bool = false) async throws -> LightningPayment {
        guard sats.map({ $0 > 0 && $0 <= AmountUnit.maxMoney }) ?? true else { throw WalletError.invalidAmount }
        let parsed = try PaymentRequest.parse(destination)
        let request = try parsed.lightningAlternative(acceptsOffers: kind == .cln) ?? parsed
        guard request.rail == .lightning else { throw WalletError.invalidRequest }
        if let sats, let fixed = request.amount, fixed != sats { throw WalletError.invalidAmount }
        let input = request.destination
        let requested = (sats ?? request.amount).map { $0 * 1000 }
        if input.lowercased().hasPrefix("lno1") || input.lowercased().hasPrefix("lni1") {
            guard kind == .cln else { throw WalletError.offerNeedsCLN }
            return try await bolt12(input, amount: requested)
        }
        let invoice: Bolt11
        var origin: String?
        var description: String?
        if input.contains("@") || input.lowercased().hasPrefix("lnurl1") {
            guard let requested else { throw WalletError.invalidAmount }
            let details = try await LNURL(input).lookup(route: route)
            invoice = try await LNURL.invoice(details, amountMsat: requested, comment: comment, route: route)
            origin = input.contains("@") ? input : details.domain
            description = details.description
        } else { invoice = try Bolt11(input) }
        if requireFixedInvoice, invoice.amountMsat == nil { throw WalletError.amountlessInvoice }
        let amount = try invoice.amountToPay(requested)
        return LightningPayment(invoice: invoice.encoded, amountMsat: amount, openAmount: invoice.amountMsat == nil,
                                hash: invoice.hash, memo: description ?? invoice.memo ?? "", payee: invoice.payee.hex,
                                expires: invoice.expires, origin: origin)
    }

    private func bolt12(_ input: String, amount: UInt64?) async throws -> LightningPayment {
        guard kind == .cln else { throw WalletError.unavailable }
        let decoded = try await call("decode", ["string": input])
        guard decoded.flag("valid") else { throw WalletError.invalidRequest }
        var result = decoded
        var invoice = input
        let offer = input.lowercased().hasPrefix("lno1")
        var requested = amount
        if offer {
            let fixed = decoded.msat("offer_amount_msat")
            guard let value = fixed ?? amount, value > 0, amount == nil || amount == value else {
                throw WalletError.invalidAmount
            }
            requested = value
            var body: JSONObject = ["offer": input, "timeout": 90]
            if fixed == nil { body["amount_msat"] = value }
            let fetched = try await call("fetchinvoice", body)
            invoice = fetched.string("invoice")
            guard invoice.lowercased().hasPrefix("lni1") else { throw WalletError.invalidRequest }
            result = try await call("decode", ["string": invoice])
            if let expected = decoded.string("offer_id").nonempty, expected != result.string("offer_id") {
                throw WalletError.invalidRequest
            }
        }
        guard result.flag("valid"), let hash = result.bytes("invoice_payment_hash"), hash.count == 32,
              let value = result.msat("invoice_amount_msat"), value > 0, requested == nil || requested == value,
              let created = result.date("invoice_created_at") else { throw WalletError.invalidRequest }
        let expiry = created.addingTimeInterval(TimeInterval(result.unsigned("invoice_relative_expiry") ?? 7200))
        guard expiry > Date() else { throw WalletError.expired }
        return LightningPayment(invoice: invoice, amountMsat: value, openAmount: false, hash: hash,
                                memo: result.string("offer_description"), payee: result.string("invoice_node_id"),
                                expires: expiry, origin: offer ? input : nil)
    }

    func pay(_ payment: LightningPayment) async throws -> LightningReceipt {
        guard payment.expires > Date() else { throw WalletError.expired }
        guard payment.amountMsat > 0, payment.amountMsat <= AmountUnit.maxMoney * 1000,
              payment.feeBasisPoints <= 10_000, payment.hash.count == 32 else { throw WalletError.invalidAmount }
        let feeLimit = payment.maxFeeMsat(for: kind)
        let response: JSONObject
        do {
            switch kind {
            case .lnd:
                response = try await payLND(payment, feeLimit: feeLimit)
            case .cln:
                let bolt12 = payment.invoice.lowercased().hasPrefix("lni1")
                var body: JSONObject = [bolt12 ? "invstring" : "bolt11": payment.invoice,
                                        "maxfee": feeLimit, "retry_for": 60]
                if payment.openAmount { body["amount_msat"] = payment.amountMsat }
                response = try await call(bolt12 ? "xpay" : "pay", body)
            case .nwc:
                var body: JSONObject = ["invoice": payment.invoice, "max_fee": feeLimit]
                if payment.openAmount { body["amount"] = payment.amountMsat }
                response = try await call("pay_invoice", body)
            }
        } catch WalletError.nodeRejected { throw WalletError.nodeRejected }
        catch { throw WalletError.paymentUnknown }
        let state = response.string("status").uppercased()
        let reason = response.string("failure_reason").uppercased()
        let failed = response["failure"] != nil && !(response["failure"] is NSNull)
        if !response.string("payment_error").isEmpty || state == "FAILED" || failed ||
            !["", "NONE", "FAILURE_REASON_NONE", "FAILURE_REASON_NONE_"].contains(reason) {
            throw WalletError.nodeRejected
        }
        guard !["IN_FLIGHT", "INFLIGHT", "PENDING", "INITIATED"].contains(state) else {
            throw WalletError.paymentUnknown
        }
        guard let preimage = response.bytes("payment_preimage") ?? response.bytes("preimage"), preimage.count == 32,
              preimage.contains(where: { $0 != 0 }), Cryptography.sha256(preimage) == payment.hash,
              response["payment_hash"] == nil || response.bytes("payment_hash") == payment.hash else {
            throw WalletError.paymentUnknown
        }
        let route = response.object("payment_route")
        var fee = route.msat("total_fees_msat") ?? response.msat("fees_paid") ?? response.msat("fee_msat")
        if fee == nil {
            let sats = route.sats("total_fees") ?? response.sats("fee_sat") ?? response.sats("fee")
            fee = sats.map { $0 * 1000 }
        }
        if let sent = response.msat("amount_sent_msat"), sent >= payment.amountMsat { fee = sent - payment.amountMsat }
        return LightningReceipt(hash: payment.hash.hex, preimage: preimage, feeMsat: fee)
    }

    private func payLND(_ payment: LightningPayment, feeLimit: UInt64) async throws -> JSONObject {
        var body: JSONObject = ["payment_request": payment.invoice]
        if payment.openAmount { body["amt_msat"] = String(payment.amountMsat) }
        var classic = body
        classic["fee_limit"] = ["fixed_msat": String(feeLimit)]
        do {
            return try await call("/v1/channels/transactions", classic)
        } catch is LNDMethodUnavailable {
            body["timeout_seconds"] = 60
            body["fee_limit_sat"] = String(feeLimit / 1000)
            body["no_inflight_updates"] = true
            body["allow_self_payment"] = true
            return try await call("/v2/router/send", body)
        }
    }
}
