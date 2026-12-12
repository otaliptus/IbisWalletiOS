#if os(iOS)
import SwiftUI

/// The same Bitcoin destination controls are used for both provider withdrawals.
/// Each provider keeps its own fee calculation, confirmation and submission path.
struct LayerWithdrawalView: View {
    private enum Review {
        case spark(SparkReview, UInt64, UInt64)
        case ark(ArkTransfer)

        var amount: UInt64 {
            switch self {
            case .spark(_, let sats, _): sats
            case .ark(let plan): plan.amount
            }
        }

        var fee: UInt64 {
            switch self {
            case .spark(_, _, let fee): fee
            case .ark(let plan): plan.fee
            }
        }
    }

    @EnvironmentObject private var model: WalletModel
    @State private var custom = false
    @State private var address = ""
    @State private var amount = ""
    @State private var maximum = false
    @State private var label = ""
    @State private var speed = SparkSpeed.fast
    @State private var busy = false
    @State private var epoch = UUID()
    @State private var target: BitcoinTransferTarget?
    @State private var review: Review?
    @State private var result: String?
    private var spark: Bool { model.rail == .spark }
    private var available: UInt64 { spark ? model.sparkState.available : model.arkState.available }

    var body: some View {
        Group {
            if let result {
                Panel("Submitted") {
                    CopyText(text: result)
                    if !custom { Hint("Connect your Bitcoin wallet to check the settlement.") }
                    Button(tr("Done")) { model.home() }.buttonStyle(ActionStyle())
                }
            } else if let target, let review {
                confirmation(target, review: review)
            } else {
                if !model.status.active { LayerConnectButton() }
                form
            }
            if busy || model.spending { ProgressView() }
        }
        .disabled(busy || model.spending)
        .onChange(of: model.networkID) { _, _ in review = nil; target = nil }
    }

    private var form: some View {
        Panel("Withdraw to Bitcoin") {
            LabeledContent(tr("Available"), value: model.amount(available))
            Toggle(tr("Max"), isOn: $maximum).accessibilityIdentifier("withdraw.maximum")
            if !maximum {
                BitcoinAmountField(amount: $amount, max: false, unit: model.preferences.layerUnit)
            }
            Toggle(tr("Custom destination"), isOn: $custom).accessibilityIdentifier("withdraw.custom")
            if custom {
                Field("Bitcoin address", $address, multiline: true)
                ScanButton(nfc: true) { data in address = String(decoding: data, as: UTF8.self) }
            } else { Hint("Receive at an unused address in this Bitcoin wallet.") }
            if spark {
                LabeledPicker("Confirmation speed", selection: $speed) {
                    ForEach(SparkSpeed.allCases, id: \.self) { Text(tr($0.rawValue)).tag($0) }
                }
            }
            Field("Label", $label)
            Button(tr("Review")) { prepare() }.buttonStyle(ActionStyle())
                .disabled(model.status != .online || available == 0 || (!maximum && amount.isEmpty)
                          || (custom && address.trimmed.isEmpty))
        }
    }

    private func confirmation(_ destination: BitcoinTransferTarget, review: Review) -> some View {
        Panel("Review transfer") {
            LabeledContent(tr("From"), value: model.rail.rawValue)
            LabeledContent(tr("To"), value: tr(destination.index == nil ? "Custom destination" : "Bitcoin wallet"))
            CopyText(text: destination.address)
            LabeledContent(tr("Receive"), value: model.amount(review.amount, privateDisplay: false))
            LabeledContent(tr("Fee"), value: model.amount(review.fee, privateDisplay: false))
            if case let .spark(plan, _, _) = review {
                DisclosureGroup(tr("Confirmation speed")) {
                    ForEach(SparkSpeed.allCases, id: \.self) { option in
                        if let fee = plan.speeds[option] {
                            LabeledContent(tr(option.rawValue), value: model.amount(fee, privateDisplay: false))
                        }
                    }
                }
                if let expiry = plan.expires { LabeledContent(tr("Expiry"), value: model.preferences.displayDate(expiry, time: true)) }
            }
            if !label.trimmed.isEmpty { LabeledContent(tr("Label"), value: label.trimmed) }
            Button(tr("Confirm transfer")) {
                model.authorize(spend: true) { submit(destination, review: review) }
            }.buttonStyle(ActionStyle()).disabled(model.status != .online || model.networkID != epoch)
            Button(tr("Edit")) { self.review = nil; target = nil }.buttonStyle(ActionStyle(filled: false))
        }
    }

    private func prepare() {
        guard !busy, let current = model.current else { return }
        busy = true
        epoch = model.networkID
        let expected = epoch
        Task {
            defer { busy = false }
            do {
                let sats = maximum ? nil : try model.preferences.layerUnit.parse(amount.replacingOccurrences(of: ",", with: "."))
                let destination = try BitcoinTransferTarget(record: current, custom: custom ? address : nil, amount: sats)
                let quote: Review
                if spark, let wallet = model.spark {
                    let recipient = SparkRecipient(destination: destination.address, amount: sats.map(String.init), drain: maximum)
                    let plan = try await wallet.prepare([recipient], token: nil, speed: speed)
                    guard plan.method == "Bitcoin", let value = plan.recipients.first?.amount,
                          let credit = UInt64(value), let fee = UInt64(plan.fee), credit > 0, credit <= available,
                          fee <= available - credit else { throw WalletError.insufficientFunds }
                    quote = .spark(plan, credit, fee)
                } else if !spark, let wallet = model.ark {
                    if maximum { quote = try await .ark(wallet.offboard(destination: destination.address, ids: [])) }
                    else {
                        let recipient = Recipient(address: destination.address, amount: sats)
                        quote = try await .ark(wallet.prepare(recipient, maximum: false, comment: ""))
                    }
                } else { throw WalletError.offline }
                guard expected == model.networkID, current.id == model.current?.id else { return }
                target = destination
                review = quote
            } catch { if expected == model.networkID { model.report(error) } }
        }
    }

    private func submit(_ target: BitcoinTransferTarget, review: Review) {
        self.review = nil
        switch review {
        case .spark(let plan, _, _):
            model.performSparkAction(epoch: epoch) { wallet in
                result = try await model.withdrawSpark(plan, to: target, wallet: wallet, label: label)
            }
        case .ark(let plan):
            model.performArkAction(epoch: epoch) { wallet in
                result = try await model.withdrawArk(plan, to: target, wallet: wallet, label: label)
            }
        }
    }
}
#endif
