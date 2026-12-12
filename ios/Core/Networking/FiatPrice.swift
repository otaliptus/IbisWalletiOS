import Foundation

/// Currency support follows the provider lists bundled with the Android wallet.
enum PriceProvider: String, CaseIterable {
    case off = "OFF", mempool = "MEMPOOL_SPACE", mempoolOnion = "MEMPOOL_ONION"
    case coinGecko = "COINGECKO", yadio = "YADIO"

    init(setting: String) {
        switch setting {
        case "mempool.space": self = .mempool
        case "CoinGecko": self = .coinGecko
        case "Yadio": self = .yadio
        default: self = PriceProvider(rawValue: setting) ?? .off
        }
    }

    var title: String {
        switch self {
        case .off: "Disabled"
        case .mempool: "mempool.space"
        case .mempoolOnion: "mempool.space (Tor)"
        case .coinGecko: "CoinGecko"
        case .yadio: "Yadio"
        }
    }

    var supportsHistory: Bool { self == .mempool || self == .mempoolOnion || self == .yadio }

    var currencies: [String] {
        switch self {
        case .off: []
        case .mempool, .mempoolOnion: ["USD", "EUR", "GBP", "CAD", "CHF", "AUD", "JPY"]
        case .coinGecko: Self.geckoCurrencies
        case .yadio: Self.yadioCurrencies
        }
    }

    private static let geckoCurrencies = """
        USD EUR GBP CAD CHF AUD JPY AED AMD ARS BAM BDT BHD BMD BRL CLP COP CRC CZK DKK DOP GEL GTQ HKD HNL
        HUF ILS INR KES KWD LBP LKR MMK MXN MYR NGN NOK NZD PEN PHP PKR PLN RON SAR SEK SGD SVC THB TRY UAH
        VEF VND XDR ZAR ZMW
        """.split(whereSeparator: \.isWhitespace).map(String.init)

    private static let yadioCurrencies = """
        AED ALL AMD ANG AOA ARS AUD AWG AZN BAM BBD BDT BHD BIF BMD BND BOB BRL BSD BTN BWP BYN BZD CAD CDF CHF
        CLP CNY COP CRC CUP CVE CZK DJF DKK DOP DZD EGP ERN ETB EUR FKP GBP GEL GGP GHS GIP GMD GNF GTQ HKD HNL
        HUF IDR ILS IMP INR IQD IRR IRT ISK JEP JMD JOD JPY KES KGS KMF KRW KWD KYD KZT LBP LKR LSL MAD MDL MGA
        MLC MNT MOP MRU MWK MXN MYR MZN NAD NGN NIO NOK NPR NZD OMR PAB PEN PHP PKR PLN PYG QAR RON RSD RUB RWF
        SAR SDG SEK SGD SHP SLE SYP SZL THB TJS TMT TND TRY TTD TWD TZS UAH UGX USD UYU UZS VES VND XAF XCD XCG
        XOF XPF YER ZAR ZMW
        """.split(whereSeparator: \.isWhitespace).map(String.init)
}

extension Preferences {
    var selectedPrice: PriceProvider {
        get { PriceProvider(setting: priceSource) }
        set {
            priceSource = newValue.rawValue
            currency = FiatMarket(source: newValue, currency: currency).currency
            if !newValue.supportsHistory { historicalFiat = false }
        }
    }

    var market: FiatMarket { FiatMarket(source: selectedPrice, currency: currency) }
}

struct FiatMarket: Equatable {
    let source: PriceProvider
    let currency: String

    init(source: PriceProvider, currency: String) {
        self.source = source
        let code = currency.uppercased()
        self.currency = source.currencies.contains(code) ? code : "USD"
    }

    func endpoint(historical: Bool) throws -> URL {
        let path: String
        switch source {
        case .off: throw WalletError.offline
        case .mempool, .mempoolOnion:
            let base = source == .mempool ? ServiceHost.mempool : ServiceHost.mempoolOnion
            path = base + (historical ? "/api/v1/historical-price?currency=\(currency)" : "/api/v1/prices")
        case .coinGecko:
            guard !historical else { throw WalletError.unavailable }
            path = "https://api.coingecko.com/api/v3/simple/price?ids=bitcoin&vs_currencies=\(currency.lowercased())"
        case .yadio:
            path = "https://api.yadio.io/" + (historical ? "hist/365/\(currency)" : "rate/\(currency)/BTC")
        }
        guard let url = URL(string: path) else { throw WalletError.network }
        return url
    }

    func price(from data: Data) throws -> Double {
        let value: Double?
        let decoder = JSONDecoder()
        switch source {
        case .off: throw WalletError.offline
        case .coinGecko:
            value = try decoder.decode([String: [String: Double]].self, from: data)["bitcoin"]?[currency.lowercased()]
        case .yadio:
            struct Quote: Decodable { let rate: Double }
            value = try decoder.decode(Quote.self, from: data).rate
        case .mempool, .mempoolOnion:
            value = try decoder.decode([String: Double].self, from: data)[currency]
        }
        guard let value, value.isFinite, value > 0 else { throw WalletError.network }
        return value
    }

    func current(route: Route) async throws -> Double {
        let request = try URLRequest(url: endpoint(historical: false))
        return try await price(from: WalletHTTP(route: route).data(request))
    }

    /// Download the entire series so a provider never receives transaction IDs or dates.
    func series(route: Route) async throws -> PriceSeries {
        let request = try URLRequest(url: endpoint(historical: true))
        let data = try await WalletHTTP(route: route).data(request, limit: 32 * 1024 * 1024)
        try Task.checkCancellation()
        return try PriceSeries(market: self, data: data)
    }
}

struct PriceSeries {
    struct Point {
        let time: Double
        let value: Double
    }

    let market: FiatMarket
    let received = Date()
    private let points: [Point]

    init(market: FiatMarket, data: Data) throws {
        self.market = market
        let rows: [[String: Any]]
        let json = try JSONSerialization.jsonObject(with: data)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "MM/dd/yyyy"
        switch market.source {
        case .mempool, .mempoolOnion:
            rows = (json as? [String: Any])?["prices"] as? [[String: Any]] ?? []
        case .yadio: rows = json as? [[String: Any]] ?? []
        default: throw WalletError.unavailable
        }
        func positive(_ value: Any?) -> Double? {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue.isFinite, number.doubleValue > 0 else { return nil }
            return number.doubleValue
        }
        var values = [Point]()
        for row in rows {
            if market.source == .yadio {
                guard let date = row["date"] as? String, let day = formatter.date(from: date),
                      day.timeIntervalSince1970 > 0, let price = positive(row["avg24h"]) else { continue }
                values.append(Point(time: day.timeIntervalSince1970, value: price))
            } else if let time = positive(row["time"]), let price = positive(row[market.currency]) {
                values.append(Point(time: time, value: price))
            }
        }
        guard !values.isEmpty else { throw WalletError.network }
        points = values.sorted { $0.time < $1.time }
    }

    func price(at date: Date) -> Double? {
        let time = date.timeIntervalSince1970
        guard time.isFinite, time > 0 else { return nil }
        var lower = 0
        var upper = points.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if points[middle].time <= time { lower = middle + 1 }
            else { upper = middle }
        }
        // Android uses the earliest available quote for dates preceding the series.
        return points[max(0, lower - 1)].value
    }
}
