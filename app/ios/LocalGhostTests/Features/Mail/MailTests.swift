import Foundation
import Testing
@testable import LocalGhost

@MainActor
struct MailTests {
  private static let row = #"{"id":7,"direction":"in","state":"new","from":"ana@example.org","fromName":"Ana","to":["Me@ghost.example"],"cc":["dan@example.org"],"replyTo":"","subject":"Lunch","sentAt":100,"receivedAt":200,"preview":"hi","attachmentCount":2,"spam":"low"}"#
  private static let list = #"{"messages":[\#(row),{"broken":true}],"counts":{"in":1,"unseen":1,"sent":0,"waiting":0}}"#
  private static let status = #"{"settings":{"address":"me@ghost.example","domain":"ghost.example","shared":true},"status":{"ready":true}}"#
  private static let message = """
    {"message":{"id":7,"direction":"in","state":"seen","from":"ana@example.org","to":["me@ghost.example"],"cc":["dan@example.org"],
    "subject":"Lunch","body":"hello","bodyKind":"plain","rawSize":2048,
    "verdicts":{"spf":{"result":"pass"},"dkim":[{"result":"pass","domain":"example.org"}],"dmarc":{"result":"none"},"spam":"low"},
    "attachments":[{"id":3,"name":"a.pdf","mime":"application/pdf","bytes":10,"kept":true}]},"thread":[]}
    """

  private func box() -> CannedBox {
    CannedBox([
      "GET /v1/mail?folder=inbox&limit=50": Self.list,
      "GET /v1/mail?folder=sent&limit=50": #"{"messages":[]}"#,
      "GET /v1/mail/message?id=7": Self.message,
      "GET /v1/mail/status": Self.status,
      "POST /v1/mail/send": "{}", "POST /v1/mail/delete": "{}", "POST /v1/mail/state": "{}",
    ])
  }

  @Test func aRowThatDoesNotReadLeavesTheOthers() async {
    let box = box()
    let model = MailModel(client: { box })
    await model.refresh()
    #expect(model.rows.map(\.id) == [7])
    #expect(MailText.marks(model.rows[0]) == "new · 2 files")
    #expect(model.counts?.inbox == 1)
    #expect(!model.hasMore)
  }

  @Test func replyToAllLeavesTheBoxOut() async {
    let box = box()
    let model = MailModel(client: { box })
    await model.open(7)
    model.reply(all: true)
    #expect(model.draft?.to == "ana@example.org")
    #expect(model.draft?.cc == "dan@example.org")
    #expect(model.draft?.subject == "Re: Lunch")
    #expect(model.draft?.replyTo == 7)
  }

  @Test func nothingIsSentWithoutARecipientAndASendLandsInSent() async {
    let box = box()
    let model = MailModel(client: { box })
    model.compose()
    await model.send()
    #expect(!box.calls.contains { $0.path == "/v1/mail/send" })
    model.draft?.to = "ana@example.org; dan@example.org"
    model.draft?.body = "yes"
    await model.send()
    #expect(box.calls.first { $0.path == "/v1/mail/send" }?.body
      == #"{"body":"yes","cc":[],"forwardOf":0,"quote":true,"replyTo":0,"subject":"","to":["ana@example.org","dan@example.org"]}"#)
    #expect(model.draft == nil)
    #expect(model.folder == "sent")
  }

  @Test func aRefusedSendKeepsTheWords() async {
    let box = box()
    box.fail("POST /v1/mail/send", with: BoxChannelError.unexpected(409))
    let model = MailModel(client: { box })
    model.compose()
    model.draft?.to = "ana@example.org"
    model.draft?.body = "yes"
    await model.send()
    #expect(model.draft?.body == "yes")
    #expect(model.sendError.contains("not set up"))
  }

  @Test func deletingTakesTwoTaps() async {
    let box = box()
    let model = MailModel(client: { box })
    await model.open(7)
    await model.delete()
    #expect(!box.calls.contains { $0.path == "/v1/mail/delete" })
    await model.delete()
    #expect(box.calls.contains { $0.path == "/v1/mail/delete" && $0.body == #"{"id":7}"# })
    #expect(model.openID == nil)
  }

  @Test func theVerdictsSayWhatWasProven() async throws {
    let message = try JSONDecoder().decode(MailMessage.self, from: Data(Self.message.utf8))
    let verdicts = try #require(message.verdicts)
    #expect(MailText.spamLine(verdicts) == "no signs of spam, sender not proven")
    #expect(MailText.verdictLines(verdicts).contains("DKIM pass: signed by example.org, unchanged since"))
  }

  @Test func aStrangersFileNameIsOnlyAName() {
    #expect(MailText.fileName("../../etc/passwd") == "passwd")
    #expect(MailText.fileName("..\\..\\x.exe") == "x.exe")
    #expect(MailText.fileName("...") == "attachment")
  }

  @Test func timesReadAsTheListWantsThem() throws {
    let zone = try #require(TimeZone(identifier: "UTC"))
    #expect(MailText.whenShort(1_766_300_000, now: 1_766_303_600, zone: zone).count == 5)
    #expect(MailText.whenShort(1_700_000_000, now: 1_766_303_600, zone: zone) == "14 Nov 2023")
    #expect(MailText.whenShort(0, now: 5) == "")
  }
}
