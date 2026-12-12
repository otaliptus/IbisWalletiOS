#if os(iOS)
import SwiftUI

extension WalletModel {
    func openLiquid(_ record: WalletRecord) throws {
        let session = try LiquidWallet(record: record)
        liquid = session
        networkTask = Task {
            do {
                let snapshot = try await session.initialSnapshot(preferred: record.liquidIndex,
                                                                 reserved: record.reservedLiquidAddresses)
                guard liquid === session, rail == .liquid else { return }
                applyLiquid(snapshot, synced: false)
            } catch { if liquid === session { report(error) } }
        }
    }

    func applyLiquid(_ snapshot: LiquidSnapshot, synced: Bool) {
        liquidSnapshot = snapshot
        balance = snapshot.balance(asset: liquidAsset)
        receiveAddress = snapshot.address
        if synced {
            updateWallet {
                $0.liquidStore = snapshot.store
                $0.reconcileFunding(snapshot.history, on: .liquid)
                $0.rememberLiquidAddress(snapshot.index)
            }
        }
        reconcileSelectedCoins()
    }

    func syncLiquid() {
        guard let liquid, let record = current, rail == .liquid, status == .online,
              !spending, !committing else { return }
        let epoch = networkID
        status = .syncing
        networkTask = Task {
            do {
                let snapshot = try await liquid.sync(index: max(record.liquidScanThrough, liquidSnapshot.index),
                                                     reserved: record.reservedLiquidAddresses)
                guard epoch == networkID else { return }
                applyLiquid(snapshot, synced: true)
                status = .online
            } catch {
                if networkID == epoch { syncFailed() }
            }
        }
    }

    func liquidAddress(_ index: UInt32, fresh: Bool = false) {
        guard let liquid, let current, rail == .liquid, !lockedWallet, !status.working else { return }
        let previous = liquidSnapshot.index
        let reserved = current.reservedLiquidAddresses
        Task {
            do {
                let next: LiquidReceiveAddress
                if fresh {
                    next = try await liquid.receivingAddress(from: index, reserved: reserved)
                } else {
                    next = try await LiquidReceiveAddress(index: index, address: liquid.address(index))
                }
                guard self.liquid === liquid, self.current?.id == current.id,
                      rail == .liquid, !lockedWallet, previous == liquidSnapshot.index,
                      !fresh || self.current?.reservedLiquidAddresses == reserved else { return }
                liquidSnapshot.address = next.address
                liquidSnapshot.index = next.index
                receiveAddress = next.address
                updateWallet { $0.rememberLiquidAddress(next.index) }
                startWalletUpdates()
            } catch { if self.liquid === liquid { report(error) } }
        }
    }

    func assetAmount(_ value: UInt64, asset: String, hidden: Bool = true) -> String {
        if hidden && preferences.hidden { return "••••••" }
        if asset == LiquidAsset.bitcoin {
            let suffix = preferences.layerUnit == .bitcoin ? "L-BTC" : "L-sats"
            return preferences.layerUnit.format(value) + " " + suffix
        }
        return AmountUnit.bitcoin.format(value) + " " + LiquidAsset.symbol(asset)
    }

    func selectAsset(_ value: String) {
        liquidAsset = value
        selectedCoins = []
        balance = liquidSnapshot.balance(asset: value)
    }
}
#endif
