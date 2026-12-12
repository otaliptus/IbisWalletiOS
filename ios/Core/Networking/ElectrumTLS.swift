import Foundation
import Network
import Security

/// Each certificate belongs to a specific endpoint. Approval is local to
/// this profile and is never imported from a portable backup or QR code.
struct ElectrumCertificate: Codable, Equatable, Sendable {
    let host: String
    let port: Int
    let digest: Data

    init(server: ElectrumServer, der: Data) {
        host = server.host
        port = server.port
        digest = Cryptography.sha256(der)
    }

    var fingerprint: String {
        digest.map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    func belongs(to server: ElectrumServer) -> Bool {
        server.useSsl && server.host == host && server.port == port && digest.count == 32
    }
}

enum ElectrumTLS {
    private static let verifier = DispatchQueue(label: "ibis.electrum.verify")

    /// The same trust decision applies to BDK, LWK, fee lookups, subscriptions
    /// and Silent Payment requests. A probe stops at the handshake.
    static func parameters(for server: ElectrumServer, route: Route,
                           inspect: (@Sendable (ElectrumCertificate) -> Void)? = nil) throws -> NWParameters {
        _ = try server.endpoint()
        guard route.proxy != nil || (!server.useTor && !server.onion) else { throw WalletError.network }
        let parameters: NWParameters
        if server.useSsl {
            let expected = server.certificate
            guard inspect != nil || expected?.belongs(to: server) == true else { throw WalletError.reviewCertificate }
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
                let value = sec_trust_copy_ref(trust).takeRetainedValue()
                guard let chain = SecTrustCopyCertificateChain(value) as? [SecCertificate],
                      let leaf = chain.first else { complete(false); return }
                let actual = ElectrumCertificate(server: server, der: SecCertificateCopyData(leaf) as Data)
                if let inspect {
                    inspect(actual)
                    complete(false)
                } else {
                    complete(expected == actual)
                }
            }, verifier)
            parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        } else {
            guard inspect == nil, server.certificate == nil else { throw WalletError.network }
            parameters = .tcp
        }
        let privacy = NWParameters.PrivacyContext(description: "Ibis Electrum")
        privacy.disableLogging()
        if let proxy = try route.proxyConfiguration() { privacy.proxyConfigurations = [proxy] }
        parameters.setPrivacyContext(privacy)
        return parameters
    }
}

/// Performs a TLS handshake without sending any wallet or Electrum requests.
/// Completion, cancellation and timeout are serialized with the connection.
final class ElectrumProbe: @unchecked Sendable {
    private let queue = DispatchQueue(label: "ibis.electrum.probe")
    private var connection: NWConnection?
    private var reply: CheckedContinuation<ElectrumCertificate, Error>?
    private var stopped = false

    static func certificate(for server: ElectrumServer, route: Route) async throws -> ElectrumCertificate {
        let probe = ElectrumProbe()
        return try await probe.read(server, route: route)
    }

    private func read(_ server: ElectrumServer, route: Route) async throws -> ElectrumCertificate {
        let parameters = try ElectrumTLS.parameters(for: server, route: route) { [weak self] certificate in
            self?.finish(.success(certificate))
        }
        guard let port = UInt16(exactly: server.port).flatMap(NWEndpoint.Port.init(rawValue:)) else {
            throw WalletError.network
        }
        let socket = NWConnection(host: NWEndpoint.Host(server.host), port: port, using: parameters)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    guard !stopped else { continuation.resume(throwing: CancellationError()); return }
                    connection = socket
                    reply = continuation
                    socket.stateUpdateHandler = { [weak self] state in
                        switch state {
                        case .failed, .cancelled: self?.finish(.failure(WalletError.network))
                        default: break
                        }
                    }
                    socket.start(queue: queue)
                    queue.asyncAfter(deadline: .now() + (route.proxy == nil ? 15 : 60)) { [weak self] in
                        self?.finish(.failure(WalletError.network))
                    }
                }
            }
        } onCancel: { self.finish(.failure(CancellationError())) }
    }

    private func finish(_ result: Result<ElectrumCertificate, Error>) {
        queue.async { [self] in
            guard !stopped else { return }
            stopped = true
            connection?.cancel()
            connection = nil
            reply?.resume(with: result)
            reply = nil
        }
    }
}
