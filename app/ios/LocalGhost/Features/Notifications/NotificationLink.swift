import Foundation
import Observation

/// Where a notification goes when it is tapped, in the list or on the lock screen. The box names
/// it ("map:2026-09-28", "memories:4182", "checkin", "status"); one from before links goes by who
/// said it and what kind it is. An argument that is not the shape it should be is dropped.
nonisolated enum NotificationLink: Sendable, Equatable {
  case nowhere, notifications, status, checkIn, news, calendar
  case map(String)
  case day(String)
  case memories, near, phrases
  case story(Int64)
  case memory(Int64)
  case mail(Int64)
  case shadow(String)

  static func resolve(_ link: String, service: String, kind: String) -> NotificationLink {
    let text = link.trimmingCharacters(in: .whitespaces)
    let cut = text.firstIndex(of: ":")
    let head = cut.map { String(text[..<$0]) } ?? text
    let argument = cut.map { String(text[text.index(after: $0)...]) } ?? ""
    let day = DayWords.valid(argument) ? argument : ""
    switch head {
    case "map": return .map(day)
    case "day": return day.isEmpty ? .memories : .day(day)
    case "memories" where argument == "near": return .near
    case "memories": return Int64(argument).map(NotificationLink.memory) ?? .memories
    case "mail": return .mail(Int64(argument) ?? 0)
    case "shadow": return .shadow(shadow(argument))
    case "checkin": return .checkIn
    case "news": return .news
    case "status": return .status
    case "calendar": return .calendar
    case "notifications", "notification": return .notifications
    default: break
    }
    let who = service.hasPrefix("ghost.") ? String(service.dropFirst(6)) : service
    switch (who, kind) {
    case ("framed", "highlight"): return .map("")
    case ("cued", "nearby"): return .near
    case ("cued", "reflection"): return .memories
    case ("secd", "checkin"): return .checkIn
    case ("synthd", "news"): return .news
    case ("noted", "mail"): return .mail(0)
    case ("watchd", _), ("shadowd", _): return .status
    default: return kind == "alert" ? .status : .nowhere
    }
  }

  /// A tap on the widget. Only the app's own widget sends these: the scheme is registered nowhere,
  /// so no page and no other app can.
  static func widget(_ url: URL) -> NotificationLink? {
    guard url.scheme == "localghost" else { return nil }
    switch url.host {
    case "phrases": return .phrases
    case "news": return Int64(url.lastPathComponent).map(NotificationLink.story) ?? .news
    default: return nil
    }
  }

  private static func shadow(_ argument: String) -> String {
    if argument.hasPrefix("chat:") { return Int64(argument.dropFirst(5)) == nil ? "" : argument }
    let plain = argument.allSatisfy { $0 == "-" || ("a"..."z").contains($0) }
    return plain && argument.count <= 41 ? argument : ""
  }

  /// What a tap opens, in a few words; "" for nothing beyond the notification itself.
  var words: String {
    switch self {
    case .nowhere, .notifications: ""
    case .status: "open Box Status ›"
    case .checkIn: "open CHECK-IN ›"
    case .news: "open NEWS ›"
    case .calendar: "open CALENDAR ›"
    case .map: "open on MAP ›"
    case .day: "open the day ›"
    case .memories: "open in MEMORIES ›"
    case .near: "see what is near ›"
    case .phrases: "open PHRASES ›"
    case .story: "open the story ›"
    case .memory: "open the memory ›"
    case .mail(let id): id > 0 ? "open the mail ›" : "open MAIL ›"
    case .shadow: "open SHADOW ›"
    }
  }
}

/// A tap on a notification outside the app, held until the signed-in shell is there to follow it
/// (the app may have been closed, or waiting for the PIN).
@MainActor
@Observable
final class NotificationTaps {
  static let shared = NotificationTaps()
  private(set) var waiting: NotificationLink?

  func tapped(_ link: NotificationLink) { waiting = link == .nowhere ? .notifications : link }

  func take() -> NotificationLink? {
    defer { waiting = nil }
    return waiting
  }
}
