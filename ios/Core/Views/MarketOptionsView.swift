#if os(iOS)
import SwiftUI

struct MarketOptionsView: View {
    @EnvironmentObject private var model: WalletModel
    var bitcoinFees = false

    var body: some View {
        Group {
            if bitcoinFees { feePanel }
            pricePanel
            if model.status == .online && (model.preferences.selectedPrice != .off ||
                (bitcoinFees && model.preferences.selectedFees != .off)) {
                Button(tr("Refresh prices and fees")) { model.refreshMarket(force: true) }
                    .buttonStyle(ActionStyle(filled: false))
            }
        }
        .onChange(of: MarketOptions(model.preferences)) { model.clearMarket() }
    }

    private var feePanel: some View {
        Panel("Fees") {
            LabeledPicker("Fee source", selection: model.preference(\.selectedFees)) {
                ForEach(FeeProvider.allCases, id: \.self) { Text(tr($0.title)).tag($0) }
            }
            if model.preferences.selectedFees == .custom {
                Field("Custom fee server", model.preference(\.feeURL), keyboard: .URL)
                ServiceURLHint(value: model.preferences.feeURL)
                Hint("Use the base URL of a server with a mempool-compatible fee API.")
            }
            if let fees = model.fees {
                LabeledContent(tr("Fast"), value: "\(fees.fast.formatted(.number.locale(model.preferences.locale))) sat/vB")
                LabeledContent(tr("Medium"), value: "\(fees.medium.formatted(.number.locale(model.preferences.locale))) sat/vB")
                LabeledContent(tr("Slow"), value: "\(fees.slow.formatted(.number.locale(model.preferences.locale))) sat/vB")
            } else if model.feeUnavailable { Hint("Fee estimates unavailable.", color: Ibis.amber) }
        }
    }

    private var pricePanel: some View {
        let source = model.preferences.selectedPrice
        return Panel("Fiat") {
            LabeledPicker("Price source", selection: model.preference(\.selectedPrice)) {
                ForEach(PriceProvider.allCases, id: \.self) { Text(tr($0.title)).tag($0) }
            }
            if source != .off {
                LabeledPicker("Currency", selection: model.preference(\.currency)) {
                    ForEach(source.currencies, id: \.self) { code in
                        Text(currencyTitle(code)).tag(code)
                    }
                }
                if source.supportsHistory {
                    Toggle(tr("Historical transaction values"), isOn: model.preference(\.historicalFiat))
                    if model.preferences.historicalFiat {
                        Hint("Historical prices are downloaded in bulk. Earlier transactions use the oldest available price.")
                        if source == .yadio { Hint("Yadio provides the last 365 days.") }
                    }
                }
                if let price = model.price {
                    LabeledContent("1 BTC", value: price.formatted(.currency(code: model.preferences.currency).locale(model.preferences.locale)))
                }
                if model.priceUnavailable { Hint("Price unavailable.", color: Ibis.amber) }
                if model.historyUnavailable { Hint("Historical prices unavailable.", color: Ibis.amber) }
                Hint("Prices refresh when you sync. The provider receives your currency choice.")
            }
        }.tint(Ibis.orange)
    }

    private func currencyTitle(_ code: String) -> String {
        let locale = model.preferences.locale
        guard let name = locale.localizedString(forCurrencyCode: code), name != code else { return code }
        return "\(code) · \(name)"
    }
}

struct ServiceURLHint: View {
    let value: String
    var body: some View {
        if (try? ServiceHost.base(value)) == nil {
            Hint("Enter an HTTPS, onion or loopback URL.", color: Ibis.amber)
        }
    }
}

struct ExplorerOptions: View {
    @EnvironmentObject private var model: WalletModel
    let rail: PaymentRail

    private var selected: Binding<ExplorerProvider> {
        switch rail {
        case .liquid: model.preference(\.selectedLiquidExplorer)
        case .ark: model.preference(\.selectedArkExplorer)
        default: model.preference(\.selectedExplorer)
        }
    }

    private var custom: Binding<String> {
        switch rail {
        case .liquid: model.preference(\.liquidExplorer)
        case .ark: model.preference(\.customArkExplorer)
        default: model.preference(\.explorer)
        }
    }

    var body: some View {
        Panel("Block explorer") {
            LabeledPicker(rail.rawValue, selection: selected) {
                ForEach(ExplorerProvider.allCases.filter { $0.rail == rail }, id: \.self) { option in
                    Text(tr(option.title)).tag(option)
                }
            }
            if selected.wrappedValue.custom {
                Field("Block explorer URL", custom, keyboard: .URL)
                ServiceURLHint(value: custom.wrappedValue)
            }
        }
    }
}
#endif
