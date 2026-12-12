#if os(iOS)
import SwiftUI

struct ArkAutoBoardToggle: View {
    @EnvironmentObject private var model: WalletModel
    @State private var confirming = false
    private var enabled: Bool { model.current?.autoBoardArk != nil }
    private var protected: Bool { model.preferences.biometricSpend || model.preferences.spendPin != nil }

    var body: some View {
        Toggle(tr("Auto-Board"), isOn: Binding(get: { enabled }, set: { value in
            if value { confirming = true }
            else { model.updateWallet { $0.autoBoardArk = nil } }
        }))
        .tint(PaymentRail.ark.tint)
        .disabled(!enabled && (!model.hasVerifiedArk || protected))
        .accessibilityIdentifier("ark.autoBoard")
        .alert(tr("Auto-Board"), isPresented: $confirming) {
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Enable")) {
                let epoch = model.networkID
                model.authorize {
                    guard epoch == model.networkID, model.hasVerifiedArk, !protected,
                          let approval = ArkAutoBoard(model.arkState) else { model.report(WalletError.stale); return }
                    model.updateWallet { $0.autoBoardArk = approval }
                    model.syncArk()
                }
            }
        } message: {
            Text(tr("Move confirmed Ark deposits into this wallet automatically while connected. Network and provider fees apply."))
        }
        if protected { Hint("Spending protection requires manual boarding.") }
        else if enabled { Hint("Confirmed deposits are boarded into Ark automatically once the ASP minimum is met.") }
        else if !model.hasVerifiedArk { Hint("Connect Ark before enabling automatic boarding.") }
    }
}
#endif
