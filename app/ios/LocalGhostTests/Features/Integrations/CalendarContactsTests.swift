import Foundation
import Testing
@testable import LocalGhost

@MainActor
struct CalendarContactsTests {
  private let calendarPage = """
    {"ok":true,"from":1800000000,"to":1802592000,
     "events":[
       {"key":"a:2","id":2,"cal":1,"calendar":"Work","title":"Stand-up","begin":1800090000,"end":1800091800},
       {"key":"a:1","id":1,"cal":1,"calendar":"Home","title":"Dentist","location":"High St","begin":1800003600,"end":1800007200},
       {"key":"a:3","id":3,"cal":1,"title":"Holiday","begin":1800086400,"end":1800172800,"allDay":true}
     ],
     "meta":{"at":1799990000,"device":"Pixel 8","from":1799000000,"to":1803000000,"events":3,"removed":0,"calendars":[{"name":"Work"}]}}
    """

  private let contactsPage = """
    {"ok":true,"meta":{"at":1799990000,"device":"Pixel 8","contacts":2,"removed":0,"numbers":2,"emails":1,"birthdays":1},
     "contacts":[
       {"key":"c:1","id":1,"name":"Ana Pop","org":"Acme","title":"Engineer","starred":true,
        "numbers":[{"number":"+40 700 000 000","label":"mobile"}],"emails":[{"address":"ana@example.com"}],"birthday":"1990-03-12"},
       {"key":"c:2","id":2,"name":"Bob","birthday":"--07-04"}
     ]}
    """

  @Test
  func theCalendarComesInTimeOrderByDay() async {
    let box = CannedBox(["GET /v1/calendar": calendarPage])
    let model = CalendarModel(client: { box })
    await model.refresh()
    #expect(model.load == .loaded)
    let titles = model.days.flatMap { $0.events.map(\.title) }
    #expect(titles == ["Dentist", "Holiday", "Stand-up"])
    #expect(model.page?.meta?.device == "Pixel 8")
    #expect(model.when(model.page!.events[2]) == "all day")
  }

  @Test
  func aCalendarSearchGoesAsOneEscapedQuery() async {
    let box = CannedBox(["GET /v1/calendar?q=caf%C3%A9%20co": #"{"ok":true,"events":null}"#])
    let model = CalendarModel(client: { box })
    model.search = "  café co "
    await model.refresh()
    #expect(model.load == .loaded)
    #expect(model.days.isEmpty)
    #expect(box.calls.first?.path == "/v1/calendar?q=caf%C3%A9%20co")
  }

  @Test
  func forgettingTheCalendarAsksTheBoxThenReads() async {
    let box = CannedBox(["GET /v1/calendar": calendarPage, "POST /v1/calendar/forget": #"{"ok":true}"#])
    let model = CalendarModel(client: { box })
    await model.refresh()
    box.answer("GET /v1/calendar", json: #"{"ok":true,"events":[]}"#)
    await model.forget()
    #expect(box.calls.map { "\($0.method) \($0.path)" } == ["GET /v1/calendar", "POST /v1/calendar/forget", "GET /v1/calendar"])
    #expect(model.page?.meta == nil)
    #expect(model.actionError == nil)
  }

  @Test
  func aRefusedForgetSaysNothingChanged() async {
    let box = CannedBox(["GET /v1/calendar": calendarPage])
    box.fail("POST /v1/calendar/forget", with: BoxChannelError.appearsDown)
    let model = CalendarModel(client: { box })
    await model.refresh()
    await model.forget()
    #expect(model.page?.events.count == 3)
    #expect(model.actionError != nil)
  }

  @Test
  func contactsDecodeWithWhatIsMissing() async {
    let box = CannedBox(["GET /v1/contacts": contactsPage])
    let model = ContactsModel(client: { box })
    await model.refresh()
    let people = model.page?.contacts ?? []
    #expect(people.map(\.name) == ["Ana Pop", "Bob"])
    #expect(people[0].starred)
    #expect(people[0].work == "Acme · Engineer")
    #expect(people[1].work == nil)
    #expect(people[1].numbers.isEmpty)
    #expect(model.page?.meta?.contacts == 2)
    #expect(people[0].birthdayText?.hasPrefix("12 ") == true)
    #expect(people[0].birthdayText?.hasSuffix(" 1990") == true)
    #expect(people[1].birthdayText?.hasPrefix("4 ") == true)
  }

  @Test
  func aContactSearchAndForget() async {
    let box = CannedBox([
      "GET /v1/contacts?q=ana": contactsPage,
      "POST /v1/contacts/forget": #"{"ok":true}"#,
      "GET /v1/contacts": #"{"ok":true,"contacts":null}"#,
    ])
    let model = ContactsModel(client: { box })
    model.search = "ana"
    await model.refresh()
    #expect(model.page?.contacts.count == 2)
    model.toggle("c:1")
    #expect(model.expanded == "c:1")
    model.search = ""
    await model.forget()
    #expect(model.page?.contacts.isEmpty == true)
    #expect(model.expanded == nil)
    #expect(box.calls.last?.path == "/v1/contacts")
  }

  @Test
  func aBoxThatDoesNotAnswerIsSaid() async {
    let box = CannedBox()
    let model = ContactsModel(client: { box })
    await model.refresh()
    guard case .failed = model.load else {
      Issue.record("expected failed, got \(model.load)")
      return
    }
  }
}
