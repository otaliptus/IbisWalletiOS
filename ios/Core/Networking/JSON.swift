import Foundation

typealias JSONObject = [String: Any]

enum JSON {
    static func encode(_ value: Any) throws -> Data {
        guard JSONSerialization.isValidJSONObject(value) else { throw WalletError.invalidRequest }
        return try JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes])
    }

    static func parse(_ bytes: Data) throws -> JSONObject {
        guard let object = try JSONSerialization.jsonObject(with: bytes) as? JSONObject else {
            throw WalletError.invalidRequest
        }
        return object
    }

    static func value(_ raw: Any?) -> String? {
        if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { return number.stringValue }
        return raw as? String
    }
}

extension Dictionary where Key == String, Value == Any {
    func rows(_ key: String) -> [JSONObject] { self[key] as? [JSONObject] ?? [] }
    func unsigned(_ key: String) -> UInt64? { JSON.value(self[key]).flatMap(UInt64.init) }
    func signed(_ key: String) -> Int64? { JSON.value(self[key]).flatMap(Int64.init) }

    func sats(_ key: String) -> UInt64? {
        guard let amount = unsigned(key), amount <= AmountUnit.maxMoney else { return nil }
        return amount
    }

    /// Core Lightning returns both numeric millisatoshis and strings such as "45000msat".
    func msat(_ key: String) -> UInt64? {
        guard var value = JSON.value(self[key]) else { return nil }
        if value.hasSuffix("msat") { value.removeLast(4) }
        guard let amount = UInt64(value), amount <= AmountUnit.maxMoney * 1000 else { return nil }
        return amount
    }

    func date(_ key: String) -> Date? {
        guard let seconds = unsigned(key), seconds > 0, seconds < 253_402_300_800 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    func bytes(_ key: String) -> Data? {
        guard let text = string(key).nonempty else { return nil }
        return Data(hex: text) ?? Data(base64Encoded: text)
    }
}
