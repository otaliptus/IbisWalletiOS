import XCTest
@testable import IbisKit

final class HistoryMetadataTests: XCTestCase {
    private let txid = String(repeating: "a1", count: 32)
    private let address = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"

    func testSparkMetadataIsDisplayOnlyAndCanBeExcluded() throws {
        let entry: WalletBackup.Object = [
            "wallet": ["name": "History"],
            "keyMaterial": ["mnemonic": SeedPhraseTests.mnemonic],
            "walletSettings": ["sparkEnabled": true],
            "sparkMetadata": [
                "paymentRecipients": ["p1": "recipient"],
                "transactionSources": ["p1": "CENTER_SWAP"],
                "depositAddresses": [txid: address],
                "pendingDeposits": [["txid": txid]],
                "onchainDepositAddress": "never-restore",
            ] as WalletBackup.Object,
            "arkData": "never-restore",
        ]
        let restored = try WalletBackup.parseWallet(entry)
        XCTAssertEqual(restored[history: .spark].paymentRecipients["p1"], "recipient")
        XCTAssertEqual(restored[history: .spark].transactionSources["p1"], .transfer)
        XCTAssertEqual(restored[history: .spark].depositAddresses[txid], address)
        XCTAssertNil(restored.sparkSnapshot)
        let exported = try WalletBackup.walletObject(restored)
        XCTAssertNil(exported["arkData"])
        XCTAssertNil(exported.object("sparkMetadata")["pendingDeposits"])
        XCTAssertNil(exported.object("sparkMetadata")["onchainDepositAddress"])
        var profile = Profile()
        try profile.add(restored)
        let decoded = try WalletBackup.decode(WalletBackup.encode(profile, password: nil), password: "")
        let wallet = try XCTUnwrap(decoded.wallets.first)
        XCTAssertEqual(wallet.historyMetadata, restored.historyMetadata)
        let privateCopy = try decoded.merging(into: Profile(), selected: [wallet.id], labels: false, settings: false)
        XCTAssertNil(privateCopy.current?.historyMetadata)
        var deleted = wallet
        deleted.removeFromHistory(["p1"], rail: .spark)
        XCTAssertNil(deleted[history: .spark].paymentRecipients["p1"])
        XCTAssertNil(deleted[history: .spark].transactionSources["p1"])
    }

    func testLabelsOnlyRestorePreservesTheExistingConnectionAndNeverCreatesAnotherNode() throws {
        var existing = WalletRecord(name: "Household", source: .lightning)
        existing.node = NodeConfiguration(type: .cln, host: "node.example", port: 3010, useTor: true, rune: "current")
        existing.labels[.lightning].transactions["invoice"] = "Old"
        var profile = Profile()
        try profile.add(existing)
        let entry: WalletBackup.Object = [
            "wallet": ["name": "Restored", "walletKind": "LIGHTNING_NODE"],
            "lightningNodeConfig": ["type": "CLN_REST", "host": "NODE.EXAMPLE", "clnRune": "previous"],
            "labels": ["lnNodeOnchainLabels": [txid: "Withdrawal"], "lnNodeLabels": ["invoice": "Updated"]]
        ]
        let restored = try WalletBackup.parseWallet(entry)
        XCTAssertEqual(restored.nodeNeedsReview, true)
        let backup = WalletBackup.Contents(wallets: [restored])
        let updated = try backup.merging(into: profile, selected: [], labelIDs: [restored.id], settings: false)
        XCTAssertEqual(updated.wallets.count, 1)
        XCTAssertEqual(updated.current?.id, existing.id)
        XCTAssertEqual(updated.current?.node, existing.node)
        XCTAssertNil(updated.current?.nodeNeedsReview)
        XCTAssertEqual(updated.current?.labels[.lightning].transactions["invoice"], "Updated")
        XCTAssertEqual(updated.current?.labels[.bitcoin].transactions[txid], "Withdrawal")
        let skipped = try backup.merging(into: Profile(), selected: [], labelIDs: [restored.id], settings: false)
        XCTAssertTrue(skipped.wallets.isEmpty)
        let withoutLabels = try backup.merging(into: profile, selected: [restored.id], labels: false, settings: false)
        XCTAssertEqual(withoutLabels.wallets.count, 1)
        XCTAssertEqual(withoutLabels.current?.labels[.lightning].transactions["invoice"], "Old")
        let new = try backup.merging(into: Profile(), selected: [restored.id], labels: false, settings: false)
        XCTAssertEqual(new.current?.nodeNeedsReview, true)
        XCTAssertEqual(new.current?.labels, WalletLabels())
    }

