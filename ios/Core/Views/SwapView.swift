#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

struct SideSwapSettings: View {
    @EnvironmentObject private var model: WalletModel

    var body: some View {
        Panel("SideSwap") {
            LabeledPicker("API connection", selection: Binding(get: { model.sideSwapRoute }, set: { value in
                model.profile.preferences.swapRoute = value
                model.save()
            })) {
                ForEach(SideSwapRoute.allCases, id: \.self) { Text(tr($0.title)).tag($0) }
            }
            .accessibilityIdentifier("swap.connection")
            .disabled(model.spending)
            Hint("SideSwap converts BTC and L-BTC. The provider receives your payout address and processes the deposit.")
            if model.sideSwapRoute == .tor {
                Hint("SideSwap requests use Tor. Bitcoin and Liquid use their own connection settings.")
            }
        }
    }
}

struct SwapView: View {
    @EnvironmentObject private var model: WalletModel
    @State private var terms: SideSwapTerms?
    @State private var amount = ""
    @State private var maximum = false
    @State private var rate = ""
    @State private var custom = false
    @State private var destination = ""
    @State private var label = ""
    @State private var selected = Set<String>()
    @State private var busy = false
    @State private var review: SwapReview?
    @State private var result: String?
    @State private var confirmingOrder = false
    @State private var showingHistory = false

    private var direction: SwapDirection { model.rail == .liquid ? .pegOut : .pegIn }
    private var unit: AmountUnit { direction == .pegIn ? model.preferences.unit : model.preferences.layerUnit }
    private var automaticDestination: Bool {
        guard let wallet = model.current else { return false }
        return model.availableRails.contains(direction.payout) ||
            direction == .pegIn && wallet.source.recovery?.format == .bip39 && model.preferences.allows(.liquid)
    }
    private var live: Bool { model.status == .online && model.sideSwapRoute != .disabled }

    var body: some View {
        Page("Swap") {
            if let result {
                Panel("Funding submitted") {
                    CopyText(text: result)
                    Hint("Check the swap history for deposit confirmations and the provider’s payout.")
                    Button(tr("Swap history")) { self.result = nil; showingHistory = true }
                    Button(tr("Done")) { model.home() }
                }
            } else if let review {
                SwapReviewPanel(plan: review, onEdit: { self.review = nil }, onChange: { self.review = $0 },
                                onSent: { self.review = nil; result = $0 })
            } else {
                if model.current?.swaps?.isEmpty == false {
                    Button { showingHistory.toggle() } label: {
                        MenuRow(title: showingHistory ? "New swap" : "Swap history",
                                icon: showingHistory ? "plus.circle" : "clock.arrow.circlepath")
                    }
                }
                if showingHistory { history }
                else {
                    if model.sideSwapRoute == .disabled { SideSwapSettings() }
                    directionPanel
                    if model.status != .online { LayerConnectButton() }
                    if live {
                        if let terms { form(terms) }
                        else {
                            Button(tr("Get rates and limits")) { loadTerms() }.buttonStyle(ActionStyle())
                                .accessibilityIdentifier("swap.rates")
                        }
                    }
                }
            }
            if busy || model.spending { ProgressView() }
        }
        .onAppear { selected = model.selectedCoins }
        .onChange(of: model.networkID) { terms = nil; review = nil }
        .onChange(of: model.sideSwapRoute) { terms = nil; review = nil }
        .disabled(busy || model.spending)
        .alert(tr("Request a deposit address?"), isPresented: $confirmingOrder) {
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Review")) { if let terms { prepare(terms) } }
        } message: { Text(tr("This sends your payout address to SideSwap. You will review the funding transaction before signing.")) }
    }

    private var directionPanel: some View {
        Panel("SideSwap") {
            HStack {
                Text(direction.title).font(Ibis.font(22, .bold))
                Spacer()
                if model.availableRails.contains(direction.payout) {
                    Button { switchDirection() } label: { Image(systemName: "arrow.left.arrow.right") }
                        .accessibilityLabel(tr("Reverse direction")).accessibilityIdentifier("swap.reverse")
                }
            }
            LabeledContent(tr("API connection"), value: tr(model.sideSwapRoute.title))
            if !automaticDestination { Hint("Enter a payout address from the destination wallet.") }
            else if !model.availableRails.contains(direction.payout) {
                Hint("Enable Liquid in Layer 2 Options to track payouts here.")
            }
        }
    }

