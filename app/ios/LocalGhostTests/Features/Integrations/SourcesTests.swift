import Foundation
import Testing
@testable import LocalGhost

@MainActor
struct SourcesTests {
  private let sources = """
    {"sources":[
      {"id":"wiki","name":"Wikipedia","state":"missing","line":"not on the box","action":"wiki","label":"Fetch Wikipedia","open":"wikipedia",
       "from":[{"name":"mirror","role":"file","state":"ready"}]},
      {"id":"news","name":"News","state":"ok","line":"24 feeds","open":"news"}
    ],"job":null}
    """

  @Test
  func sourcesDecodeAndOpenTheirScreens() async {
    let box = CannedBox(["GET /v1/sources": sources])
    let model = SourcesModel(client: { box })
    await model.refresh()
    #expect(model.page?.sources.map(\.id) == ["wiki", "news"])
    #expect(model.source("wiki")?.from.first?.role == "file")
    #expect(model.source("news")?.isWell == true)
    #expect(model.source("wiki")?.isWell == false)
    #expect(SourceDetailView.screen("wikipedia") == .wikipedia)
    #expect(SourceDetailView.screen("news") == .news)
    #expect(SourceDetailView.screen("maps") == nil)
  }

  @Test
  func aFetchGoesToTheBoxAndARefusalSaysWhy() async {
    let box = CannedBox(["GET /v1/sources": sources, "POST /v1/sources/fetch": #"{"ok":false,"why":"a fetch is running"}"#])
    let model = SourcesModel(client: { box })
    await model.refresh()
    await model.fetch(model.source("wiki")!)
    #expect(model.actionError == "a fetch is running")
    #expect(box.calls.contains(.init(method: "POST", path: "/v1/sources/fetch", body: #"{"region":"","step":"wiki"}"#)))
    box.answer("POST /v1/sources/fetch", json: #"{"ok":true}"#)
    box.answer("GET /v1/sources", json: #"{"sources":[],"job":{"step":"wiki","running":true,"exit":0,"last":"12%"}}"#)
    await model.fetch(model.source("wiki")!)
    #expect(model.actionError == nil)
    #expect(model.running?.last == "12%")
  }

  @Test
  func feedsAreAddedSwitchedAndRemovedOnTheBox() async {
    let one = #"{"ok":true,"news":{"feeds":[{"id":"bbc","name":"BBC","url":"https://bbc.example/rss","enabled":true,"lastFetch":1,"lastItems":20,"failures":0}]}}"#
    let off = #"{"ok":true,"news":{"feeds":[{"id":"bbc","name":"BBC","url":"https://bbc.example/rss","enabled":false}]}}"#
    let box = CannedBox(["GET /v1/news/feeds": one, "POST /v1/news/feeds": off])
    let model = NewsFeedsModel(client: { box })
    await model.refresh()
    #expect(model.feeds.first?.enabled == true)

    #expect(await model.add(name: "x", url: "http://plain.example/rss") == false)
    #expect(model.actionError == "A feed is an https address.")
    #expect(await model.add(name: " Guardian ", url: "https://guardian.example/world/rss"))
    #expect(box.calls.contains(.init(method: "POST", path: "/v1/news/feeds",
      body: #"{"add":{"name":"Guardian","url":"https:\/\/guardian.example\/world\/rss"}}"#)))

    await model.toggle(model.feeds[0])
    #expect(box.calls.last?.body == #"{"enable":"bbc","on":true}"# || box.calls.last?.body == #"{"enable":"bbc","on":false}"#)
    #expect(model.feeds.first?.enabled == false)

    await model.tapRemove(model.feeds[0])
    #expect(model.armedRemove == "bbc")
    box.answer("POST /v1/news/feeds", json: #"{"ok":false,"why":"the box did not answer"}"#)
    await model.tapRemove(model.feeds[0])
    #expect(box.calls.last?.body == #"{"remove":"bbc"}"#)
    #expect(model.actionError == "the box did not answer")
    #expect(model.feeds.count == 1)
  }

  @Test
  func wikipediaSearchAndAnArticle() async {
    let box = CannedBox([
      "GET /v1/wiki": #"{"state":"ready","edition":"English Wikipedia","articles":6812345,"hits":null}"#,
      "GET /v1/wiki?q=Craiova&n=8": #"{"state":"ready","articles":6812345,"hits":[{"idx":42,"title":"Craiova","lead":"A city in Romania.","how":"title"}]}"#,
      "GET /v1/wiki?idx=42": #"{"state":"ready","article":{"idx":42,"title":"Craiova","lead":"A city.","body":"The whole of it."}}"#,
    ])
    let model = WikiModel(client: { box })
    await model.refresh()
    #expect(model.stateLine == "English Wikipedia · 6,812,345 articles")
    model.search = "Craiova"
    await model.refresh()
    #expect(model.answer?.hits.map(\.title) == ["Craiova"])
    await model.open(model.answer!.hits[0])
    #expect(model.article?.body == "The whole of it.")
    model.closeArticle()
    #expect(model.article == nil)
  }
}
