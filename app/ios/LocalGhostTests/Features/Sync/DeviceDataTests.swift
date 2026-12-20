import Foundation
import Testing
@testable import LocalGhost

@MainActor
struct DeviceDataTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func data(access: LibraryAccess = .all, calendar: CalendarUploadBody? = nil, contacts: ContactsUploadBody? = nil) -> DeviceDataClient {
    DeviceDataClient(
      calendarAccess: { access }, requestCalendar: { .all },
      readCalendar: { device, from, to in
        calendar ?? CalendarUploadBody(device: device, zone: "Europe/London", utcOffset: 0,
          from: Int64(from.timeIntervalSince1970), to: Int64(to.timeIntervalSince1970), calendars: [], events: [])
      },
      contactsAccess: { access }, requestContacts: { .all },
      readContacts: { device in contacts ?? ContactsUploadBody(device: device, contacts: []) }
    )
  }

  @Test
  func theCalendarGoesAsAYearEitherSideUnderThisIPhonesName() async {
    let box = CannedBox(["POST /v1/calendar/upload": #"{"ok":true,"events":0,"removed":3}"#])
    let model = DeviceDataModel(client: { box }, data: data(), device: { "Vlad's iPhone" }, now: { now })
    await model.sendCalendar()
    let body = box.calls.first?.body ?? ""
    #expect(body.contains(#""device":"Vlad's iPhone""#))
    #expect(body.contains(#""from":1768464000"#))
    #expect(body.contains(#""to":1831536000"#))
    #expect(model.calendarLine == "> the box keeps 0 events from this iPhone, 3 gone since the last time")
  }

  @Test
  func anEventIsSentInTheBoxsWords() throws {
    let event = CalendarEventUpload(
      id: 7, cal: 2, calendar: "Work", account: nil, title: "Stand-up", location: nil, notes: nil,
      begin: 100, end: 200, allDay: false, tz: "Europe/London", status: "confirmed", selfResponse: "accepted",
      busy: true, organizer: nil, attendees: nil
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let text = String(decoding: try encoder.encode(event), as: UTF8.self)
    #expect(text == #"{"allDay":false,"begin":100,"busy":true,"cal":2,"calendar":"Work","end":200,"id":7,"self":"accepted","status":"confirmed","title":"Stand-up","tz":"Europe\/London"}"#)
  }

  @Test
  func contactsGoWholeAndARefusalIsSaid() async {
    let people = ContactsUploadBody(device: "iPhone", contacts: [
      ContactUpload(lookup: "ABC", name: "Ana Pop", given: "Ana", family: "Pop", nickname: nil, org: nil, title: nil,
        numbers: [ContactNumberUpload(number: "+40 700", label: "mobile")], emails: nil, birthday: "--03-12"),
    ])
    let box = CannedBox(["POST /v1/contacts/upload": #"{"ok":true,"contacts":1,"removed":0}"#])
    let model = DeviceDataModel(client: { box }, data: data(contacts: people), device: { "iPhone" }, now: { now })
    await model.sendContacts()
    #expect(box.calls.first?.body.contains(#""lookup":"ABC""#) == true)
    #expect(model.contactsLine == "> the box keeps 1 contacts from this iPhone")
    box.answer("POST /v1/contacts/upload", json: #"{"ok":false}"#)
    await model.sendContacts()
    #expect(model.contactsLine == "The contacts did not go: the box did not take them.")
  }

  @Test
  func withoutAccessNothingIsRead() async {
    let box = CannedBox()
    let model = DeviceDataModel(client: { box }, data: data(access: .denied), device: { "iPhone" }, now: { now })
    await model.sendCalendar()
    await model.sendContacts()
    #expect(box.calls.isEmpty)
  }

  @Test
  func idsAreStableAndPositiveAndBirthdaysAreTheBoxsShape() {
    #expect(StableID.of("event-1") == StableID.of("event-1"))
    #expect(StableID.of("event-1") != StableID.of("event-2"))
    #expect(StableID.of("") > 0)
    #expect(LiveDeviceData.birthday(DateComponents(year: 1990, month: 3, day: 12)) == "1990-03-12")
    #expect(LiveDeviceData.birthday(DateComponents(month: 7, day: 4)) == "--07-04")
    #expect(LiveDeviceData.birthday(nil) == nil)
  }
}