    @ViewBuilder private func form(_ terms: SideSwapTerms) -> some View {
        Panel("You send") {
            LabeledContent(tr("Minimum"), value: "\(terms.minimum) sats")
            if let hot = terms.hotBalance { LabeledContent(tr("Hot wallet balance"), value: "\(hot) sats") }
            LabeledContent(tr("Service fee"), value: model.preferences.displayPercent(terms.percent / 100))
            Button(tr("Update rates")) { loadTerms() }
            Toggle(tr("Max"), isOn: $maximum)
            if !maximum {
                BitcoinAmountField(amount: $amount, max: false, unit: unit)
            }
            Field("Fee rate (sat/vB)", $rate, keyboard: .decimalPad)
            coinSelection
        }
        Panel("You receive") {
            if automaticDestination { Toggle(tr("Use a different address"), isOn: $custom) }
            if custom || !automaticDestination {
                Field(direction == .pegIn ? "Liquid address" : "Bitcoin address", $destination, multiline: true)
                ScanButton(nfc: true) { data in
                    let raw = String(decoding: data, as: UTF8.self)
                    if let request = try? PaymentRequest.parse(raw), request.rail == direction.payout,
                       request.payjoin == nil, request.amount == nil,
                       request.assetID == nil || request.assetID == LiquidAsset.bitcoin {
                        destination = request.destination
                    } else { destination = raw }
                }
            } else { LabeledContent(tr("Wallet"), value: model.current?.name ?? "") }
            Field("Label", $label)
            if !maximum, let sats = try? unit.parse(amount), let quote = try? terms.quote(amount: sats) {
                SwapBreakdown(quote: quote)
            }
        }
        Button(tr("Review")) { confirmingOrder = true }.buttonStyle(ActionStyle())
            .disabled((!maximum && (try? unit.parse(amount)) ?? 0 < terms.minimum) ||
                      ((custom || !automaticDestination) && destination.trimmed.isEmpty) ||
                      (model.preferences.coinPolicy.requireSelection && selected.isEmpty))
    }

    @ViewBuilder private var coinSelection: some View {
        let fee = Double(rate.replacingOccurrences(of: ",", with: "."))
        let control = model.coinControl(forSwap: true, rate: fee)
        DisclosureGroup(tr("Coin control") + " · \(selected.count)") {
            CoinControlPanel(control: control, rail: model.rail, selected: $selected)
        }
    }

    private var history: some View {
        ForEach(model.swapHistory) { order in
            SwapHistoryCard(order: order, onResume: {
                perform { review = try await model.resumeSwap(order) }
            })
        }
    }

    private func switchDirection() {
        let target = direction.payout
        guard model.availableRails.contains(target) else { return }
        do {
            try model.activate(rail: target)
            model.home()
            model.navigate(.swap)
        } catch { model.report(error) }
    }

    private func loadTerms() {
        perform {
            let epoch = model.networkID
            let route = model.sideSwapRoute
            let result = try await model.withSwapClient { try await $0.terms(direction) }
            guard model.networkID == epoch, route == model.sideSwapRoute else { return }
            terms = result
            if rate.isEmpty { rate = String(result.suggestedFundingRate) }
        }
    }

    private func prepare(_ terms: SideSwapTerms) {
        perform {
            let sats = maximum ? nil : try unit.parse(amount)
            guard let fee = Double(rate.replacingOccurrences(of: ",", with: ".")), fee.isFinite,
                  (direction == .pegIn ? 0.1...100_000.0 : 0.1...25.0).contains(fee) else {
                throw WalletError.invalidAmount
            }
            let payout = custom || !automaticDestination ? destination : ""
            let request = SwapRequest(direction: direction, amount: sats, rate: fee, selected: selected,
                                      destination: payout, label: label)
            review = try await model.prepareSwap(request, terms: terms)
        }
    }

    private func perform(_ work: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await work() }
            catch { model.report(error as? WalletError ?? WalletError.network) }
        }
    }
}

struct SwapBreakdown: View {
    let quote: SideSwapQuote

    var body: some View {
        LabeledContent(tr("Service fee"), value: "\(quote.service) sats")
        LabeledContent(tr("Payout network fee"), value: "\(quote.payoutFee) sats")
        LabeledContent(tr("Estimated credit"), value: "\(quote.credit) sats").font(Ibis.font(17, .semibold))
        if let fast = quote.withinHotBalance {
            if quote.direction == .pegIn { Hint(fast ? "About 2 Bitcoin confirmations" : "About 102 Bitcoin confirmations") }
            else { Hint(fast ? "About 2 Liquid confirmations" : "About 20–30 minutes") }
        }
    }
}
#endif
