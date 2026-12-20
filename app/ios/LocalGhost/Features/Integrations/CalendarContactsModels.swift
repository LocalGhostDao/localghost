import Foundation
import Observation

/// What a box-held list screen is doing.
nonisolated enum BoxListLoad: Equatable, Sendable {
  case loading
  case failed(String)
  case loaded
}

@MainActor
@Observable
final class CalendarModel {
  private(set) var page: CalendarPage?
  private(set) var load: BoxListLoad = .loading
  private(set) var working = false
  private(set) var actionError: String?
  var search = ""

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting
  /// A search typed while an earlier one is on its way: only the last one's answer is shown.
  @ObservationIgnored private var asking = 0

  init(client: @escaping @MainActor () throws -> any BoxRequesting) {
    self.client = client
  }

  /// The events by day, in the order they come: (day's start, the events that begin that day).
  var days: [(day: Date, events: [HomeCalendarEvent])] {
    let calendar = Calendar.current
    var out: [(day: Date, events: [HomeCalendarEvent])] = []
    for event in (page?.events ?? []).sorted(by: { $0.begin < $1.begin }) {
      let day = calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(event.begin)))
      if let last = out.last, last.day == day {
        out[out.count - 1].events.append(event)
      } else {
        out.append((day: day, events: [event]))
      }
    }
    return out
  }

  func refresh() async {
    asking += 1
    let mine = asking
    if page == nil { load = .loading }
    do {
      let answer = try await client().calendar(search: search)
      guard mine == asking else { return }
      page = answer
      load = .loaded
    } catch is CancellationError {
      return
    } catch {
      guard mine == asking else { return }
      load = .failed("The box did not answer: it may be locked, or the session ended.")
    }
  }

  func forget() async {
    guard !working else { return }
    working = true
    actionError = nil
    defer { working = false }
    do {
      try await client().forgetCalendar()
      page = nil
      await refresh()
    } catch is CancellationError {
      return
    } catch {
      actionError = "The box did not drop the calendar. Nothing was changed."
    }
  }

  func updated(_ meta: CalendarMeta) -> String {
    let date = Date(timeIntervalSince1970: TimeInterval(meta.at))
    return "From \(meta.device.isEmpty ? "a phone" : meta.device), \(meta.events) events, sent \(date.formatted(.relative(presentation: .named, unitsStyle: .wide)))."
  }

  /// "09:30 – 10:00", "all day".
  func when(_ event: HomeCalendarEvent) -> String {
    if event.allDay == true { return "all day" }
    let begin = Date(timeIntervalSince1970: TimeInterval(event.begin))
    let end = Date(timeIntervalSince1970: TimeInterval(event.end))
    let time = Date.FormatStyle(date: .omitted, time: .shortened)
    return event.end > event.begin ? "\(begin.formatted(time)) – \(end.formatted(time))" : begin.formatted(time)
  }
}

@MainActor
@Observable
final class ContactsModel {
  private(set) var page: ContactsPage?
  private(set) var load: BoxListLoad = .loading
  private(set) var working = false
  private(set) var actionError: String?
  private(set) var expanded: String?
  var search = ""

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting
  @ObservationIgnored private var asking = 0

  init(client: @escaping @MainActor () throws -> any BoxRequesting) {
    self.client = client
  }

  func refresh() async {
    asking += 1
    let mine = asking
    if page == nil { load = .loading }
    do {
      let answer = try await client().contacts(search: search)
      guard mine == asking else { return }
      page = answer
      load = .loaded
    } catch is CancellationError {
      return
    } catch {
      guard mine == asking else { return }
      load = .failed("The box did not answer: it may be locked, or the session ended.")
    }
  }

  func toggle(_ key: String) {
    expanded = expanded == key ? nil : key
  }

  func forget() async {
    guard !working else { return }
    working = true
    actionError = nil
    defer { working = false }
    do {
      try await client().forgetContacts()
      page = nil
      expanded = nil
      await refresh()
    } catch is CancellationError {
      return
    } catch {
      actionError = "The box did not drop the contacts. Nothing was changed."
    }
  }

  func updated(_ meta: ContactsMeta) -> String {
    let date = Date(timeIntervalSince1970: TimeInterval(meta.at))
    return "From \(meta.device.isEmpty ? "a phone" : meta.device), \(meta.contacts) contacts, sent \(date.formatted(.relative(presentation: .named, unitsStyle: .wide)))."
  }
}
