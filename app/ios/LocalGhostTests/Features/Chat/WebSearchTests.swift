import Foundation
import Testing
@testable import LocalGhost

private actor CannedWeb: WebFetching {
  let pages: [String: String]
  private(set) var asked: [String] = []
  init(_ pages: [String: String]) { self.pages = pages }

  func fetch(_ request: URLRequest) async throws -> WebReply {
    let address = request.url?.absoluteString ?? ""
    asked.append(address + (request.httpBody.map { " " + String(decoding: $0, as: UTF8.self) } ?? ""))
    guard let page = pages[address] else { return WebReply(status: 404, type: "", body: Data()) }
    return WebReply(status: 200, type: "text/html; charset=utf-8", body: Data(page.utf8))
  }
}

struct WebSearchTests {
  @Test func aSearchThatNamesThePersonStays() {
    #expect(QueryGuard.ok("best ramen london 2026"))
    #expect(!QueryGuard.ok("where did I park"))
    #expect(!QueryGuard.ok("my dentist opening hours"))
    #expect(!QueryGuard.ok("ana@example.org address"))
    #expect(!QueryGuard.ok("who called from 020 7946 0958"))
    #expect(QueryGuard.ok("population of Craiova 2021"))
  }

  @Test func whoDecidesWhetherToLook() {
    func decide(_ q: String, _ mode: ChatWebMode = .auto, _ length: ChatAnswerLength = .medium, earlier: [String] = [], plan: ChatPlan? = nil) -> WebDecision {
      WebDecision.make(mode: mode, length: length, question: q, earlier: earlier, plan: plan)
    }
    #expect(!decide("latest android version?", .off).search)
    #expect(decide("latest android version?").search)
    #expect(!decide("who built hagia sophia").search)
    #expect(decide("who built hagia sophia", plan: ChatPlan(search: true, queries: ["hagia sophia architect"])).search)
    #expect(!decide("what is the price of bitcoin now?", .on).search)
    #expect(!decide("is it going to rain tomorrow?", .on).search)
    #expect(decide("weather in Rome tomorrow?", .on).search)
    // the box held its searches back, and a long answer does not go round it
    let held = decide("how much did I spend at Tesco this year?", .auto, .long, plan: ChatPlan(search: false, queries: [], withheld: "your own details"))
    #expect(!held.search)
    #expect(held.notes.first == "no web search: your own details")
    #expect(!decide("how many times did I go to the gym this year?").search)
  }

  @Test func aFollowUpBorrowsOnlyWhatWouldHaveGoneByItself() {
    #expect(FollowUp.standalone("and in euros?", earlier: ["what is the uk minimum wage?"]) == "what is the uk minimum wage euros")
    #expect(FollowUp.standalone("which planets have rings around them", earlier: ["x"]) == "which planets have rings around them")
    let private_ = WebDecision.make(mode: .auto, length: .medium, question: "and now?", earlier: ["what did Maria say on Tuesday"], plan: nil)
    #expect(!private_.search)
  }

  @Test func theQuestionBecomesSearches() {
    #expect(WebWords.clean("hey, can you please tell me who won the \"euros\"?") == "who won the euros")
    #expect(WebWords.plan("latest android version?", year: 2026).map(\.text).last == "latest android version 2026")
    #expect(WebWords.subject("what is a quasar?") == "quasar")
    #expect(WebWords.subject("what is the weather like?") == nil)
    #expect(WebWords.subject("what is my wife's birthday") == nil)
  }

