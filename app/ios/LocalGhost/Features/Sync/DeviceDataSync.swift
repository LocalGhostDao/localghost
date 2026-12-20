import Contacts
import CryptoKit
import EventKit
import Foundation
import Observation
import UIKit

// THE CALENDAR AND THE CONTACTS, sent to the box on a tap, as the Android app's CalendarSync and
// ContactsSync do: a window of the calendar (a year back, a year ahead) replacing what the box held
// for that window from this iPhone (`/v1/calendar/upload`), and the whole set of contacts replacing
// this iPhone's (`/v1/contacts/upload`). Read only: nothing is ever written to the calendar or the
// contacts. The box keys every row by this iPhone's name, so another phone's are left alone.

nonisolated struct CalendarSourceUpload: Encodable, Sendable, Equatable {
  let id: Int64
  let name: String
  let account: String?
  let type: String?
  let color: String?
  let visible: Bool
  let events: Int
}

nonisolated struct CalendarAttendeeUpload: Encodable, Sendable, Equatable {
  let name: String?
  let email: String?
  let status: String?
}

nonisolated struct CalendarEventUpload: Encodable, Sendable, Equatable {
  let id: Int64
  let cal: Int64
  let calendar: String?
  let account: String?
  let title: String
  let location: String?
  let notes: String?
  let begin: Int64
  let end: Int64
  let allDay: Bool
  let tz: String?
  let status: String?
  let selfResponse: String?
  let busy: Bool
  let organizer: String?
  let attendees: [CalendarAttendeeUpload]?

  private enum CodingKeys: String, CodingKey {
    case id, cal, calendar, account, title, location, notes, begin, end, allDay, tz, status, busy, organizer, attendees
    case selfResponse = "self"
  }
}

nonisolated struct CalendarUploadBody: Encodable, Sendable, Equatable {
  let device: String
  let zone: String
  let utcOffset: Int
  let from: Int64
  let to: Int64
  let calendars: [CalendarSourceUpload]
  let events: [CalendarEventUpload]
}

nonisolated struct ContactNumberUpload: Encodable, Sendable, Equatable {
  let number: String
  let label: String?
}

nonisolated struct ContactEmailUpload: Encodable, Sendable, Equatable {
  let address: String
  let label: String?
}

nonisolated struct ContactUpload: Encodable, Sendable, Equatable {
  let lookup: String
  let name: String
  let given: String?
  let family: String?
  let nickname: String?
  let org: String?
  let title: String?
  let numbers: [ContactNumberUpload]?
  let emails: [ContactEmailUpload]?
  /// YYYY-MM-DD, or --MM-DD when the year is not known.
  let birthday: String?
}

nonisolated struct ContactsUploadBody: Encodable, Sendable, Equatable {
  let device: String
  let contacts: [ContactUpload]
}

/// What the box answers to an upload: how many it keeps, how many of this iPhone's it dropped.
nonisolated struct UploadAnswer: Decodable, Sendable, Equatable {
  let ok: Bool
  let events: Int?
  let contacts: Int?
  let removed: Int?
}

extension BoxRequesting {
  func uploadCalendar(_ body: CalendarUploadBody) async throws -> UploadAnswer {
    let answer: UploadAnswer = try await postJSON("/v1/calendar/upload", body: body)
    guard answer.ok else { throw BoxChannelError.malformed }
    return answer
  }

  func uploadContacts(_ body: ContactsUploadBody) async throws -> UploadAnswer {
    let answer: UploadAnswer = try await postJSON("/v1/contacts/upload", body: body)
    guard answer.ok else { throw BoxChannelError.malformed }
    return answer
  }
}

nonisolated enum StableID {
  /// A positive 63-bit number from a string: the box wants numeric ids, iOS gives strings.
  static func of(_ text: String) -> Int64 {
    let digest = SHA256.hash(data: Data(text.utf8))
    let value = digest.prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) } & 0x7FFF_FFFF_FFFF_FFFF
    return value == 0 ? 1 : Int64(value)
  }
}

/// What the screen and the tests ask of the calendar and the contacts.
struct DeviceDataClient {
  let calendarAccess: @MainActor () -> LibraryAccess
  let requestCalendar: @MainActor () async -> LibraryAccess
  /// The calendar between the two times, as the box takes it.
  let readCalendar: @MainActor (_ device: String, _ from: Date, _ to: Date) async throws -> CalendarUploadBody
  let contactsAccess: @MainActor () -> LibraryAccess
  let requestContacts: @MainActor () async -> LibraryAccess
  let readContacts: @MainActor (_ device: String) async throws -> ContactsUploadBody

