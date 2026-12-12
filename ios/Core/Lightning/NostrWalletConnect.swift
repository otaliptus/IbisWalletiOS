import Foundation

/// Only NIP-44 v2 events are accepted. Each request gets a fresh nonce and subscription.
struct NostrEvent: Codable {
    let id: String
    let pubkey: String
    let createdAt: Int64
    let kind: Int
    let tags: [[String]]
    let content: String
    let sig: String

    enum CodingKeys: String, CodingKey {
        case id, pubkey, kind, tags, content, sig
        case createdAt = "created_at"
    }

    static func sign(kind: Int, tags: [[String]], content: String, secret: Data) throws -> NostrEvent {
        let curve = try Curve()
        let key = try curve.publicKey(secret).dropFirst().hex
        let now = Int64(Date().timeIntervalSince1970)
        let digest = try identifier(key: key, time: now, kind: kind, tags: tags, content: content)
        let signature = try curve.signSchnorr(digest, secret: secret)
        return NostrEvent(id: digest.hex, pubkey: key, createdAt: now, kind: kind,
                          tags: tags, content: content, sig: signature.hex)
    }

    private static func identifier(key: String, time: Int64, kind: Int, tags: [[String]], content: String) throws -> Data {
        let fields: [Any] = [0, key, time, kind, tags, content]
        return try Cryptography.sha256(JSON.encode(fields))
    }

    func isValidResponse(to request: NostrEvent, from server: Data) -> Bool {
        guard kind == 23195, pubkey == server.hex, request.kind == 23194,
              tag("e") == request.id, tag("p") == request.pubkey,
              let signature = Data(hex: sig), let curve = try? Curve(),
              let digest = try? Self.identifier(key: pubkey, time: createdAt, kind: kind, tags: tags, content: content),
              digest.hex == id else { return false }
        return curve.verifySchnorr(signature, digest: digest, xOnly: server)
    }

    private func tag(_ key: String) -> String? {
        let values = tags.filter { $0.first == key }
        guard values.count == 1, values[0].count > 1 else { return nil }
        return values[0][1]
    }
}

struct NostrWalletConnect {
    let connection: NWCConnection
    let route: Route
    private let open: WalletSocket.Factory

    init(connection: NWCConnection, route: Route, open: @escaping WalletSocket.Factory = WalletSocket.init) throws {
        for relay in connection.relays { try route.validate(relay, websocket: true) }
        self.connection = connection
        self.route = route
        self.open = open
    }

    func call(_ method: String, params: JSONObject) async throws -> JSONObject {
        let encryption = try NIP44(secret: connection.secret, peer: connection.peer)
        let content = try encryption.encrypt(JSON.encode(["method": method, "params": params]))
        let tags = [["p", connection.peer.hex], ["encryption", "nip44_v2"]]
        let event = try NostrEvent.sign(kind: 23194, tags: tags, content: content, secret: connection.secret)
        for relay in connection.relays {
            try Task.checkCancellation()
            do {
                let response = try await exchange(event, relay: relay)
                let result = try JSON.parse(encryption.decrypt(response.content))
                guard result.string("result_type", method) == method else { throw WalletError.invalidRequest }
                if result["error"] != nil && !(result["error"] is NSNull) { throw WalletError.nodeRejected }
                guard let object = result["result"] as? JSONObject else { throw WalletError.invalidRequest }
                return object
            } catch WalletError.nodeRejected { throw WalletError.nodeRejected }
            catch {
                // A disconnected relay may already have delivered a side effect.
                if ["pay_invoice", "make_invoice"].contains(method) { throw WalletError.paymentUnknown }
            }
        }
        throw WalletError.network
    }

    private func exchange(_ event: NostrEvent, relay: URL) async throws -> NostrEvent {
        let socket = try open(relay, route)
        return try await socket.run(limit: 4_300_000, timeout: .seconds(route.proxy == nil ? 60 : 100)) {
            let subscription = UUID().uuidString
            let filter: JSONObject = ["kinds": [23195], "authors": [connection.peer.hex],
                                      "#e": [event.id], "#p": [event.pubkey]]
            let request = try JSON.encode(["REQ", subscription, filter] as [Any])
            let signed = try JSON.parse(JSONEncoder().encode(event))
            let publish = try JSON.encode(["EVENT", signed] as [Any])
            try await socket.send(String(decoding: request, as: UTF8.self))
            try await socket.send(String(decoding: publish, as: UTF8.self))
            while true {
                let bytes = try await socket.receive()
                guard let array = try? JSONSerialization.jsonObject(with: bytes) as? [Any],
                      array.count == 3, array[0] as? String == "EVENT", array[1] as? String == subscription,
                      let answer = try? JSONDecoder().decode(NostrEvent.self, from: JSON.encode(array[2])),
                      answer.isValidResponse(to: event, from: connection.peer) else { continue }
                return answer
            }
        }
    }
}
