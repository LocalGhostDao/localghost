import Foundation
import Testing
@testable import LocalGhost

@MainActor
struct NotificationsTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private let list = """
    {"notifications":[
      {"id":7,"service":"ghost.cued","kind":"ask","title":"Keep this one?","body":"A photo from today","seen":false,
       "options":["Keep","Skip"],"created":1799999000},
      {"id":5,"service":"ghost.watchd","kind":"alert","title":"framed went down","body":"restarted","seen":true,
       "created":1799900000,"link":"status"},
      {"id":3,"service":"ghost.noted","title":"Evening","body":"How are you feeling today?","created":1799000000}
    ]}
    """

  private func model(_ box: CannedBox) -> NotificationsModel {
    NotificationsModel(client: { box }, now: { now })
  }

  @Test
  func theListDecodesTheBoxsShapesAndMissingFields() async {
    let box = CannedBox(["GET /v1/notifications/list": list, "GET /v1/notifications/mute": #"{"mutes":{}}"#])
    let model = model(box)
    await model.refresh()
    #expect(model.load == .loaded)
    #expect(model.items.map(\.id) == [7, 5, 3])
    #expect(model.items[0].isAsk)
    #expect(model.items[0].source == "cued · ask")
    #expect(model.items[2].kind == "message")
    #expect(model.items[2].source == "noted")
    #expect(model.items[1].link == "status")
    #expect(model.unseenCount == 2)
    #expect(model.ago(model.items[0]) == "16 min ago")
  }

  @Test
  func anEmptyOrNullListIsEmptyNotAFailure() async {
    let box = CannedBox(["GET /v1/notifications/list": #"{"notifications":null}"#])
    let model = model(box)
    await model.refresh()
    #expect(model.load == .loaded)
    #expect(model.items.isEmpty)
  }

  @Test
  func aBoxThatDoesNotAnswerSaysSo() async {
    let box = CannedBox()
    box.fail("GET /v1/notifications/list", with: BoxChannelError.appearsDown)
    let model = model(box)
    await model.refresh()
    guard case .failed = model.load else {
      Issue.record("expected a failure, got \(model.load)")
      return
    }
  }

  @Test
  func openingTellsTheBoxItWasSeenOnce() async {
    let box = CannedBox(["GET /v1/notifications/list": list, "POST /v1/notifications/seen": #"{"ok":true}"#])
    let model = model(box)
    await model.refresh()
    await model.toggle(7)
    #expect(model.expanded == 7)
    #expect(model.items[0].seen)
    await model.toggle(7)
    await model.toggle(7)
    #expect(box.calls.filter { $0.path == "/v1/notifications/seen" }.map(\.body) == [#"{"id":7}"#])
    // one already seen is not sent again
    await model.toggle(5)
    #expect(box.calls.filter { $0.path == "/v1/notifications/seen" }.count == 1)
  }

  @Test
  func deleteNeedsASecondTapAndGoesToTheBox() async {
    let box = CannedBox(["GET /v1/notifications/list": list, "POST /v1/notifications/delete": #"{"ok":true}"#])
    let model = model(box)
    await model.refresh()
    await model.tapDelete(5)
    #expect(model.armedDelete == 5)
    #expect(box.calls.allSatisfy { $0.path != "/v1/notifications/delete" })
    await model.tapDelete(5)
    #expect(model.items.map(\.id) == [7, 3])
    #expect(box.calls.last == .init(method: "POST", path: "/v1/notifications/delete", body: #"{"id":5}"#))
  }

  @Test
  func aFailedDeleteKeepsTheNotification() async {
    let box = CannedBox(["GET /v1/notifications/list": list])
    box.fail("POST /v1/notifications/delete", with: BoxChannelError.unexpected(500))
    let model = model(box)
    await model.refresh()
    await model.tapDelete(5)
    await model.tapDelete(5)
    #expect(model.items.count == 3)
    #expect(model.actionError != nil)
  }

  @Test
  func anAskIsAnsweredWithTheChoiceItOffered() async {
    let box = CannedBox(["GET /v1/notifications/list": list, "POST /v1/notifications/answer": #"{"ok":true}"#])
    let model = model(box)
    await model.refresh()
    await model.answer(7, with: "Keep")
    #expect(model.items[0].answer == "Keep")
    #expect(box.calls.last?.body == #"{"answer":"Keep","id":7}"#)
  }

  @Test
  func aSecondAnswerTheBoxRefusesSaysItAlreadyHasOne() async {
    let box = CannedBox(["GET /v1/notifications/list": list])
    box.fail("POST /v1/notifications/answer", with: BoxChannelError.unexpected(409))
    let model = model(box)
    await model.refresh()
    await model.answer(7, with: "Skip")
    #expect(model.items[0].answer == "")
    #expect(model.actionError == "The box already has an answer to that.")
  }

  @Test
  func muteAndUnmuteEverythingOnTheBox() async {
    let box = CannedBox([
      "GET /v1/notifications/list": list,
      "GET /v1/notifications/mute": #"{"mutes":{}}"#,
      "POST /v1/notifications/mute": #"{"ok":true}"#,
    ])
    let model = model(box)
    await model.refresh()
    #expect(model.globalMute == nil)
    box.answer("GET /v1/notifications/mute", json: #"{"mutes":{"*":1800086400}}"#)
    await model.muteAll(.day)
    #expect(box.calls.contains(.init(method: "POST", path: "/v1/notifications/mute", body: #"{"preset":"1d","scope":"*"}"#)))
    #expect(model.globalMute?.until == Date(timeIntervalSince1970: 1_800_086_400))
    box.answer("GET /v1/notifications/mute", json: #"{"mutes":{}}"#)
    await model.unmuteAll()
    #expect(box.calls.contains(.init(method: "POST", path: "/v1/notifications/mute", body: #"{"clear":true,"scope":"*"}"#)))
    #expect(model.globalMute == nil)
  }

  @Test
  func aMuteThatHasEndedIsNotShown() async {
    let box = CannedBox([
      "GET /v1/notifications/list": list,
      "GET /v1/notifications/mute": #"{"mutes":{"*":1799000000,"ghost.cued":1900000000}}"#,
    ])
    let model = model(box)
    await model.refresh()
    #expect(model.mutes.count == 2)
    #expect(model.globalMute == nil)
  }

  @Test
  func timeAgoMatchesAndroid() {
    #expect(NotificationTime.ago(seconds: 30) == "just now")
    #expect(NotificationTime.ago(seconds: 600) == "10 min ago")
    #expect(NotificationTime.ago(seconds: 7200) == "2 h ago")
    #expect(NotificationTime.ago(seconds: 5 * 86400) == "5 days ago")
  }
}
