import Foundation

// WHAT THE BOX DRAWS ON beyond the person's own archive (`/v1/sources`): its Wikipedia, the news
// feeds, the market numbers, the weather, the maps, the speech engine, each with its state and,
// when it is not there yet, the step that brings it from the mirror (`/v1/sources/fetch`, the
// box's one door to the internet after setup, opened only from an unlocked phone). The news
// feeds the box pulls (`/v1/news/feeds`) and its Wikipedia (`/v1/wiki`) have their own screens.

nonisolated struct SourceFrom: Decodable, Sendable, Equatable, Hashable {
  let name: String
  let role: String
  let state: String
}

nonisolated struct BoxSource: Decodable, Sendable, Equatable, Identifiable {
  let id: String
  let name: String
  let state: String
  let line: String
  let detail: String
  /// The update step that brings it ("wiki", "maps", …), "" when there is none.
  let action: String
  let label: String
  /// The screen it opens on the phone ("wikipedia", "news", "crypto", …).
  let open: String
  let bytes: Int64
  let from: [SourceFrom]

  private enum CodingKeys: String, CodingKey { case id, name, state, line, detail, action, label, open, bytes, from }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decode(String.self, forKey: .id)
    name = try values.decodeIfPresent(String.self, forKey: .name) ?? id
    state = try values.decodeIfPresent(String.self, forKey: .state) ?? ""
    line = try values.decodeIfPresent(String.self, forKey: .line) ?? ""
    detail = try values.decodeIfPresent(String.self, forKey: .detail) ?? ""
    action = try values.decodeIfPresent(String.self, forKey: .action) ?? ""
    label = try values.decodeIfPresent(String.self, forKey: .label) ?? ""
    open = try values.decodeIfPresent(String.self, forKey: .open) ?? ""
    bytes = try values.decodeIfPresent(Int64.self, forKey: .bytes) ?? 0
    from = try values.decodeIfPresent([SourceFrom].self, forKey: .from) ?? []
  }

  /// Whether the state reads as working.
  var isWell: Bool { ["ok", "ready", "running", "live", "up", "fresh"].contains(state.lowercased()) }
}

nonisolated struct FetchJob: Decodable, Sendable, Equatable {
  let step: String
  let running: Bool
  let exit: Int
  let last: String

  private enum CodingKeys: String, CodingKey { case step, running, exit, last }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    step = try values.decodeIfPresent(String.self, forKey: .step) ?? ""
    running = try values.decodeIfPresent(Bool.self, forKey: .running) ?? false
    exit = try values.decodeIfPresent(Int.self, forKey: .exit) ?? 0
    last = try values.decodeIfPresent(String.self, forKey: .last) ?? ""
  }
}

nonisolated struct SourcesPage: Decodable, Sendable, Equatable {
  let sources: [BoxSource]
  let job: FetchJob?

  private enum CodingKeys: String, CodingKey { case sources, job }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    sources = try values.decodeIfPresent([BoxSource].self, forKey: .sources) ?? []
    job = try values.decodeIfPresent(FetchJob.self, forKey: .job)
  }
}

nonisolated struct NewsFeed: Decodable, Sendable, Equatable, Identifiable {
  let id: String
  let name: String
  let url: String
  let enabled: Bool
  let lastFetch: Int64
  let lastOk: Int64
  let lastStatus: String
  let lastItems: Int
  let failures: Int

  private enum CodingKeys: String, CodingKey {
    case id, name, url, enabled, lastFetch, lastOk, lastStatus, lastItems, failures
  }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decode(String.self, forKey: .id)
    name = try values.decodeIfPresent(String.self, forKey: .name) ?? id
    url = try values.decodeIfPresent(String.self, forKey: .url) ?? ""
    enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
    lastFetch = try values.decodeIfPresent(Int64.self, forKey: .lastFetch) ?? 0
    lastOk = try values.decodeIfPresent(Int64.self, forKey: .lastOk) ?? 0
    lastStatus = try values.decodeIfPresent(String.self, forKey: .lastStatus) ?? ""
    lastItems = try values.decodeIfPresent(Int.self, forKey: .lastItems) ?? 0
    failures = try values.decodeIfPresent(Int.self, forKey: .failures) ?? 0
  }
}

