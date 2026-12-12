import BitcoinDevKit
import Foundation

/// Android stores the silent output's tweak and a summary of its transaction.
/// Do not count those amounts until the full transaction is retrieved and
/// checked against the seed. A restored server never inherits scan permission.
extension WalletBackup {
    static func restoreSilentPayments(_ settings: Object, into wallet: inout WalletRecord) throws {
        let destinations = settings.object("silentPaymentDestinations")
        let recorded = Set(destinations.keys.map { $0.lowercased() })
        var result = [String: [String: String]]()
        for id in settings["silentPaymentKnownNonSp"] as? [String] ?? [] {
            let txid = id.lowercased()
            guard Data(hex: txid)?.count == 32, !recorded.contains(txid) else { continue }
            result[txid] = [:]
        }
        if let recipients = destinations as? [String: [Object]] {
            let curve = try Curve()
            for (id, entries) in recipients where Data(hex: id)?.count == 32 {
                guard (1...250).contains(entries.count) else { continue }
                var matched = [String: String]()
                for entry in entries {
                    let output = entry.string("iosOutputAddress")
                    guard output.hasPrefix("bc1p"), (try? Address(address: output, network: .bitcoin)) != nil,
                          let address = try? SilentAddress(entry.string("address"), curve: curve) else { continue }
                    matched[output] = address.value
                }
                // Android backups may omit iosOutputAddress. Resolve them
                // against the original inputs only when a bump is requested.
                if matched.count == entries.count { result[id.lowercased()] = matched }
            }
        }
        if !result.isEmpty { wallet.silentRecipients = result }

        guard let phrase = wallet.source.recovery,
              settings.keys.contains(where: { $0.hasPrefix("silentPayment") }) else { return }
        let receiver = try SilentReceiver(phrase: phrase)
        var state = SilentLedger()
        state.enabled = settings.flag("silentPaymentReceiveMode")
        let labels = settings["silentPaymentLabels"] as? [Object] ?? []
        guard labels.count <= SilentLedger.maxLabels else { throw WalletError.invalidFile }
        for item in labels {
            guard let id = item["label"] as? UInt32, (1...UInt32(Int32.max)).contains(id),
                  !state.labelIndices.contains(id), let name = item.string("name").trimmed.nonempty else {
                throw WalletError.invalidFile
            }
            let address = try receiver.labeled(id).value
            guard address == item.string("address").lowercased() else { throw WalletError.invalidFile }
            let date = Date(timeIntervalSince1970: (item["createdAt"] as? Double ?? 0) / 1000)
            state.labels.append(SilentLabel(id: id, name: name, address: address, created: date))
        }
        state.labels.sort { $0.id < $1.id }

        let curve = try Curve()
        let outputs = settings["silentPaymentUtxos"] as? [Object] ?? []
        let pending = settings["silentPaymentPending"] as? [Object] ?? []
        guard outputs.count + pending.count <= 100_000 else { throw WalletError.invalidFile }
        for item in outputs + pending {
            let id = item.string("txid", item.string("txHash")).lowercased()
            let tweak = item.string("tweakKeyHex", item.string("tweakKey"))
            guard Data(hex: id)?.count == 32, let point = Data(hex: tweak), point.count == 33,
                  (try? curve.point(point)) != nil else { continue }
            let height = item["height"] as? Int64 ?? 0
            guard (-1...500_000_000).contains(height) else { continue }
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            let first = min(now, item["firstSeenMs"] as? Int64 ?? now)
            let last = min(now, item["lastSeenMs"] as? Int64 ?? 0)
            if state.pending[id] == nil {
                state.pending[id] = SilentHistoryItem(txid: id, tweak: point.hex, height: height,
                                                      firstSeenMs: first, lastSeenMs: last)
            }
        }
        // Start from the wallet birthday, even if a backup supplied a later
        // checkpoint. Otherwise an incomplete file could hide older payments.
        wallet.silentLedger = state
    }

