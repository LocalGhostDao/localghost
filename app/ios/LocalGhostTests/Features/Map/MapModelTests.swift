import CoreGraphics
import Foundation
import Testing
@testable import LocalGhost

@MainActor
struct MapModelTests {
  private func store() -> MapStore {
    MapStore(folder: FileManager.default.temporaryDirectory.appendingPathComponent("map-\(UUID().uuidString)"))
  }

  private static let tracks = """
    {"tracks":[{"day":"2026-12-20","coords":[[45,24],[45.01,24.01]],"times":[100,200],"distanceM":900,
    "questions":[{"from":100,"to":200,"ts":[100],"lat":45,"lon":24}]},{"day":"2026-12-19","coords":[[45,24],[45.1,24]]}]}
    """

  private func box() -> CannedBox {
    CannedBox([
      "GET /v1/geo/tracks?limit=60": Self.tracks,
      "GET /v1/geo/route?d=2026-12-20": #"{"day":"2026-12-20","stays":[{"name":"Paltiniș","kind":"near","lat":45,"lon":24,"from":100,"to":200}],"moves":[]}"#,
      "POST /v1/geo/trail/forget": #"{"ok":true,"ts":[100]}"#,
      "POST /v1/geo/trail/answer": #"{"ok":true}"#,
    ])
  }

  @Test func theNewestDayIsLitWithItsRoute() async {
    let box = box()
    let model = MapModel(client: { box }, store: store())
    await model.open()
    #expect(model.litDay == "2026-12-20")
    #expect(model.route?.stays.first?.place == "near Paltiniș")
    #expect(model.neighbour(older: true) == "2026-12-19")
    #expect(model.neighbour(older: false) == nil)
    #expect(model.questions.count == 1)
  }

  @Test func aDeleteAsksFirstAndForgetsHereToo() async {
    let box = box()
    var gone: Set<Int64> = []
    let model = MapModel(client: { box }, forgetPoints: { gone = $0 }, store: store())
    model.sized(width: 400, height: 700, pixels: 2)
    await model.open()
    model.move(model.camera.at(lat: 45.01, lon: 24.01, radiusKm: 0.2))
    await model.tap(x: 200, y: 350)
    #expect(model.pick?.state == .ready)
    #expect(box.calls.last { $0.path == "/v1/geo/trail/forget" }?.body == #"{"dry":true,"ts":200}"#)
    #expect(gone.isEmpty)
    await model.deletePick()
    #expect(box.calls.last { $0.path == "/v1/geo/trail/forget" }?.body == #"{"dry":false,"ts":200}"#)
    #expect(gone == [100, 200])
    #expect(model.pick == nil)
  }

  @Test func aNoTakesThePointsOffThisPhoneAndAYesDoesNot() async throws {
    let box = box()
    var gone: Set<Int64> = []
    let model = MapModel(client: { box }, forgetPoints: { gone = $0 }, store: store())
    await model.open()
    let question = try #require(model.questions.first)
    await model.answer(question, keep: true)
    #expect(gone.isEmpty)
    await model.answer(question, keep: false)
    #expect(gone == [100])
  }

  @Test func theWorldIsDrawnGreenOnTheSea() async throws {
    let renderer = MapRenderer()
    let square: [(Double, Double)] = [(-10, -10), (10, -10), (10, 10), (-10, 10)]
    await renderer.setWorld([square.flatMap { [Float(MapMath.x($0.0)), Float(MapMath.y($0.1))] }])
    let picture = try #require(await renderer.draw(MapCamera(width: 200, height: 200), pixels: 1, roadKeys: []))
    #expect(picture.image.width == 300)
    let data = try #require(picture.image.dataProvider?.data as Data?)
    func pixel(_ x: Int, _ y: Int) -> [UInt8] {
      let at = y * picture.image.bytesPerRow + x * 4
      return [data[at + 2], data[at + 1], data[at]]
    }
    #expect(pixel(150, 150) == [0x16, 0x21, 0x1A])
    #expect(pixel(150, 60) == [0x0A, 0x16, 0x20])
  }

  @Test func aCountryStopsWhenTheBoxDoes() async throws {
    let box = CannedBox(["GET /v1/geo/country?code=RO": #"{"code":"RO","coastKeys":[1,2,3,4,5,6,7]}"#, "GET /v1/geo/landtile?x=1&y=0": "tile"])
    let store = store()
    let model = MapDownloadsModel(client: { box }, store: store)
    let country = try JSONDecoder().decode(MapCountry.self, from: Data(#"{"code":"RO","name":"Romania","coast":7,"bytes":1000}"#.utf8))
    await model.download(country)
    #expect(model.line.contains("stopped answering at 1 of 7"))
    #expect(await store.has(MapStore.land(1)))
  }
}
