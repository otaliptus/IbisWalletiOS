#if os(iOS)
import SwiftUI

struct ArkBoardView: View {
    private enum Source: String, CaseIterable {
        case bitcoin = "Bitcoin wallet", deposit = "Ark deposit balance"
    }

    @EnvironmentObject private var model: WalletModel
    @State private var withdrawal = false
    @State private var connection: TransferBitcoinSession?
    @State private var source = Source.bitcoin
    @State private var coins: [Coin] = []
    @State private var selected = Set<String>()
    @State private var amount = ""
    @State private var rate = ""
    @State private var label = ""
    @State private var maximum = false
    @State private var quote: ArkBoardQuote?
    @State private var epoch = UUID()
    @State private var result: String?
    @State private var busy = false
    @State private var retry = false
    @State private var discard = false
    private var state: ArkSnapshot { model.arkState }

    var body: some View {
        Page("Bitcoin transfers") {
            if quote == nil && result == nil && model.current?.arkBoardTransaction == nil {
                TransferDirectionPicker(withdrawal: $withdrawal)
            }
            if withdrawal { LayerWithdrawalView() }
            else {
                deposit
                if busy || model.spending { ProgressView() }
            }
        }
        .onChange(of: model.networkID) { _, _ in connection = nil; quote = nil }
        .disabled(busy || model.spending)
        .onAppear {
            guard let record = model.current else { return }
            do {
                let engine = try BitcoinWallet(source: record.source, snapshot: record.snapshot, gap: record.gap,
                                           silent: record.silentLedger)
                coins = engine.coins().filter { !record.unavailableCoins.contains($0.id) }
            } catch { model.report(error) }
        }
        .alert(tr("Retry broadcast?"), isPresented: $retry, presenting: model.current?.arkBoardTransaction) { registration in
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Broadcast"), role: .destructive) {
                model.authorize(spend: true) {
                    model.performArkAction(epoch: epoch) { result = try await model.retryBoard(registration, wallet: $0) }
                }
            }
        } message: { item in Text(item.txid) }
        .alert(tr("Discard local retry?"), isPresented: $discard) {
            Button(tr("Keep"), role: .cancel) {}
            Button(tr("Discard"), role: .destructive) {
                model.authorize { model.updateWallet { $0.arkBoardTransaction = nil } }
            }
        } message: {
            Text(tr("This does not cancel a transaction. Verify its status on Bitcoin and Ark before discarding."))
        }
    }

    @ViewBuilder private var deposit: some View {
        if !model.status.active { LayerConnectButton() }
        if let result {
            Panel("Submitted") {
                CopyText(text: result)
                Hint("Wait for Bitcoin confirmations before spending these funds on Ark.")
                Button(tr("Done")) { model.home() }
            }
        } else if let registration = model.current?.arkBoardTransaction { pending(registration) }
        else if let quote { review(quote) }
        else {
            if let onchain = state.onchain {
                Panel("Ark deposit balance") {
                    LabeledContent(tr("Total"), value: model.amount(onchain))
                    LabeledContent(tr("Confirmed"), value: model.amount(state.confirmed))
                    if model.hasVerifiedArk, !state.bitcoinAddress.isEmpty { CopyText(text: state.bitcoinAddress) }
                    if state.confirmed > 0 {
                        NavigationLink(tr("Withdraw to Bitcoin")) { ArkDepositWithdrawal() }
                    }
                }
            }
            if source == .bitcoin {
                TransferBitcoinConnection(connection: $connection, busy: $busy) { session in
                    coins = session.coins
                    selected.formIntersection(coins.map(\.id))
                    if rate.isEmpty, let fees = session.fees ?? model.fees { rate = String(fees.medium) }
                }
            }
            form
        }
        if !state.boards.isEmpty {
            Panel("Pending deposits") {
                ForEach(state.boards) { item in
                    Text(model.amount(item.amount))
                    CopyText(text: item.id)
                    Hint(item.vtxo)
                }
            }
        }
    }

    private func pending(_ item: ArkBoardRegistration) -> some View {
        Panel("Registered deposit") {
            Text(model.amount(item.amount, privateDisplay: false))
            CopyText(text: item.fundingAddress)
            CopyText(text: item.txid)
            LabeledContent(tr("Expiry block"), value: String(item.expiry))
            Hint("The transaction is registered. Check its status before retrying.", color: Ibis.amber)
            Button(tr("Retry broadcast")) { epoch = model.networkID; retry = true }
                .buttonStyle(ActionStyle()).disabled(model.status != .online)
            Button(tr("Discard local retry"), role: .destructive) { discard = true }
        }
    }

    @ViewBuilder private var form: some View {
        Panel("Board Bitcoin") {
            if state.onchain != nil {
                LabeledPicker("From", selection: $source) {
                    ForEach(Source.allCases, id: \.self) { Text(tr($0.rawValue)).tag($0) }
                }
            } else { Hint("Fund Ark from your Bitcoin wallet in one transaction.") }
            if state.boardMinimum > 0 {
                LabeledContent(tr("Minimum deposit"), value: model.amount(state.boardMinimum))
            }
            Toggle(tr("Max"), isOn: $maximum)
            if !maximum {
                BitcoinAmountField(amount: $amount, max: false, unit: model.preferences.layerUnit)
            }
            if source == .bitcoin {
                FeeSelector(value: $rate, estimates: connection?.fees)
                TransferCoinControl(coins: coins, rate: rate, selected: $selected)
                Field("Label", $label)
            }
            Button(tr("Review")) { prepare() }.buttonStyle(ActionStyle())
                .disabled(model.status != .online || (source == .bitcoin ? coins.isEmpty : state.confirmed == 0))
        }
    }

    private func prepare() {
        guard let wallet = model.ark, let record = model.current else { return }
        busy = true
        epoch = model.networkID
        Task {
            defer { busy = false }
            do {
                let sats = maximum ? nil : try model.preferences.layerUnit.parse(amount.replacingOccurrences(of: ",", with: "."))
                let feeRate = Double(rate.replacingOccurrences(of: ",", with: ".")) ?? 0
                let estimate = try await wallet.prepareBoard(record: record, amount: sats, rate: feeRate, selected: selected,
                                                              policy: model.preferences.coinPolicy, fromDeposit: source == .deposit)
                if wallet === model.ark { quote = estimate }
            } catch { if wallet === model.ark { model.report(error) } }
        }
    }

    private func review(_ plan: ArkBoardQuote) -> some View {
        Panel("Review deposit") {
            LabeledContent(tr("From"), value: tr(source.rawValue))
            LabeledContent(tr("Amount"), value: model.amount(plan.amount, privateDisplay: false))
            if let funding = plan.funding { CopyText(text: funding.address) }
            if let tx = plan.transaction, let fee = tx.fee {
                LabeledContent(tr("Bitcoin fee"), value: model.amount(fee, privateDisplay: false))
                DisclosureGroup(tr("Inputs")) { ForEach(tx.inputs, id: \.self) { CopyText(text: $0) } }
            } else { Hint("Bark calculates the Bitcoin network fee when it submits the deposit.") }
            LabeledContent(tr("Ark fee"), value: model.amount(plan.fee, privateDisplay: false))
            LabeledContent(tr("Estimated credit"), value: model.amount(plan.net, privateDisplay: false))
            LabeledContent(tr("Confirmations"), value: String(state.boardConfirmations))
            if source == .bitcoin, !label.trimmed.isEmpty { LabeledContent(tr("Label"), value: label.trimmed) }
            Button(tr("Board Bitcoin")) {
                model.authorize(spend: true) {
                    model.performArkAction(epoch: epoch) { wallet in
                        defer { quote = nil }
                        result = try await model.boardBitcoin(plan, wallet: wallet, label: label)
                    }
                }
            }.buttonStyle(ActionStyle()).disabled(epoch != model.networkID || model.status != .online)
            Button(tr("Edit")) { quote = nil }
        }
    }
}

