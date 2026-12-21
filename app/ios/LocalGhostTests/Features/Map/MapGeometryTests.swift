import Foundation
import Testing
@testable import LocalGhost

struct MapGeometryTests {
  private func bytes(_ parts: [Int], _ sizes: [Int]) -> Data {
    var data = Data()
    for (value, size) in zip(parts, sizes) { for i in 0..<size { data.append(UInt8(value >> (8 * i) & 0xFF)) } }
    return data
  }

  @Test func theProjectionGoesThereAndBack() {
    #expect(abs(MapMath.lat(MapMath.y(51.5)) - 51.5) < 1e-9)
    #expect(abs(MapMath.lon(MapMath.x(-0.12)) + 0.12) < 1e-9)
    #expect(abs(MapMath.y(0) - 512) < 1e-9)
  }

  @Test func aPinchKeepsTheGroundUnderTheFingers() {
    let camera = MapCamera(width: 400, height: 700).at(lat: 45, lon: 24, radiusKm: 50)
    let x = camera.x + (100 - 200) / camera.scale, y = camera.y + (300 - 350) / camera.scale
    let after = camera.zoomed(by: 3, atX: 100, y: 300)
    #expect(abs(after.screenX(x) - 100) < 1e-6)
    #expect(abs(after.screenY(y) - 300) < 1e-6)
  }

  @Test func theCameraStaysOnTheMap() {
    var camera = MapCamera(width: 400, height: 400)
    camera.zoom = 4
    camera.x = -50
    #expect(camera.clamped().x == 128)
    camera.x = .nan
    #expect(camera.clamped().zoom == 1)
    #expect(camera.clamped().width == 400)
  }

  @Test func aWindowPastTheEdgeAsksForTheWorld() {
    let near = MapWindow(minLat: 80, maxLat: 88, minLon: 0, maxLon: 8)
    #expect(near.widened == MapWindow(minLat: -90, maxLat: 90, minLon: -180, maxLon: 180))
    #expect(MapWindow(minLat: 10, maxLat: 12, minLon: 0, maxLon: 2).widened.minLat == 9)
  }

  @Test func aLandTileReadsAndATruncatedOneDoesNot() throws {
    let good = bytes([0x4C47_5431, 180, 141, 1, 3, 0, 0, 65535, 0, 100, 200], [4, 2, 2, 4, 4, 2, 2, 2, 2, 2, 2])
    let tile = try #require(LandTiles.decode(good))
    #expect(tile.rings == [[0, 0, 65535, 0, 100, 200]])
    #expect(LandTiles.decode(good.dropLast()) == nil)
    #expect(LandTiles.borderEdge(0, 0, 65535, 0))
    #expect(!LandTiles.borderEdge(65535, 0, 100, 200))
  }

  @Test func aRoadTileCarriesNamesAndBadCountsAreRefused() throws {
    var data = bytes([0x3152_4C47, 0, 1798, 1415, 1, 6, 2, 4], [4, 1, 2, 2, 4, 1, 1, 2])
    data.append(Data("Pall".utf8))
    data.append(bytes([2, 1, 2, 3, 4], [2, 2, 2, 2, 2]))
    let tile = try #require(RoadTiles.decode(data))
    #expect(tile.pieces == [RoadTiles.Piece(kind: 6, flags: 2, name: "Pall", points: [1, 2, 3, 4])])
    #expect(tile.key == RoadTiles.Key(level: 0, x: 1798, y: 1415))
    #expect(RoadTiles.decode(bytes([0x3152_4C47, 0, 1, 1, 0x7FFF_FFFF], [4, 1, 2, 2, 4])) == nil)
  }

  @Test func theRoadIndexKnowsItsCells() throws {
    var data = Data(count: 4 + 360 * 180 + 3600 * 1800 / 8)
    data.replaceSubrange(0..<4, with: bytes([0x3158_4C47], [4]))
    data[4 + 141 * 360 + 179] = 1
    let k = 1415 * 3600 + 1798
    data[4 + 360 * 180 + k / 8] = UInt8(1 << (k % 8))
    let index = try #require(RoadTiles.Index(data))
    let london = MapWindow(minLat: 51.51, maxLat: 51.55, minLon: -0.19, maxLon: -0.15)
    #expect(RoadTiles.wanted(index, london, scale: 100) == [RoadTiles.Key(level: 1, x: 179, y: 141)])
    #expect(RoadTiles.wanted(index, london, scale: 1000).last == RoadTiles.Key(level: 0, x: 1798, y: 1415))
    #expect(RoadTiles.wanted(index, london, scale: 10).isEmpty)
    #expect(RoadTiles.Index(data.dropLast()) == nil)
  }

