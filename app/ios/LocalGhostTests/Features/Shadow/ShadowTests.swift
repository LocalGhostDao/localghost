import Foundation
import Testing
@testable import LocalGhost

@MainActor
struct ShadowTests {
  private static let fleet = """
    {"catalogue":[{"n":29,"name":"Caving","detectors":["conduct"]},{"n":4,"name":"Nagging"}],
    "detectors":[{"id":"conduct","entry":29,"name":"Giving way","unit":"times","baseline":1,"min":1,"max":3,"step":0.5,"threshold":1.5,"fired":1,"lastFired":100},
    {"id":"new-one","entry":99,"name":"New"}],"nextReset":1766300000,"resetDays":90,"maxMuteHours":72,"changes":[]}
    """

  private func box() -> CannedBox {
    CannedBox([
      "GET /v1/shadow": Self.fleet,
      "GET /v1/shadow/observations?limit=6": #"{"observations":[{"id":1,"detector":"conduct","subject":"chat:12/4","at":5,"title":"t","body":"b"}]}"#,
      "GET /v1/shadow/observations?detector=conduct&limit=40": #"{"observations":[]}"#,
      "POST /v1/shadow/threshold": #"{"ok":true,"threshold":2}"#,
      "POST /v1/shadow/mute": #"{"ok":false}"#,
      "POST /v1/shadow/read": #"{"ok":true,"reading":false,"why":"nothing to read"}"#,
      "GET /v1/shadow/chat?id=12": #"{"chat":12,"trail":[{"msgId":3,"at":1000,"read":{"kind":"judgement","verdict":"no"}}],"reading":false}"#,
    ])
  }

  @Test func theFleetNamesItsSectionsAndItsStrangers() async throws {
    let box = box()
    let model = ShadowModel(client: { box })
    await model.refresh()
    let fleet = try #require(model.fleet)
    #expect(ShadowText.sections(fleet).map(\.title) == ["The box's own answers", "Other"])
    #expect(ShadowText.builtCount(fleet).hasPrefix("2 detectors over 1 of 2 patterns"))
    #expect(model.named?.first?.chat == 12)
  }

  @Test func aStepStaysInsideTheBounds() async throws {
    let box = box()
    let model = ShadowModel(open: "conduct", client: { box })
    await model.refresh()
    let detector = try #require(model.detector)
    #expect(ShadowText.stepped(detector, up: false) == 1)
    #expect(ShadowText.thresholdLine(detector) == "speaks at 1.5 (baseline 1; 1 to 3)")
    await model.step(up: true)
    #expect(box.calls.contains { $0.path == "/v1/shadow/threshold" && $0.body == #"{"detector":"conduct","value":2}"# })
    await model.mute(hours: 24)
    #expect(model.note == "The box did not take that.")
  }

  @Test func aLinkToADetectorThisBoxLacksOpensTheFleet() async {
    let box = box()
    let model = ShadowModel(open: "from-a-newer-box", client: { box })
    await model.refresh()
    #expect(model.page == .fleet)
  }

  @Test func aChatsTrailSaysWhyNothingWasRead() async {
    let box = box()
    let model = ShadowModel(open: "chat:12", client: { box })
    await model.refresh()
    #expect(model.trail?.entries.first?.flagged == true)
    await model.readCold()
    #expect(model.note == "nothing to read")
  }
}