private struct ArkDepositWithdrawal: View {
    @EnvironmentObject private var model: WalletModel
    @State private var address = ""
    @State private var amount = ""
    @State private var rate = ""
    @State private var confirm = false
    @State private var epoch = UUID()
    @State private var result: String?

    var body: some View {
        Page("Withdraw to Bitcoin") {
            if let result { Panel("Submitted") { CopyText(text: result) } }
            else {
                Panel {
                    LabeledContent(tr("Confirmed"), value: model.amount(model.arkState.confirmed))
                    Field("Bitcoin address", $address, multiline: true)
                    ScanButton(nfc: true) { address = String(decoding: $0, as: UTF8.self) }
                    BitcoinAmountField(amount: $amount, max: false, unit: model.preferences.layerUnit)
                    Field("Fee rate (sat/vB)", $rate, keyboard: .numberPad)
                    Hint("Bark selects the inputs and calculates the final network fee at submission.")
                }
                Button(tr("Withdraw")) { epoch = model.networkID; confirm = true }.buttonStyle(ActionStyle())
                    .disabled(model.status != .online || model.spending || amount.isEmpty || address.isEmpty || rate.isEmpty)
            }
        }
        .alert(tr("Confirm withdrawal"), isPresented: $confirm) {
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Withdraw"), role: .destructive) {
                model.authorize(spend: true) {
                    model.performArkAction(epoch: epoch) { wallet in
                        let sats = try model.preferences.layerUnit.parse(amount)
                        guard let fee = UInt64(rate) else { throw WalletError.invalidAmount }
                        result = try await wallet.withdrawDeposit(destination: address, amount: sats, rate: fee)
                    }
                }
            }
        } message: { Text("\(amount) \(model.preferences.layerUnit.rawValue)\n\(address)\n\(rate) sat/vB") }
    }
}
#endif
