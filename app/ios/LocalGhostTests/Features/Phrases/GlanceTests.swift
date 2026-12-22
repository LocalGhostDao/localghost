import Foundation
import Testing
@testable import LocalGhost

@MainActor
struct GlanceTests {
  private let packs = PhrasePack.bundled()
  private let defaults = UserDefaults(suiteName: "glance-\(UUID().uuidString)")!
  private var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/London")!
    return calendar
  }

  private func at(_ hour: Int, _ minute: Int) -> Date {
    calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: hour, minute: minute))!
  }

  private func brief(_ date: Date) -> GlanceBrief {
    let now = Int64(date.timeIntervalSince1970)
    func story(_ id: Int64, _ sources: Int, _ age: Int64) -> GlanceBrief.Story {
      .init(id: id, title: "Story \(id)", lead: "", outlets: ["A"], sources: sources, lastSeen: now - age)
    }
    return GlanceBrief(
      at: now, stories: [story(1, 2, 60), story(2, 5, 90), story(3, 9, 90_000)],
      prices: [.init(symbol: "BTC", usd: 65_000, change: 1.23), .init(symbol: "ETH", usd: 3250, change: nil)], weather: "13° clear", weatherAt: now
    )
  }

  private func glance(_ date: Date, _ brief: GlanceBrief?, home: String = "GB") -> Glance { glance(date, .automatic, brief, home: home) }

  private func glance(_ date: Date, _ shows: GlanceShows, _ brief: GlanceBrief?, home: String = "GB") -> Glance {
    Glance(at: date, shows, packs: packs, brief: brief, defaults, home: home, calendar: calendar)
  }

  @Test func atHomeItIsTheNewsAndAwayThePhrase() {
    let noon = at(12, 0)
    guard case .news = glance(noon, brief(noon)).card else { Issue.record("home should show the news"); return }
    defaults.set("ES", forKey: "phrases.last-country")
    guard case .phrase(let words) = glance(noon, brief(noon)).card else { Issue.record("Spain should show a phrase"); return }
    #expect(words.lang == "es")
    #expect(words.head == "● midday · Spain")
    // living there, the news again; and a country picked by hand is asked for
    guard case .news = glance(noon, brief(noon), home: "ES").card else { Issue.record("home in Spain"); return }
    defaults.set("ES", forKey: "phrases.country")
    guard case .phrase = glance(noon, brief(noon), home: "ES").card else { Issue.record("picked by hand"); return }
    guard case .news = glance(noon, .news, brief(noon)).card else { Issue.record("news were asked for"); return }
  }

  @Test func withNothingFromTheBoxThereIsStillAPhrase() {
    guard case .phrase = glance(at(12, 0), nil).card else { Issue.record("no phrase"); return }
    guard case .nothing = glance(at(12, 0), .news, nil).card else { Issue.record("no news to show"); return }
  }

  @Test func theDaysMostToldStoryLeadsAndOldThingsGo() {
    let noon = at(12, 0), brief = brief(noon), now = brief.at
    #expect(brief.stories(at: now).map(\.id) == [2, 1])
    #expect(brief.weather(at: now + 3 * 3600) == "13° clear")
    #expect(brief.weather(at: now + 3 * 3600 + 1).isEmpty)
    #expect(glance(noon.addingTimeInterval(90_000), .news, brief).prices.isEmpty)
    #expect(brief.prices.map(\.line) == ["BTC 65,000 +1.2%", "ETH 3,250"])
    #expect(brief.prices.map(\.short) == ["BTC 65.0k", "ETH 3,250"])
    #expect(glance(noon, brief).asOf == "12:00")
  }

  @Test func theTimelineMovesWithTheWalk() {
    defaults.set("ES", forKey: "phrases.country")
    let line = Glance.timeline(from: at(10, 58), .automatic, packs: packs, brief: nil, defaults, home: "GB", calendar: calendar, cards: 5)
    // Spain's morning runs from six to noon: a card every twenty-five minutes, and one at its end
    #expect(line.map(\.date) == [at(10, 58), at(11, 0), at(11, 25), at(11, 50), at(12, 0)])
    #expect(Set(line.map(\.glance.card).map { "\($0)" }).count == 5)
  }

  @Test func nextAndGotItMoveTheCard() throws {
    defaults.set("ES", forKey: "phrases.country")
    let noon = at(12, 0)
    func moment() -> PhraseMoment { PhraseMoment(PhrasePlace(packs, defaults), at: noon, defaults, calendar: calendar) }
    let walk = moment().walk
    #expect(moment().index == 0)
    GlanceTaps.next(news: false, packs: packs, defaults, at: noon, calendar: calendar)
    #expect(moment().phrase?.id == walk[1].id)
    GlanceTaps.gotIt(walk[1].id, lang: "es", packs: packs, defaults, at: noon, calendar: calendar)
    #expect(moment().known == [walk[1].id])
    #expect(moment().phrase?.id == walk[2].id)
    // the hand's NEXT belongs to one part of the day
    let later = PhraseMoment(PhrasePlace(packs, defaults), at: at(20, 0), defaults, calendar: calendar)
    #expect(later.index == 0)
  }

  @Test func nextTurnsTheStories() {
    let noon = at(12, 0), brief = brief(noon)
    let first = glance(noon, brief).card
    GlanceTaps.next(news: true, packs: packs, defaults, at: noon, calendar: calendar)
    #expect(glance(noon, brief).card != first)
    GlanceTaps.next(news: true, packs: packs, defaults, at: noon, calendar: calendar)
    #expect(glance(noon, brief).card == first)
  }

  @Test func theAppAndTheWidgetShowTheSamePhrase() {
    let now = Date()
    let box = CannedBox()
    var drawn = 0
    let model = PhrasesModel(packs: packs, defaults: defaults, now: { now }, client: { box }, position: { nil }, changed: { drawn += 1 })
    model.choose(country: "IT")
    #expect(drawn == 1)
    GlanceTaps.next(news: false, packs: packs, defaults, at: now)
    #expect(model.current?.id == PhraseMoment(PhrasePlace(packs, defaults), at: now, defaults).phrase?.id)
  }

  @Test func whatHomeReadIsKeptEveryFiveMinutes() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("glance-\(UUID().uuidString).json")
    defer { GlanceStore.forget(at: file) }
    func home(_ price: Int, _ top: String) throws -> HomeSnapshot {
      try JSONDecoder().decode(HomeSnapshot.self, from: Data("""
        {"at":1,"prices":{"BTC":{"price":\(price),"change24":1,"hasChange":true,"at":1,"n":3}},"brief":"","briefAt":0,"briefStories":[],"top":[\(top)]}
        """.utf8))
    }
    let story = #"{"id":7,"title":"T","lead":"L","outlets":["A"],"sources":2,"lastSeen":5}"#
    var drawn = 0
    let start = at(9, 0)
    GlanceKeeper.keep(try home(100, story), nil, now: start, file: file, redraw: { drawn += 1 })
    GlanceKeeper.keep(try home(200, ""), nil, now: start.addingTimeInterval(299), file: file, redraw: { drawn += 1 })
    #expect(GlanceStore.brief(at: file)?.prices.first?.usd == 100)
    GlanceKeeper.keep(try home(200, ""), nil, now: start.addingTimeInterval(300), file: file, redraw: { drawn += 1 })
    #expect(drawn == 2)
    #expect(GlanceStore.brief(at: file)?.prices.first?.usd == 200)
    #expect(GlanceStore.brief(at: file)?.stories.map(\.id) == [7]) // an answer with no stories keeps the last ones
  }

  @Test func aTapOpensWhatWasShown() throws {
    #expect(NotificationLink.widget(try #require(URL(string: "localghost://phrases"))) == .phrases)
    #expect(NotificationLink.widget(try #require(URL(string: "localghost://news/42"))) == .story(42))
    #expect(NotificationLink.widget(try #require(URL(string: "localghost://news"))) == .news)
    #expect(NotificationLink.widget(try #require(URL(string: "https://news/42"))) == nil)
    let noon = at(12, 0)
    #expect(glance(noon, brief(noon)).link?.host == "news")
  }
}
