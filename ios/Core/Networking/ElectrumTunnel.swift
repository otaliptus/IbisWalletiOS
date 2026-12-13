import Foundation
import Network

/// BDK and LWK consume a URL. Keep the local listener on loopback and
/// restrict each connection to one reviewed remote endpoint.
final class ElectrumTunnel: @unchecked Sendable {
    private let queue = DispatchQueue(label: "ibis.electrum.tunnel")
    private let listener: NWListener
    private let remote: NWEndpoint
    private let parameters: NWParameters
    private var ready: CheckedContinuation<UInt16, Error>?
    private var streams: [UUID: (NWConnection, NWConnection)] = [:]
    private var started = false
    private var closed = false

    init(server: ElectrumServer, route: Route) throws {
        _ = try server.endpoint()
        guard let port = NWEndpoint.Port(rawValue: UInt16(server.port)) else { throw WalletError.network }
        remote = .hostPort(host: NWEndpoint.Host(server.host), port: port)
        parameters = try ElectrumTLS.parameters(for: server, route: route)
        let local = NWParameters.tcp
        local.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: local)
    }

    deinit {
        listener.cancel()
        for (incoming, outgoing) in streams.values { incoming.cancel(); outgoing.cancel() }
    }

    func start() async throws -> UInt16 {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    guard !closed, !started, !Task.isCancelled else {
                        continuation.resume(throwing: Task.isCancelled ? CancellationError() : WalletError.network)
                        return
                    }
                    started = true
                    ready = continuation
                    listener.newConnectionHandler = { [weak self] local in
                        guard let self, !self.closed, self.streams.count < 4 else { local.cancel(); return }
                        self.accept(local)
                    }
                    listener.stateUpdateHandler = { [weak self] state in
                        guard let self else { return }
                        switch state {
                        case .ready:
                            guard !self.closed, let port = self.listener.port else { self.stop(); return }
                            self.ready?.resume(returning: port.rawValue)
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
        } onCancel: {
            self.close()
        }
    }

    func close() { queue.async { [self] in stop() } }

    private func stop() {
        closed = true
        ready?.resume(throwing: WalletError.network)
        ready = nil
        listener.cancel()
        for (local, upstream) in streams.values { local.cancel(); upstream.cancel() }
        streams.removeAll()
    }

    private func accept(_ local: NWConnection) {
        let upstream = NWConnection(to: remote, using: parameters)
        let id = UUID()
        streams[id] = (local, upstream)
        for connection in [local, upstream] {
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .waiting, .failed, .cancelled: self?.remove(id)
                default: break
                }
            }
            connection.start(queue: queue)
        }
        pipe(id, from: local, to: upstream)
        pipe(id, from: upstream, to: local)
    }

    private func remove(_ id: UUID) {
        guard let (local, upstream) = streams.removeValue(forKey: id) else { return }
        local.cancel()
        upstream.cancel()
    }

    private func pipe(_ id: UUID, from input: NWConnection, to output: NWConnection) {
        input.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self, let data, !data.isEmpty, error == nil else { self?.remove(id); return }
            output.send(content: data, completion: .contentProcessed { [weak self] failure in
                if done || failure != nil { self?.remove(id) }
                else { self?.pipe(id, from: input, to: output) }
            })
        }
    }
}
