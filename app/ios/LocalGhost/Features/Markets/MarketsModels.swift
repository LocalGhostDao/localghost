import Foundation
import Observation

/// One row of CRYPTO: the rank list's coin with the box's own price when it has one.
nonisolated struct CryptoRow: Identifiable, Equatable, Sendable {
  let rank: Int
  let symbol: String
  let name: String
  let price: Double
  let change: Double?
  let marketCap: Double

  var id: String { "\(symbol)#\(rank)" }
}

@MainActor
@Observable
final class CryptoModel {
  private(set) var rates: CryptoRates?
  private(set) var fast: HomeFastRates?
  private(set) var sparks: [String: [Double]] = [:]
  private(set) var load: BoxListLoad = .loading

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting

  init(client: @escaping @MainActor () throws -> any BoxRequesting) {
    self.client = client
  }

  /// The first hundred of the rank list, each priced by the box's fast lane, else its minute
  /// blend, else the list's own price (Android's HomeText.merge).
  var rows: [CryptoRow] {
    guard let rates else { return [] }
    return rates.ranks.sorted { $0.rank < $1.rank }.prefix(100).map { coin in
      let symbol = coin.symbol.uppercased()
      let live = fast?.index[symbol].flatMap { $0.price > 0 ? $0 : nil }
        ?? rates.index[symbol].flatMap { $0.price > 0 ? $0 : nil }
      return CryptoRow(
        rank: coin.rank, symbol: symbol, name: coin.name,
        price: live?.price ?? coin.priceUsd,
        change: live?.change ?? coin.change24,
        marketCap: coin.marketCap
      )
    }
  }

  /// "CRYPTO50 1234.5 +0.4%".
  var marketLine: String {
    guard let market = rates?.market, market.value > 0 else { return "" }
    return "\(market.code) \(String(format: "%.1f", locale: Locale(identifier: "en_GB"), market.value)) \(MarketWords.change(market.dayChange))"
  }

  func refresh() async {
    if rates == nil { load = .loading }
    do {
      let box = try client()
      rates = try await box.cryptoRates()
      load = .loaded
      fast = (try? await box.fastRates()) ?? fast
      if let lines = try? await box.coinSparks() { sparks = lines }
    } catch is CancellationError {
      return
    } catch {
      if rates == nil { load = .failed("The box did not answer: it may be locked, or the session ended.") }
    }
  }

  /// Every five seconds while the screen is up, as Android's: the fast lane only.
  func tick() async {
    guard let box = try? client(), let answer = try? await box.fastRates() else { return }
    fast = answer
  }
}

@MainActor
@Observable
final class CoinModel {
  let symbol: String
  private(set) var page: CoinPage?
  private(set) var points: [PricePoint] = []
  private(set) var range: PriceRange = .week
  private(set) var load: BoxListLoad = .loading

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting
  @ObservationIgnored private var asking = 0

  init(symbol: String, client: @escaping @MainActor () throws -> any BoxRequesting) {
    self.symbol = symbol.uppercased()
    self.client = client
  }

  /// The price the page leads with: the box's blend, else the list's.
  var price: Double { page?.index.flatMap { $0.price > 0 ? $0.price : nil } ?? page?.listPrice ?? 0 }
  var change: Double? { page?.index?.change ?? page.map(\.change24) }

  /// Up or down over the range on screen, in per cent.
  var rangeChange: Double? {
    guard let first = points.first?.c, let last = points.last?.c, first > 0 else { return nil }
    return (last - first) / first * 100
  }

  func refresh() async {
    if page == nil { load = .loading }
    do {
      let box = try client()
      page = try await box.coinPage(symbol)
      load = .loaded
      await loadSeries()
    } catch is CancellationError {
      return
    } catch {
      if page == nil { load = .failed("The box did not answer: it may be locked, or the session ended.") }
    }
  }

  func show(_ newRange: PriceRange) async {
    guard newRange != range else { return }
    range = newRange
    await loadSeries()
  }

  private func loadSeries() async {
    asking += 1
    let mine = asking
    let wanted = range
    guard let box = try? client(), let answer = try? await box.priceSeries(symbol, range: wanted) else { return }
    guard mine == asking else { return }
    points = answer
  }
}

@MainActor
@Observable
final class NewsModel {
  private(set) var news: HomeNews?
  private(set) var load: BoxListLoad = .loading
  private(set) var expanded: Int64?

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting

  init(client: @escaping @MainActor () throws -> any BoxRequesting, seed: HomeNews? = nil) {
    self.client = client
    news = seed
    if seed != nil { load = .loaded }
  }

  /// Most-reported first, then the newest, as Home's card.
  var stories: [HomeNewsStory] {
    (news?.stories ?? [])
      .filter { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
      .sorted { $0.sources == $1.sources ? $0.lastSeen > $1.lastSeen : $0.sources > $1.sources }
  }

  func refresh() async {
    if news == nil { load = .loading }
    do {
      news = try await client().newsStories()
      load = .loaded
    } catch is CancellationError {
      return
    } catch {
      if news == nil { load = .failed("The box did not answer: it may be locked, or the session ended.") }
    }
  }

  func toggle(_ id: Int64) {
    expanded = expanded == id ? nil : id
  }

  func focus(_ id: Int64) {
    expanded = id
  }
}
