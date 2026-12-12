import BitcoinDevKit
import Foundation

/// Bark can submit a board before the app broadcasts it. A timeout alone
/// cannot distinguish an accepted transaction from one that never arrived.
struct ArkBroadcast {
    let raw: Data
    let txid: String

    init(raw: Data) throws {
        let review = try TransactionReview.decode(raw)
        guard review.finalized, review.raw == raw else { throw WalletError.invalidTransaction }
        self.raw = raw
        txid = review.txid
    }

    /// Check only the selected Esplora endpoint (including its local Tor
    /// adapter). No alternate service receives a wallet transaction ID.
    func lookup(on explorer: String) async throws -> Data {
        guard let base = URL(string: explorer) else { throw WalletError.network }
        var request = URLRequest(url: base.appending(path: "tx/\(txid)/raw"))
        request.timeoutInterval = 10
        return try await WalletHTTP(route: .direct).data(request)
    }

    func resolve(publish: Bool = true, delay: Duration = .seconds(4),
                 send: () async throws -> String, lookup: () async throws -> Data) async throws -> String {
        try Task.checkCancellation()
        var duplicate = false
        if publish {
            do {
                let sent = try await send()
                if sent == txid { return sent }
            } catch is CancellationError { throw CancellationError() }
            catch {
                duplicate = BitcoinBroadcastRejection(String(describing: error)) == .knownTransaction
            }
        }
        // Mirror the Android propagation window. Never send a second time.
        for attempt in 0..<3 {
            if attempt > 0 { try await Task.sleep(for: delay) }
            try Task.checkCancellation()
            do {
                let bytes = try await lookup()
                guard let transaction = try? Transaction(transactionBytes: bytes),
                      transaction.computeTxid().description == txid else {
                    throw WalletError.invalidTransaction
                }
                return txid
            } catch is CancellationError { throw CancellationError() }
            catch WalletError.invalidTransaction { throw WalletError.invalidTransaction }
            catch { continue }
        }
        if duplicate { return txid }
        throw publish ? WalletError.paymentUnknown : WalletError.stale
    }
}

extension ArkWallet {
    func publish(_ raw: Data, ifPending pending: Bool = true) async throws -> String {
        let session = try active()
        let attempt = try ArkBroadcast(raw: raw)
        let result = try await attempt.resolve(publish: pending) {
            try await session.wallet.broadcastTx(txHex: raw.hex)
        } lookup: {
            guard try active().wallet === session.wallet else { throw CancellationError() }
            return try await attempt.lookup(on: session.endpoints.explorer)
        }
        guard try active().wallet === session.wallet else { throw WalletError.paymentUnknown }
        return result
    }
}
