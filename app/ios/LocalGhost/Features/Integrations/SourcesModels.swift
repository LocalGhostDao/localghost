import Foundation
import Observation

@MainActor
@Observable
final class SourcesModel {
  private(set) var page: SourcesPage?
  private(set) var load: BoxListLoad = .loading
  private(set) var working = false
  private(set) var actionError: String?

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting

  init(client: @escaping @MainActor () throws -> any BoxRequesting) {
    self.client = client
  }

  func source(_ id: String) -> BoxSource? { page?.sources.first { $0.id == id } }

  /// A fetch the box is running now: the page is asked again every five seconds while it runs.
  var running: FetchJob? { page?.job.flatMap { $0.running ? $0 : nil } }

  func refresh() async {
    if page == nil { load = .loading }
    do {
      page = try await client().sources()
      load = .loaded
    } catch is CancellationError {
      return
    } catch {
      if page == nil { load = .failed("The box did not answer: it may be locked, or the session ended.") }
    }
  }

  func fetch(_ source: BoxSource) async {
    guard !source.action.isEmpty, !working else { return }
    working = true
    actionError = nil
    defer { working = false }
    do {
      try await client().fetchSource(step: source.action)
      await refresh()
    } catch let refusal as BoxRefusal {
      actionError = refusal.why
    } catch is CancellationError {
      return
    } catch {
      actionError = "The box did not start it."
    }
  }
}

@MainActor
@Observable
final class NewsFeedsModel {
  private(set) var feeds: [NewsFeed] = []
  private(set) var load: BoxListLoad = .loading
  private(set) var working = false
  private(set) var actionError: String?
  /// The feed whose remove was tapped once.
  private(set) var armedRemove: String?

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting

  init(client: @escaping @MainActor () throws -> any BoxRequesting) {
    self.client = client
  }

  func refresh() async {
    if feeds.isEmpty { load = .loading }
    do {
      feeds = try await client().newsFeeds()
      load = .loaded
    } catch is CancellationError {
      return
    } catch {
      if feeds.isEmpty { load = .failed("The box did not answer: it may be locked, or the session ended.") }
    }
  }

  /// The box takes https addresses only; said here before it is asked.
  func add(name: String, url: String) async -> Bool {
    let address = url.trimmingCharacters(in: .whitespacesAndNewlines)
    guard address.lowercased().hasPrefix("https://"), address.count <= 500, URL(string: address)?.host != nil else {
      actionError = "A feed is an https address."
      return false
    }
    return await change { try await $0.addNewsFeed(name: name.trimmingCharacters(in: .whitespacesAndNewlines), url: address) }
  }

  func toggle(_ feed: NewsFeed) async {
    armedRemove = nil
    _ = await change { try await $0.switchNewsFeed(feed.id, on: !feed.enabled) }
  }

  func tapRemove(_ feed: NewsFeed) async {
    guard armedRemove == feed.id else {
      armedRemove = feed.id
      return
    }
    armedRemove = nil
    _ = await change { try await $0.removeNewsFeed(feed.id) }
  }

  private func change(_ work: @MainActor (any BoxRequesting) async throws -> [NewsFeed]) async -> Bool {
    guard !working else { return false }
    working = true
    actionError = nil
    defer { working = false }
    do {
      feeds = try await work(try client())
      load = .loaded
      return true
    } catch let refusal as BoxRefusal {
      actionError = refusal.why
    } catch is CancellationError {
      return false
    } catch {
      actionError = "The box did not take that."
    }
    return false
  }
}

@MainActor
@Observable
final class WikiModel {
  private(set) var answer: WikiAnswer?
  private(set) var article: WikiArticle?
  private(set) var load: BoxListLoad = .loading
  var search = ""

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting
  @ObservationIgnored private var asking = 0

  init(client: @escaping @MainActor () throws -> any BoxRequesting) {
    self.client = client
  }

  /// "English Wikipedia · 6,812,345 articles", or what state it is in.
  var stateLine: String {
    guard let answer else { return "" }
    if answer.articles > 0 {
      let edition = answer.edition.isEmpty ? "Wikipedia" : answer.edition
      return "\(edition) · \(answer.articles.formatted(.number.locale(Locale(identifier: "en_GB")))) articles"
    }
    return answer.state.isEmpty ? "No Wikipedia on the box yet." : "Wikipedia: \(answer.state)"
  }

  func refresh() async {
    asking += 1
    let mine = asking
    do {
      let reply = try await client().wiki(search: search)
      guard mine == asking else { return }
      answer = reply
      load = .loaded
    } catch is CancellationError {
      return
    } catch {
      guard mine == asking else { return }
      load = .failed("The box did not answer: it may be locked, or the session ended.")
    }
  }

  func open(_ hit: WikiHit) async {
    asking += 1
    let mine = asking
    guard let reply = try? await client().wiki(article: hit.idx), mine == asking else { return }
    article = reply.article
  }

  func closeArticle() {
    article = nil
  }
}
