import Foundation

/// Local authorization for deposits in Bark's on-chain wallet only. Ordinary
/// Bitcoin wallet outputs always require manual selection and review.
struct ArkAutoBoard: Codable, Equatable {
    let server: String
    let serverKey: String
    var lastAttempt: Date?

    init?(_ state: ArkSnapshot) {
        guard !state.server.isEmpty, !state.serverKey.isEmpty else { return nil }
        server = state.server
        serverKey = state.serverKey
    }

    func permits(_ wallet: WalletRecord, preferences: Preferences, now: Date = Date()) -> Bool {
        guard let state = wallet.arkSnapshot, wallet.autoBoardArk == self,
              wallet.arkBoardTransaction == nil, wallet.arkSignedClaim == nil,
              wallet.arkExitRegistrationPending != true, wallet.enabled.contains(.ark),
              preferences.allows(.ark), preferences.spendPin == nil, !preferences.biometricSpend,
              state.server == server, state.serverKey == serverKey, preferences.arkServer == server,
              !state.partial, state.recovery?.complete != false, state.boards.isEmpty,
              state.exitSafety?.requiresDatabase == false, !state.requiresExitDatabase,
              state.confirmed > 0, state.confirmed == state.onchain,
              state.confirmed >= state.boardMinimum, state.confirmed <= AmountUnit.maxMoney else { return false }
        // A manual pull-to-refresh immediately after submission must not
        // initiate a second board while the backend catches up.
        return lastAttempt.map { now.timeIntervalSince($0) >= 60 } ?? true
    }
}
