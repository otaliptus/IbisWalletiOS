#if os(iOS)
import SwiftUI

struct SparkTransferView: View {
    @EnvironmentObject private var model: WalletModel
    @State private var withdrawal = false
    @State private var connection: TransferBitcoinSession?
    @State private var custom = false
    @State private var address = ""
    @State private var amount = ""
    @State private var rate = ""
    @State private var selected = Set<String>()
    @State private var maximum = false
    @State private var label = ""
    @State private var review: SparkFunding?
    @State private var result: String?
    @State private var busy = false
    @State private var discard = false

    var body: some View {
        Page("Bitcoin transfers") {
            if let result {
                Panel("Submitted") {
                    CopyText(text: result)
                    if !custom { Hint("Wait for Bitcoin confirmations before claiming the deposit.") }
                    Button(tr("Done")) { model.home() }.buttonStyle(ActionStyle())
                }
            } else if let pending = model.current?.pendingSparkDeposit {
                if !model.status.active { LayerConnectButton() }
                syncControls
                retry(pending)
            } else if let review, let connection {
                confirmation(review, connection: connection)
            } else {
                TransferDirectionPicker(withdrawal: $withdrawal)
                if withdrawal { LayerWithdrawalView() }
                else {
                    if !model.status.active { LayerConnectButton() }
                    syncControls
                    depositForm
                }
            }
            if !withdrawal && (busy || model.spending) { ProgressView() }
        }
        .disabled(busy || model.spending)
        .onChange(of: model.networkID) { _, _ in connection = nil; review = nil; selected = [] }
        .onChange(of: model.preferences.bitcoinServer) { _, server in
            if connection?.selected != server { connection = nil; review = nil; selected = [] }
        }
        .onChange(of: model.preferences.tor) { _, _ in connection = nil; review = nil; selected = [] }
        .alert(tr("Discard local retry?"), isPresented: $discard) {
            Button(tr("Keep"), role: .cancel) {}
            Button(tr("Discard"), role: .destructive) {
                guard let pending = model.current?.pendingSparkDeposit else { return }
                model.authorize {
                    guard pending == model.current?.pendingSparkDeposit else { return }
                    model.updateWallet { $0.pendingSparkDeposit = nil }
                    connection = nil
                    selected = []
                }
            }
        } message: {
            Text(tr("This does not cancel a transaction. Verify its status on Bitcoin and Spark before discarding."))
        }
    }

    private var syncControls: some View {
        TransferBitcoinConnection(connection: $connection, busy: $busy) { session in
            selected.formIntersection(session.coins.map(\.id))
            if rate.isEmpty, let fees = session.fees ?? model.fees { rate = String(fees.medium) }
        }
    }

    private var depositForm: some View {
        Panel("Fund Spark") {
            Toggle(tr("Max"), isOn: $maximum)
            if !maximum {
                BitcoinAmountField(amount: $amount, max: false, unit: model.preferences.layerUnit)
            }
            Toggle(tr("Custom destination"), isOn: $custom).accessibilityIdentifier("spark.deposit.custom")
            if custom {
                Field("Bitcoin address", $address, multiline: true)
                ScanButton(nfc: true) { data in address = String(decoding: data, as: UTF8.self) }
                Hint("A custom address may belong to another wallet. Verify the destination carefully.", color: Ibis.amber)
            } else { Hint("Spark will provide a fresh Bitcoin deposit address for review.") }
            FeeSelector(value: $rate, estimates: connection?.fees)
            if let connection { TransferCoinControl(coins: connection.coins, rate: rate, selected: $selected) }
            Field("Label", $label)
            Button(tr("Review")) { prepare() }.buttonStyle(ActionStyle())
                .disabled(model.status != .online || connection?.coins.isEmpty != false || rate.isEmpty
                          || (!maximum && amount.isEmpty) || (custom && address.trimmed.isEmpty))
        }
    }

    private func confirmation(_ funding: SparkFunding, connection: TransferBitcoinSession) -> some View {
        Panel("Review deposit") {
            LabeledContent(tr("From"), value: tr("Bitcoin wallet"))
            LabeledContent(tr("To"), value: funding.personal ? "Spark" : tr("Custom destination"))
            CopyText(text: funding.address)
            LabeledContent(tr("Deposit"), value: model.amount(funding.amount, privateDisplay: false))
            if let fee = funding.review.fee {
                LabeledContent(tr("Bitcoin fee"), value: model.amount(fee, privateDisplay: false))
                if fee > funding.amount / 10 { Hint("The fee exceeds 10% of the payment.", color: Ibis.amber) }
            }
            if !label.trimmed.isEmpty { LabeledContent(tr("Label"), value: label.trimmed) }
            if funding.personal { Hint("Spark may charge a separate claim fee when the deposit arrives.") }
            DisclosureGroup(tr("Inputs")) {
                ForEach(funding.review.inputs, id: \.self) { CopyText(text: $0) }
            }
            Button(tr("Confirm transfer")) {
                model.authorize(spend: true) {
                    model.performSparkAction(epoch: connection.epoch) { _ in
                        defer { review = nil }
                        result = try await model.submitSparkDeposit(funding, label: label, connection: connection)
                    }
                }
            }.buttonStyle(ActionStyle()).disabled(model.status != .online)
            Button(tr("Edit")) { review = nil }.buttonStyle(ActionStyle(filled: false))
        }
    }

    private func retry(_ pending: PendingSparkDeposit) -> some View {
        Panel("Signed deposit") {
            CopyText(text: pending.txid)
            CopyText(text: pending.address)
            LabeledContent(tr("Deposit"), value: model.amount(pending.amount, privateDisplay: false))
            LabeledContent(tr("Bitcoin fee"), value: model.amount(pending.fee, privateDisplay: false))
            Hint("Sync Bitcoin to check the transaction. Retrying sends the same signed transaction.", color: Ibis.amber)
            Button(tr("Retry broadcast")) {
                guard let connection else { return }
                model.authorize(spend: true) {
                    model.performSparkAction(epoch: connection.epoch) { _ in
                        custom = !pending.personal
                        result = try await model.retrySparkDeposit(pending, connection: connection)
                    }
                }
            }.buttonStyle(ActionStyle()).disabled(model.status != .online || connection == nil)
            Button(tr("Discard local retry"), role: .destructive) { discard = true }
        }
    }

    private func prepare() {
        guard let spark = model.spark, let connection, let current = model.current,
              connection.epoch == model.networkID, connection.walletID == current.id, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let sats = maximum ? nil : try model.preferences.layerUnit.parse(amount.replacingOccurrences(of: ",", with: "."))
                guard let feeRate = Double(rate.replacingOccurrences(of: ",", with: ".")),
                      feeRate.isFinite, feeRate > 0 else { throw WalletError.invalidAmount }
                let destination: String
                if custom { destination = address.trimmed }
                else {
                    destination = try await spark.receive(kind: .bitcoin, amount: nil, token: nil, memo: "").request
                }
                guard spark === model.spark, connection.epoch == model.networkID, current.id == model.current?.id else { return }
                review = try SparkFunding(record: current, address: destination, personal: !custom, amount: sats,
                                          rate: feeRate, selected: selected, policy: model.preferences.coinPolicy,
                                          server: connection.selected)
            } catch { if spark === model.spark { model.report(error) } }
        }
    }
}
#endif
