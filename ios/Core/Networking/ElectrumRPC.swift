import Foundation
import Network

/// Line-delimited Electrum methods outside BDK's Swift interface. Each channel has one
/// outstanding request. Notifications are skipped without confusing them with responses.
actor ElectrumRPC {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "ibis.electrum")
    private let timeout: TimeInterval
    private var buffered = Data()
    private var sequence = 0
    private var pendingNotifications = [Data]()
    private var pendingBytes = 0
    private var active = false

    init(settings: ElectrumServer, route: Route, timeout: TimeInterval? = nil) throws {
        _ = try settings.endpoint()
        guard let port = NWEndpoint.Port(rawValue: UInt16(settings.port)),
              route.proxy != nil || (!settings.useTor && !settings.onion) else { throw WalletError.network }
        let parameters = try ElectrumTLS.parameters(for: settings, route: route)
        connection = NWConnection(host: NWEndpoint.Host(settings.host), port: port, using: parameters)
        self.timeout = timeout ?? (route.proxy == nil ? 30 : 90)
        // A rejected handshake can enter the waiting state with no pending
        // network change. Stop that request instead of waiting for its deadline.
        connection.stateUpdateHandler = { [weak connection] state in
            switch state {
            case .waiting(.tls), .failed: connection?.cancel()
            default: break
            }
        }
        connection.start(queue: queue)
    }

    deinit { connection.cancel() }
    func close() { connection.cancel() }

    func request<T: Decodable>(_ method: String, parameters: [Any] = [], as: T.Type = T.self) async throws -> T {
        guard !active else { throw WalletError.network }
        active = true
        sequence += 1
        let id = sequence
        var body = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": id, "method": method, "params": parameters,
        ] as [String: Any])
        body.append(10)
        let deadline = DispatchWorkItem { [connection] in connection.cancel() }
        queue.asyncAfter(deadline: .now() + timeout, execute: deadline)
        defer { active = false; deadline.cancel() }
        let payload = body
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await send(payload)
            while true {
                try Task.checkCancellation()
                let bytes = try await line()
                let header = try JSONDecoder().decode(ResponseID.self, from: bytes)
                guard let responseID = header.id else {
                    // A previous script can change while another subscription is being acknowledged.
                    if method.hasSuffix(".subscribe") {
                        guard pendingNotifications.count < 128, pendingBytes + bytes.count <= 16 * 1024 * 1024 else {
                            throw WalletError.network
                        }
                        pendingNotifications.append(bytes)
                        pendingBytes += bytes.count
                    }
                    continue
                }
                guard responseID == id else { throw WalletError.network }
                if let error = header.error { throw error }
                return try JSONDecoder().decode(Response<T>.self, from: bytes).result
            }
        } onCancel: { [connection] in connection.cancel() }
    }

    /// Dedicated subscription sockets deliver notifications after their request
    /// acknowledgment. Ordinary requests use a separate channel.
    func nextNotification(waitingForHistory: Bool, stallTimeout: TimeInterval? = nil) async throws -> Data {
        guard !active else { throw WalletError.network }
        if !pendingNotifications.isEmpty {
            let frame = pendingNotifications.removeFirst()
            pendingBytes -= frame.count
            return frame
        }
        active = true
        let deadline = DispatchWorkItem { [connection] in connection.cancel() }
        if waitingForHistory { queue.asyncAfter(deadline: .now() + (stallTimeout ?? timeout), execute: deadline) }
        defer { active = false; deadline.cancel() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await line()
        } onCancel: { [connection] in connection.cancel() }
    }

    // Never log or display server-provided error text. It can echo request parameters.
    struct Rejection: Decodable, Error {
        let code: Int?
        let message: String?

        private enum Keys: String, CodingKey { case code, message }

        init(from decoder: Decoder) throws {
            if let text = try? decoder.singleValueContainer().decode(String.self) {
                code = nil
                message = text
            } else {
                let fields = try decoder.container(keyedBy: Keys.self)
                code = try? fields.decode(Int.self, forKey: .code)
                message = try? fields.decode(String.self, forKey: .message)
            }
        }
    }

    private struct ResponseID: Decodable {
        let id: Int?
        let error: Rejection?
    }
    private struct Response<T: Decodable>: Decodable { let result: T }

    private func send(_ payload: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: payload, completion: .contentProcessed { error in
                if error != nil { continuation.resume(throwing: WalletError.network) }
                else { continuation.resume() }
            })
        }
    }

    private func line() async throws -> Data {
        while true {
            if let end = buffered.firstIndex(of: 10) {
                let frame = Data(buffered[..<end])
                buffered.removeSubrange(...end)
                return frame
            }
            guard buffered.count < 16 * 1024 * 1024 else { throw WalletError.invalidFile }
            let chunk: Data = try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, error in
                    guard let data, !data.isEmpty, error == nil else {
                        continuation.resume(throwing: WalletError.network)
                        return
                    }
                    continuation.resume(returning: data)
                }
            }
            buffered.append(chunk)
        }
    }
}