    static func exportSilentPayments(_ wallet: WalletRecord, into settings: inout Object) throws {
        if let recipients = wallet.silentRecipients, !recipients.isEmpty {
            var destinations = settings.object("silentPaymentDestinations")
            let ordinary = recipients.compactMap { $0.value.isEmpty ? $0.key : nil }
            if !ordinary.isEmpty { settings["silentPaymentKnownNonSp"] = ordinary.sorted() }
            let history = (wallet.snapshot?.history ?? []) + (wallet.silentLedger?.transactions.values.compactMap(\.bytes) ?? [])
            for bytes in history {
                let transaction = try Transaction(transactionBytes: bytes)
                let id = transaction.computeTxid().description
                guard let mapping = recipients[id] else { continue }
                let entries: [Object] = transaction.output().compactMap { txout in
                    let output = TransferOutput(txout, wallet: nil)
                    guard let address = mapping[output.destination] else { return nil }
                    return ["address": address, "amountSats": output.amount, "iosOutputAddress": output.destination]
                }
                if !entries.isEmpty { destinations[id] = entries }
            }
            settings["silentPaymentDestinations"] = destinations
        }
        guard let state = wallet.silentLedger else { return }
        settings["silentPaymentLabels"] = state.labels.map { label -> Object in
            ["label": label.id, "name": label.name, "address": label.address,
             "createdAt": Int64(label.created.timeIntervalSince1970 * 1000)]
        }
        settings["silentPaymentReceiveMode"] = state.enabled
        settings["silentPaymentReceiveTouched"] = true
        settings["silentPaymentScanHeight"] = state.scanHeight
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        settings["silentPaymentPending"] = state.pending.values.sorted { $0.txid < $1.txid }.map { item -> Object in
            ["txHash": item.txid, "tweakKey": item.tweak, "height": item.height,
             "firstSeenMs": item.firstSeenMs ?? now, "lastSeenMs": item.lastSeenMs ?? 0]
        }
        var entries = [String: Object]()
        // Keep imported summaries until the first live scan has rechecked them.
        for item in settings["silentPaymentUtxos"] as? [Object] ?? [] {
            let id = item.string("txid").lowercased()
            if state.pending[id] != nil, let index = item["vout"] as? UInt32 {
                entries["\(id):\(index)"] = item
            }
        }
        for coin in state.coins.values where !coin.missing {
            var item: Object = [
                "txid": coin.txid, "vout": coin.vout, "valueSats": coin.amount,
                "scriptPubKeyHex": coin.script.hex, "tweakKeyHex": coin.tweak.hex, "tweakIndex": coin.counter,
                "isChange": coin.label == 0, "height": coin.height ?? 0, "spent": coin.spentBy != nil,
            ]
            item["label"] = coin.label
            item["timestamp"] = state.transactions[coin.txid]?.timestamp.map { Int64($0.timeIntervalSince1970) }
            item["spendTxid"] = coin.spentBy
            if let id = coin.spentBy, let spend = state.transactions[id] {
                item["spendFeeSats"] = spend.fee
                item["spendHeight"] = spend.height ?? 0
                item["spendTimestamp"] = spend.timestamp.map { Int64($0.timeIntervalSince1970) }
                item["spendAddress"] = spend.outputs.first(where: { !$0.mine })?.destination
            }
            entries[coin.id] = item
        }
        settings["silentPaymentUtxos"] = entries.keys.sorted().compactMap { entries[$0] }
    }
}

extension WalletRecord {
    /// Android stores the silent address and amount. Reproduce the original
    /// output keys before trusting that metadata to change a replacement.
    func destinationsForBump(_ id: String, in engine: BitcoinWallet) throws -> [String: String]? {
        if let local = silentRecipients?[id] { return local }
        guard let androidExtras, !hiddenIDs(on: .bitcoin).contains(id),
              let extra = try JSONSerialization.jsonObject(with: androidExtras) as? WalletBackup.Object,
              let entries = extra.object("walletSettings").object("silentPaymentDestinations")[id] as? [WalletBackup.Object],
              (1...250).contains(entries.count) else { return nil }
        let txid = try Txid.fromString(hex: id)
        guard let parent = engine.wallet.txDetails(txid: txid), parent.chainPosition.height == nil else {
            throw WalletError.stale
        }
        let scratch = try engine.replacementWallet(for: txid)
        let inputs = parent.tx.input().map { $0.previousOutput.identifier }
        let addresses = entries.map { $0.string("address") }
        let derived = try scratch.silentOutputs(inputs, recipients: addresses, curve: Curve())
        let outputs = parent.tx.output().map { TransferOutput($0, wallet: engine.wallet) }
        var result = [String: String]()
        for (entry, output) in zip(entries, derived) {
            let key = try output.address()
            guard result[key] == nil, let amount = entry["amountSats"] as? UInt64, amount > 0,
                  outputs.contains(where: { !$0.mine && $0.destination == key && $0.amount == amount }) else {
                throw WalletError.invalidTransaction
            }
            result[key] = output.recipient
        }
        return result
    }
}