    func testNodeLabelsAndValidation() throws {
        var entry: WalletBackup.Object = [
            "wallet": ["name": "Node", "walletKind": "LIGHTNING_NODE"],
            "lightningNodeConfig": ["type": "CLN_REST", "host": "NODE.EXAMPLE", "clnRune": "example"],
            "labels": ["lnNodeOnchainLabels": [txid: "Withdrawal"], "lnNodeLabels": ["invoice": "Dues"]],
        ]
        let wallet = try WalletBackup.parseWallet(entry)
        XCTAssertEqual(wallet.node?.port, 3010)
        XCTAssertEqual(wallet.node?.host, "node.example")
        XCTAssertEqual(wallet.labels[.bitcoin].transactions[txid], "Withdrawal")
        XCTAssertEqual(wallet.labels[.lightning].transactions["invoice"], "Dues")
        let labels = try WalletBackup.walletObject(wallet).object("labels")
        XCTAssertEqual(labels.object("lnNodeOnchainLabels").string(txid), "Withdrawal")
        entry["lightningNodeConfig"] = ["type": "CLN_REST", "host": "node.example"]
        XCTAssertThrowsError(try WalletBackup.parseWallet(entry))
    }

    func testSwapReceiptsCannotCreateFundableOrders() throws {
        let receipt: WalletBackup.Object = [
            "service": "SIDESWAP", "direction": "BTC_TO_LBTC", "swapId": "order",
            "role": "SETTLEMENT", "depositAddress": "deposit", "expectedReceiveAmountSats": 5000,
        ]
        let metadata: WalletBackup.Object = ["swapDetails": [txid: receipt]]
        let entry: WalletBackup.Object = [
            "wallet": ["name": "History"], "keyMaterial": ["watchAddress": address],
            "liquidMetadata": metadata, "bitcoinMetadata": metadata,
        ]
        let restored = try WalletBackup.parseWallet(entry)
        XCTAssertNil(restored.swaps)
        XCTAssertEqual(restored[history: .liquid].swapDetails[txid]?.role, .settlement)
        XCTAssertEqual(restored[history: .liquid].transactionSources[txid], .swap)
        XCTAssertTrue(restored[history: .bitcoin].swapDetails.isEmpty)
        let roundTrip = try WalletBackup.parseWallet(WalletBackup.walletObject(restored))
        XCTAssertEqual(restored.historyMetadata, roundTrip.historyMetadata)
    }

    func testHidingPersonalLabelsPreservesSilentAddressRecovery() throws {
        let phrase = try RecoveryPhrase(SeedPhraseTests.mnemonic)
        var wallet = WalletRecord(name: "Main", source: try .fromWords(phrase, type: .segwit))
        let account = try phrase.account(path: AddressType.segwit.path)
        let origin = try wallet.source.labelOrigin()
        XCTAssertEqual(origin, "wpkh(\(account.origin))")
        var state = SilentLedger()
        let derived = try SilentReceiver(phrase: phrase).labeled(9).value
        state.labels.append(.init(id: 9, name: "Sensitive", address: derived, created: Date()))
        wallet.silentLedger = state
        wallet.clearPortableLabels()
        let content = try WalletBackup.walletObject(wallet)
        let bytes = try JSONSerialization.data(withJSONObject: content)
        XCTAssertNil(bytes.range(of: Data("Sensitive".utf8)))
        let imported = try WalletBackup.parseWallet(content)
        XCTAssertEqual(imported.silentLedger?.labels.first?.address, derived)
        XCTAssertEqual(imported.silentLedger?.labels.first?.id, 9)
    }
}
