import Foundation
import Testing
@testable import LocalGhost

@MainActor
struct MarketsTests {
  private let rates = """
    {"fxDay":"2026-12-18","fx":{},"btcUsd":0,"btcAt":0,"btcN":0,"btcSpread":0,"btcUsed":"","ranksSource":"coinbase","days":0,"fxDays":0,
     "ranksAt":1800000000,
     "index":{
       "BTC":{"price":100000,"at":1800000000,"n":5,"spread":0.1,"used":"","change24":2.5,"hasChange":true,"markets":5,"paths":"USD"},
       "ETH":{"price":0,"at":0,"n":0,"spread":0,"used":"","change24":0,"hasChange":false,"markets":0,"paths":""}
     },
     "ranks":[
       {"rank":2,"symbol":"eth","name":"Ethereum","priceUsd":3500,"marketCap":4.2e11,"change24":-1.0,"supply":1.2e8},
       {"rank":1,"symbol":"btc","name":"Bitcoin","priceUsd":99000,"marketCap":2.0e12,"change24":1.0,"supply":1.9e7}
     ],
     "market":{"code":"CRYPTO50","value":1234.56,"dayChange":0.4,"constituents":50,"priced":50,"month":"2026-12"}}
    """

  @Test
  func cryptoRowsFollowTheRankListAndTheBoxsNewestPrice() async {
    let box = CannedBox([
      "GET /v1/rates": rates,
      "GET /v1/rates/fast": #"{"at":1800000005000,"index":{"BTC":{"price":100500,"at":1800000005,"n":3,"spread":0,"used":"","change24":2.6,"hasChange":true,"markets":3,"paths":"USD"}}}"#,
      "GET /v1/rates/sparks": #"{"hours":168,"sparks":{"BTC":[1,2,3]}}"#,
    ])
    let model = CryptoModel(client: { box })
    await model.refresh()
    #expect(model.load == .loaded)
    #expect(model.rows.map(\.symbol) == ["BTC", "ETH"])
    // the fast lane over the minute blend over the list
    #expect(model.rows[0].price == 100500)
    #expect(model.rows[0].change == 2.6)
    // ETH has no price on the box: the list's own
    #expect(model.rows[1].price == 3500)
    #expect(model.rows[1].change == -1.0)
    #expect(model.sparks["BTC"] == [1, 2, 3])
    // String(format:locale:) groups thousands for en_GB, as Home's market line does
    #expect(model.marketLine == "CRYPTO50 1,234.6 +0.4%")
  }

  @Test
  func cryptoWithoutSparksOrFastStillShowsTheList() async {
    let box = CannedBox(["GET /v1/rates": rates])
    let model = CryptoModel(client: { box })
    await model.refresh()
    #expect(model.rows.count == 2)
    #expect(model.rows[0].price == 100000)
  }

  @Test
  func aCoinPageAndItsLineForEachRange() async {
    let box = CannedBox([
      "GET /v1/coins/info?symbol=BTC": """
        {"symbol":"BTC","name":"Bitcoin","rank":1,"description":"d","written":"Bitcoin is a coin.","writtenFrom":"Wikipedia",
         "listPrice":99000,"marketCap":2e12,"supply":1.9e7,"volume24":3e10,"change24":1.0,
         "index":{"price":100000,"at":1800000000,"n":5,"spread":0.1,"used":"","change24":2.5,"hasChange":true,"markets":5,"paths":"USD"},
         "markets":[{"exchange":"kraken","quote":"USD","price":100000,"usd":100000,"volume":10,"ageS":3,"weight":0.6},
                    {"exchange":"tiny","quote":"EUR","price":1,"usd":1,"volume":0,"ageS":900,"weight":0,"out":"stale"}],"at":1}
        """,
      "GET /v1/rates/series?code=BTC&res=1h&hours=168": #"{"points":[{"ts":1,"c":100},{"ts":2,"c":0},{"ts":3,"c":110}]}"#,
      "GET /v1/rates/series?code=BTC&res=1m&hours=24": #"{"points":[{"ts":1,"c":50}]}"#,
    ])
    let model = CoinModel(symbol: "btc", client: { box })
    await model.refresh()
    #expect(model.page?.name == "Bitcoin")
    #expect(model.price == 100000)
    #expect(model.change == 2.5)
    #expect(model.page?.markets.map(\.out) == ["", "stale"])
    #expect(model.points.map(\.c) == [100, 110])
    #expect(model.rangeChange == 10)
    await model.show(.day)
    #expect(model.points.map(\.c) == [50])
    #expect(model.rangeChange == 0)
  }

  @Test
  func newsIsMostReportedFirstAndAStoryOpens() async {
    let box = CannedBox(["GET /v1/news?since=0": """
      {"stories":[
        {"id":1,"title":"Small","summary":"a","sources":1,"firstSeen":1,"lastSeen":5},
        {"id":2,"title":"Big","summary":"b\\nmore","sources":4,"firstSeen":1,"lastSeen":3,
         "items":[{"feed":"f","outlet":"BBC","title":"Big at BBC","link":"https://bbc.example/x","summary":"","published":1}]},
        {"id":3,"title":" ","summary":"","sources":9,"firstSeen":1,"lastSeen":9}
      ],"lastFetch":1,"lastDigest":1,"brief":"The day.","briefAt":1,"briefStories":[2]}
      """])
    let model = NewsModel(client: { box })
    await model.refresh()
    #expect(model.stories.map(\.id) == [2, 1])
    #expect(model.news?.brief == "The day.")
    model.toggle(2)
    #expect(model.expanded == 2)
    model.toggle(2)
    #expect(model.expanded == nil)
    model.focus(1)
    #expect(model.expanded == 1)
  }

  @Test
  func wordsForNumbersAndDays() {
    #expect(MarketWords.big(2.0e12) == "2.00T")
    #expect(MarketWords.big(4.2e11) == "420.0B")
    #expect(MarketWords.big(12_500_000) == "12.5M")
    #expect(MarketWords.money(0.5) == "0.5000")
    #expect(MarketWords.change(-1.25) == "-1.3%" || MarketWords.change(-1.25) == "-1.2%")
    #expect(WeatherWords.day("2026-12-20") == "Sun")
    #expect(WeatherWords.word(61) == "rain")
  }

  @Test func aYearComesFromTheDailyCloses() async throws {
    let box = CannedBox(["GET /v1/rates/history?code=BTC&days=365": #"{"days":[{"day":"2026-01-02","close":3},{"day":"2026-01-01","close":2},{"day":"bad","close":1}]}"#])
    let points = try await box.priceSeries("BTC", range: .year)
    #expect(points.map(\.c) == [2, 3])
    #expect(points.first?.ts == 1_767_225_600)
  }
}
