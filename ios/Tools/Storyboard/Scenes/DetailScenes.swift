#if DEBUG && targetEnvironment(simulator)
import SwiftUI
@testable import IbisKit

extension ScreenBook {
    func account(_ wallet: WalletRecord) async throws {
        try await detail("labels", LabelTransferView(walletID: wallet.id))
        try await detail("public-info", KeyMaterialView(wallet: wallet))
        try await detail("silent-start", SilentScanSettings(wallet: wallet))
        try await detail("wallet-pin", PINEditor(title: "Wallet PIN", detail: "Require a PIN to open this wallet.") { _ in })
        for kind in [SecurityView.PINKind.app, .spend, .wipe, .cloak] {
            let name = kind.rawValue.lowercased().replacingOccurrences(of: " ", with: "-")
            try await detail(name, PINEditor(title: kind.rawValue, detail: kind.detail, destructive: kind == .wipe) { _ in })
        }
        try await detail("duress-setup", DuressSetupView(detail: SecurityView.PINKind.duress.detail))
        let server = ElectrumServer(name: "Test server", url: "electrum.example")
        try await show("server-editor", ServerEditor(server: server, liquid: false))
        let request = ElectrumTrustRequest(
            epoch: model.networkID, server: server, presented: ElectrumCertificate(server: server, der: Data([1, 2, 3])),
            liquid: false, tor: false
        )
        try await show("certificate", ElectrumTrustView(request: request))
    }

    func transactions() async throws {
        let sample = try requireURL("unsigned", "psbt")
        try model.previewTransaction(at: sample)
        if let file = model.incomingTransaction {
            try await show("open-file", IncomingTransactionView(preview: file))
            model.incomingTransaction = nil
            try await paymentScreens(file.document)
        }
        try await show("send", home(.send))
        try await show("receive", home(.receive))
        model.profile.preferences.hidden = true
        try await show("hidden", home(.balance))
        model.profile.preferences.hidden = false
        // These activities exist only in the display model, never in the signer.
        let outgoing = Activity(
            id: String(repeating: "ab", count: 32), rail: .bitcoin, delta: -25_150, fee: 150,
            pending: true, replaceable: true, outputs: [
                TransferOutput(destination: "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4", amount: 25_000, mine: false)
            ]
        )
        let incoming = Activity(
            id: String(repeating: "cd", count: 32), rail: .bitcoin, delta: 50_000, pending: true,
            outputs: [TransferOutput(destination: model.receiveAddress, amount: 50_000, mine: true)]
        )
        model.balance = WalletBalance(total: 50_000, coins: [
            Coin(txid: incoming.id, index: 0, value: 50_000, address: model.receiveAddress,
                 script: Data(), isChange: false, confirmed: false)
        ], history: [incoming, outgoing])
        try await detail("replace", ActivityDetail(item: outgoing))
        try await detail("child", ActivityDetail(item: incoming))
    }

    func home(_ tab: WalletTab) -> WalletHome {
        model.home(tab)
        return WalletHome()
    }

    private func requireURL(_ name: String, _ type: String) throws -> URL {
        guard let url = Bundle.main.url(forResource: name, withExtension: type) else { throw CocoaError(.fileNoSuchFile) }
        return url
    }
}
#endif
