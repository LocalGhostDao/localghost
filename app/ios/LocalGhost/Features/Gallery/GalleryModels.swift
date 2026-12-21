import Foundation
import Observation

@MainActor
@Observable
final class GalleryModel {
  private(set) var frames: [BoxFrame] = []
  private(set) var load: BoxListLoad = .loading
  private(set) var loadingMore = false
  /// The box gave a short page: there is nothing older.
  private(set) var reachedEnd = false
  var viewing: BoxFrame?
  /// What the search found; nil while nothing is searched for.
  private(set) var found: [BoxFrame]?
  private(set) var note: String?

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting
  @ObservationIgnored private let pageSize: Int
  /// Changes at every refresh: a page asked for under an earlier one is dropped.
  @ObservationIgnored private var generation = 0

  init(client: @escaping @MainActor () throws -> any BoxRequesting, pageSize: Int = 60) {
    self.client = client
    self.pageSize = pageSize
  }

  func refresh() async {
    generation += 1
    let mine = generation
    if frames.isEmpty { load = .loading }
    do {
      let page = try await client().frames(limit: pageSize)
      guard mine == generation else { return }
      frames = page
      reachedEnd = page.count < pageSize
      load = .loaded
    } catch is CancellationError {
      return
    } catch {
      guard mine == generation else { return }
      if frames.isEmpty { load = .failed("The box did not answer: it may be locked, or the session ended.") }
    }
  }

  /// Two letters or more, once the typing stops.
  func search(_ text: String) async {
    let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
    note = nil
    guard words.count >= 2 else { found = nil; return }
    do {
      try await Task.sleep(for: .milliseconds(350))
      let answer = try await client().searchFrames(words)
      try Task.checkCancellation()
      found = answer
    } catch {
      guard !Task.isCancelled else { return }
      found = []
      note = "The box did not answer the search."
    }
  }

  /// Shown at once, and put back when the box does not take it.
  func tag(_ frame: BoxFrame, _ text: String, add: Bool) async {
    let tag = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let before = viewing?.hash == frame.hash ? viewing?.tags ?? frame.tags : frame.tags
    guard add ? (2...24).contains(tag.count) && !before.contains(tag) : before.contains(tag) else { return }
    note = nil
    set(add ? before + [tag] : before.filter { $0 != tag }, on: frame.hash)
    do { try await client().tagFrame(frame.hash, tag, add: add) } catch {
      set(before, on: frame.hash)
      note = "The box did not take the tag."
    }
  }

  private func set(_ tags: [String], on hash: String) {
    if let i = frames.firstIndex(where: { $0.hash == hash }) { frames[i].tags = tags }
    if let i = found?.firstIndex(where: { $0.hash == hash }) { found?[i].tags = tags }
    if viewing?.hash == hash { viewing?.tags = tags }
  }

  /// Called as the last cells come on screen.
  func loadMore(after frame: BoxFrame) async {
    guard frame.id == frames.last?.id, !loadingMore, !reachedEnd, load == .loaded else { return }
    let mine = generation
    loadingMore = true
    defer { loadingMore = false }
    guard let page = try? await client().frames(before: frame, limit: pageSize), mine == generation else { return }
    let known = Set(frames.map(\.id))
    frames += page.filter { !known.contains($0.id) }
    reachedEnd = page.count < pageSize
  }
}

@MainActor
@Observable
final class DayModel {
  let date: String
  private(set) var day: BoxDay?
  private(set) var load: BoxListLoad = .loading

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting

  init(date: String, client: @escaping @MainActor () throws -> any BoxRequesting) {
    self.date = date
    self.client = client
  }

  func refresh() async {
    do {
      day = try await client().day(date)
      load = .loaded
    } catch is CancellationError {
      return
    } catch {
      if day == nil { load = .failed("The box did not answer: it may be locked, or the session ended.") }
    }
  }
}
