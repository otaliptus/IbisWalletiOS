#if os(iOS)
import SwiftUI

struct ArkConnection: View {
    @EnvironmentObject private var model: WalletModel

    var body: some View {
        Page("Ark") {
            if model.lockedWallet { Hint("Unlock your wallet to continue.") }
            else {
                ArkSettings()
                ExplorerOptions(rail: .ark)
                MarketOptionsView()
                if !model.arkState.serverKey.isEmpty {
                    Panel("Server public key") {
                        CopyText(text: model.arkState.serverKey)
                        LabeledContent(tr("Block height"), value: String(model.arkState.tip))
                        LabeledContent(tr("VTXO lifetime"), value: String(model.arkState.lifetime))
                        LabeledContent(tr("Minimum deposit"), value: model.amount(model.arkState.boardMinimum))
                        LabeledContent(tr("Confirmations"), value: String(model.arkState.boardConfirmations))
                    }
                }
            }
        }
    }
}

struct ArkSettings: View {
    @EnvironmentObject private var model: WalletModel
    @State private var server = ""
    @State private var explorer = ""
    @State private var provider = ArkEsploraProvider.second
    @State private var fallback = true
    @State private var confirmRefresh = false

    private var edited: Bool {
        server != model.preferences.arkServer || explorer != model.preferences.arkEsplora ||
            fallback != model.preferences.esploraFallback
    }

    var body: some View {
        Panel("Ark") {
            if onion {
                Hint("Esplora uses Tor. The Ark service provider still connects directly.")
            } else {
                Hint("Ark connects directly to the service provider and Esplora. They can see your network address.")
            }
            if let active = model.activeArkExplorer, active != model.preferences.arkEsplora {
                LabeledContent(tr("Esplora"), value: active)
            }
            DisclosureGroup(tr("Server settings")) {
                VStack(spacing: 12) {
                    Field("Ark server", $server)
                    LabeledPicker("Esplora", selection: Binding(get: { provider }, set: select)) {
                        ForEach(ArkEsploraProvider.allCases, id: \.self) { item in
                            Text(tr(item.rawValue)).tag(item)
                        }
                    }
                    if provider == .custom { Field("Esplora URL", $explorer, keyboard: .URL) }
                    if !onion {
                        Toggle(tr("Switch servers automatically"), isOn: $fallback)
                        if fallback {
                            Hint("If Esplora is unavailable, try mempool.second.tech, mempool.space or rbitcoin.space.")
                        }
                    }
                    HStack {
                        Button(tr("Reset to defaults")) {
                            server = Preferences().arkServer
                            select(.second)
                        }
                        Spacer()
                        Button(tr("Save")) { save() }.disabled(!edited)
                    }
                    Hint("Changes apply to all Ark wallets. An existing wallet checks the provider’s public key.")
                }.padding(.top, 12)
            }
            Toggle(tr("Automatic refresh"), isOn: Binding(get: { model.current?.autoRefreshArk == true }, set: {
                if $0 { confirmRefresh = true }
                else { model.updateWallet { $0.autoRefreshArk = false } }
            })).tint(PaymentRail.ark.tint)
            if model.current?.autoRefreshArk == true {
                Hint("While connected, delegate refreshes up to 5,000 sats each and 25,000 sats per UTC day across wallets.")
                if model.preferences.biometricSpend || model.preferences.spendPin != nil {
                    Hint("Your spending protection requires manual refresh approval.", color: Ibis.amber)
                }
            }
            ArkAutoBoardToggle()
            if model.rail != .ark {
                Button(tr("Open Ark")) { model.switchRail(.ark) }.buttonStyle(ActionStyle())
                    .accessibilityIdentifier("ark.open")
            } else if model.status.working || model.status.active {
                Button(tr("Disconnect")) { model.disconnect() }.buttonStyle(ActionStyle(filled: false))
                if model.status.working { HStack { ProgressView(); Hint(model.status.rawValue) } }
            } else {
                Button(tr("Connect")) { model.connectArk() }.buttonStyle(ActionStyle()).disabled(edited)
            }
        }
        .onAppear {
            server = model.preferences.arkServer
            explorer = model.preferences.arkEsplora
            provider = .match(explorer)
            fallback = model.preferences.esploraFallback
        }
        .disabled(model.spending)
        .alert(tr("Allow automatic refresh?"), isPresented: $confirmRefresh) {
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Enable")) {
                model.authorize(spend: true) {
                    model.updateWallet { $0.autoRefreshArk = true }
                    if model.rail == .ark { model.syncArk() }
                }
            }
        } message: {
            Text(tr("This allows Ark to spend up to 5,000 sats per refresh and 25,000 sats per UTC day while connected. Manual approval is still required with a spend PIN or biometrics."))
        }
    }

    private var onion: Bool {
        URL(string: explorer.trimmed)?.host?.lowercased().hasSuffix(".onion") == true
    }

    private func select(_ preset: ArkEsploraProvider) {
        provider = preset
        explorer = preset.base ?? (ArkEsploraProvider.match(model.preferences.arkEsplora) == .custom
                                   ? model.preferences.arkEsplora : model.preferences.customArkEsplora ?? "")
        fallback = preset != .custom && !onion
    }

    private func save() {
        do {
            var updated = model.preferences
            updated.arkServer = server
            updated.arkEsplora = explorer
            let plan = try ArkEsploraPlan(updated)
            let allowsFallback = fallback && !plan.onion
            model.authorize {
                if model.rail == .ark { model.disconnect() }
                server = plan.server
                explorer = plan.preferred.absoluteString
                fallback = allowsFallback
                model.profile.preferences.arkServer = server
                model.profile.preferences.arkEsplora = explorer
                if provider == .custom { model.profile.preferences.customArkEsplora = explorer }
                model.profile.preferences.esploraFallback = allowsFallback
                model.profile.preferences.lastArkEsplora = nil
                model.save()
            }
        } catch { model.report(error) }
    }
}

