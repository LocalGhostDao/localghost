import Foundation
import Testing
@testable import LocalGhost

@MainActor
struct MemoryTopTests {
  private func model(_ box: CannedBox, _ point: TrailPoint? = nil) -> MemoryTopModel { MemoryTopModel(client: { box }, lastPoint: { point }) }

  @Test func aNoteThatWasNotReadIsNeverOverwritten() async {
    let box = CannedBox()
    let top = model(box)
    await top.show(.about)
    top.aboutText = "new"
    #expect(!top.canSaveAbout)
    #expect(await !top.saveAbout())
    #expect(box.calls.allSatisfy { $0.method == "GET" })
  }

  @Test func theNoteAboutMeIsSavedOnceChanged() async {
    let box = CannedBox([
      "GET /v1/about": #"{"text":"I'm Vlad.","name":"Vlad","me":3,"people":1}"#, "POST /v1/about": #"{"text":"More.","pending":true}"#,
    ])
    let top = model(box)
    await top.show(.about)
    #expect(top.about?.status == "you are Vlad · 3 about you · 1 person")
    #expect(!top.canSaveAbout)
    top.aboutText = " More. "
    #expect(await top.saveAbout())
    #expect(box.calls.last?.body == #"{"text":"More."}"#)
    #expect(top.about?.status == "the box reads it within ten minutes")
    top.aboutText = String(repeating: "a", count: 8001)
    #expect(!top.canSaveAbout)
  }

  @Test func aJotThatDidNotLandKeepsItsWords() async {
    let box = CannedBox()
    let top = model(box)
    top.jot = "milk"
    await top.sendJot()
    #expect(top.jot == "milk")
    box.answer("POST /v1/notes", json: #"{"ok":true}"#)
    await top.sendJot()
    #expect(top.jot.isEmpty)
    #expect(top.said[.jot]?.hasPrefix(">") == true)
  }

  @Test func nearIsAroundThePhoneElseAroundTheBoxsTrail() async {
    let places = #"{"suggestions":[{"name":"Cove","kind":"beach","distanceKm":0.4,"bearing":"north","why":"you photograph beaches"}]}"#
    let phone = CannedBox(["GET /v1/nearby?lat=51.50000&lon=-0.12000&km=15": places])
    let top = model(phone, TrailPoint(ts: 9, lat: 51.5, lon: -0.12))
    await top.show(.near)
    #expect(top.fix == .phone(9))
    #expect(top.near?.suggestions.first?.line == "Cove · beach · 400 m north · new")

    let box = CannedBox([
      "GET /v1/geo/tracks?limit=2": #"{"tracks":[{"day":"2026-12-20","coords":[[51.4,-0.1],[51.5,-0.12]],"times":[5,7]}]}"#,
      "GET /v1/nearby?lat=51.50000&lon=-0.12000&km=40": places,
    ])
    let other = model(box)
    await other.look(within: 40)
    #expect(other.fix == .box(7))
    #expect(other.near?.suggestions.count == 1)
  }

  @Test func withNoPositionNothingIsAsked() async {
    let box = CannedBox(["GET /v1/geo/tracks?limit=2": #"{"tracks":[]}"#])
    let top = model(box)
    await top.show(.near)
    #expect(top.fix == .none)
    #expect(box.calls.count == 1)
  }

  @Test func theTasteIsALineACategory() throws {
    let taste = try JSONDecoder().decode(PhotoTaste.self, from: Data(
      #"{"likes":[{"tag":"cat","category":"animal","share":0.1},{"tag":"beach","category":"nature","share":0.4},{"tag":"peak","category":"nature","share":0.12},{"tag":"x","category":"odd","share":0.05}]}"#.utf8
    ))
    #expect(taste.lines == ["nature: beach 40% · peak 12%", "animal: cat 10%", "odd: x 5%"])
  }

  @Test func otherYearsAreAskedForOnce() async {
    let box = CannedBox(["GET /v1/onthisday": #"{"years":[{"year":2024,"years_ago":2,"photos":["a"]}]}"#])
    let top = model(box)
    await top.toggle(.years)
    await top.toggle(.years)
    await top.toggle(.years)
    #expect(top.years?.first?.yearsAgo == 2)
    #expect(box.calls.count == 1)
  }
}
