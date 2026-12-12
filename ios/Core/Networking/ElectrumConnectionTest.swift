import Foundation

/// A one-shot test of the edited endpoint, independent of wallet sync and
/// automatic failover. Never send script hashes, keys or transactions here.
enum ElectrumConnectionTest: Equatable {
    case connected(version: String?, height: UInt32?)
    case needsTrust
    case certificateChanged
    case failed(String?)

    static func run(_ server: ElectrumServer, forceTor: Bool) async -> Self {
        let tor = forceTor || server.useTor || server.onion
        guard tor else { return await handshake(server, route: .direct) }
        // Cancelling a test must not close the active wallet's Tor session.
        let router = OnionRouter()
        return await withTaskCancellationHandler {
            let result: Self
            do {
                try Task.checkCancellation()
                let route = try await router.route(tor: true)
                result = await handshake(server, route: route)
            } catch { result = .failed(nil) }
            await router.stop()
            return result
        } onCancel: { Task { await router.stop() } }
    }

    static func handshake(_ server: ElectrumServer, route: Route) async -> Self {
        do {
            try Task.checkCancellation()
            if server.useSsl {
                let presented = try await ElectrumProbe.certificate(for: server, route: route)
                guard let certificate = server.certificate else { return .needsTrust }
                guard certificate == presented else { return .certificateChanged }
            }
            try Task.checkCancellation()
            let rpc = try ElectrumRPC(settings: server, route: route, timeout: 10)
            do {
                let version: Version = try await rpc.request("server.version", parameters: ["Ibis", "1.4"])
                let tip: Tip? = try? await rpc.request("blockchain.headers.subscribe")
                await rpc.close()
                try Task.checkCancellation()
                return .connected(version: clean(version.name), height: tip?.height.flatMap { $0 > 0 ? $0 : nil })
            } catch {
                await rpc.close()
                throw error
            }
        } catch let rejection as ElectrumRPC.Rejection {
            return .failed(clean(rejection.message))
        } catch { return .failed(nil) }
    }

    private static func clean(_ raw: String?) -> String? {
        guard let raw else { return nil }
        return WalletLabels.sanitize(String(raw.unicodeScalars.prefix(160)))
    }

    private struct Version: Decodable {
        let name: String?
        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            name = (try? value.decode([String].self))?.first ?? (try? value.decode(String.self))
        }
    }

    private struct Tip: Decodable { let height: UInt32? }
}
