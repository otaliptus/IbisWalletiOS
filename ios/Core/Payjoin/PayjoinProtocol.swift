import Foundation
import IbisPayjoin

/// A Rust handle owns the response buffer and (for network requests) its
/// single-use decryption context. Keep it local to a single request/response.
private final class PayjoinHandle {
    private let pointer: OpaquePointer

    init(_ input: Data, replyTo: PayjoinHandle? = nil) throws {
        let handle = input.withUnsafeBytes { bytes -> OpaquePointer? in
            let address = bytes.bindMemory(to: UInt8.self).baseAddress
            if let replyTo { return ibis_pj_respond(replyTo.pointer, address, bytes.count) }
            return ibis_pj_run(address, bytes.count)
        }
        guard let handle else { throw WalletError.invalidRequest }
        pointer = handle
    }

    deinit { ibis_pj_free(pointer) }

    func decode<T: Decodable>() throws -> T {
        let copy: Data = try withExtendedLifetime(self) {
            var count = 0
            guard let bytes = ibis_pj_bytes(pointer, &count), (1...32 * 1024 * 1024).contains(count) else {
                throw WalletError.invalidRequest
            }
            return Data(bytes: bytes, count: count)
        }
        return try JSONDecoder().decode(T.self, from: copy)
    }
}

enum PayjoinPhase: String, Codable {
    case postingOriginal, awaitingProposal, reviewSender
    case awaitingOriginal, checkingOriginal, reviewReceiver, postingProposal, postingError, monitoring
    case completed, fallback, cancelled, expired, failed, conflicted

    var polling: Bool {
        [.postingOriginal, .awaitingProposal, .awaitingOriginal, .postingProposal, .postingError].contains(self)
    }
    var terminal: Bool { [.completed, .fallback, .cancelled, .expired, .failed, .conflicted].contains(self) }
}

struct PayjoinUpdate: Decodable {
    let events: String
    let phase: PayjoinPhase
    var uri: String?
    var fallback: Data?
    var psbt: String?
    var reserved: String?
    var amount: UInt64?
    var receiver: Data?
}

struct PayjoinInvitation: Decodable {
    let address: String
    let amount: UInt64?
    let receiver: Data
    let endpoint: String

    /// The PDK has already parsed and validated the complete endpoint. EX
    /// contains four little-endian bytes encoded as checksum-free Bech32.
    func expiry() throws -> Date {
        let tokens = endpoint.split(separator: "#", maxSplits: 1)
        guard tokens.count == 2,
              let value = tokens[1].split(whereSeparator: { $0 == "+" || $0 == "-" })
                .first(where: { $0.uppercased().hasPrefix("EX1") }) else { throw WalletError.invalidRequest }
        let data = try Bech32.uncheckedPayload(String(value), prefix: "ex")
        guard data.count == 4 else { throw WalletError.invalidRequest }
        let seconds = data.reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }
}

struct PayjoinPacket: Decodable {
    let url: URL
    let body: Data
    let contentType: String
}

final class PayjoinExchange {
    let packet: PayjoinPacket
    private let context: PayjoinHandle

    init(sender: Bool, events: String, relay: String) throws {
        let request: JSONObject = ["action": "request", "sender": sender, "events": events, "relay": relay]
        let handle = try PayjoinHandle(JSON.encode(request))
        packet = try handle.decode()
        context = handle
        guard packet.contentType == "message/ohttp-req", packet.body.count == 8192 else {
            throw WalletError.invalidRequest
        }
    }

    func finish(_ bytes: Data) throws -> PayjoinUpdate {
        guard bytes.count == 8192 else { throw WalletError.network }
        return try PayjoinHandle(bytes, replyTo: context).decode()
    }
}

enum PayjoinProtocol {
    static func offer(address: String, amount: UInt64?, directory: String, keys: Data) throws -> PayjoinUpdate {
        var message: JSONObject = ["action": "offer", "address": address, "directory": directory,
                                    "keys": keys.base64EncodedString()]
        message["amount"] = amount
        return try PayjoinHandle(JSON.encode(message)).decode()
    }

    static func inspect(_ request: PaymentRequest) throws -> PayjoinInvitation {
        guard request.payjoin != nil, request.rail == .bitcoin else { throw WalletError.invalidRequest }
        let result: PayjoinInvitation = try PayjoinHandle(JSON.encode(["action": "inspect", "uri": request.protocolURI])).decode()
        guard result.amount == request.amount, result.address == request.destination, result.receiver.count == 33 else {
            throw WalletError.invalidRequest
        }
        guard try result.expiry() > Date() else { throw WalletError.expired }
        return result
    }

    static func start(_ request: PaymentRequest, signed: TransactionReview, rate: Double) throws -> PayjoinUpdate {
        guard let psbt = signed.psbt, signed.finalized, let raw = signed.raw,
              rate.isFinite, (0.1...100_000).contains(rate) else { throw WalletError.invalidTransaction }
        let invitation = try inspect(request)
        let message: JSONObject = ["action": "send", "uri": request.protocolURI, "psbt": psbt,
                                    "rate": UInt64((rate * 250).rounded())]
        let result: PayjoinUpdate = try PayjoinHandle(JSON.encode(message)).decode()
        guard result.receiver == invitation.receiver, result.fallback == raw else { throw WalletError.invalidTransaction }
        return result
    }

    static func contribute(events: String, selection: JSONObject) throws -> PayjoinUpdate {
        let message: JSONObject = ["action": "contribute", "events": events, "selection": selection]
        return try PayjoinHandle(JSON.encode(message)).decode()
    }

    static func finalize(events: String, psbt: String) throws -> PayjoinUpdate {
        try PayjoinHandle(JSON.encode(["action": "finalize", "events": events, "psbt": psbt])).decode()
    }

    enum Resolution: String, Decodable { case payjoin, fallback, other, unrelated }

    static func classify(events: String, transaction: Data) throws -> Resolution {
        struct Result: Decodable { let resolution: Resolution }
        let command = ["action": "classify", "events": events, "transaction": transaction.base64EncodedString()]
        let result: Result = try PayjoinHandle(JSON.encode(command)).decode()
        return result.resolution
    }
}