  @Test func aClassComesInFaintAndLater() {
    #expect(RoadTiles.emphasis(6, RoadTiles.fine) == nil)
    #expect(RoadTiles.emphasis(6, RoadTiles.fine * 4) == 0)
    #expect(RoadTiles.emphasis(6, RoadTiles.fine * 16) == 1)
  }

  @Test func theWorldIsReadWithoutATree() throws {
    let json = #"{"features":[{"properties":{"name":"a [1,2] \"b\""},"geometry":{"coordinates":[[[0,0],[10.5,0],[1e1,-1.0E1,7],[0,0]]]}},{"geometry":{"coordinates":[[[1,1],[2,2]]]}}]}"#
    let rings = WorldRings.scan(Data(json.utf8))
    #expect(rings.count == 1)
    #expect(rings[0].count == 8)
    #expect(abs(Double(rings[0][2]) - MapMath.x(10.5)) < 1e-3)
    #expect(abs(Double(rings[0][5]) - MapMath.y(-10)) < 1e-3)
    #expect(WorldRings.unpack(WorldRings.pack(rings)) == rings)
    #expect(WorldRings.unpack(WorldRings.pack(rings).dropLast()) == nil)
    #expect(WorldRings.simplify(rings[0], 500) == nil)
  }
}

struct TrailTests {
  private func point(_ ts: Int64, _ lat: Double, _ lon: Double = 24) -> TrailPoint { TrailPoint(ts: ts, lat: lat, lon: lon) }

  @Test func aSpikeGoesAndAFlightStays() {
    let spike = [point(0, 45), point(900, 45.0001), point(1000, 46), point(1100, 45.0001), point(2000, 45.0002)]
    #expect(TrailClean.clean(spike).dropped == 1)
    let flight = [point(0, 45), point(3600, 51), point(7200, 51.0001)]
    #expect(TrailClean.clean(flight).dropped == 0)
    #expect(TrailClean.clean([point(0, 45), point(10, 50)]).dropped == 1)
  }

  @Test func thePhoneDrawsOnlyWhatTheBoxLacks() throws {
    let box = try JSONDecoder().decode(DayTrack.self, from: Data(#"{"day":"1970-01-01","coords":[[45,24],[45.001,24]],"times":[0,900],"distanceM":111}"#.utf8))
    let waiting = DayTrack.waiting([point(900, 45), point(1800, 45.001), point(2700, 45.002), point(90000, 45.003)], beside: [box])
    #expect(waiting.map(\.day) == ["1970-01-01", "1970-01-02"])
    #expect(waiting.first?.times == [1800, 2700])
    #expect(waiting.first?.onPhone == true)
  }

  @Test func aQuestionSaysWhyItAsks() throws {
    let q = try JSONDecoder().decode(TrailQuestion.self, from: Data(#"{"from":100,"to":200,"ts":[100,200],"awayM":12500,"goneS":1800,"kmh":140,"kind":"fast","place":"Slatina"}"#.utf8))
    #expect(q.words { "t\($0)" } == "At t100 the trail goes to Slatina, 12 km away (2 fixes there until t200) and is back 30 min later. That would take 140 km/h. Were you there?")
  }

  @Test func aFixIsPickedOnlyRightInAndOnlyWithAClock() throws {
    let far = MapCamera(width: 400, height: 700).at(lat: 45, lon: 24, radiusKm: 12)
    let near = MapCamera(width: 400, height: 700).at(lat: 45, lon: 24, radiusKm: 0.2)
    #expect(!MapText.canPick(far))
    #expect(MapText.canPick(near))
    let day = DayTrack(day: "d", phone: [point(5, 45), point(6, 45.01)], glitches: 0)
    #expect(MapText.nearest(day, near, x: 205, y: 352)?.index == 0)
    #expect(MapText.nearest(day, near, x: 300, y: 352) == nil)
  }
}
