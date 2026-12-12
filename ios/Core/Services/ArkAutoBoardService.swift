#if os(iOS)
import Foundation

extension WalletModel {
    func automaticallyBoard(_ wallet: ArkWallet) async {
        arkBoardDeferred = false
        guard wallet === ark, foreground, phase == .wallet, hasVerifiedArk, !spending, !committing,
              let record = current, var approval = record.autoBoardArk,
              approval.permits(record, preferences: preferences) else { return }
        do {
            let quote = try await wallet.prepareBoard(record: record, amount: nil, rate: 1, selected: [],
                                                      policy: preferences.coinPolicy, fromDeposit: true)
            guard wallet === ark, foreground, !spending, !committing, hasVerifiedArk,
                  let latest = current, record.id == latest.id, approval.permits(latest, preferences: preferences),
                  quote.amount == arkState.confirmed, quote.funding == nil, quote.transaction == nil else { return }

            spending = true
            defer { spending = false }
            approval.lastAttempt = Date()
            try await commitArk(wallet) { $0.autoBoardArk = approval }
            guard wallet === ark, current?.autoBoardArk == approval, foreground, hasVerifiedArk,
                  preferences.spendPin == nil, !preferences.biometricSpend else { return }
            _ = try await boardBitcoin(quote, wallet: wallet)
            let refreshed = try await wallet.refresh(previous: arkState, sync: false)
            if wallet === ark { saveArk(refreshed, synced: true) }
        } catch {
            if wallet === ark { arkBoardDeferred = true }
        }
    }
}
#endif
