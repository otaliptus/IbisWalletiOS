#if os(iOS)
import SwiftUI

struct TransferDirectionPicker: View {
    @EnvironmentObject private var model: WalletModel
    @Binding var withdrawal: Bool

    var body: some View {
        Picker(tr("Direction"), selection: $withdrawal) {
            Text("Bitcoin → \(model.rail.rawValue)").tag(false)
            Text("\(model.rail.rawValue) → Bitcoin").tag(true)
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("transfer.direction")
    }
}

/// A temporary Bitcoin sync is separate from the open Spark or Ark provider.
struct TransferBitcoinConnection: View {
    @EnvironmentObject private var model: WalletModel
    @Binding var connection: TransferBitcoinSession?
    @Binding var busy: Bool
    var refreshed: (TransferBitcoinSession) -> Void
    @State private var syncTask: Task<Void, Never>?

    var body: some View {
        Panel("Bitcoin wallet") {
            if let server = model.preferences.bitcoinServer {
                LabeledContent(tr("Server"), value: server.name.nonempty ?? server.host)
                if model.preferences.plan(server, liquid: false).usesTor(server) { Hint("Tor") }
                if let connection {
                    let total = connection.coins.reduce(UInt64(0)) { $0 + $1.value }
                    LabeledContent(tr("Available"), value: model.preferences.hidden ? "••••••" : "\(total) sats")
                }
                Button(tr(connection == nil ? "Sync Bitcoin" : "Refresh")) { sync() }
                    .buttonStyle(ActionStyle(filled: false))
                    .accessibilityIdentifier("transfer.sync")
            } else {
                Hint("Select a Bitcoin server to refresh your available coins.")
            }
            NavigationLink { ServerSettings() } label: { MenuRow(title: "Electrum Servers", icon: "network") }
        }
        .onDisappear { syncTask?.cancel() }
        .onChange(of: model.preferences.bitcoinServer) { _, server in
            if connection?.selected != server { connection = nil }
        }
        .onChange(of: model.networkID) { _, _ in connection = nil }
        .onChange(of: model.preferences.tor) { _, _ in connection = nil }
    }

    private func sync() {
        guard !busy else { return }
        busy = true
        connection = nil
        let expected = model.networkID
        syncTask = Task {
            defer { busy = false; syncTask = nil }
            do {
                let value = try await model.refreshTransferBitcoin()
                guard !Task.isCancelled, expected == model.networkID else { return }
                connection = value
                refreshed(value)
            } catch { if expected == model.networkID { model.report(error) } }
        }
    }
}

struct TransferCoinControl: View {
    @EnvironmentObject private var model: WalletModel
    let coins: [Coin]
    let rate: String
    @Binding var selected: Set<String>

    var body: some View {
        let fee = Double(rate.replacingOccurrences(of: ",", with: "."))
        let control = CoinControl(bitcoin: coins, record: model.current, policy: model.preferences.coinPolicy,
                                  rate: fee, ledger: model.current?.silentLedger)
        if coins.isEmpty { Hint("No available Bitcoin outputs. Sync the Bitcoin wallet before funding.") }
        else {
            DisclosureGroup(tr("Coin control") + " · \(selected.count)") {
                CoinControlPanel(control: control, rail: .bitcoin, selected: $selected)
            }
        }
    }
}
#endif
