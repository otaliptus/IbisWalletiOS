import Foundation

/// Electrum servers advertise Silent Payments as a single version or a
/// version list. Only an exact version 0 enables the BIP 352 scanner.
struct ElectrumFeatures: Decodable {
    let genesisHash: String
    let supportsSilentPayments: Bool

    private enum CodingKeys: String, CodingKey {
        case genesisHash = "genesis_hash"
        case versions = "silent_payments"
    }

    private struct Version: Decodable {
        let supported: Bool

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let number = try? value.decode(Int.self) { supported = number == 0 }
            else { supported = (try? value.decode(String.self))?.trimmed == "0" }
        }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        genesisHash = try values.decode(String.self, forKey: .genesisHash).lowercased()
        if let versions = try? values.decode([Version].self, forKey: .versions) {
            supportsSilentPayments = versions.contains(where: \.supported)
        } else {
            supportsSilentPayments = (try? values.decode(Version.self, forKey: .versions))?.supported == true
        }
    }
}
