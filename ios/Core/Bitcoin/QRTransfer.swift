import Compression
import Foundation
import URKit

enum QRFormat: String, CaseIterable {
    case ur = "UR"
    case barbecue = "BBQr"
    case plain = "Base64"
}

/// Air-gapped transfers are assembled entirely in memory. A new scanner gets a new accumulator.
final class QRTransfer {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8)
    private var decoder = URDecoder()
    private var header: String?
    private var parts = [Int: String]()
    private(set) var progress = 0.0

    static func frames(_ data: Data, format: QRFormat, density: Int, type: String = "crypto-psbt") throws -> [String] {
        let size = min(800, max(50, density))
        guard !data.isEmpty, data.count <= 1_000_000 else { throw WalletError.invalidFile }
        switch format {
        case .plain:
            guard data.count <= 2100 else { throw WalletError.invalidFile }
            return [data.base64EncodedString()]
        case .ur:
            let encoder = try UREncoder(UR(type: type, cbor: .bytes(data)), maxFragmentLen: size)
            guard encoder.seqLen <= 4096 else { throw WalletError.invalidFile }
            return (0..<encoder.seqLen).map { _ in encoder.nextPart().uppercased() }
        case .barbecue:
            let kind = type == "crypto-psbt" ? "P" : type == "crypto-tx" ? "T" : "U"
            return try barbecueFrames(data, kind: kind, preferredWidth: size)
        }
    }

    static func labelFrames(_ jsonLines: Data, density: Int) throws -> [String] {
        try barbecueFrames(jsonLines, kind: "J", preferredWidth: density)
    }

    /// The Android scanner accepts up to 500 frames. Use a whole number of
    /// five-byte Base32 blocks per frame so hardware readers can split them.
    private static func barbecueFrames(_ data: Data, kind: String, preferredWidth: Int) throws -> [String] {
        let maxFrames = 500
        let maxWidth = 1_600
        guard !data.isEmpty, data.count <= maxWidth * maxFrames else { throw WalletError.invalidFile }
        let minimum = (data.count + maxFrames - 1) / maxFrames
        let preferred = min(maxWidth, max(50, preferredWidth))
        let width = max((minimum + 4) / 5 * 5, preferred / 5 * 5)
        let count = (data.count + width - 1) / width
        return (0..<count).map { index in
            let block = data.dropFirst(index * width).prefix(width)
            return "B$2" + kind + base36(count) + base36(index) + base32(block)
        }
    }

    private static func base36(_ value: Int) -> String {
        let result = String(value, radix: 36, uppercase: true)
        return result.count == 1 ? "0" + result : result
    }

    private static func base32(_ data: Data) -> String {
        var result = [UInt8]()
        var bits = 0
        var buffer: UInt16 = 0
        for byte in data {
            buffer = buffer << 8 | UInt16(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                result.append(alphabet[Int((buffer >> bits) & 31)])
            }
        }
        if bits > 0 { result.append(alphabet[Int((buffer << (5 - bits)) & 31)]) }
        return String(decoding: result, as: UTF8.self)
    }

    private static func decode32(_ text: String) throws -> Data {
        var result = Data()
        var bits = 0
        var buffer: UInt16 = 0
        for c in text.utf8 {
            guard let index = alphabet.firstIndex(of: c) else { throw WalletError.invalidFile }
            buffer = buffer << 5 | UInt16(index)
            bits += 5
            if bits >= 8 {
                bits -= 8
                result.append(UInt8(truncatingIfNeeded: buffer >> bits))
            }
        }
        guard bits < 5, buffer & ((1 << bits) - 1) == 0 else { throw WalletError.invalidFile }
        return result
    }

    private static func inflate(_ compressed: Data) throws -> Data {
        let capacity = 8 * 1024 * 1024 + 1
        var output = [UInt8](repeating: 0, count: capacity)
        let count = compressed.withUnsafeBytes { bytes in
            guard let source = bytes.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_decode_buffer(&output, capacity, source, compressed.count, nil, COMPRESSION_ZLIB)
        }
        guard count > 0, count < capacity else { throw WalletError.invalidFile }
        return Data(output.prefix(count))
    }

    func accept(_ text: String, account: URAccount? = nil) throws -> Data? {
        guard !text.isEmpty, text.utf8.count <= 12 * 1024 else { throw WalletError.invalidFile }
        let text = text.trimmed
        guard !text.isEmpty else { throw WalletError.invalidFile }
        if text.lowercased().hasPrefix("ur:") {
            let path = text.split(separator: "/")
            if path.count == 3 {
                let seq = path[1].split(separator: "-")
                guard seq.count == 2, let count = Int(seq[1]), (1...4096).contains(count) else {
                    throw WalletError.invalidFile
                }
            }
            guard header == nil, decoder.receivePart(text) else { return nil }
            progress = decoder.estimatedPercentComplete
            guard let result = decoder.result else { return nil }
            let resource = try result.get()
            if ["crypto-psbt", "psbt", "bytes", "crypto-tx"].contains(resource.type),
               case let .bytes(payload) = resource.cbor { return payload }
            guard let account else { throw WalletError.invalidFile }
            return try Data(account.decode(resource).utf8)
        }
        guard text.uppercased().hasPrefix("B$") else {
            guard header == nil, decoder.expectedType == nil else { return nil }
            return Data(text.utf8)
        }
        let frame = text.uppercased()
        let prefix = String(frame.prefix(6))
        guard decoder.expectedType == nil, frame.count > 8, header == nil || prefix == header,
              let count = Int(prefix.suffix(2), radix: 36), (1...500).contains(count),
              let index = Int(frame.dropFirst(6).prefix(2), radix: 36), (0..<count).contains(index) else {
            throw WalletError.invalidFile
        }
        header = prefix
        let payload = String(frame.dropFirst(8))
        guard parts[index] == nil || parts[index] == payload else { throw WalletError.invalidFile }
        parts[index] = payload
        progress = Double(parts.count) / Double(count)
        guard parts.count == count else { return nil }
        let joined = (0..<count).compactMap { parts[$0] }.joined()
        switch prefix.dropFirst(2).first {
        case "H":
            guard let data = Data(hex: joined) else { throw WalletError.invalidFile }
            return data
        case "2": return try Self.decode32(joined)
        case "Z": return try Self.inflate(Self.decode32(joined))
        default: throw WalletError.invalidFile
        }
    }
}
