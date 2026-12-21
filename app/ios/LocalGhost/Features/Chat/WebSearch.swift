import Foundation

/// One thing found. `kind` is page (read) or summary (Wikipedia's).
nonisolated struct WebHit: Encodable, Sendable, Equatable {
  let title: String
  let url: String
  let snippet: String
  var excerpt = ""
  var kind = "page"
  var source = "duckduckgo"
  var published = ""
  var fetched = ""
  var paragraphs: [String] = []
}

nonisolated struct WebReply: Sendable {
  let status: Int
  let type: String
  let body: Data
}

/// One request to the open web, bounded; the tests answer from a table.
protocol WebFetching: Sendable {
  func fetch(_ request: URLRequest) async throws -> WebReply
}

nonisolated struct WebEngine: Sendable, Equatable {
  /// Brave with the person's own key, else DuckDuckGo, which needs none.
  var braveKey = ""
  var brave: Bool { !braveKey.isEmpty }
}

nonisolated enum WebDepth: Sendable {
  case quick, normal, deep
  var results: Int { self == .quick ? 3 : self == .normal ? 5 : 8 }
  var pages: Int { self == .quick ? 2 : self == .normal ? 3 : 6 }

  init(_ length: ChatAnswerLength) { self = length == .short ? .quick : length == .long ? .deep : .normal }
}

protocol WebSearching: Sendable {
  func search(_ question: String, queries: [String], need: String, all: Bool, subject: String, depth: WebDepth, engine: WebEngine) async -> [WebHit]
}

