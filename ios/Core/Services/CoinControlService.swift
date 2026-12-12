#if os(iOS)
import Foundation

extension WalletModel {
    func coinControl(excludeSilent: Bool = false, forSwap: Bool = false, rate: Double? = nil) -> CoinControl {
        if rail == .liquid {
            let coins = liquidSnapshot.coins.filter { !forSwap || $0.asset == LiquidAsset.bitcoin }
            return CoinControl(liquid: coins, record: current, policy: preferences.coinPolicy)
        }
        return CoinControl(bitcoin: balance.coins, record: current, policy: preferences.coinPolicy,
                           rate: rate ?? fees?.medium, ledger: bitcoin?.silentLedger, excludeSilent: excludeSilent)
    }

    func reconcileSelectedCoins() {
        guard !selectedCoins.isEmpty else { return }
        let remaining = coinControl().reconcile(selectedCoins)
        if remaining != selectedCoins { selectedCoins = remaining }
    }
}
#endif
