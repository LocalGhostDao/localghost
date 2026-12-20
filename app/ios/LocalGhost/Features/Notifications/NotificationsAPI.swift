import Foundation

// THE BOX'S NOTIFICATIONS: what its daemons said in the last week, newest first
// (`/v1/notifications/list`), each one seen, deleted or, for an ask, answered on the box. Reading
// the list takes nothing from the background poll's cursor. The mute is the box's too
// (`/v1/notifications/mute`): everything, or one daemon, for a while or until it is turned back on.

nonisolated struct BoxNotification: Decodable, Sendable, Equatable, Identifiable {
  let id: Int64
  let service: String
  let kind: String
  let title: String
  let body: String
  var seen: Bool
  /// An ask: the choices the box offers, and the one taken ("" until then).
  let options: [String]
  var answer: String
  let created: Int64
  /// Where it points: "status", "news", "map:<day>", "memories:<id>", "" for none.
  let link: String

  private enum CodingKeys: String, CodingKey {
    case id, service, kind, title, body, seen, options, answer, created, link
  }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decode(Int64.self, forKey: .id)
    service = try values.decodeIfPresent(String.self, forKey: .service) ?? ""
    kind = try values.decodeIfPresent(String.self, forKey: .kind) ?? "message"
    title = try values.decodeIfPresent(String.self, forKey: .title) ?? ""
    body = try values.decodeIfPresent(String.self, forKey: .body) ?? ""
    seen = try values.decodeIfPresent(Bool.self, forKey: .seen) ?? false
    options = try values.decodeIfPresent([String].self, forKey: .options) ?? []
    answer = try values.decodeIfPresent(String.self, forKey: .answer) ?? ""
    created = try values.decodeIfPresent(Int64.self, forKey: .created) ?? 0
    link = try values.decodeIfPresent(String.self, forKey: .link) ?? ""
  }

  init(
    id: Int64, service: String, kind: String = "message", title: String, body: String,
    seen: Bool = false, options: [String] = [], answer: String = "", created: Int64 = 0, link: String = ""
  ) {
    self.id = id
    self.service = service
    self.kind = kind
    self.title = title
    self.body = body
    self.seen = seen
    self.options = options
    self.answer = answer
    self.created = created
    self.link = link
  }

  var isAsk: Bool { !options.isEmpty }

  /// "noted", "cued · ask": the daemon without its prefix, and the kind when it says something.
  var source: String {
    let name = service.hasPrefix("ghost.") ? String(service.dropFirst(6)) : service
    return kind.isEmpty || kind == "message" ? name : "\(name) · \(kind)"
  }
}

nonisolated enum NotificationTime {
  /// "just now", "3 min ago", "2 h ago", "4 days ago": Android's NotificationTime.ago.
  static func ago(seconds: Int64) -> String {
    switch seconds {
    case ..<90: "just now"
    case ..<3600: "\(seconds / 60) min ago"
    case ..<(2 * 86400): "\(seconds / 3600) h ago"
    default: "\(seconds / 86400) days ago"
    }
  }
}

/// A mute on the box: everything ("*") or one daemon, until a time.
nonisolated struct NotificationMute: Equatable, Sendable {
  let scope: String
  let until: Date

  /// The box stores "forever" as a time decades away.
  var isForever: Bool { until.timeIntervalSinceNow > 50 * 365 * 86400 }
}

nonisolated enum MutePreset: String, CaseIterable, Sendable {
  case hour = "1h"
  case day = "1d"
  case week = "1w"
  case forever

  var label: String {
    switch self {
    case .hour: "An hour"
    case .day: "A day"
    case .week: "A week"
    case .forever: "Until I turn them back on"
    }
  }
}

nonisolated struct NotificationList: Decodable, Sendable {
  let notifications: [BoxNotification]

  private enum CodingKeys: String, CodingKey { case notifications }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    notifications = try values.decodeIfPresent([BoxNotification].self, forKey: .notifications) ?? []
  }
}

nonisolated struct MuteList: Decodable, Sendable {
  let mutes: [String: Int64]?
}

private nonisolated struct NotificationRef: Encodable, Sendable {
  let id: Int64
}

private nonisolated struct NotificationAnswer: Encodable, Sendable {
  let id: Int64
  let answer: String
}

private nonisolated struct MuteChange: Encodable, Sendable {
  let scope: String
  var preset: String?
  var clear: Bool?
}

extension BoxRequesting {
  func notifications() async throws -> [BoxNotification] {
    let list: NotificationList = try await getJSON("/v1/notifications/list")
    return list.notifications
  }

  func markNotificationSeen(_ id: Int64) async throws {
    let _: BoxAck = try await postJSON("/v1/notifications/seen", body: NotificationRef(id: id))
  }

  func deleteNotification(_ id: Int64) async throws {
    let _: BoxAck = try await postJSON("/v1/notifications/delete", body: NotificationRef(id: id))
  }

  func answerNotification(_ id: Int64, with choice: String) async throws {
    let _: BoxAck = try await postJSON(
      "/v1/notifications/answer", body: NotificationAnswer(id: id, answer: choice)
    )
  }

  func notificationMutes() async throws -> [NotificationMute] {
    let list: MuteList = try await getJSON("/v1/notifications/mute")
    return (list.mutes ?? [:])
      .map { NotificationMute(scope: $0.key, until: Date(timeIntervalSince1970: TimeInterval($0.value))) }
      .sorted { $0.scope < $1.scope }
  }

  func muteNotifications(scope: String, for preset: MutePreset) async throws {
    let _: BoxAck = try await postJSON(
      "/v1/notifications/mute", body: MuteChange(scope: scope, preset: preset.rawValue)
    )
  }

  func unmuteNotifications(scope: String) async throws {
    let _: BoxAck = try await postJSON(
      "/v1/notifications/mute", body: MuteChange(scope: scope, clear: true)
    )
  }
}