/// THE PHONE SEARCHES, THE BOX NEVER DOES. A question that needs the outside world is looked up
/// here, over plain HTTPS with no cookies, and the findings go to the box with the question as
/// labelled context. A search engine sees the search and this phone's address, and never the
/// position. Everything is bounded, and nothing found is an answer too.
actor WebSearch: WebSearching {
  static let shared = WebSearch(web: PublicWebFetcher())

  private let web: any WebFetching
  private let now: @Sendable () -> Date
  private var cache: [String: (at: Date, hits: [WebHit])] = [:]

  init(web: any WebFetching, now: @escaping @Sendable () -> Date = { Date() }) {
    self.web = web
    self.now = now
  }

  func search(
    _ question: String, queries: [String], need: String, all: Bool, subject: String, depth: WebDepth, engine: WebEngine
  ) async -> [WebHit] {
    let key = "\(question)|\(queries)|\(all)|\(subject)|\(depth)|\(engine.brave)"
    if let kept = cache[key], now().timeIntervalSince(kept.at) < 600 { return kept.hits }
    let hits = await run(question, queries, need, all, subject, depth, engine)
    if cache.count > 32 { cache = [:] }
    if !hits.isEmpty { cache[key] = (now(), hits) }
    return hits
  }

  private func run(
    _ question: String, _ queries: [String], _ need: String, _ all: Bool, _ subject: String, _ depth: WebDepth, _ engine: WebEngine
  ) async -> [WebHit] {
    let web = web
    let year = Calendar(identifier: .gregorian).component(.year, from: now())
    var plan = queries.isEmpty ? WebWords.plan(question, year: year) : queries.enumerated().map { ($1, all || $0 == 0) }
    // the guard again, whoever wrote the search: this is where it would leave
    plan = plan.filter { QueryGuard.ok($0.text) }
    if depth == .quick { plan = Array(plan.prefix(1)) }
    let named = WebWords.subject(question) ?? (WebWords.fits(subject) ? subject : nil)
    async let summary = Self.summary(named, web)

    var pages: [WebHit] = []
    var agreed: [String: Int] = [:]
    for query in plan where query.always || pages.count < 3 {
      for hit in await Self.results(query.text, engine, web) {
        if agreed[hit.url] == nil { pages.append(hit) }
        agreed[hit.url, default: 0] += 1
      }
      if Task.isCancelled { return [] }
    }
    // several searches agreeing on a page moves it up; otherwise the engine's order
    let ordered = pages.enumerated().sorted { a, b in
      let x = agreed[a.element.url] ?? 1, y = agreed[b.element.url] ?? 1
      return x == y ? a.offset < b.offset : x > y
    }.map(\.element).prefix(depth.results)
    let terms = WebWords.terms(WebWords.clean(question)) + WebWords.terms(need)
    var hits = Array(ordered)
    await withTaskGroup(of: (Int, WebHit).self) { group in
      for i in hits.indices.prefix(depth.pages) {
        let hit = hits[i]
        group.addTask { (i, await Self.read(hit, terms, web)) }
      }
      for await (i, hit) in group { hits[i] = hit }
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyy-MM-dd HH:mm 'UTC'"
    let stamp = formatter.string(from: now())
    return ([await summary].compactMap { $0 } + hits).map { hit in
      var hit = hit
      hit.fetched = stamp
      return hit
    }
  }

  /// Two rounds as one list, by address, the first round's order first.
  static func merge(_ first: [WebHit], _ second: [WebHit]) -> [WebHit] {
    var seen = Set<String>()
    return (first + second).filter { seen.insert($0.url.isEmpty ? $0.title : $0.url).inserted }
  }

  // MARK: The engines

  private static func results(_ query: String, _ engine: WebEngine, _ web: any WebFetching) async -> [WebHit] {
    if engine.brave, let hits = await brave(query, engine.braveKey, web), !hits.isEmpty { return hits }
    if let page = await form("https://html.duckduckgo.com/html/", query, "&kl=wt-wt", web) {
      let hits = duckDuckGo(page, link: "result__a", words: ("a", "result__snippet"))
      if !hits.isEmpty { return hits }
    }
    guard let page = await form("https://lite.duckduckgo.com/lite/", query, "&kl=wt-wt", web) else { return [] }
    return duckDuckGo(page, link: "result-link", words: ("td", "result-snippet"))
  }

  private static func form(_ address: String, _ query: String, _ rest: String, _ web: any WebFetching) async -> String? {
    guard let url = URL(string: address), let q = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
    var request = URLRequest(url: url, timeoutInterval: 8)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    request.httpBody = Data("q=\(q)\(rest)".utf8)
    guard let reply = try? await web.fetch(request), (200..<300).contains(reply.status) else { return nil }
    return String(decoding: reply.body, as: UTF8.self)
  }

  /// Its results are found by class, whatever the attributes' order. A burst of searches is
  /// answered with a bot check, which holds none.
  static func duckDuckGo(_ html: String, link: String, words: (tag: String, name: String)) -> [WebHit] {
    if ["anomaly-modal", "bots use DuckDuckGo too", "challenge-form"].contains(where: { html.contains($0) }) { return [] }
    let page = Array(html.utf8)[...]
    func classed(_ tag: String, _ name: String) -> [(href: String, text: String)] {
      WebPage.elements(page, tag, max: 2000).compactMap { element in
        let a = WebPage.attributes(element.tag)
        guard (a["class"] ?? "").split(separator: " ").contains(where: { $0 == name }) else { return nil }
        return (a["href"] ?? "", WebPage.clean(element.inside))
      }
    }
    let snippets = classed(words.tag, words.name)
    var seen = Set<String>()
    var out: [WebHit] = []
    for (i, one) in classed("a", link).enumerated() where out.count < 5 {
      let url = unwrap(one.href)
      guard !one.text.isEmpty, url.hasPrefix("http"), !url.contains("duckduckgo.com"), seen.insert(url).inserted else { continue }
      out.append(WebHit(title: one.text, url: url, snippet: snippets.indices.contains(i) ? snippets[i].text : ""))
    }
    return out
  }

  /// DuckDuckGo wraps every result: //duckduckgo.com/l/?uddg=<address>&rut=…
  static func unwrap(_ href: String) -> String {
    let plain = href.replacingOccurrences(of: "&amp;", with: "&")
    guard let at = plain.range(of: "uddg=") else { return plain.hasPrefix("//") ? "https:" + plain : plain }
    return String(plain[at.upperBound...].prefix { $0 != "&" }).removingPercentEncoding ?? ""
  }

  private static func brave(_ query: String, _ key: String, _ web: any WebFetching) async -> [WebHit]? {
    var components = URLComponents(string: "https://api.search.brave.com/res/v1/web/search")
    components?.queryItems = [URLQueryItem(name: "count", value: "5"), URLQueryItem(name: "q", value: query)]
    guard let url = components?.url else { return nil }
    var request = URLRequest(url: url, timeoutInterval: 8)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue(key, forHTTPHeaderField: "X-Subscription-Token")
    guard let reply = try? await web.fetch(request), (200..<300).contains(reply.status) else { return nil }
    return parseBrave(reply.body)
  }

  static func parseBrave(_ data: Data) -> [WebHit] {
    struct Answer: Decodable {
      struct Web: Decodable { let results: [Result]? }
      struct Result: Decodable { let title: String?; let url: String?; let description: String?; let page_age: String? }
      let web: Web?
    }
    func plain(_ text: String?) -> String { WebPage.clean(Array((text ?? "").utf8)[...]) }
    let results = (try? JSONDecoder().decode(Answer.self, from: data))?.web?.results ?? []
    return results.compactMap { r in
      guard let url = r.url, url.hasPrefix("http") else { return nil }
      let title = plain(r.title), age = r.page_age ?? ""
      return WebHit(
        title: title.isEmpty ? url : title, url: url, snippet: plain(r.description), source: "brave",
        published: age.count >= 10 ? String(age.prefix(10)) : ""
      )
    }.prefix(5).map { $0 }
  }

  // MARK: Reading

  private static func read(_ hit: WebHit, _ terms: [String], _ web: any WebFetching) async -> WebHit {
    var hit = hit
    guard let url = URL(string: hit.url) else { return hit }
    // Wikipedia hands its lead paragraph back clean
    if let host = url.host, host.hasSuffix(".wikipedia.org"), url.path.hasPrefix("/wiki/"), let lang = host.split(separator: ".").first {
      if let s = await wikipedia(String(url.path.dropFirst(6)), String(lang), web) {
        hit.excerpt = s.excerpt
        if !s.published.isEmpty { hit.published = s.published }
        return hit
      }
    }
    var request = URLRequest(url: url, timeoutInterval: 6)
    request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
    guard let reply = try? await web.fetch(request), (200..<300).contains(reply.status),
          reply.type.contains("html") || reply.type.contains("text") else { return hit }
    let page = WebPage(html: text(reply))
    hit.excerpt = page.excerpt(for: terms)
    hit.paragraphs = page.worthSending(for: terms)
    if !page.published.isEmpty { hit.published = page.published }
    return hit
  }

  /// UTF-8 unless the page says otherwise; Latin-1 never fails, so it is the last word.
  private static func text(_ reply: WebReply) -> String {
    let said = (reply.type + String(decoding: reply.body.prefix(4096), as: UTF8.self)).lowercased()
    if said.contains("charset=iso-8859-1") || said.contains("charset=windows-1252") || said.contains("charset=\"windows-1252")
      || said.contains("charset=\"iso-8859-1") { return String(data: reply.body, encoding: .windowsCP1252) ?? String(decoding: reply.body, as: UTF8.self) }
    return String(decoding: reply.body, as: UTF8.self)
  }

  private static func summary(_ subject: String?, _ web: any WebFetching) async -> WebHit? {
    guard let subject else { return nil }
    return await wikipedia(subject, "en", web)
  }

  private static func wikipedia(_ title: String, _ lang: String, _ web: any WebFetching) async -> WebHit? {
    guard (2...3).contains(lang.count), lang.allSatisfy({ ("a"..."z").contains($0) }),
          let path = title.replacingOccurrences(of: " ", with: "_").addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "_-"))),
          let url = URL(string: "https://\(lang).wikipedia.org/api/rest_v1/page/summary/\(path)") else { return nil }
    var request = URLRequest(url: url, timeoutInterval: 5)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    guard let reply = try? await web.fetch(request), reply.status == 200 else { return nil }
    return parseSummary(reply.body)
  }

  static func parseSummary(_ data: Data) -> WebHit? {
    struct Answer: Decodable {
      struct Addresses: Decodable { struct Page: Decodable { let page: String? }; let desktop: Page? }
      let type: String?
      let title: String?
      let extract: String?
      let description: String?
      let timestamp: String?
      let content_urls: Addresses?
    }
    guard let a = try? JSONDecoder().decode(Answer.self, from: data), a.type != "disambiguation",
          let extract = a.extract, !extract.isBlank else { return nil }
    let head = a.description.map { $0.isEmpty ? "" : $0 + ". " } ?? ""
    return WebHit(
      title: "Wikipedia · \(a.title ?? "")", url: a.content_urls?.desktop?.page ?? "", snippet: "Wikipedia summary",
      excerpt: String((head + extract).prefix(1500)), kind: "summary", source: "wikipedia", published: String((a.timestamp ?? "").prefix(10))
    )
  }
}
