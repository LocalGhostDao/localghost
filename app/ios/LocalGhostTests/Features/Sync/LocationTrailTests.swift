import Foundation
import Testing
@testable import LocalGhost

@MainActor
struct LocationTrailTests {
  private func store() -> TrailStore {
    TrailStore(file: FileManager.default.temporaryDirectory
      .appendingPathComponent("lg-trail-\(UUID().uuidString)", isDirectory: true)
      .appendingPathComponent("trail.jsonl"))
  }

  @Test
  func pointsWaitInOrderUntilDropped() {
    let trail = store()
    defer { trail.clear() }
    trail.append([TrailPoint(ts: 1, lat: 51.5, lon: -0.1), TrailPoint(ts: 2, lat: 44.3, lon: 23.8)])
    trail.append([TrailPoint(ts: 3, lat: 45.0, lon: 23.3)])
    #expect(trail.pending().map(\.ts) == [1, 2, 3])
    trail.drop(2)
    #expect(trail.pending().map(\.ts) == [3])
  }

  @Test
  func aFlushSendsEverythingUnderThisIPhonesSourceAndKeepsWhatFailed() async {
    let trail = store()
    defer { trail.clear() }
    trail.append([TrailPoint(ts: 10, lat: 1, lon: 2)])
    let box = CannedBox(["POST /v1/locations": #"{}"#])
    let sent = await TrailUploader.flush(store: trail, source: "iphone-abc", client: { box })
    #expect(sent == 1)
    #expect(trail.pending().isEmpty)
    #expect(box.calls.first?.body == #"{"points":[{"lat":1,"lon":2,"ts":10}],"source":"iphone-abc"}"#)

    trail.append([TrailPoint(ts: 11, lat: 1, lon: 2)])
    box.fail("POST /v1/locations", with: BoxChannelError.appearsDown)
    #expect(await TrailUploader.flush(store: trail, source: "iphone-abc", client: { box }) == 0)
    #expect(trail.pending().count == 1)
  }

  @Test
  func theWaitingPointsStayOutOfTheIPhonesBackup() throws {
    let file = FileManager.default.temporaryDirectory
      .appendingPathComponent("lg-trail-\(UUID().uuidString)", isDirectory: true)
      .appendingPathComponent("trail.jsonl")
    let trail = TrailStore(file: file)
    defer { trail.clear() }
    trail.append([TrailPoint(ts: 1, lat: 51.5, lon: -0.1)])
    let folder = file.deletingLastPathComponent()
    #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
  }

  @Test
  func forgettingTheBoxDropsTheTrailThatWaitedForIt() throws {
    let suite = "lg-trail-forget-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: TrailRecorder.enabledKey)
    let trail = store()
    trail.append([TrailPoint(ts: 1, lat: 51.5, lon: -0.1)])
    let source = TrailUploader.source(defaults: defaults)
    let recorder = TrailRecorder(store: trail, defaults: defaults)
    #expect(recorder.waiting == 1)
    recorder.forget()
    #expect(!recorder.enabled)
    #expect(recorder.waiting == 0)
    #expect(trail.pending().isEmpty)
    #expect(!defaults.bool(forKey: TrailRecorder.enabledKey))
    #expect(TrailUploader.source(defaults: defaults) != source)
  }

  @Test
  func theSourceIsMadeOnceAndKept() throws {
    let suite = "lg-trail-source-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let first = TrailUploader.source(defaults: defaults)
    #expect(first.hasPrefix("iphone-"))
    #expect(first.count == 15)
    #expect(TrailUploader.source(defaults: defaults) == first)
  }
}