  @Test func aPlanIsHeldToTheRuleAgain() throws {
    func plan(_ json: String) throws -> ChatPlan? { try JSONDecoder().decode(ChatPlanAnswer.self, from: Data(json.utf8)).plan }
    #expect(try plan(#"{"ok":false}"#) == nil)
    let mixed = try plan(#"{"ok":true,"search":true,"queries":["my boiler model","boiler E119 fault"]}"#)
    #expect(mixed?.queries == ["boiler E119 fault"])
    let none = try plan(#"{"ok":true,"search":true,"queries":["my boiler model"]}"#)
    #expect(none?.search == false)
    #expect(none?.withheld.isEmpty == false)
  }

  @Test func aPageIsReducedToWhatItSays() {
    let page = WebPage(html: """
      <html><head><title>Tom &amp; Co</title><meta content="A short description of it" name=description>
      <meta property="article:published_time" content="2026-12-01T10:00"></head><body><nav><p>Home Home Home Home Home Home Home Home Home Home</p></nav>
      <p>The caf&eacute; opened in 1998 and 1 < 2 is still true, &#8364;5 a cup.</p><!-- <p>hidden hidden hidden hidden hidden hidden hidden</p> -->
      <p><a href="/a">a list of links that goes on and on and on and on</a></p><script>var p = "<p>not this, not this, not this, not this</p>"</script></body></html>
      """)
    #expect(page.title == "Tom & Co")
    #expect(page.description == "A short description of it")
    #expect(page.published == "2026-12-01T10:00")
    #expect(page.paragraphs == ["The café opened in 1998 and 1 < 2 is still true, €5 a cup."])
  }

  @Test func aPageMadeToBeSlowIsNot() {
    let start = ContinuousClock.now
    for piece in ["<nav>", "<!--", "<a ", "<p", "&amp", "</nav", "<meta "] {
      _ = WebPage(html: String(repeating: piece, count: 400_000 / piece.count))
    }
    #expect(ContinuousClock.now - start < .seconds(20))
  }

  @Test func resultsAreFoundByClass() {
    let html = """
      <a class="x result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.org%2Fa%3Fb%3D1&amp;rut=z">One <b>two</b></a>
      <a href="u" class="result__snippet">words</a><a class="result__a" href="https://duckduckgo.com/y.js?ad">ad</a>
      """
    #expect(WebSearch.duckDuckGo(html, link: "result__a", words: ("a", "result__snippet")).map(\.url) == ["https://example.org/a?b=1"])
    #expect(WebSearch.duckDuckGo(html + "anomaly-modal", link: "result__a", words: ("a", "result__snippet")).isEmpty)
  }

  @Test func aSearchReadsThePagesAndNothingPersonalLeaves() async {
    let web = CannedWeb([
      "https://html.duckduckgo.com/html/": #"<a class="result__a" href="https://example.org/a">Tungsten</a>"#,
      "https://example.org/a": "<body><p>Tungsten is weakly paramagnetic, which means a magnet hardly moves it at all.</p></body>",
    ])
    let search = WebSearch(web: web, now: { Date(timeIntervalSince1970: 1_797_000_000) })
    let hits = await search.search("is tungsten magnetic", queries: ["tungsten magnetic", "my ring tungsten"], need: "", all: true, subject: "", depth: .normal, engine: WebEngine())
    #expect(hits.map(\.url) == ["https://example.org/a"])
    #expect(hits.first?.paragraphs.count == 1)
    #expect(hits.first?.fetched.hasSuffix("UTC") == true)
    #expect(await web.asked.first == "https://html.duckduckgo.com/html/ q=tungsten%20magnetic&kl=wt-wt")
    #expect(await !web.asked.contains { $0.contains("ring") })
  }

  @Test func wikipediaAndBraveRead() {
    #expect(WebSearch.parseSummary(Data(#"{"type":"disambiguation","extract":"x"}"#.utf8)) == nil)
    #expect(WebSearch.parseSummary(Data(#"{"title":"Quasar","description":"nucleus","extract":"A quasar is…"}"#.utf8))?.excerpt == "nucleus. A quasar is…")
    let brave = WebSearch.parseBrave(Data(#"{"web":{"results":[{"title":"<strong>A</strong> b","url":"https://a.b","page_age":"2026-01-02T03"},{"url":"javascript:x"}]}}"#.utf8))
    #expect(brave.map(\.title) == ["A b"])
    #expect(brave.first?.published == "2026-01-02")
  }
}
