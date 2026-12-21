import Foundation
import Testing
@testable import LocalGhost

@MainActor
struct WorkAccountTests {
  @Test func anAccountIsLinkedReadAndUnlinked() async {
    let box = CannedBox([
      "GET /v1/anchor": #"{"ok":true,"anchor":{"user":"","hasKey":false,"memories":0,"state":null}}"#,
      "POST /v1/anchor": #"{"ok":true,"anchor":{"user":"vlad","hasKey":true,"memories":4,"state":{"at":1000,"decisions":2,"leftOut":1}}}"#,
    ])
    let model = WorkAccountModel(.anchor, client: { box })
    await model.load()
    #expect(!model.linked)
    await model.go()
    #expect(box.calls.count == 1) // nothing typed, nothing asked
    model.user = " vlad "
    model.key = "inv_1"
    await model.go()
    #expect(box.calls.last?.body == #"{"key":"inv_1","user":"vlad"}"#)
    #expect(model.key.isEmpty)
    #expect(model.state?.line(.anchor, now: 1060) == "vlad · 4 memories · 2 decisions (1 about your machines left there) · read just now")
    await model.go()
    #expect(box.calls.last?.body == #"{"now":true}"#)
    await model.unlink()
    #expect(box.calls.last?.body == #"{"now":true}"#) // armed only
    await model.unlink()
    #expect(box.calls.last?.body == #"{"forget":true}"#)
  }

  @Test func whatWentWrongIsSaidAndNothingIsLost() async {
    let box = CannedBox([
      "GET /v1/github": #"{"ok":true,"github":{"user":"vlad","memories":1,"state":{"at":1000,"why":"GitHub said wait"}}}"#,
      "POST /v1/github": #"{"ok":false,"why":"no such account"}"#,
    ])
    let model = WorkAccountModel(.github, client: { box })
    await model.load()
    #expect(model.state?.line(.github, now: 1000 + 7200) == "vlad · 1 memory · read 2 h ago · GitHub said wait")
    model.user = "vladd"
    await model.go()
    #expect(box.calls.last?.body == #"{"user":"vladd"}"#)
    #expect(model.result == "no such account")
    #expect(model.user == "vladd")
    #expect(model.linked)
  }
}