struct ArkDashboard: View {
    @EnvironmentObject private var model: WalletModel
    private var state: ArkSnapshot { model.arkState }

    var body: some View {
        if model.arkBackupFailed { ArkBackupLink() }
        if model.arkBoardDeferred { Hint("Automatic boarding was deferred. Check the deposit before retrying.", color: Ibis.amber) }
        if state.partial { Hint("Some data could not be refreshed. Pull down to retry.", color: Ibis.amber) }
        if model.arkNeedsAttention || !state.autoRefreshCoins.isEmpty {
            NavigationLink { ArkCoinsView() } label: {
                Label(tr("Review expiring VTXOs"), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Ibis.amber)
            }
        }
        if let recovery = state.recovery, !recovery.complete {
            Hint("Recovery is incomplete. Check the recovery report before spending.", color: Ibis.amber)
        }
        Panel {
            NavigationLink { ArkCoinsView() } label: {
                MenuRow(title: "VTXOs", icon: "square.stack.3d.up", detail: String(state.coins.count))
            }.accessibilityIdentifier("ark.coins")
            if let height = state.nextRefresh {
                LabeledContent(tr("Next refresh"), value: tr("Block") + " \(height)").font(Ibis.font(14))
            }
            NavigationLink { ArkBoardView() } label: {
                MenuRow(title: "Bitcoin transfers", icon: "arrow.left.arrow.right", detail: state.onchain.map { model.amount($0) })
            }.accessibilityIdentifier("ark.board")
            NavigationLink { ArkRecoveryView() } label: {
                MenuRow(title: "Recovery and backups", icon: "arrow.triangle.2.circlepath")
            }.accessibilityIdentifier("ark.recovery")
            NavigationLink { ArkExitView() } label: {
                MenuRow(title: "Unilateral exit", icon: "arrow.up.forward.square",
                        detail: state.exiting == 0 ? nil : model.amount(state.exiting))
            }.accessibilityIdentifier("ark.exit")
        }
    }
}

struct ArkAddressList: View {
    @EnvironmentObject private var model: WalletModel
    var body: some View {
        Page("Addresses") {
            if !model.hasVerifiedArk { Hint("Connect to verify the receive address.") }
            else if model.arkState.addresses.isEmpty { Hint("No addresses yet.") }
            ForEach(model.hasVerifiedArk ? model.arkState.addresses : [], id: \.self) { address in
                Panel {
                    CopyText(text: address)
                    LabelEditor(reference: address, transaction: false)
                }
            }
        }
    }
}
#endif
