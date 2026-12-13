#if os(iOS)
import SwiftUI

enum UpdateStatus: Equatable {
    case idle, checking, current, available(AppRelease), failed
}

extension WalletModel {
    var automaticUpdates: Bool {
        phase == .wallet && profile.welcomed && preferences.checkUpdates && session?.decoy == false
    }

    var newRelease: AppRelease? {
        guard case let .available(release) = updateStatus, release.tag != preferences.seenVersion else { return nil }
        return release
    }

    func checkVersion(automatic: Bool) async {
        guard let session, !session.decoy, phase == .wallet, updateStatus != .checking else { return }
        if automatic {
            guard automaticUpdates else { return }
            if let last = lastVersionCheck, Date().timeIntervalSince(last) < 86400 { return }
        }
        updateStatus = .checking
        let scoped = OnionRouter()
        do {
            let tor = serviceUsesTor
            let route = try await scoped.route(tor: tor)
            try Task.checkCancellation()
            let release = try await AppRelease.fetch(route: route)
            await scoped.stop()
            try Task.checkCancellation()
            guard self.session?.id == session.id else { return }
            lastVersionCheck = Date()
            updateStatus = release.map(UpdateStatus.available) ?? .current
        } catch {
            await scoped.stop()
            if self.session?.id == session.id {
                updateStatus = Task.isCancelled ? .idle : .failed
            }
        }
    }

    func acknowledgeRelease(_ tag: String) {
        profile.preferences.seenVersion = tag
        save()
    }
}
#endif
