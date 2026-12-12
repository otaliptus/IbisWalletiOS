import Foundation

/// A destination can offer both on-chain and Lightning payment. Keep the
/// original URI until the user chooses the balance from which to pay.
struct PaymentRoute: Identifiable, Equatable {
    let rail: PaymentRail
    let request: PaymentRequest
    var id: PaymentRail { rail }
}

struct IncomingPayment: Identifiable {
    enum Origin { case link, scan, donation }
    let id = UUID()
    let walletID: UUID
    let original: String
    let choices: [PaymentRoute]
    let origin: Origin
}

extension PaymentRequest {
    /// Keep About's QR, clipboard and editable send request on the same
    /// destination as DONATE_BITCOIN_ADDRESS in Android's AboutScreen.
    static let donation = PaymentRequest(rail: .bitcoin, destination: "bc1qwjvn8qf27g6fesna35828u4wjpeh325rlu05a8")

    /// Resolve a BIP 21 fallback only on a network that can pay it. A required
    /// Payjoin cannot be bypassed by attaching another payment option.
    func lightningAlternative(acceptsOffers: Bool) throws -> PaymentRequest? {
        guard rail == .bitcoin, !payjoinRequired else { return nil }
        guard let input = (acceptsOffers ? offer : nil) ?? lightning?.nonempty else { return nil }
        let fixed: UInt64?
        if input.lowercased().hasPrefix("lno1") {
            guard acceptsOffers else { return nil }
            let decoded = try Bolt12Offer(input)
            guard decoded.supportsBitcoin else { throw WalletError.invalidRequest }
            fixed = decoded.currency == nil ? decoded.amount : nil
        } else {
            fixed = try Bolt11(input).amountMsat
        }
        if let amount, let fixed {
            guard amount <= AmountUnit.maxMoney, amount * 1000 == fixed else { throw WalletError.invalidAmount }
        }
        // Never round a fixed millisatoshi amount to populate a whole-sat field.
        let sats = fixed.flatMap { $0.isMultiple(of: 1000) ? $0 / 1000 : nil }
        return PaymentRequest(rail: .lightning, destination: input, amount: amount ?? sats,
                              label: label, message: message)
    }

    func routes(in wallet: WalletRecord) throws -> [PaymentRoute] {
        var choices = [PaymentRoute]()
        for candidate in wallet.rails {
            let supportsOffers = candidate == .ark || (candidate == .lightning && wallet.node?.type == .cln)
            let lightningCapable = [.ark, .spark, .lightning].contains(candidate)
            if rail == .lightning && lightningCapable {
                let input = destination.lowercased()
                if !supportsOffers && (input.hasPrefix("lno1") || input.hasPrefix("lni1")) { continue }
                if input.hasPrefix("lni1") && candidate != .lightning { continue }
                if candidate == .lightning, input.hasPrefix("lnbc"), try Bolt11(destination).amountMsat == nil {
                    throw WalletError.amountlessInvoice
                }
                choices.append(PaymentRoute(rail: candidate, request: self))
            } else if rail == candidate {
                if candidate == .bitcoin {
                    if case .address = wallet.source { continue }
                    if wallet.source == .lightning && (payjoin != nil || destination.lowercased().hasPrefix("sp1")) {
                        continue
                    }
                }
                choices.append(PaymentRoute(rail: candidate, request: self))
            } else if lightningCapable, let alternative = try lightningAlternative(acceptsOffers: supportsOffers) {
                if candidate == .lightning, alternative.destination.lowercased().hasPrefix("lnbc"),
                   try Bolt11(alternative.destination).amountMsat == nil { continue }
                choices.append(PaymentRoute(rail: candidate, request: alternative))
            } else if rail == .bitcoin, candidate == .ark || candidate == .spark,
                      payjoin == nil, !destination.lowercased().hasPrefix("sp1") {
                // Both providers can pay a regular on-chain address. Keep a
                // Payjoin or a silent request on the Bitcoin wallet.
                choices.append(PaymentRoute(rail: candidate, request: self))
            }
        }
        guard !choices.isEmpty else { throw WalletError.unavailable }
        return choices
    }
}
