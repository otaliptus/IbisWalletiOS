import BitcoinDevKit
import Foundation

/// Mirror Android's read-only sync policy. This retry must never wrap a broadcast.
struct ElectrumSync {
    static let standardBatch: UInt64 = 500
    let full: Bool
    let quickBatch: UInt64

    init(full: Bool, savedBatch: UInt64?) {
        self.full = full
        quickBatch = min(Self.standardBatch, max(25, savedBatch ?? Self.standardBatch))
    }

    static func scanBatch(route: Route) -> UInt64 {
        route.proxy == nil ? standardBatch : 50
    }

    var reducedBatch: UInt64 { max(25, quickBatch / 2) }

    /// The caller builds a fresh BDK request for every attempt. The Rust client
    /// consumes requests even if it cannot complete them.
    @MainActor
    func read<T>(_ request: () async throws -> T) async throws -> T {
        for attempt in 0...1 {
            try Task.checkCancellation()
            let start = ContinuousClock.now
            do {
                let result = try await request()
                try Task.checkCancellation()
                // BDK bounds individual socket reads. A quick sync can also
                // run over budget after several otherwise successful batches.
                if timedOut(after: start.duration(to: .now)) { throw URLError(.timedOut) }
                return result
            } catch {
                try Task.checkCancellation()
                if timedOut(after: start.duration(to: .now)) { throw URLError(.timedOut) }
                guard attempt == 0, let failure = error as? ElectrumError,
                      Self.isTransient(failure) else { throw error }
                try await Task.sleep(for: .seconds(full ? 2 : 1))
            }
        }
        throw WalletError.network
    }

    func timedOut(after elapsed: Duration) -> Bool {
        !full && elapsed >= .seconds(60)
    }

    static func isTransient(_ error: ElectrumError) -> Bool {
        switch error {
        case .AllAttemptsErrored: return true
        case let .IoError(message), let .SharedIoError(message), let .Message(message),
             let .CouldNotCreateConnection(message):
            let detail = message.lowercased()
            return ["timed out", "timeout(", "connection reset", "broken pipe", "eof"].contains {
                detail.contains($0)
            }
        default: return false
        }
    }
}
