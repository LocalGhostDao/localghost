import Foundation
import Testing
@testable import LocalGhost

@MainActor
struct MemoriesTests {
  private let list = """
    {"memories":[
      {"id":1,"title":"Abruzzo walk","body":"the long hike","kind":"trip","created_at":100,"ref":"trip:2026-09-12"},
      {"id":2,"title":"Day one","body":"first day","kind":"day","created_at":110,"meta":{"part_of":"trip:2026-09-12","covers":["ab","",  "cd"]}},
      {"id":3,"title":"Mum","body":"my mum","kind":"person","created_at":90,"anchor":true,"meta":{"facts":[{"x":1}]}},
      {"id":4,"title":"Mine","body":"I wrote this","kind":"user","created_at":200,"edited":true}
    ]}
    """

  private func loaded(_ extra: [String: String] = [:]) async -> (MemoriesModel, CannedBox) {
    var answers = ["GET /v1/memories?limit=600": list]
    for (key, value) in extra { answers[key] = value }
    let box = CannedBox(answers)
    let model = MemoriesModel(client: { box })
    await model.refresh()
    return (model, box)
  }

  @Test
  func allShowsWholesNotTheirPartsAndAnchorsFirst() async {
    let (model, _) = await loaded()
    #expect(model.load == .loaded)
    #expect(model.shown.map(\.id) == [3, 4, 1])
    #expect(model.all[1].partOf == "trip:2026-09-12")
    #expect(model.all[1].covers == ["ab", "cd"])
    model.chip = .days
    #expect(model.shown.map(\.id) == [2])
    model.chip = .anchors
    #expect(model.shown.map(\.id) == [3])
    #expect(model.count(.distilled) == 1)
    #expect(model.count(.yours) == 1)
  }

  @Test
  func theFilterNeedsEveryWord() async {
    let (model, _) = await loaded()
    model.filter = "LONG hike"
    #expect(model.shown.map(\.id) == [1])
    model.filter = "hike mum"
    #expect(model.shown.isEmpty)
  }

  @Test
  func openingAWholeTellsTheBoxAndListsItsParts() async {
    let (model, box) = await loaded([
      "POST /v1/memories/open": #"{"links":[{"id":3,"title":"Mum","kind":"person","why":"she was there","anchor":true}]}"#,
      "GET /v1/memories?part_of=trip:2026-09-12": #"{"memories":[{"id":2,"title":"Day one","kind":"day"},{"id":1,"title":"Abruzzo walk","kind":"trip"}]}"#,
    ])
    await model.show(model.all[0])
    #expect(model.open?.id == 1)
    #expect(model.links.map(\.why) == ["she was there"])
    #expect(model.parts.map(\.id) == [2])
    #expect(box.calls.contains(.init(method: "POST", path: "/v1/memories/open", body: #"{"id":1}"#)))
    await model.showLinked(3)
    #expect(model.open?.id == 3)
    #expect(model.parts.isEmpty)
    model.close()
    #expect(model.open == nil)
  }

  @Test
  func writingRewritingMarkingAndDeleting() async {
    let (model, box) = await loaded([
      "POST /v1/memories/add": #"{"ok":true,"id":9}"#,
      "POST /v1/memories/edit": #"{"ok":true}"#,
      "POST /v1/memories/anchor": #"{"ok":true,"anchor":true}"#,
      "POST /v1/memories/delete": #"{"ok":true}"#,
      "POST /v1/memories/open": #"{"links":[]}"#,
    ])
    #expect(await model.add(title: "  New one ", body: " text "))
    #expect(box.calls.contains(.init(method: "POST", path: "/v1/memories/add", body: #"{"body":"text","title":"New one"}"#)))

    await model.show(model.all.first { $0.id == 1 }!)
    #expect(await model.edit(title: "Abruzzo", body: "rewritten"))
    #expect(model.open?.title == "Abruzzo")
    #expect(model.open?.edited == true)
    #expect(box.calls.contains(.init(method: "POST", path: "/v1/memories/edit", body: #"{"body":"rewritten","id":1,"title":"Abruzzo"}"#)))

    await model.toggleAnchor()
    #expect(model.open?.anchor == true)
    #expect(box.calls.last?.body == #"{"id":1,"on":true}"#)

    await model.tapDelete()
    #expect(model.armedDelete)
    #expect(box.calls.allSatisfy { $0.path != "/v1/memories/delete" })
    await model.tapDelete()
    #expect(model.open == nil)
    #expect(!model.all.contains { $0.id == 1 })
  }

  @Test
  func theBoxsLimitsAreCheckedBeforeAsking() async {
    let (model, box) = await loaded()
    #expect(await model.add(title: "   ", body: "x") == false)
    #expect(model.actionError == "A memory needs a title.")
    #expect(await model.add(title: String(repeating: "a", count: 161), body: "") == false)
    #expect(await model.add(title: "ok", body: String(repeating: "b", count: 2001)) == false)
    #expect(box.calls.allSatisfy { $0.path != "/v1/memories/add" })
  }

  @Test
  func aRefusedChangeLeavesTheMemoryAsItWas() async {
    let (model, box) = await loaded(["POST /v1/memories/open": #"{"links":[]}"#])
    box.fail("POST /v1/memories/edit", with: BoxChannelError.appearsDown)
    await model.show(model.all.first { $0.id == 4 }!)
    #expect(await model.edit(title: "Changed", body: "x") == false)
    #expect(model.open?.title == "Mine")
    #expect(model.actionError != nil)
  }

  @Test
  func aMemoryAskedForBeforeTheListIsReadOpensOnceItIs() async {
    let box = CannedBox(["GET /v1/memories?limit=600": list, "POST /v1/memories/open": #"{"links":[]}"#])
    let model = MemoriesModel(client: { box })
    await model.focus(4)
    #expect(model.open == nil)
    await model.refresh()
    #expect(model.open?.id == 4)
  }
}