  static let live = DeviceDataClient(
    calendarAccess: { LiveDeviceData.calendarAccess() },
    requestCalendar: { await LiveDeviceData.requestCalendar() },
    readCalendar: { device, from, to in try await LiveDeviceData.readCalendar(device: device, from: from, to: to) },
    contactsAccess: { LiveDeviceData.contactsAccess() },
    requestContacts: { await LiveDeviceData.requestContacts() },
    readContacts: { device in try await LiveDeviceData.readContacts(device: device) }
  )
}

/// EventKit and Contacts, made and used off the main actor.
nonisolated enum LiveDeviceData {
  static func calendarAccess() -> LibraryAccess {
    switch EKEventStore.authorizationStatus(for: .event) {
    case .notDetermined: .notAsked
    case .fullAccess: .all
    case .writeOnly, .denied: .denied
    case .restricted: .restricted
    @unknown default: .denied
    }
  }

  static func requestCalendar() async -> LibraryAccess {
    _ = try? await EKEventStore().requestFullAccessToEvents()
    return calendarAccess()
  }

  static func readCalendar(device: String, from: Date, to: Date) async throws -> CalendarUploadBody {
    let store = EKEventStore()
    let calendars = store.calendars(for: .event)
    var counts: [String: Int] = [:]
    var events: [CalendarEventUpload] = []
    // EventKit answers at most four years a predicate; two years is one ask
    let matching = store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil))
    for event in matching {
      guard let calendar = event.calendar, let start = event.startDate else { continue }
      counts[calendar.calendarIdentifier, default: 0] += 1
      let me = event.attendees?.first { $0.isCurrentUser }
      events.append(CalendarEventUpload(
        id: StableID.of(event.calendarItemIdentifier),
        cal: StableID.of(calendar.calendarIdentifier),
        calendar: calendar.title,
        account: calendar.source?.title,
        title: event.title ?? "",
        location: event.location,
        notes: event.notes,
        begin: Int64(start.timeIntervalSince1970),
        end: Int64((event.endDate ?? start).timeIntervalSince1970),
        allDay: event.isAllDay,
        tz: event.timeZone?.identifier,
        status: words(event.status),
        selfResponse: me.map { words($0.participantStatus) },
        busy: event.availability == .busy,
        organizer: event.organizer?.name,
        attendees: event.attendees.map { people in
          people.map { CalendarAttendeeUpload(name: $0.name, email: email($0.url), status: words($0.participantStatus)) }
        }
      ))
    }
    let sources = calendars.map { calendar in
      CalendarSourceUpload(
        id: StableID.of(calendar.calendarIdentifier), name: calendar.title, account: calendar.source?.title,
        type: kind(calendar.type), color: hex(calendar.cgColor), visible: true,
        events: counts[calendar.calendarIdentifier] ?? 0
      )
    }
    let zone = TimeZone.current
    return CalendarUploadBody(
      device: device, zone: zone.identifier, utcOffset: zone.secondsFromGMT(for: from),
      from: Int64(from.timeIntervalSince1970), to: Int64(to.timeIntervalSince1970),
      calendars: sources, events: events
    )
  }

  static func contactsAccess() -> LibraryAccess {
    switch CNContactStore.authorizationStatus(for: .contacts) {
    case .notDetermined: return .notAsked
    case .authorized: return .all
    case .denied: return .denied
    case .restricted: return .restricted
    default: return .limited // iOS 18's limited access: the contacts the person chose
    }
  }

  static func requestContacts() async -> LibraryAccess {
    _ = try? await CNContactStore().requestAccess(for: .contacts)
    return contactsAccess()
  }

  static func readContacts(device: String) async throws -> ContactsUploadBody {
    let keys: [CNKeyDescriptor] = [
      CNContactIdentifierKey, CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey,
      CNContactOrganizationNameKey, CNContactJobTitleKey, CNContactPhoneNumbersKey,
      CNContactEmailAddressesKey, CNContactBirthdayKey,
    ].map { $0 as CNKeyDescriptor } + [CNContactFormatter.descriptorForRequiredKeys(for: .fullName)]
    let request = CNContactFetchRequest(keysToFetch: keys)
    var out: [ContactUpload] = []
    try CNContactStore().enumerateContacts(with: request) { contact, _ in
      let name = CNContactFormatter.string(from: contact, style: .fullName) ?? ""
      let numbers = contact.phoneNumbers.map {
        ContactNumberUpload(number: $0.value.stringValue, label: $0.label.map(CNLabeledValue<NSString>.localizedString(forLabel:)))
      }
      let emails = contact.emailAddresses.map {
        ContactEmailUpload(address: $0.value as String, label: $0.label.map(CNLabeledValue<NSString>.localizedString(forLabel:)))
      }
      out.append(ContactUpload(
        lookup: contact.identifier, name: name,
        given: blankToNil(contact.givenName), family: blankToNil(contact.familyName),
        nickname: blankToNil(contact.nickname), org: blankToNil(contact.organizationName),
        title: blankToNil(contact.jobTitle),
        numbers: numbers.isEmpty ? nil : numbers, emails: emails.isEmpty ? nil : emails,
        birthday: birthday(contact.birthday)
      ))
    }
    return ContactsUploadBody(device: device, contacts: out)
  }

  static func birthday(_ parts: DateComponents?) -> String? {
    guard let parts, let month = parts.month, let day = parts.day else { return nil }
    if let year = parts.year { return String(format: "%04d-%02d-%02d", year, month, day) }
    return String(format: "--%02d-%02d", month, day)
  }

  private static func blankToNil(_ text: String) -> String? { text.isEmpty ? nil : text }

  private static func words(_ status: EKEventStatus) -> String? {
    switch status {
    case .confirmed: "confirmed"
    case .tentative: "tentative"
    case .canceled: "cancelled"
    default: nil
    }
  }

  private static func words(_ status: EKParticipantStatus) -> String {
    switch status {
    case .accepted: "accepted"
    case .declined: "declined"
    case .tentative: "tentative"
    case .pending: "invited"
    default: "none"
    }
  }

  private static func kind(_ type: EKCalendarType) -> String {
    switch type {
    case .local: "local"
    case .calDAV: "caldav"
    case .exchange: "exchange"
    case .subscription: "subscription"
    case .birthday: "birthday"
    @unknown default: "other"
    }
  }

  private static func email(_ url: URL) -> String? {
    url.scheme?.lowercased() == "mailto" ? String(url.absoluteString.dropFirst("mailto:".count)) : nil
  }

  private static func hex(_ color: CGColor?) -> String? {
    guard let color, let rgb = color.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
          let parts = rgb.components, parts.count >= 3
    else { return nil }
    return String(format: "#%02X%02X%02X", Int(parts[0] * 255), Int(parts[1] * 255), Int(parts[2] * 255))
  }
}

