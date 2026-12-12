#if os(iOS)
import SwiftUI

struct WalletHome: View {
    @EnvironmentObject private var model: WalletModel

    var body: some View {
        NavigationStack(path: $model.path) {
            ZStack(alignment: .leading) {
                Ibis.background.ignoresSafeArea()
                VStack(spacing: 0) {
                    header
                    if let release = model.newRelease {
                        Button { model.navigate(.about) } label: {
                            Label(tr("Update available") + " · " + release.tag, systemImage: "arrow.down.circle")
                                .font(Ibis.font(14, .medium)).padding(.vertical, 8)
                        }
                    }
                    if model.current == nil { empty }
                    else if model.lockedWallet {
                        Spacer()
                        Button { model.unlockWallet() } label: { Label(tr("Unlock wallet"), systemImage: "lock") }
                            .buttonStyle(ActionStyle()).padding()
                        Spacer()
                    } else if model.availableRails.isEmpty {
                        Spacer()
                        Hint(model.rail.rawValue + " · " + tr("Disabled"))
                        Button(tr("Layer 2 Options")) { model.navigate(.layers) }
                            .buttonStyle(ActionStyle()).padding()
                        Spacer()
                    } else {
                        if model.availableRails.count > 1 { NetworkTabs(rails: model.availableRails) }
                        WalletTabs()
                    }
                }
                .allowsHitTesting(!model.drawer)
                .accessibilityHidden(model.drawer)
                if model.drawer {
                    Color.black.opacity(0.55).ignoresSafeArea().onTapGesture { model.drawer = false }
                    DrawerView().transition(.move(edge: .leading))
                }
            }
            .animation(.easeOut(duration: 0.18), value: model.drawer)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Destination.self) { destination in
                switch destination {
                case .generate: GenerateView()
                case .node: NodeSettings()
                case .servers:
                    if model.current != nil && model.availableRails.isEmpty { LayerOptions() }
                    else if model.rail == .ark { ArkConnection() }
                    else if model.rail == .spark { SparkConnection() }
                    else if model.isRemoteNode { NodeConnectionView() }
                    else { ServerSettings() }
                case .payjoin: PayjoinView()
                case .silentPayments: SilentPaymentsView()
                case .addresses:
                    if model.isRemoteNode { NodeOutputs(addressBook: true) }
                    else if model.rail == .liquid { LiquidAddresses() } else { AddressesView() }
                case .coins:
                    if model.isRemoteNode { NodeOutputs(addressBook: false) }
                    else { CoinsView() }
                case .signer: TransactionInput(mode: .sign)
                case .broadcast: TransactionInput(mode: .broadcast)
                case .decoder: TransactionInput(mode: .decode)
                case .sweep: SweepView()
                case .signMessage: MessageView(signing: true)
                case .verifyMessage: MessageView(signing: false)
                case .restore: ImportView()
                case .manage: ManageView()
                case .multisig: MultisigView()
                case .security: SecurityView()
                case .backup: BackupView()
                case .preferences: PreferencesView()
                case .tools: ToolsView()
                case .checksum: ChecksumView()
                case .about: AboutView()
                case .layers: LayerOptions()
                case .swap: SwapView()
                }
            }
        }
        .id(model.homeGeneration)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { model.drawer = true } label: {
                Image(systemName: "line.3.horizontal").frame(width: 44, height: 44)
            }.accessibilityLabel(tr("Options")).accessibilityIdentifier("drawer.open")
            Spacer()
            Menu {
                ForEach(model.profile.wallets) { wallet in
                    Button(wallet.name) { model.choose(wallet.id) }
                }
                Button(tr("Manage Wallets")) { model.navigate(.manage) }
            } label: {
                HStack(spacing: 6) {
                    Text(model.current?.name ?? "Ibis Wallet").font(Ibis.font(18, .semibold))
                        .lineLimit(1).foregroundStyle(Ibis.primary)
                    Image(systemName: "chevron.down").font(.caption)
                }
            }
            Spacer()
            Button {
                model.profile.preferences.hidden.toggle()
                model.save()
            } label: {
                Image(systemName: model.preferences.hidden ? "eye.slash" : "eye").frame(width: 44, height: 44)
            }
            .accessibilityLabel(tr("Privacy mode"))
            .accessibilityValue(tr(model.preferences.hidden ? "Enabled" : "Disabled"))
        }
        .font(.system(size: 20))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Ibis.surface)
    }

    private var empty: some View {
        GeometryReader { proxy in
            ScrollView {
                emptyContent.frame(minHeight: proxy.size.height)
            }
        }
    }

    private var emptyContent: some View {
        VStack(spacing: 16) {
            Spacer()
            Image("ibis", bundle: .main).resizable().scaledToFit().frame(height: 146)
                .accessibilityHidden(true)
            Text(tr("No Wallet")).font(Ibis.font(24, .bold))
            Hint("Generate or import a wallet to get started").multilineTextAlignment(.center)
            Button { model.navigate(.generate) } label: { Label(tr("Generate Wallet"), systemImage: "plus") }
                .buttonStyle(ActionStyle()).accessibilityIdentifier("wallet.generate").padding(.top, 12)
            Button { model.navigate(.restore) } label: { Label(tr("Import Wallet"), systemImage: "square.and.arrow.down") }
                .buttonStyle(ActionStyle(filled: false)).accessibilityIdentifier("wallet.import")
            NodeImportButton()
            Spacer()
            Spacer()
        }.frame(maxWidth: 430).padding(28).frame(maxWidth: .infinity)
    }
}

struct DrawerView: View {
    @EnvironmentObject private var model: WalletModel
    private let destinations: [Destination] = [.manage, .servers, .layers, .preferences, .security, .backup, .tools, .about]
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(tr("Options")).font(Ibis.font(22, .bold))
                    Spacer()
                    Button { model.drawer = false } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                        .accessibilityLabel(tr("Close"))
                }
                Divider()
                ForEach(destinations, id: \.self) { item in
                    Button { model.navigate(item) } label: {
                        MenuRow(title: item.rawValue, icon: item.icon, trailing: false)
                    }
                    .accessibilityIdentifier("drawer.\(item == .tools ? "tools" : item.rawValue)")
                }
                Divider()
                if model.configuration?.hasPIN == true || model.configuration?.biometrics == true || model.configuration?.cloak == true {
                    Button { model.lock() } label: { MenuRow(title: "Lock", icon: "lock", trailing: false) }
                }
                Hint("Ibis Wallet  ·  v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")")
            }.padding(20)
        }.frame(maxWidth: 304).background(Ibis.surface.ignoresSafeArea())
    }
}

#endif