nonisolated struct WikiHit: Decodable, Sendable, Equatable, Identifiable {
  let idx: Int64
  let title: String
  let lead: String
  let disamb: Bool

  var id: Int64 { idx }

  private enum CodingKeys: String, CodingKey { case idx, title, lead, disamb }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    idx = try values.decode(Int64.self, forKey: .idx)
    title = try values.decodeIfPresent(String.self, forKey: .title) ?? ""
    lead = try values.decodeIfPresent(String.self, forKey: .lead) ?? ""
    disamb = try values.decodeIfPresent(Bool.self, forKey: .disamb) ?? false
  }
}

nonisolated struct WikiArticle: Decodable, Sendable, Equatable {
  let idx: Int64
  let title: String
  let lead: String
  let body: String

  private enum CodingKeys: String, CodingKey { case idx, title, lead, body }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    idx = try values.decodeIfPresent(Int64.self, forKey: .idx) ?? 0
    title = try values.decodeIfPresent(String.self, forKey: .title) ?? ""
    lead = try values.decodeIfPresent(String.self, forKey: .lead) ?? ""
    body = try values.decodeIfPresent(String.self, forKey: .body) ?? ""
  }
}

nonisolated struct WikiAnswer: Decodable, Sendable, Equatable {
  let state: String
  let edition: String
  let articles: Int64
  let hits: [WikiHit]
  let article: WikiArticle?

  private enum CodingKeys: String, CodingKey { case state, edition, articles, hits, article }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    state = try values.decodeIfPresent(String.self, forKey: .state) ?? ""
    edition = try values.decodeIfPresent(String.self, forKey: .edition) ?? ""
    articles = try values.decodeIfPresent(Int64.self, forKey: .articles) ?? 0
    hits = try values.decodeIfPresent([WikiHit].self, forKey: .hits) ?? []
    article = try values.decodeIfPresent(WikiArticle.self, forKey: .article)
  }
}

private nonisolated struct FeedsAnswer: Decodable, Sendable {
  nonisolated struct News: Decodable, Sendable { let feeds: [NewsFeed]? }
  let ok: Bool?
  let why: String?
  let news: News?
}

private nonisolated struct FetchAnswer: Decodable, Sendable {
  let ok: Bool
  let why: String?
}

private nonisolated struct FeedAdd: Encodable, Sendable {
  nonisolated struct Feed: Encodable, Sendable {
    let name: String
    let url: String
  }
  let add: Feed
}
private nonisolated struct FeedRemove: Encodable, Sendable { let remove: String }
private nonisolated struct FeedSwitch: Encodable, Sendable {
  let enable: String
  let on: Bool
}
private nonisolated struct FetchStep: Encodable, Sendable {
  let step: String
  let region: String
}

/// The box said no, in its own words.
nonisolated struct BoxRefusal: Error, LocalizedError, Equatable {
  let why: String
  var errorDescription: String? { why }
}

extension BoxRequesting {
  func sources() async throws -> SourcesPage {
    try await getJSON("/v1/sources")
  }

  /// Starts the update step that brings a source from the mirror.
  func fetchSource(step: String) async throws {
    let answer: FetchAnswer = try await postJSON("/v1/sources/fetch", body: FetchStep(step: step, region: ""))
    guard answer.ok else { throw BoxRefusal(why: answer.why ?? "the box said no") }
  }

  func newsFeeds() async throws -> [NewsFeed] {
    let answer: FeedsAnswer = try await getJSON("/v1/news/feeds")
    return answer.news?.feeds ?? []
  }

  func addNewsFeed(name: String, url: String) async throws -> [NewsFeed] {
    try await changeFeeds(FeedAdd(add: .init(name: name, url: url)))
  }

  func removeNewsFeed(_ id: String) async throws -> [NewsFeed] {
    try await changeFeeds(FeedRemove(remove: id))
  }

  func switchNewsFeed(_ id: String, on: Bool) async throws -> [NewsFeed] {
    try await changeFeeds(FeedSwitch(enable: id, on: on))
  }

  private func changeFeeds<Body: Encodable & Sendable>(_ body: Body) async throws -> [NewsFeed] {
    let answer: FeedsAnswer = try await postJSON("/v1/news/feeds", body: body)
    guard answer.ok == true else { throw BoxRefusal(why: answer.why ?? "the box said no") }
    return answer.news?.feeds ?? []
  }

  func wiki(search: String = "", article: Int64 = 0) async throws -> WikiAnswer {
    var query: [(String, String)] = []
    let words = search.trimmingCharacters(in: .whitespacesAndNewlines)
    if !words.isEmpty { query += [("q", words), ("n", "8")] }
    if article > 0 { query.append(("idx", String(article))) }
    return try await getJSON(BoxPath.make("/v1/wiki", query))
  }
}
