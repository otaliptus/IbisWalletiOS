#if os(iOS)
import SwiftUI

struct LayerOptions: View {
    @EnvironmentObject private var model: WalletModel
    @State private var gap = ""
    @State private var confirm: PaymentRail?
    @State private var descriptor = ""
    @State private var importing = false

    var body: some View {
        Page("Layer 2 Options") {
            if let wallet = model.current {
                Panel(wallet.name) {
                    if model.lockedWallet {
                        Button(tr("Unlock wallet")) { model.unlockWallet() }.buttonStyle(ActionStyle())
                    } else if wallet.source.recovery?.format == .bip39 {
                        toggle(.liquid, wallet: wallet)
                        toggle(.spark, wallet: wallet)
                        toggle(.ark, wallet: wallet)
                    } else {
                        Hint("Enabling additional networks requires a BIP39 seed wallet.")
                    }
                }
                if model.availableRails.contains(.liquid) && !model.lockedWallet { liquid(wallet) }
                if model.availableRails.contains(.spark) && !model.lockedWallet { SparkSettings() }
                if model.availableRails.contains(.ark) && !model.lockedWallet { ArkSettings() }
            }
            availability
            SideSwapSettings()
            Panel("Liquid") {
                Button { importing = true } label: { MenuRow(title: "Import Liquid watch-only", icon: "eye") }
            }
        }
        .navigationDestination(isPresented: $importing) { ImportView(startingKind: .liquid) }
        .onAppear { gap = String(model.current?.liquidGap ?? model.current?.gap ?? 20) }
        .confirmationDialog(tr("Disable network?"), isPresented: Binding(get: { confirm != nil }, set: {
            if !$0 { confirm = nil }
        }), titleVisibility: .visible, presenting: confirm) { rail in
            Button(tr("Disable"), role: .destructive) { change(rail, enabled: false) }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { _ in Text(tr("Disabling hides this network. It does not withdraw funds or delete recovery data.")) }
    }

    private var availability: some View {
        Panel {
            DisclosureGroup(tr("Networks for all wallets")) {
                VStack(alignment: .leading, spacing: 12) {
                    Hint("Disabling hides this network. It does not withdraw funds or delete recovery data.")
                    ForEach(Preferences.providerSettings.map(\.rail), id: \.self) { rail in
                        Toggle(isOn: Binding(get: { model.preferences.allows(rail) }, set: { enabled in
                            model.authorize {
                                Task {
                                    do { try await model.setProvider(rail, available: enabled) }
                                    catch { model.report(error) }
                                }
                            }
                        })) {
                            Label(rail.rawValue, systemImage: rail.symbol).foregroundStyle(rail.tint)
                        }
                        .tint(rail.tint)
                        .accessibilityIdentifier("provider.\(rail.rawValue)")
                    }
                }
                .padding(.top, 12)
                .disabled(model.committing || model.spending)
            }
        }
    }

    @ViewBuilder private func toggle(_ rail: PaymentRail, wallet: WalletRecord) -> some View {
        Toggle(isOn: Binding(get: { wallet.enabled.contains(rail) }, set: { enabled in
            if enabled { change(rail, enabled: true) } else { confirm = rail }
        })) {
            Label(rail.rawValue, systemImage: rail.symbol).foregroundStyle(rail.tint)
        }
        .tint(rail.tint)
        .accessibilityIdentifier("layer.\(rail.rawValue)")
        .disabled(!model.preferences.allows(rail))
        if !model.preferences.allows(rail) { Hint("Provider disabled") }
    }

    private func change(_ rail: PaymentRail, enabled: Bool) {
        model.authorize {
            Task {
                do {
                    var next = model.profile
                    guard let i = next.wallets.firstIndex(where: { $0.id == next.currentID }),
                          !model.lockedWallet, !model.spending else { throw WalletError.locked }
                    if enabled {
                        if rail == .liquid { _ = try LiquidWallet(record: next.wallets[i]) }
                        next.wallets[i].enabled.insert(rail)
                    } else { next.wallets[i].enabled.remove(rail) }
                    try await model.commit(next)
                    if !enabled && model.rail == rail { try model.activate() }
                } catch { model.report(error) }
            }
        }
    }

    private func liquid(_ wallet: WalletRecord) -> some View {
        Panel("Liquid") {
            Hint("The confidential descriptor includes a blinding key. Keep it private.")
            Field("Gap limit", $gap, keyboard: .numberPad)
            Button(tr("Save")) {
                guard let amount = UInt32(gap), (1...5000).contains(amount) else { model.report(WalletError.invalidAmount); return }
                model.updateWallet { $0.liquidGap = amount }
                if model.rail == .liquid {
                    do { try model.activate(rail: .liquid) } catch { model.report(error) }
                }
            }
            Button(tr(descriptor.isEmpty ? "Show descriptor" : "Hide")) {
                if !descriptor.isEmpty { descriptor = ""; return }
                model.authorize {
                    Task {
                        do {
                            let loaded = try LiquidWallet(record: wallet)
                            descriptor = try await loaded.snapshot(index: 0).descriptor
                        } catch { model.report(error) }
                    }
                }
            }
            if !descriptor.isEmpty {
                CopyText(text: descriptor, sensitive: true)
                QRCodeView(content: descriptor)
            }
            Button(tr("Open Liquid")) { model.switchRail(.liquid) }
                .buttonStyle(ActionStyle()).accessibilityIdentifier("liquid.open")
        }
    }
}

struct NetworkTabs: View {
    @EnvironmentObject private var model: WalletModel
    let rails: [PaymentRail]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            tabs
            ScrollViewReader { reader in
                ScrollView(.horizontal) { tabs }
                    .onAppear { reader.scrollTo(model.rail, anchor: .center) }
                    .onChange(of: model.rail) { _, rail in reader.scrollTo(rail, anchor: .center) }
            }
        }
        .disabled(model.spending)
        .padding(.horizontal, 12).padding(.vertical, 6).background(Ibis.surface)
    }

    private var tabs: some View {
        HStack(spacing: 4) {
            ForEach(rails, id: \.self) { item in
                Button { model.switchRail(item) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: item.symbol)
                        Text(item.rawValue).font(Ibis.font(14, .semibold))
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 5)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(model.rail == item ? item.tint : Ibis.muted)
                    .background(model.rail == item ? item.tint.opacity(0.13) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 9))
                }
                .id(item)
                .accessibilityLabel(item.rawValue)
                .accessibilityIdentifier("network.\(item.rawValue)")
                .accessibilityAddTraits(model.rail == item ? .isSelected : [])
            }
        }
    }
}
#endif
