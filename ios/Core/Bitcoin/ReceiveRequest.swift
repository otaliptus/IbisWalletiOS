import Foundation

/// A saved address label stays on the device until the user explicitly
/// includes it in a request. Reset that choice whenever the address changes.
struct ReceiveRequest {
    var amount = ""
    var label = ""
    var embedLabel = false
    var message = ""
    var validAmount = true

    var sharedLabel: String? { embedLabel ? label.trimmed.nonempty : nil }

    mutating func clearAmount() {
        amount = ""
        validAmount = true
    }

    mutating func setAddressLabel(_ value: String?) {
        label = value ?? ""
        embedLabel = false
        message = ""
    }

    func payload(address: String, rail: PaymentRail, unit: AmountUnit, asset: String? = nil) throws -> String {
        guard !address.isEmpty, rail != .lightning, rail == .liquid || asset == nil else {
            throw WalletError.invalidRequest
        }
        guard validAmount else { throw WalletError.invalidAmount }
        let number = amount.trimmed.replacingOccurrences(of: ",", with: ".")
        let value = number.isEmpty ? nil : try unit.parse(number, maximum: LiquidAsset.maximum(asset))
        let assetID = asset == LiquidAsset.bitcoin && value == nil ? nil : asset
        let request = PaymentRequest(rail: rail, destination: address, amount: value,
                                     label: sharedLabel, message: message.trimmed.nonempty, assetID: assetID)
        let encoded = request.uri
        return encoded.contains("?") ? encoded : address
    }
}
