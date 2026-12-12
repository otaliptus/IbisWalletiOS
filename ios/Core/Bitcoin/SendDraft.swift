import Foundation

/// A form belongs to one open wallet. It can survive tab changes, but never a
/// lock or a wallet switch. Only an explicitly prepared PSBT/PSET is persisted.
struct BitcoinSendDraft {
    struct Entry: Identifiable {
        let id = UUID()
        var address = ""
        var amount = ""
        var max = false
        var payjoin: PaymentRequest?
        var usePayjoin = true
        var validAmount = true

        var readyForReview: Bool { !address.trimmed.isEmpty && (max || validAmount) }

        mutating func apply(_ payment: PaymentRequest, unit: AmountUnit) {
            address = payment.destination
            payjoin = payment.payjoin == nil ? nil : payment
            usePayjoin = true
            validAmount = true
            if let value = payment.amount {
                amount = unit.format(value)
                max = false
            }
        }
    }

    var entries = [Entry()]
    var label = ""
    var rate = ""
    var allowUnconfirmed = false
    private(set) var unit: AmountUnit

    init(unit: AmountUnit, payment: PaymentRequest? = nil) {
        self.unit = unit
        if let payment {
            entries[0].apply(payment, unit: unit)
            label = payment.label ?? payment.message ?? ""
        }
    }

    mutating func use(_ next: AmountUnit) {
        guard next != unit else { return }
        for index in entries.indices {
            entries[index].amount = unit.convertEntry(entries[index].amount, to: next)
        }
        unit = next
    }
}

/// Only text and user choices cross a tab change. Payment quotes and approvals
/// remain in their originating view and must be obtained again after leaving it.
struct LayerSendDraft {
    var entries = [BitcoinSendDraft.Entry()]
    var label = ""
    var comment = ""
    var speed = SparkSpeed.medium
    var feePercent = "5"
    private(set) var unit: AmountUnit
    private(set) var tokenID: String?

    init(unit: AmountUnit = .sats, tokenID: String? = nil, payment: PaymentRequest? = nil) {
        self.unit = unit
        self.tokenID = tokenID
        if let payment {
            entries[0].apply(payment, unit: unit)
            label = payment.label ?? payment.message ?? ""
        }
    }

    mutating func use(_ next: AmountUnit, tokenID nextToken: String? = nil) {
        guard tokenID != nextToken || unit != next else { return }
        for index in entries.indices {
            if tokenID != nextToken {
                // A drain intent and a numeric amount both belong to the old asset.
                entries[index].amount = ""
                entries[index].max = false
                entries[index].validAmount = true
            } else if nextToken == nil {
                entries[index].amount = unit.convertEntry(entries[index].amount, to: next)
            }
        }
        tokenID = nextToken
        unit = next
    }
}

struct LiquidSendDraft {
    struct Entry: Identifiable {
        let id = UUID()
        var address = ""
        var amount = ""
        var asset: String
        var max = false
    }

    var entries = [Entry]()
    var label = ""
    var rate = "0.1"
    private(set) var unit: AmountUnit = .sats

    mutating func use(_ next: AmountUnit) {
        guard next != unit else { return }
        for index in entries.indices where entries[index].asset == LiquidAsset.bitcoin {
            entries[index].amount = unit.convertEntry(entries[index].amount, to: next)
        }
        unit = next
    }
}

extension AmountUnit {
    /// Never reinterpret a partially typed BTC value as satoshis or vice versa.
    /// On a unit change, discard an invalid amount while retaining the recipient.
    fileprivate func convertEntry(_ value: String, to next: AmountUnit) -> String {
        guard let sats = try? parse(value, allowZero: true) else { return "" }
        return next.format(sats)
    }
}
