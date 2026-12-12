#if os(iOS)
import Foundation
import Network

/// This observer lives only for the lifetime of a connected Spark wallet.
/// A queued callback can never reconnect a disconnected or switched wallet.
@MainActor
final class SparkNetworkWatch {
    private let monitor = NWPathMonitor()
    private var scheduled: Task<Void, Never>?
    private weak var model: WalletModel?
    private let epoch: UUID
    private var policy: SparkReconnectPolicy

    init(model: WalletModel, lastAttempt: ContinuousClock.Instant? = nil) {
        self.model = model
        epoch = model.networkID
        policy = SparkReconnectPolicy(lastAttempt: lastAttempt)
    }

    var heartbeat: Duration { policy.heartbeat }

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            let active = path.availableInterfaces.filter { path.usesInterfaceType($0.type) }
            let route: SparkRoute = path.status == .satisfied
                ? .connected(interfaces: Set(active.map(\.index)), expensive: path.isExpensive, constrained: path.isConstrained)
                : .unavailable
            Task { @MainActor [weak self] in self?.update(route) }
        }
        monitor.start(queue: .main)
    }

    func cancel() {
        model = nil
        scheduled?.cancel()
        scheduled = nil
        monitor.cancel()
    }

    func update(_ route: SparkRoute) {
        guard model != nil else { return }
        let previous = policy.deadline
        policy.update(route, at: .now)
        guard previous != policy.deadline else { return }
        scheduled?.cancel()
        guard let deadline = policy.deadline else { return }
        scheduled = Task { [weak self] in
            do {
                try await Task.sleep(until: deadline, clock: .continuous)
                // Never tear down a wallet while it is committing or spending.
                while self?.busy == true { try await Task.sleep(for: .milliseconds(500)) }
                if !Task.isCancelled { _ = self?.reconnect(forced: false) }
            } catch { return }
        }
    }

    private var busy: Bool {
        guard let model, model.foreground, model.networkID == epoch else { return false }
        return model.spending || model.committing || model.busy || model.status.working
    }

    @discardableResult
    func refreshed(success: Bool, explicit: Bool) -> Bool {
        policy.refreshed(success: success, explicit: explicit) && reconnect(forced: true)
    }

    private func reconnect(forced: Bool) -> Bool {
        guard let model, model.sparkWatch === self, model.networkID == epoch, model.foreground,
              model.phase == .wallet, !model.lockedWallet, model.rail == .spark,
              model.spark != nil, model.status == .online, !busy,
              policy.begin(forced: forced, at: .now) else { return false }
        model.connectSpark(recoveringAt: policy.lastAttempt)
        return model.networkID != epoch
    }
}
#endif
