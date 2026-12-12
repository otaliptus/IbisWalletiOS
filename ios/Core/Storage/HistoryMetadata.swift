import Foundation

/// Portable, display-only history. Nothing here can start an order, approve a
/// payment or supply a deposit address to the receive screen.
struct HistoryMetadata: Codable, Equatable {
    enum Source: String, Codable {
        case swap = "CHAIN_SWAP"
        case transfer = "CENTER_SWAP"
        case payjoin = "PAYJOIN"
        case native = "NATIVE"

        var title: String? {
            switch self {
            case .swap: "SideSwap"
            case .transfer: "Transfer"
            case .payjoin: "Payjoin"
            case .native: nil
            }
        }
    }

    struct Swap: Codable, Equatable {
        enum Role: String, Codable { case funding = "FUNDING", settlement = "SETTLEMENT" }
        var service = "SIDESWAP"
        let direction: SwapDirection
        let swapId: String
        let role: Role
        let depositAddress: String
        var receiveAddress: String?
        var refundAddress: String?
        var sendAmountSats: UInt64?
        var expectedReceiveAmountSats: UInt64?
        var status: String?
    }

    var transactionSources = [String: Source]()
    var swapDetails = [String: Swap]()
    var paymentRecipients = [String: String]()
    var depositAddresses = [String: String]()

    mutating func remove(_ id: String) {
        transactionSources[id] = nil
        swapDetails[id] = nil
        paymentRecipients[id] = nil
        depositAddresses[id] = nil
    }

    mutating func merge(_ other: HistoryMetadata) {
        transactionSources.merge(other.transactionSources) { _, rhs in rhs }
        swapDetails.merge(other.swapDetails) { _, rhs in rhs }
        paymentRecipients.merge(other.paymentRecipients) { _, rhs in rhs }
        depositAddresses.merge(other.depositAddresses) { _, rhs in rhs }
    }

    static let backupFields: [(PaymentRail, String)] = [
        (.bitcoin, "bitcoinMetadata"), (.liquid, "liquidMetadata"), (.spark, "sparkMetadata"),
    ]

    static func parse(_ object: WalletBackup.Object, rail: PaymentRail) -> Self {
        var result = Self()
        func valid(_ id: String) -> Bool {
            if rail == .spark { return !id.trimmed.isEmpty && id.utf8.count <= 1024 }
            return id.utf8.count == 64 && Data(hex: id)?.count == 32
        }
        for (id, value) in object.object("transactionSources") where valid(id) {
            guard let raw = value as? String, let source = Source(rawValue: raw) else { continue }
            result.transactionSources[id] = source
        }
        if rail == .spark {
            for (id, value) in object.object("paymentRecipients") where valid(id) {
                guard let text = value as? String, text.utf8.count <= 65_536 else { continue }
                result.paymentRecipients[id] = text.trimmed.nonempty
            }
            for (txid, value) in object.object("depositAddresses") {
                guard txid.utf8.count == 64, Data(hex: txid)?.count == 32, let text = value as? String,
                      text.utf8.count <= 256 else { continue }
                result.depositAddresses[txid] = text.trimmed.nonempty
            }
        } else {
            for (txid, raw) in object.object("swapDetails") where valid(txid) {
                guard var fields = raw as? WalletBackup.Object else { continue }
                if fields["role"] == nil { fields["role"] = "FUNDING" }
                guard let bytes = try? JSONSerialization.data(withJSONObject: fields),
                      let swap = try? JSONDecoder().decode(Swap.self, from: bytes),
                      swap.service == "SIDESWAP", !swap.swapId.trimmed.isEmpty, swap.swapId.utf8.count <= 256,
                      !swap.depositAddress.isEmpty, swap.depositAddress.utf8.count <= 1024,
                      (swap.sendAmountSats ?? 0) <= AmountUnit.maxMoney,
                      (swap.expectedReceiveAmountSats ?? 0) <= AmountUnit.maxMoney,
                      (swap.role == .funding ? swap.direction.funding : swap.direction.payout) == rail else { continue }
                result.swapDetails[txid] = swap
                result.transactionSources[txid] = .swap
            }
        }
        return result
    }
}

extension WalletRecord {
    subscript(history rail: PaymentRail) -> HistoryMetadata {
        get { historyMetadata?[rail.rawValue] ?? HistoryMetadata() }
        set {
            if newValue == HistoryMetadata() { historyMetadata?[rail.rawValue] = nil }
            else {
                if historyMetadata == nil { historyMetadata = [:] }
                historyMetadata?[rail.rawValue] = newValue
            }
        }
    }

    mutating func annotate(_ order: SideSwapOrder) {
        let direction = order.direction
        func details(_ role: HistoryMetadata.Swap.Role, _ deposit: SideSwapDeposit?) -> HistoryMetadata.Swap {
            .init(direction: direction, swapId: order.id, role: role, depositAddress: order.depositAddress,
                  receiveAddress: order.destination, sendAmountSats: deposit?.amount ?? order.quote.amount,
                  expectedReceiveAmountSats: deposit?.payout ?? order.quote.credit, status: deposit?.state)
        }
        if let id = order.fundingID, !hiddenIDs(on: direction.funding).contains(id) {
            let deposit = order.deposits.first { $0.txid == id }
            self[history: direction.funding].swapDetails[id] = details(.funding, deposit)
            self[history: direction.funding].transactionSources[id] = .swap
        }
        for deposit in order.deposits {
            guard let id = deposit.payoutID, !hiddenIDs(on: direction.payout).contains(id) else { continue }
            self[history: direction.payout].swapDetails[id] = details(.settlement, deposit)
            self[history: direction.payout].transactionSources[id] = .swap
        }
    }

    /// SDK recovery can produce the Spark payment and Bitcoin settlement in
    /// separate syncs. Join them only by the transaction identifier.
    mutating func reconcileSparkHistory(_ payments: [Activity]) {
        let saved = self[history: .spark]
        let bitcoin = self[history: .bitcoin]
        for payment in payments where !payment.failed {
            guard let txid = payment.onchainID, txid.utf8.count == 64, Data(hex: txid)?.count == 32 else { continue }
            if payment.received, saved.depositAddresses[txid] != nil,
               bitcoin.transactionSources[txid] == .transfer, saved.transactionSources[payment.id] == nil {
                let name = labels[.spark].transactions[payment.id] ?? labels[.bitcoin].transactions[txid]
                recordTransfer(payment.id, on: .spark, label: name)
            }
            if payment.sent, saved.transactionSources[payment.id] == .transfer,
               bitcoin.transactionSources[txid] == nil {
                let name = labels[.bitcoin].transactions[txid] ?? labels[.spark].transactions[payment.id]
                recordTransfer(txid, on: .bitcoin, label: name)
            }
        }
    }

    /// Keep BIP 352 indices and derived addresses for recovery even when the
    /// user chooses to omit their personal names from an export or import.
    mutating func clearPortableLabels() {
        labels = WalletLabels()
        historyMetadata = nil
        if var ledger = silentLedger {
            for index in ledger.labels.indices {
                ledger.labels[index].name = "Label \(ledger.labels[index].id)"
            }
            silentLedger = ledger
        }
    }
}
