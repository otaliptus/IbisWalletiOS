#if DEBUG && targetEnvironment(simulator)
import SwiftUI
@testable import IbisKit

extension ScreenBook {
    func networks() async throws {
        model.updateWallet { $0.enabled = [.liquid, .spark, .ark] }
        try await detail("networks", LayerOptions())
        for rail in [PaymentRail.liquid, .spark, .ark] {
            try model.activate(rail: rail)
            let prefix = rail.rawValue.lowercased() + "-"
            for tab in WalletTab.allCases {
                try await show(prefix + tab.rawValue.lowercased(), home(tab))
            }
            model.home()
            model.navigate(.servers)
            try await show(prefix + "server", WalletHome())
            model.home()
            switch rail {
            case .liquid:
                try await detail("liquid-addresses", LiquidAddresses())
                try await detail("swap", SwapView())
                try await liquidReview()
            case .spark:
                try await detail("spark-transfer", SparkTransferView())
                try await sparkDeposit()
                try await detail("spark-exit", SparkRecoveryView())
                try await withdrawal("spark-withdraw")
                try await sparkRecoveryScreens()
            case .ark:
                try await detail("ark-transfer", ArkBoardView())
                try await arkCoins()
                try await detail("ark-recovery", ArkRecoveryView())
                try await detail("ark-exit", ArkExitView())
                try await detail("ark-backup", ArkBackupView())
                try await detail("ark-addresses", ArkAddressList())
                try await withdrawal("ark-withdraw")
                try await registeredDeposit()
            default: break
            }
        }
    }

    private func withdrawal(_ name: String) async throws {
        try await detail(name, Page("Bitcoin transfers") {
            TransferDirectionPicker(withdrawal: .constant(true))
            LayerWithdrawalView()
        })
    }

    func node() async throws {
        let watch = WalletRecord(name: "Watch only", source: .address(watchAddress))
        try await model.add(watch)
        try await show("watch-only", home(.send))
        var record = WalletRecord(name: "Test node", source: .lightning)
        record.node = try NodeConfiguration.parse("lndconnect://node.example:8080?macaroon=AQID")
        try await model.add(record)
        for type in [NodeConfiguration.Kind.cln, .nwc] {
            var blank = WalletRecord(name: "", source: .lightning)
            blank.node = NodeConfiguration(type: type)
            try await detail(type == .cln ? "node-cln" : "node-nwc", NodeSettings(wallet: blank))
        }
        try await detail("manage-many", ManageView())
        try await detail("node-server", NodeConnectionView())
        model.updateWallet { $0.nodeNeedsReview = true }
        try await detail("node-restore", NodeConnectionView())
        model.updateWallet { $0.nodeNeedsReview = nil }
        // No network access. The only response used by this preview is a synthetic channel.
        model.nodeClient = NodeClient(kind: .lnd) { _, path, _ in
            guard path == "/v1/channels" else { return [:] }
            return ["channels": [[
                "channel_point": String(repeating: "fa", count: 32) + ":1", "active": true,
                "peer_alias": "Test peer", "capacity": "100000", "local_balance": "60000", "remote_balance": "40000"
            ]]]
        }
        model.status = .online
        try await detail("node-channels", NodeManagement())
        try await show("node-receive", home(.receive))
        model.nodeInvoice = try Bolt11(BoltFixture.invoice())
        try await show("node-invoice", home(.receive))
        model.nodeInvoice = nil
        let coin = Coin(txid: String(repeating: "bb", count: 32), index: 0, value: 10_000,
                        address: watchAddress, script: Data(), isChange: false, confirmed: false)
        model.updateWallet {
            $0.nodeChain = NodeChain(total: coin.value, spendable: coin.value, coins: [coin], addresses: [watchAddress])
        }
        model.switchRail(.bitcoin)
        for tab in WalletTab.allCases {
            try await show("node-bitcoin-" + tab.rawValue.lowercased(), home(tab))
        }
        try await detail("node-addresses", NodeOutputs(addressBook: true))
        try await detail("node-coins", NodeOutputs(addressBook: false))
        model.status = .offline
        model.profile.preferences.setAvailable(false, for: .lightning)
        try await show("node-disabled", home(.balance))
    }
}
#endif
