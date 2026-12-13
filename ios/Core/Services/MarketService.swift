#if os(iOS)
import SwiftUI

struct MarketOptions: Equatable {
    let source: FeeProvider
    let customFees: String
    let market: FiatMarket
    let history: Bool

    init(_ preferences: Preferences) {
        source = preferences.selectedFees
        customFees = preferences.feeURL.trimmed
        market = preferences.market
        history = preferences.historicalFiat && market.source.supportsHistory
    }
}

extension WalletModel {
    /// Auxiliary requests inherit the current network's Tor choice, even with an HTTPS provider.
    var serviceUsesTor: Bool {
        if preferences.tor || current?.node?.needsTor == true { return true }
        if rail == .ark, (try? ArkEsploraPlan(preferences).onion) == true { return true }
        let selected = rail == .liquid ? preferences.liquidServer : preferences.bitcoinServer
        if rail == .liquid && preferences.liquidTor { return true }
        return selected?.onion == true || selected?.useTor == true || server?.route.proxy != nil
    }

    func clearMarket() {
        marketTask?.cancel()
        marketTask = nil
        quoteTask?.cancel()
        quoteTask = nil
        marketOptions = nil
        feesUpdated = nil
        priceUpdated = nil
        price = nil
        fees = nil
        historyPrices = nil
        feeUnavailable = false
        priceUnavailable = false
        historyUnavailable = false
    }

    func refreshMarket(force: Bool = false) {
        guard status == .online, !lockedWallet else { return }
        let options = MarketOptions(preferences)
        if marketOptions != options {
            clearMarket()
            marketOptions = options
        }
        // Only a successful result starts the 60-second deduplication
        // window. A failed request can retry on the very next sync.
        func shouldFetch(_ task: Task<Void, Never>?, since updated: ContinuousClock.Instant?) -> Bool {
            if force { return true }
            guard task == nil else { return false }
            guard let updated else { return true }
            return updated.duration(to: .now) >= .seconds(60)
        }
        let epoch = networkID
        let tor = serviceUsesTor
        let backend = server
        if options.source != .off && shouldFetch(marketTask, since: feesUpdated) {
            marketTask?.cancel()
            marketTask = Task {
                defer { if !Task.isCancelled { marketTask = nil } }
                let rates: FeeEstimates?
                do {
                    if options.source == .electrum {
                        rates = try await backend?.fees()
                    } else if let url = try options.source.service(custom: options.customFees) {
                        let scoped = OnionRouter()
                        do {
                            let route = try await scoped.route(tor: tor || url.host?.lowercased().hasSuffix(".onion") == true)
                            try Task.checkCancellation()
                            rates = try await FeeEstimates.fetch(from: url, route: route)
                            await scoped.stop()
                        } catch {
                            await scoped.stop()
                            throw error
                        }
                    } else { rates = nil }
                } catch { rates = nil }
                guard !Task.isCancelled, epoch == networkID, options == MarketOptions(preferences) else { return }
                fees = rates
                feesUpdated = rates == nil ? nil : .now
                feeUnavailable = rates == nil
            }
        }
        let market = options.market
        guard market.source != .off, shouldFetch(quoteTask, since: priceUpdated) else { return }
        quoteTask?.cancel()
        quoteTask = Task {
            defer { if !Task.isCancelled { quoteTask = nil } }
            let scoped = OnionRouter()
            do {
                let route = try await scoped.route(tor: tor || market.source == .mempoolOnion)
                try Task.checkCancellation()
                let result = try? await market.current(route: route)
                guard !Task.isCancelled, epoch == networkID, options == MarketOptions(preferences) else {
                    await scoped.stop()
                    return
                }
                price = result
                priceUpdated = result == nil ? nil : .now
                priceUnavailable = result == nil
                guard options.history else { await scoped.stop(); return }
                if let previous = historyPrices, previous.market == market,
                   Date().timeIntervalSince(previous.received) < 86400 { await scoped.stop(); return }
                let series = try? await market.series(route: route)
                await scoped.stop()
                guard !Task.isCancelled, epoch == networkID, options == MarketOptions(preferences) else { return }
                historyPrices = series
                historyUnavailable = series == nil
            } catch {
                await scoped.stop()
                guard !Task.isCancelled, epoch == networkID else { return }
                price = nil
                priceUpdated = nil
                priceUnavailable = true
            }
        }
    }

    func fiat(_ sats: UInt64, at date: Date? = nil) -> String? {
        guard !preferences.hidden, preferences.selectedPrice != .off, sparkToken == nil,
              rail != .liquid || liquidAsset == LiquidAsset.bitcoin else { return nil }
        let rate: Double?
        if let date {
            guard preferences.historicalFiat, let historyPrices, historyPrices.market == preferences.market else { return nil }
            rate = historyPrices.price(at: date)
        } else { rate = price }
        guard let rate else { return nil }
        let amount = Double(sats) / 100_000_000 * rate
        guard amount.isFinite else { return nil }
        return amount.formatted(.currency(code: preferences.market.currency).locale(preferences.locale))
    }

    func fiat(for item: Activity) -> String? {
        guard item.token == nil, !item.failed, item.rail != .liquid || item.asset == LiquidAsset.bitcoin,
              let date = item.timestamp, !item.pending else { return nil }
        return fiat(item.delta.magnitude, at: date)
    }
}
#endif
