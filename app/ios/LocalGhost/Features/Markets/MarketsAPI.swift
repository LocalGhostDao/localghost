import Foundation

// CRYPTO AND A COIN'S PAGE, from what the box keeps: Coinbase's hourly rank list with the box's
// own blended prices (`/v1/rates`, `/v1/rates/fast`), a week of hourly closes per coin for the
// rows' lines (`/v1/rates/sparks`), one coin's page (`/v1/coins/info`) and its price series
// (`/v1/rates/series`).

nonisolated struct CoinRank: Decodable, Sendable, Equatable {
  let rank: Int
  let symbol: String
  let name: String
  let priceUsd: Double
  let marketCap: Double
  let change24: Double
  let supply: Double
}

/// The parts of `/v1/rates` CRYPTO reads (Home reads the rest as HomeRates).
nonisolated struct CryptoRates: Decodable, Sendable, Equatable {
  let index: [String: HomeRateRow]
  let ranks: [CoinRank]
  let ranksAt: Int64
  let market: HomeMarket?

  private enum CodingKeys: String, CodingKey { case index, ranks, ranksAt, market }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    index = try values.decodeIfPresent([String: HomeRateRow].self, forKey: .index) ?? [:]
    ranks = try values.decodeIfPresent([CoinRank].self, forKey: .ranks) ?? []
    ranksAt = try values.decodeIfPresent(Int64.self, forKey: .ranksAt) ?? 0
    market = try values.decodeIfPresent(HomeMarket.self, forKey: .market)
  }
}

nonisolated struct CoinSparks: Decodable, Sendable {
  let sparks: [String: [Double]]

  private enum CodingKeys: String, CodingKey { case sparks }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    sparks = try values.decodeIfPresent([String: [Double]].self, forKey: .sparks) ?? [:]
  }
}

nonisolated struct CoinMarket: Decodable, Sendable, Equatable, Identifiable {
  let exchange: String
  let quote: String
  let price: Double
  let usd: Double
  let volume: Double
  let ageS: Int64
  let weight: Double
  /// Why the box left it out of the price ("" when it counted).
  let out: String

  var id: String { "\(exchange)/\(quote)" }

  private enum CodingKeys: String, CodingKey { case exchange, quote, price, usd, volume, ageS, weight, out }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    exchange = try values.decodeIfPresent(String.self, forKey: .exchange) ?? ""
    quote = try values.decodeIfPresent(String.self, forKey: .quote) ?? ""
    price = try values.decodeIfPresent(Double.self, forKey: .price) ?? 0
    usd = try values.decodeIfPresent(Double.self, forKey: .usd) ?? 0
    volume = try values.decodeIfPresent(Double.self, forKey: .volume) ?? 0
    ageS = try values.decodeIfPresent(Int64.self, forKey: .ageS) ?? 0
    weight = try values.decodeIfPresent(Double.self, forKey: .weight) ?? 0
    out = try values.decodeIfPresent(String.self, forKey: .out) ?? ""
  }
}

nonisolated struct CoinPage: Decodable, Sendable, Equatable {
  let symbol: String
  let name: String
  let rank: Int
  let description: String
  let website: String
  let written: String
  let writtenFrom: String
  let writtenAt: Int64
  let listPrice: Double
  let marketCap: Double
  let supply: Double
  let volume24: Double
  let change24: Double
  let index: HomeRateRow?
  let markets: [CoinMarket]

  private enum CodingKeys: String, CodingKey {
    case symbol, name, rank, description, website, written, writtenFrom, writtenAt
    case listPrice, marketCap, supply, volume24, change24, index, markets
  }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    symbol = try values.decodeIfPresent(String.self, forKey: .symbol) ?? ""
    name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
    rank = try values.decodeIfPresent(Int.self, forKey: .rank) ?? 0
    description = try values.decodeIfPresent(String.self, forKey: .description) ?? ""
    website = try values.decodeIfPresent(String.self, forKey: .website) ?? ""
    written = try values.decodeIfPresent(String.self, forKey: .written) ?? ""
    writtenFrom = try values.decodeIfPresent(String.self, forKey: .writtenFrom) ?? ""
    writtenAt = try values.decodeIfPresent(Int64.self, forKey: .writtenAt) ?? 0
    listPrice = try values.decodeIfPresent(Double.self, forKey: .listPrice) ?? 0
    marketCap = try values.decodeIfPresent(Double.self, forKey: .marketCap) ?? 0
    supply = try values.decodeIfPresent(Double.self, forKey: .supply) ?? 0
    volume24 = try values.decodeIfPresent(Double.self, forKey: .volume24) ?? 0
    change24 = try values.decodeIfPresent(Double.self, forKey: .change24) ?? 0
    index = try values.decodeIfPresent(HomeRateRow.self, forKey: .index)
    markets = try values.decodeIfPresent([CoinMarket].self, forKey: .markets) ?? []
  }
}

