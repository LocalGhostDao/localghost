import Foundation
import Observation

@MainActor
@Observable
final class NotificationsModel {
  enum Load: Equatable {
    case loading
    case failed(String)
    case loaded
  }

  private(set) var items: [BoxNotification] = []
  private(set) var load: Load = .loading
  private(set) var mutes: [NotificationMute] = []
  /// The notification whose page is open in the list.
  private(set) var expanded: Int64?
  /// The notification whose delete was tapped once: a second tap deletes (Android's ✕ arming).
  private(set) var armedDelete: Int64?
  private(set) var working = false
  private(set) var actionError: String?

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting
  @ObservationIgnored private let now: () -> Date

  init(
    client: @escaping @MainActor () throws -> any BoxRequesting,
    now: @escaping () -> Date = { Date() }
  ) {
    self.client = client
    self.now = now
  }

  var unseenCount: Int { items.filter { !$0.seen }.count }

  /// Everything is muted on the box: the background poll sees a box that looks down.
  var globalMute: NotificationMute? {
    mutes.first { $0.scope == "*" && $0.until > now() }
  }

  func refresh() async {
    if items.isEmpty { load = .loading }
    do {
      let box = try client()
      items = try await box.notifications()
      load = .loaded
      // the mutes are a line on the screen; without them the list is still the list
      mutes = (try? await box.notificationMutes()) ?? mutes
    } catch is CancellationError {
      return
    } catch {
      load = .failed("The box did not answer: it may be locked, or the session ended.")
    }
  }

  func ago(_ notification: BoxNotification) -> String? {
    guard notification.created > 0 else { return nil }
    return NotificationTime.ago(seconds: Int64(now().timeIntervalSince1970) - notification.created)
  }

  /// Opens a notification's page, and tells the box it was seen.
  func toggle(_ id: Int64) async {
    armedDelete = nil
    if expanded == id {
      expanded = nil
      return
    }
    expanded = id
    guard let index = items.firstIndex(where: { $0.id == id }), !items[index].seen else { return }
    items[index].seen = true
    // the list shows it seen either way; the box hears again the next time it is opened
    try? await client().markNotificationSeen(id)
  }

  func tapDelete(_ id: Int64) async {
    guard armedDelete == id else {
      armedDelete = id
      return
    }
    armedDelete = nil
    await act {
      try await $0.deleteNotification(id)
      self.items.removeAll { $0.id == id }
      if self.expanded == id { self.expanded = nil }
    }
  }

  func answer(_ id: Int64, with choice: String) async {
    await act {
      try await $0.answerNotification(id, with: choice)
      if let index = self.items.firstIndex(where: { $0.id == id }) {
        self.items[index].answer = choice
        self.items[index].seen = true
      }
    }
  }

  func muteAll(_ preset: MutePreset) async {
    await act {
      try await $0.muteNotifications(scope: "*", for: preset)
      self.mutes = (try? await $0.notificationMutes()) ?? self.mutes
    }
  }

  func unmuteAll() async {
    await act {
      try await $0.unmuteNotifications(scope: "*")
      self.mutes = (try? await $0.notificationMutes()) ?? self.mutes.filter { $0.scope != "*" }
    }
  }

  private func act(_ work: @MainActor (any BoxRequesting) async throws -> Void) async {
    guard !working else { return }
    working = true
    actionError = nil
    defer { working = false }
    do {
      try await work(try client())
    } catch is CancellationError {
      return
    } catch BoxChannelError.unexpected(409) {
      actionError = "The box already has an answer to that."
    } catch {
      actionError = (error as? LocalizedError)?.errorDescription ?? "The box did not take that."
    }
  }
}
