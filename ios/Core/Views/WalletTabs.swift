#if os(iOS)
import SwiftUI

struct WalletTabs: View {
    @EnvironmentObject private var model: WalletModel
    var body: some View {
        Group {
            switch model.tab {
            case .balance: BalanceView()
            case .send:
                if model.rail == .ark { ArkSendView(form: $model.layerDraft) }
                else if model.rail == .spark { SparkSendView(form: $model.layerDraft) }
                else if model.isRemoteNode { NodeSendView(form: $model.layerDraft) }
                else if model.rail == .liquid { LiquidSendView(form: $model.liquidDraft) }
                else if model.rail != .bitcoin { Hint("Connect this network to continue.") }
                else if case .address = model.current?.source {
                    VStack(spacing: 18) {
                        Image(systemName: "eye").font(.largeTitle).foregroundStyle(Ibis.amber)
                        Text(tr("Watch-only")).font(Ibis.font(22, .bold))
                        Hint("This address has no public key or wallet descriptor. Prepare the transaction with the original wallet.")
                        Button(tr("Broadcast Transaction")) { model.navigate(.broadcast) }.buttonStyle(ActionStyle())
                    }.padding(24)
                } else { SendView(form: $model.bitcoinDraft) }
            case .receive:
                if model.rail == .ark { ArkReceiveView() }
                else if model.rail == .spark { SparkReceiveView() }
                else if model.isRemoteNode { NodeReceiveView() }
                else { ReceiveView() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .simultaneousGesture(DragGesture(minimumDistance: 38).onEnded { value in
            guard !model.spending, !model.drawer, model.path.isEmpty, model.challenge == nil,
                  abs(value.translation.width) > max(65, abs(value.translation.height) * 2) else { return }
            let step = value.translation.width < 0 ? 1 : -1
            switch model.preferences.swipeMode {
            case .disabled: return
            case .tabs:
                guard let current = WalletTab.allCases.firstIndex(of: model.tab) else { return }
                let index = current + step
                if WalletTab.allCases.indices.contains(index) { model.tab = WalletTab.allCases[index] }
                else if index < 0 { model.drawer = true }
            case .wallets:
                let wallets = model.profile.wallets
                guard let current = wallets.firstIndex(where: { $0.id == model.current?.id }),
                      wallets.indices.contains(current + step) else { return }
                let next = wallets[current + step]
                model.withAccess(to: next) { model.choose(next.id) }
            case .layers:
                let layers = model.availableRails
                guard let current = layers.firstIndex(of: model.rail),
                      layers.indices.contains(current + step) else { return }
                model.switchRail(layers[current + step])
            }
        })
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 0) {
                ForEach(WalletTab.allCases, id: \.self) { tab in
                    Button { model.tab = tab } label: {
                        VStack(spacing: 5) {
                            Image(systemName: tab.icon).font(.system(size: 21, weight: .medium))
                            Text(tr(tab.rawValue)).font(Ibis.font(13, .semibold))
                                .lineLimit(2).minimumScaleFactor(0.75).multilineTextAlignment(.center)
                        }.frame(maxWidth: .infinity, minHeight: 62)
                            .foregroundStyle(model.tab == tab ? Ibis.amber : Ibis.muted)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(tr(tab.rawValue))
                    .accessibilityAddTraits(model.tab == tab ? .isSelected : [])
                    .accessibilityIdentifier("tab.\(tab.rawValue.lowercased())")
                }
            }.background(Ibis.surface).disabled(model.spending)
        }
    }
}
#endif
