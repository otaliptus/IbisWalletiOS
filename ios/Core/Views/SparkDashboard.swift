#if os(iOS)
import SwiftUI

struct SparkSettings: View {
    @EnvironmentObject private var model: WalletModel
    @State private var key = ""
    @State private var confirmRemoval = false

    var body: some View {
        Panel("Spark") {
            Hint("The Breez SDK connects directly to Spark services. The Electrum Tor setting does not cover this connection.")
            LabeledContent(tr("API key"), value: tr(model.sparkKey.isEmpty ? "Not configured" : "Configured"))
            Field("Breez API key", $key, secret: true)
            Button(tr("Save API key")) {
                model.authorize {
                    if model.rail == .spark { model.disconnect() }
                    model.profile.preferences.sparkAPIKey = key.trimmed
                    model.save()
                    key = ""
                }
            }.disabled(key.trimmed.isEmpty || model.spending)
            if !model.preferences.sparkAPIKey.isEmpty {
                Button(tr("Remove saved key"), role: .destructive) { confirmRemoval = true }
            }
            if model.rail == .spark {
                if model.status.active || model.status.working {
                    Button(tr("Disconnect")) { model.disconnect() }.buttonStyle(ActionStyle(filled: false))
                } else {
                    Button(tr("Connect")) { model.connectSpark() }.buttonStyle(ActionStyle()).disabled(model.sparkKey.isEmpty)
                }
            } else {
                Button(tr("Open Spark")) { model.switchRail(.spark) }.buttonStyle(ActionStyle())
                    .accessibilityIdentifier("spark.open")
            }
        }
        .disabled(model.spending)
        .confirmationDialog(tr("Remove saved key?"), isPresented: $confirmRemoval) {
            Button(tr("Remove"), role: .destructive) {
                model.authorize {
                    if model.rail == .spark { model.disconnect() }
                    model.profile.preferences.sparkAPIKey = ""
                    model.save()
                }
            }
        }
    }
}

struct SparkConnection: View {
    @EnvironmentObject private var model: WalletModel

    var body: some View {
        Page("Spark") {
            if !model.lockedWallet {
                SparkSettings()
                MarketOptionsView()
                if !model.sparkState.identity.isEmpty {
                    Panel("Identity public key") { CopyText(text: model.sparkState.identity) }
                }
            } else { Hint("Unlock your wallet to continue.") }
        }
    }
}

struct SparkAssetPicker: View {
    @EnvironmentObject private var model: WalletModel

    var body: some View {
        Menu {
            Button("BTC") { model.chooseSparkAsset(nil) }
            ForEach(model.sparkState.tokens) { token in
                Button("\(token.ticker) · \(token.name) · …\(token.id.suffix(8))") { model.chooseSparkAsset(token.id) }
            }
        } label: {
            HStack {
                Text(tr("Asset"))
                Spacer()
                Text(model.sparkToken?.ticker ?? "BTC")
                Image(systemName: "chevron.down")
            }.font(Ibis.font(16, .semibold)).padding(14).background(Ibis.card, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

struct SparkDashboard: View {
    @EnvironmentObject private var model: WalletModel
    @State private var identifier = ""
    @State private var lookingUp = false

    var body: some View {
        SparkAssetPicker()
        if model.sparkState.partial { Hint("Some data could not be refreshed. Pull down to retry.", color: Ibis.amber) }
        Panel {
            if let token = model.sparkToken {
                Text(token.name).font(Ibis.font(16, .semibold))
                CopyText(text: token.id)
                if token.freezable { Hint("The issuer can freeze this asset.", color: Ibis.amber) }
            }
            if model.status.active {
                DisclosureGroup(tr("Add token")) {
                    VStack(alignment: .leading, spacing: 12) {
                        Field("Token identifier", $identifier, multiline: true)
                        HStack {
                            ScanButton { identifier = String(decoding: $0, as: UTF8.self) }
                            Spacer()
                            Button(tr("Add")) { lookup() }.disabled(identifier.isEmpty || lookingUp)
                        }
                    }.padding(.top, 12)
                }
            }
            NavigationLink { SparkTransferView() } label: {
                MenuRow(title: "Bitcoin transfers", icon: "arrow.left.arrow.right")
            }.accessibilityIdentifier("spark.transfer")
            NavigationLink { SparkDepositsView() } label: {
                MenuRow(title: "Bitcoin deposits", icon: "arrow.down.circle", detail: String(model.sparkState.deposits.count))
            }
            NavigationLink { SparkRecoveryView() } label: {
                MenuRow(title: "Unilateral exit", icon: "arrow.up.forward.square")
            }.accessibilityIdentifier("spark.exit")
        }
    }

    private func lookup() {
        guard let spark = model.spark else { return }
        lookingUp = true
        Task {
            defer { lookingUp = false }
            do {
                let value = try await spark.token(identifier)
                guard model.spark === spark else { return }
                var state = model.sparkState
                if !state.tokens.contains(where: { $0.id == value.id }) { state.tokens.append(value) }
                model.saveSpark(state)
                model.chooseSparkAsset(value.id)
                identifier = ""
            } catch { if model.spark === spark { model.report(error) } }
        }
    }
}

struct SparkDepositsView: View {
    @EnvironmentObject private var model: WalletModel

    var body: some View {
        Page("Bitcoin deposits") {
            if !model.status.active { LayerConnectButton() }
            if model.sparkState.deposits.isEmpty { Hint("No pending deposits") }
            ForEach(model.sparkState.deposits) { item in
                NavigationLink { SparkDepositView(depositID: item.id) } label: {
                    Panel {
                        MenuRow(title: model.amount(item.amount), icon: "arrow.down.circle", detail: tr(item.status.rawValue))
                        Hint(item.id)
                    }
                }
            }
            Panel("Addresses") {
                ForEach(model.sparkState.addresses, id: \.self) { address in
                    CopyText(text: address)
                    LabelEditor(reference: address, transaction: false)
                }
            }
        }
    }
}

struct LayerConnectButton: View {
    @EnvironmentObject private var model: WalletModel

    var body: some View {
        Panel(model.rail.rawValue) {
            if model.status.working {
                HStack { ProgressView(); Hint(model.status.rawValue) }
            } else {
                Hint("Connect this network to continue.")
                Button { model.navigate(.servers) } label: { MenuRow(title: "Connection settings", icon: "network") }
            }
        }
    }
}
#endif
