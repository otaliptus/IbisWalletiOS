import Foundation
import Network

/// Bark accepts an Esplora URL but has no SOCKS parameter. Give each SDK
/// session a private, loopback-only URL with a random path. Only the selected
/// onion origin is reachable through this adapter. Tests use loopback fixtures.
final class ArkEsploraRelay: @unchecked Sendable {
    private let queue = DispatchQueue(label: "ibis.ark.esplora")
    private let listener: NWListener
    private let client: WalletHTTP
    private let upstream: URL
    private let prefix = "/" + UUID().uuidString
    // All mutable state belongs to queue.
    private var ready: CheckedContinuation<String, Error>?
    private var connections = [UUID: (NWConnection, Task<Void, Never>)]()
    private var started = false
    private var closed = false

    init(upstream: URL, route: Route) throws {
        try route.validate(upstream)
        guard let host = upstream.host?.lowercased(), host.hasSuffix(".onion") || host == "127.0.0.1",
              try ServiceHost.base(upstream.absoluteString) == upstream else { throw WalletError.invalidAddress }
        self.upstream = upstream
        client = WalletHTTP(route: route)
        let local = NWParameters.tcp
        local.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: local)
    }

    deinit {
        listener.cancel()
        for (stream, worker) in connections.values { stream.cancel(); worker.cancel() }
    }

    func start() async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    guard !closed, !started else {
                        continuation.resume(throwing: WalletError.network)
                        return
                    }
                    started = true
                    ready = continuation
                    listener.newConnectionHandler = { [weak self] stream in
                        guard let self, !self.closed, self.connections.count < 32 else { stream.cancel(); return }
                        self.accept(stream)
                    }
                    listener.stateUpdateHandler = { [weak self] state in
                        guard let self else { return }
                        switch state {
                        case .ready:
                            guard let port = self.listener.port else { self.stop(); return }
                            self.ready?.resume(returning: "http://127.0.0.1:\(port.rawValue)" + self.prefix)
                            self.ready = nil
                        case .failed, .cancelled: self.stop()
                        default: break
                        }
                    }
                    listener.start(queue: queue)
                    queue.asyncAfter(deadline: .now() + 10) { [weak self] in
                        if self?.ready != nil { self?.stop() }
                    }
                }
            }
        } onCancel: { close() }
    }

    func close() { queue.async { [self] in stop() } }

    private func stop() {
        guard !closed else { return }
        closed = true
        ready?.resume(throwing: WalletError.network)
        ready = nil
        listener.cancel()
        for (stream, worker) in connections.values { stream.cancel(); worker.cancel() }
        connections.removeAll()
    }

    private func accept(_ stream: NWConnection) {
        let id = UUID()
        stream.start(queue: queue)
        let task = Task { [client, upstream, prefix, weak self] in
            let data: Data
            do {
                let request = try await Self.read(stream, prefix: prefix, upstream: upstream)
                try Task.checkCancellation()
                let result = try await client.response(request, limit: 16 * 1024 * 1024, includeErrors: true)
                data = Self.reply(status: result.status, type: result.type, body: result.body)
            } catch {
                data = Self.reply(status: 502, type: nil, body: Data())
            }
            guard !Task.isCancelled else { return }
            stream.send(content: data, completion: .contentProcessed { [weak self] _ in
                stream.cancel()
                self?.connections.removeValue(forKey: id)
            })
        }
        connections[id] = (stream, task)
        queue.asyncAfter(deadline: .now() + 185) { [weak self] in
            guard let (channel, worker) = self?.connections.removeValue(forKey: id) else { return }
            worker.cancel()
            channel.cancel()
        }
    }

    private static func read(_ stream: NWConnection, prefix: String, upstream: URL) async throws -> URLRequest {
        var bytes = Data()
        while !Task.isCancelled {
            let next: Data = try await withCheckedThrowingContinuation { continuation in
                stream.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, error in
                    guard let data, !data.isEmpty, error == nil else {
                        continuation.resume(throwing: WalletError.network)
                        return
                    }
                    continuation.resume(returning: data)
                }
            }
            bytes += next
            if let parsed = try ArkEsploraRequest(bytes, prefix: prefix, upstream: upstream) { return parsed.request }
        }
        throw CancellationError()
    }

    private static func reply(status: Int, type: String?, body: Data) -> Data {
        let known = ["application/json", "text/plain", "application/octet-stream"]
        let mime = type.flatMap { known.contains($0) ? $0 : nil } ?? "application/octet-stream"
        let reason = (200...299).contains(status) ? "OK" : "Error"
        let headers = "HTTP/1.1 \(status) \(reason)\r\nContent-Length: \(body.count)\r\n" +
            "Content-Type: \(mime)\r\nConnection: close\r\n\r\n"
        return Data(headers.utf8) + body
    }
}
