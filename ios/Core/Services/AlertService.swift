#if os(iOS)
import SwiftUI
import UserNotifications

extension WalletModel {
    func enableAlerts(_ enabled: Bool) async {
        guard let session, !session.decoy else { return }
        let center = UNUserNotificationCenter.current()
        let granted = enabled ? (try? await center.requestAuthorization(options: [.alert, .sound])) == true : false
        guard self.session?.id == session.id else { return }
        profile.preferences.notifications = granted
        if enabled && !granted { message = tr("Allow notifications in iOS Settings to receive wallet alerts.") }
        if !granted {
            center.removeAllPendingNotificationRequests()
            center.removeAllDeliveredNotifications()
        }
        save()
    }

    /// Keep a baseline even when delivery is disabled to avoid announcing old deposits.
    func trackPayments() {
        guard let current, !lockedWallet, phase == .wallet else { return }
        var alerts = current.alerts ?? WalletAlerts()
        var received = 0
        if isRemoteNode {
            received += alerts.incoming(current.otherHistory, rail: .lightning).count
            if let chain = current.nodeChain { received += alerts.incoming(chain.balance.history, rail: .bitcoin).count }
        } else {
            let history: [Activity]
            switch rail {
            case .liquid: history = liquidSnapshot.history
            case .spark:
                guard !sparkState.partial else { return }
                history = sparkState.payments
            case .ark:
                guard !arkState.partial else { return }
                history = arkState.history
            default: history = balance.history
            }
            received = alerts.incoming(history, rail: rail).count
        }
        guard alerts != current.alerts else { return }
        updateWallet { $0.alerts = alerts }
        guard received > 0, preferences.notifications, session?.decoy == false,
              configuration?.cloak != true, current.lock == nil else { return }
        // Never put names, addresses, amounts or transaction identifiers on the lock screen.
        let content = UNMutableNotificationContent()
        content.title = "Ibis Wallet"
        content.body = tr("Open app to view")
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    func beginBackgroundSync() {
        guard preferences.keepConnection, phase == .wallet, !lockedWallet, status.active,
              backgroundToken == .invalid else { return }
        backgroundToken = UIApplication.shared.beginBackgroundTask(withName: "Finish wallet sync") { [weak self] in
            Task { @MainActor in self?.finishBackgroundSync() }
        }
        allowBackgroundWork = backgroundToken != .invalid
        guard allowBackgroundWork else { return }
        if status == .online, !spending, !committing { sync() }
        if status != .syncing { finishBackgroundSync() }
    }

    func finishBackgroundSync() {
        allowBackgroundWork = false
        if !foreground { stopWalletUpdates() }
        guard backgroundToken != .invalid else { return }
        let token = backgroundToken
        backgroundToken = .invalid
        UIApplication.shared.endBackgroundTask(token)
    }
}
#endif
