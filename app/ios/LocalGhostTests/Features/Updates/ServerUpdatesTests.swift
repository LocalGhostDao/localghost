import Foundation
import Testing
@testable import LocalGhost

/// The mirror from a table; a file's hash is the text it holds.
private nonisolated struct CannedMirror: MirrorReading {
  let files: [String: String]

  func fetch(_ path: String, limit _: Int64) async throws -> URL {
    guard let text = files[path] else { throw URLError(.fileDoesNotExist) }
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("canned-\(UUID().uuidString)")
    try Data(text.utf8).write(to: file)
    return file
  }

  func sha256(_ file: URL) async throws -> String {
    String(String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("version") ? "a" : "b").padding(toLength: 64, withPad: "0", startingAt: 0)
  }
}

@MainActor
struct ServerUpdatesTests {
  private static let build = "20261220T101112Z"
  private static let notes = "version=0.0.9\nname=wisp\ncommit=1062b7f\ndate=2026-12-20T10:00:00Z\nsince=0.0.8\nchanges:\n  one\n  two\n"

  private static func manifest(bundleHash: Character = "b") -> String {
    let a = "a".padding(toLength: 64, withPad: "0", startingAt: 0)
    let b = String(bundleHash).padding(toLength: 64, withPad: "0", startingAt: 0)
    return """
      # LocalGhost Mirror Manifest
      # Build: \(build)
      # Signed: now

      \(a)  /\(build)/server/RELEASE.txt
      \(b)  /\(build)/server/wisp.tar.gz
      \(b)  /\(build)/tiles/n51.hgt
      \(b)  /\(build)/server/../../etc
      """
  }

  private func mirror(bundleHash: Character = "b") -> CannedMirror {
    CannedMirror(files: [
      "/MANIFEST.txt": Self.manifest(bundleHash: bundleHash), "/MANIFEST.txt.asc": "signature",
      "/\(Self.build)/server/RELEASE.txt": Self.notes, "/\(Self.build)/server/wisp.tar.gz": "bundle",
    ])
  }

  private func box() -> CannedBox {
    CannedBox([
      "GET /v1/update": #"{"version":"v0.0.8","name":"wisp","trial":{"state":"confirmed","prev":"0.0.7"},"shelf":[{"version":"0.0.7","set":true},{"version":"v0.0.8","set":true}]}"#,
      "POST /v1/update/apply": #"{"ok":true,"version":"0.0.9"}"#,
    ])
  }

  @Test func onlyTheServerSetIsRead() throws {
    let manifest = try #require(ReleaseInfo.manifest(Self.manifest()))
    #expect(manifest.server.map(\.name) == ["RELEASE.txt", "wisp.tar.gz"])
    #expect(ReleaseInfo.manifest("something else") == nil)
  }

  @Test func versionsCompareByNumber() {
    #expect(ReleaseInfo.newer("0.0.10", than: "v0.0.9"))
    #expect(!ReleaseInfo.newer("0.0.9", than: "v0.0.9-5-gabc1234-dirty"))
    #expect(ReleaseInfo.newer("0.0.1", than: "dev"))
    #expect(ReleaseInfo.newer("0.0.1", than: "1234567"))
  }

  @Test func whatTheWebSaysIsHeldToItsShape() throws {
    let release = try #require(ReleaseInfo.release("version=1.2.3\nname=<b>\ncommit=zz\nchanges:\n  fine\u{7}\n"))
    #expect(release.name == "")
    #expect(release.commit == "")
    #expect(release.changes == ["fine"])
    #expect(ReleaseInfo.release("version=1.2.3; rm\n") == nil)
    #expect(ReleaseInfo.at("2026-10-04T17:12:00Z") == "4 Oct 2026, 17:12 UTC")
  }

  @Test func aDeployHandsTheManifestOverFirst() async {
    let box = box()
    let model = ServerUpdateModel(client: { box }, mirror: mirror())
    await model.refresh()
    await model.check()
    #expect(model.isNewer)
    #expect(model.status?.others.map(\.version) == ["0.0.7"])
    await model.deploy()
    #expect(box.calls.filter { $0.method == "UPLOAD" }.map(\.path) == [
      "/v1/update/file?name=MANIFEST.txt", "/v1/update/file?name=MANIFEST.txt.asc",
      "/v1/update/file?name=\(Self.build)/server/RELEASE.txt", "/v1/update/file?name=\(Self.build)/server/wisp.tar.gz",
    ])
    #expect(model.restarting)
  }

  @Test func aFileThatIsNotWhatTheManifestSaysNeverReachesTheBox() async {
    let box = box()
    let model = ServerUpdateModel(client: { box }, mirror: mirror(bundleHash: "c"))
    await model.refresh()
    await model.check()
    await model.deploy()
    #expect(model.result == "not deployed: wisp.tar.gz is not what the manifest says")
    #expect(!box.calls.contains { $0.method == "UPLOAD" })
    #expect(!model.restarting)
  }
}