nonisolated struct PricePoint: Decodable, Sendable, Equatable {
  let ts: Int64
  let c: Double
}

nonisolated struct PriceSeries: Decodable, Sendable {
  let points: [PricePoint]

  private enum CodingKeys: String, CodingKey { case points }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    points = (try values.decodeIfPresent([PricePoint].self, forKey: .points) ?? []).filter { $0.c > 0 }
  }
}

/// A coin's close a day, back through the years, oldest first.
nonisolated struct DailyCloses: Decodable, Sendable {
  private nonisolated struct Close: Decodable, Sendable { let day: String; let close: Double }
  let points: [PricePoint]
  private enum CodingKeys: String, CodingKey { case days }

  init(from decoder: Decoder) throws {
    let rows: [Close] = try decoder.container(keyedBy: CodingKeys.self).many(.days)
    points = rows.compactMap { row in
      guard row.close > 0, let at = try? Date(row.day + "T00:00:00Z", strategy: .iso8601) else { return nil }
      return PricePoint(ts: Int64(at.timeIntervalSince1970), c: row.close)
    }.sorted { $0.ts < $1.ts }
  }
}

/// How far back a coin's line goes, and at what step.
nonisolated enum PriceRange: String, CaseIterable, Sendable {
  case day = "1D"
  case week = "1W"
  case month = "1M"
  case year = "1Y"
  case all = "ALL"

  var resolution: String { self == .day ? "1m" : "1h" }
  var hours: Int {
    switch self {
    case .day: 24
    case .week: 168
    case .month: 720
    case .year, .all: 0
    }
  }

  /// Read from the box's daily closes instead, this many days back; 0 for the finer series.
  var days: Int { self == .year ? 365 : self == .all ? 5000 : 0 }
}

extension BoxRequesting {
  func cryptoRates() async throws -> CryptoRates {
    try await getJSON("/v1/rates")
  }

  func fastRates() async throws -> HomeFastRates {
    try await getJSON("/v1/rates/fast")
  }

  func coinSparks() async throws -> [String: [Double]] {
    let answer: CoinSparks = try await getJSON("/v1/rates/sparks")
    return answer.sparks
  }

  func coinPage(_ symbol: String) async throws -> CoinPage {
    try await getJSON(BoxPath.make("/v1/coins/info", [("symbol", symbol)]))
  }

  func priceSeries(_ symbol: String, range: PriceRange) async throws -> [PricePoint] {
    if range.days > 0 {
      let closes: DailyCloses = try await getJSON(BoxPath.make("/v1/rates/history", [("code", symbol), ("days", String(range.days))]))
      return closes.points
    }
    let answer: PriceSeries = try await getJSON(BoxPath.make(
      "/v1/rates/series", [("code", symbol), ("res", range.resolution), ("hours", String(range.hours))]
    ))
    return answer.points
  }

  func newsStories() async throws -> HomeNews {
    try await getJSON("/v1/news?since=0")
  }
}

/// Numbers as Home writes them, for the screens Home opens.
nonisolated enum MarketWords {
  private static let british = Locale(identifier: "en_GB")

  static func money(_ value: Double) -> String {
    switch value {
    case ...0: "0"
    case ..<1: String(format: "%.4f", locale: british, value)
    case ..<1_000: String(format: "%.2f", locale: british, value)
    default: value.formatted(.number.precision(.fractionLength(0)).locale(british))
    }
  }

  static func change(_ value: Double?) -> String {
    guard let value else { return "" }
    return String(format: "%+.1f%%", locale: british, value)
  }

  /// 1.2T, 340B, 12M: a cap or a volume.
  static func big(_ value: Double) -> String {
    switch value {
    case 1e12...: String(format: "%.2fT", locale: british, value / 1e12)
    case 1e9...: String(format: "%.1fB", locale: british, value / 1e9)
    case 1e6...: String(format: "%.1fM", locale: british, value / 1e6)
    case 1e3...: String(format: "%.1fK", locale: british, value / 1e3)
    default: String(format: "%.0f", locale: british, value)
    }
  }
}
