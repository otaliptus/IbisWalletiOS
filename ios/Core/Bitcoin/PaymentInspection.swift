import Bark
import BitcoinDevKit
import Foundation
#if os(iOS)
import LiquidWalletKit
#endif

/// Decodes public payment details locally, without opening a wallet or looking
/// up an LNURL callback. A provider still validates the destination when paying.
struct PaymentInspection {
    let request: PaymentRequest
    let type: String
    var invoice: Bolt11?
    var offer: Bolt12Offer?
    var endpoint: URL?
    var identity: Data?

    init(_ text: String) throws {
        let payment = try PaymentRequest.parse(text)
        request = payment
        let destination = payment.destination
        let lower = destination.lowercased()
        switch payment.rail {
        case .bitcoin:
            if lower.hasPrefix("sp1") { type = "Silent payment" }
            else {
                let script = try BitcoinDevKit.Address(address: destination, network: .bitcoin).scriptPubkey().toBytes()
                switch ScriptKind(script) {
                case .p2pkh: type = "Legacy (P2PKH)"
                case .p2sh: type = "P2SH"
                case .p2wpkh: type = "SegWit (P2WPKH)"
                case .p2wsh: type = "SegWit (P2WSH)"
                case .p2tr: type = "Taproot (P2TR)"
                case .unknown: type = "Bitcoin address"
                }
            }
        case .liquid:
            #if os(iOS)
            let address = try LiquidWalletKit.Address(s: destination)
            guard address.network().isMainnet() else { throw WalletError.invalidAddress }
            type = address.toUnconfidential().description == address.description ? "Unconfidential address" : "Confidential address"
            #else
            throw WalletError.unavailable
            #endif
        case .ark:
            guard lower.hasPrefix("ark1"), try Bark.validateArkAddress(address: destination) else {
                throw WalletError.invalidAddress
            }
            type = "Ark address"
        case .spark:
            guard lower.utf8.count <= 1024 else { throw WalletError.invalidAddress }
            let decoded = try Bech32.decode(destination, checksum: .modified)
            let payload = try Bech32.bytes(decoded.words)
            guard ["spark", "sparkinvoice"].contains(decoded.prefix),
                  payload.starts(with: [10, 33]), payload.count >= 35 else { throw WalletError.invalidAddress }
            let key = Data(payload[2..<35])
            _ = try Curve().point(key)
            identity = key
            type = payload.count == 35 && decoded.prefix == "spark" ? "Spark address" : "Spark invoice"
        case .lightning:
            if lower.hasPrefix("lnbc") {
                type = "BOLT11"
                invoice = try Bolt11(destination)
            } else if lower.hasPrefix("lno1") {
                type = "BOLT12"
                offer = try Bolt12Offer(destination)
            } else {
                let uri = try LNURL(destination).endpoint
                guard let host = uri.host, !host.isEmpty, uri.user == nil, uri.password == nil, uri.fragment == nil,
                      uri.scheme == "https" || (uri.scheme == "http" && host.hasSuffix(".onion")) else {
                    throw WalletError.invalidRequest
                }
                type = destination.contains("@") ? "Lightning address" : "LNURL"
                endpoint = uri
            }
        }
        if let asset = payment.assetID {
            guard payment.rail == .liquid, asset.utf8.count == 64, Data(hex: asset)?.count == 32 else {
                throw WalletError.invalidRequest
            }
        }
    }
}
