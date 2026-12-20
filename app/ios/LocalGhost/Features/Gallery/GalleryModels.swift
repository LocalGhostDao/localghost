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
