import Foundation
import Testing
@testable import LocalGhost

@MainActor
private final class FakeLibrary {
  var access = LibraryAccess.all
  var photos: [LibraryItem] = []
  var gone: Set<String> = []

  var client: PhotoLibraryClient {
    PhotoLibraryClient(
      access: { self.access },
      requestAccess: { self.access = .all; return .all },
      items: { kind, after, limit in
        Array((kind == .photo ? self.photos : []).filter { $0.createdMs > after }.sorted { $0.createdMs < $1.createdMs }.prefix(limit))
      },
      export: { item, file in
        if self.gone.contains(item.id) { throw SyncError.gone }
        try Data(item.id.utf8).write(to: file)
        return "image/jpeg"
      }
    )
  }
}

@MainActor
struct PhotoSyncTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func photo(_ id: String, _ ms: Int64) -> LibraryItem {
    LibraryItem(id: id, createdMs: ms, kind: .photo)
  }

  private func model(_ box: CannedBox, _ library: FakeLibrary, batch: Int = 2) -> PhotoSyncModel {
    PhotoSyncModel(
      client: { box }, library: library.client, now: { now }, batch: batch,
      scratch: FileManager.default.temporaryDirectory.appendingPathComponent("lg-sync-test-\(UUID().uuidString)")
    )
  }

  @Test
  func theHashIsFramedsOwn() {
    #expect(FrameHash.of(data: Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223")
  }

  @Test
  func sendsWhatTheBoxLacksInOrderAndMovesTheCursor() async {
    let library = FakeLibrary()
    library.photos = [photo("p3", 3000), photo("p1", 1000), photo("p2", 2000)]
    let have = FrameHash.of(data: Data("p2".utf8))
    let box = CannedBox([
      "GET /v1/sync/cursor": #"{"photo":{"ts":0,"id":0,"src":"device"}}"#,
      "POST /v1/frames/exists": #"{"have":["\#(have)"]}"#,
      "POST /v1/sync/cursor": #"{"ok":true}"#,
    ])
    let model = model(box, library)
    await model.run()
    #expect(model.phase == .done)
    #expect(model.sent == 2)
    #expect(model.alreadyThere == 1)
    let uploads = box.calls.filter { $0.method == "UPLOAD" }
    #expect(uploads.map(\.body) == ["X-Ghost-Taken=1000 image/jpeg 2", "X-Ghost-Taken=3000 image/jpeg 2"])
    let cursors = box.calls.filter { $0.method == "POST" && $0.path == "/v1/sync/cursor" }.map(\.body)
    #expect(cursors == [#"{"id":0,"kind":"photo","ts":2000}"#, #"{"id":0,"kind":"photo","ts":3000}"#])
  }

  @Test
  func startsFromTheBoxsCursor() async {
    let library = FakeLibrary()
    library.photos = [photo("old", 1000), photo("new", 5000)]
    let box = CannedBox([
      "GET /v1/sync/cursor": #"{"photo":{"ts":2000,"id":0}}"#,
      "POST /v1/frames/exists": #"{"have":[]}"#,
      "POST /v1/sync/cursor": #"{"ok":true}"#,
    ])
    let model = model(box, library)
    await model.run()
    #expect(box.calls.filter { $0.method == "UPLOAD" }.count == 1)
    #expect(model.sent == 1)
  }

  @Test
  func aCursorCarriedIntoTheFutureStartsOver() async {
    let library = FakeLibrary()
    library.photos = [photo("a", 1000)]
    let box = CannedBox([
      "GET /v1/sync/cursor": #"{"photo":{"ts":1900000000000,"id":0}}"#,
      "POST /v1/frames/exists": #"{"have":[]}"#,
      "POST /v1/sync/cursor": #"{"ok":true}"#,
    ])
    let model = model(box, library)
    await model.run()
    #expect(model.sent == 1)
  }

  @Test
  func aFailedUploadStopsWithTheCursorBeforeIt() async {
    let library = FakeLibrary()
    library.photos = [photo("a", 1000), photo("b", 2000)]
    let box = CannedBox([
      "GET /v1/sync/cursor": #"{}"#,
      "POST /v1/frames/exists": #"{"have":[]}"#,
      "POST /v1/sync/cursor": #"{"ok":true}"#,
    ])
    box.failUploads(after: 1)
    let model = model(box, library)
    await model.run()
    #expect(model.sent == 1)
    #expect(model.failed == 1)
    let cursors = box.calls.filter { $0.method == "POST" && $0.path == "/v1/sync/cursor" }.map(\.body)
    #expect(cursors == [#"{"id":0,"kind":"photo","ts":1000}"#])
    guard case .stopped = model.phase else {
      Issue.record("expected stopped, got \(model.phase)")
      return
    }
  }

  @Test
  func anItemDeletedSinceItWasListedIsSkipped() async {
    let library = FakeLibrary()
    library.photos = [photo("a", 1000), photo("gone", 2000)]
    library.gone = ["gone"]
    let box = CannedBox([
      "GET /v1/sync/cursor": #"{}"#,
      "POST /v1/frames/exists": #"{"have":[]}"#,
      "POST /v1/sync/cursor": #"{"ok":true}"#,
    ])
    let model = model(box, library)
    await model.run()
    #expect(model.sent == 1)
    #expect(model.phase == .done)
  }

  @Test
  func withoutTheLibraryNothingIsAsked() async {
    let library = FakeLibrary()
    library.access = .denied
    let box = CannedBox()
    let model = model(box, library)
    await model.run()
    #expect(box.calls.isEmpty)
    guard case .stopped = model.phase else {
      Issue.record("expected stopped")
      return
    }
  }
}
