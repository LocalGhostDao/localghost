import Foundation

// WHAT THE BOX HOLDS OF THE PHONE'S CALENDAR AND CONTACTS. The Android app sends them
// (`/v1/calendar/upload`, `/v1/contacts/upload`); these screens read what the box has and can
// tell it to drop all of it. This iPhone sends neither yet (#15).

nonisolated struct CalendarSourceInfo: Decodable, Sendable, Equatable {
  let name: String?
  let account: String?
}

nonisolated struct CalendarMeta: Decodable, Sendable, Equatable {
  let at: Int64
  let device: String
  let from: Int64
  let to: Int64
  let events: Int
  let calendars: [CalendarSourceInfo]?
}

nonisolated struct CalendarPage: Decodable, Sendable, Equatable {
  let events: [HomeCalendarEvent]
  let from: Int64
  let to: Int64
  let meta: CalendarMeta?

  private enum CodingKeys: String, CodingKey { case events, from, to, meta }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    events = try values.decodeIfPresent([HomeCalendarEvent].self, forKey: .events) ?? []
    from = try values.decodeIfPresent(Int64.self, forKey: .from) ?? 0
    to = try values.decodeIfPresent(Int64.self, forKey: .to) ?? 0
    meta = try values.decodeIfPresent(CalendarMeta.self, forKey: .meta)
  }
}

nonisolated struct ContactNumber: Decodable, Sendable, Equatable, Hashable {
  let number: String
  let label: String?
}

nonisolated struct ContactEmail: Decodable, Sendable, Equatable, Hashable {
  let address: String
  let label: String?
}

nonisolated struct BoxContact: Decodable, Sendable, Equatable, Identifiable {
  let key: String
  let name: String
  let org: String?
  let title: String?
  let nickname: String?
  let starred: Bool
  let numbers: [ContactNumber]
  let emails: [ContactEmail]
  /// YYYY-MM-DD, or --MM-DD when the year is not known.
  let birthday: String?

  var id: String { key }

  private enum CodingKeys: String, CodingKey {
    case key, name, org, title, nickname, starred, numbers, emails, birthday
  }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    key = try values.decode(String.self, forKey: .key)
    name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
    org = try values.decodeIfPresent(String.self, forKey: .org)
    title = try values.decodeIfPresent(String.self, forKey: .title)
    nickname = try values.decodeIfPresent(String.self, forKey: .nickname)
    starred = try values.decodeIfPresent(Bool.self, forKey: .starred) ?? false
    numbers = try values.decodeIfPresent([ContactNumber].self, forKey: .numbers) ?? []
    emails = try values.decodeIfPresent([ContactEmail].self, forKey: .emails) ?? []
    birthday = try values.decodeIfPresent(String.self, forKey: .birthday)
  }

  /// "Acme · Engineer", what is under the name.
  var work: String? {
    let parts = [org, title].compactMap { $0 }.filter { !$0.isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  /// "12 March", or "12 March 1990" when the year is known.
  var birthdayText: String? {
    guard let birthday, !birthday.isEmpty else { return nil }
    let parts = birthday.split(separator: "-", omittingEmptySubsequences: true).map(String.init)
    guard parts.count >= 2, let month = Int(parts[parts.count - 2]), let day = Int(parts[parts.count - 1]),
          (1...12).contains(month)
    else { return birthday }
    let monthName = DateFormatter().monthSymbols[month - 1]
    return parts.count == 3 ? "\(day) \(monthName) \(parts[0])" : "\(day) \(monthName)"
  }
}

nonisolated struct ContactsMeta: Decodable, Sendable, Equatable {
  let at: Int64
  let device: String
  let contacts: Int
}

nonisolated struct ContactsPage: Decodable, Sendable, Equatable {
  let contacts: [BoxContact]
  let meta: ContactsMeta?

  private enum CodingKeys: String, CodingKey { case contacts, meta }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    contacts = try values.decodeIfPresent([BoxContact].self, forKey: .contacts) ?? []
    meta = try values.decodeIfPresent(ContactsMeta.self, forKey: .meta)
  }
}

private nonisolated struct EmptyBody: Encodable, Sendable {}

extension BoxRequesting {
  /// The events overlapping from..to (unix seconds); with a search, the ones matching every word
  /// of it. No window is the next thirty days.
  func calendar(from: Int64 = 0, to: Int64 = 0, search: String = "") async throws -> CalendarPage {
    var query: [(String, String)] = []
    if from > 0, to > from {
      query += [("from", String(from)), ("to", String(to))]
    }
    let words = search.trimmingCharacters(in: .whitespacesAndNewlines)
    if !words.isEmpty { query.append(("q", String(words.prefix(200)))) }
    return try await getJSON(BoxPath.make("/v1/calendar", query))
  }

  func forgetCalendar() async throws {
    let _: BoxAck = try await postJSON("/v1/calendar/forget", body: EmptyBody())
  }

  func contacts(search: String = "") async throws -> ContactsPage {
    let words = search.trimmingCharacters(in: .whitespacesAndNewlines)
    let query: [(String, String)] = words.isEmpty ? [] : [("q", String(words.prefix(200)))]
    return try await getJSON(BoxPath.make("/v1/contacts", query))
  }

  func forgetContacts() async throws {
    let _: BoxAck = try await postJSON("/v1/contacts/forget", body: EmptyBody())
  }
}