@MainActor
@Observable
final class DeviceDataModel {
  private(set) var calendarAccess: LibraryAccess
  private(set) var contactsAccess: LibraryAccess
  private(set) var calendarLine: String?
  private(set) var contactsLine: String?
  private(set) var working = false

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting
  @ObservationIgnored private let data: DeviceDataClient
  @ObservationIgnored private let device: @MainActor () -> String
  @ObservationIgnored private let now: () -> Date

  init(
    client: @escaping @MainActor () throws -> any BoxRequesting,
    data: DeviceDataClient = .live,
    device: @escaping @MainActor () -> String,
    now: @escaping () -> Date = { Date() }
  ) {
    self.client = client
    self.data = data
    self.device = device
    self.now = now
    calendarAccess = data.calendarAccess()
    contactsAccess = data.contactsAccess()
  }

  func refreshAccess() {
    calendarAccess = data.calendarAccess()
    contactsAccess = data.contactsAccess()
  }

  func askCalendar() async { calendarAccess = await data.requestCalendar() }
  func askContacts() async { contactsAccess = await data.requestContacts() }

  /// A year back and a year ahead, replacing what the box held for that window from this iPhone.
  func sendCalendar() async {
    guard calendarAccess.canRead, !working else { return }
    working = true
    defer { working = false }
    calendarLine = "> reading the calendar…"
    do {
      let today = now()
      let body = try await data.readCalendar(device(), today.addingTimeInterval(-365 * 86400), today.addingTimeInterval(365 * 86400))
      calendarLine = "> sending \(body.events.count) events…"
      let answer = try await client().uploadCalendar(body)
      calendarLine = "> the box keeps \(answer.events ?? body.events.count) events from this iPhone"
        + ((answer.removed ?? 0) > 0 ? ", \(answer.removed!) gone since the last time" : "")
    } catch {
      calendarLine = "The calendar did not go: the box did not take it."
    }
  }

  func sendContacts() async {
    guard contactsAccess.canRead, !working else { return }
    working = true
    defer { working = false }
    contactsLine = "> reading the contacts…"
    do {
      let body = try await data.readContacts(device())
      contactsLine = "> sending \(body.contacts.count) contacts…"
      let answer = try await client().uploadContacts(body)
      contactsLine = "> the box keeps \(answer.contacts ?? body.contacts.count) contacts from this iPhone"
        + ((answer.removed ?? 0) > 0 ? ", \(answer.removed!) gone since the last time" : "")
    } catch {
      contactsLine = "The contacts did not go: the box did not take them."
    }
  }
}
