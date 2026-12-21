import Foundation
import Observation

/// `/v1/update`: the build the box runs, the release on trial, the shelf it keeps.
nonisolated struct BoxUpdateStatus: Decodable, Sendable, Equatable {
  nonisolated struct Kept: Decodable, Sendable, Equatable, Identifiable {
    let version: String
    let name: String
    let commit: String
    let date: String
    let go: String
    let set: Bool
    var id: String { version }
    var label: String { name.isBlank ? version : "\(name) \(version)" }

    private enum CodingKeys: String, CodingKey { case version, name, commit, date, go, set }

    init(from decoder: Decoder) throws {
      let v = try decoder.container(keyedBy: CodingKeys.self)
      version = try v.decode(String.self, forKey: .version)
      name = v.text(.name)
      commit = v.text(.commit)
      date = v.text(.date)
      go = v.text(.go)
      set = v.flag(.set)
    }
  }

  nonisolated struct Trial: Decodable, Sendable, Equatable {
    var version = ""
    var prev = ""
    var state = ""
    var reason = ""

    private enum CodingKeys: String, CodingKey { case version, prev, state, reason }

    init() {}
    init(from decoder: Decoder) throws {
      let v = try decoder.container(keyedBy: CodingKeys.self)
      version = v.text(.version)
      prev = v.text(.prev)
      state = v.text(.state)
      reason = v.text(.reason)
    }
  }

  let version: String
  let name: String
  let commit: String
  let builtAt: String
  let go: String
  let trial: Trial
  let shelf: [Kept]
  var label: String { name.isBlank ? version : "\(name) \(version)" }
  var others: [Kept] { shelf.filter { $0.set && $0.version != version } }
  var canRollBack: Bool { trial.state == "trial" || trial.state == "confirmed" }

  private enum CodingKeys: String, CodingKey { case version, name, commit, builtAt, go, trial, shelf }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    version = try v.decode(String.self, forKey: .version)
    name = v.text(.name)
    commit = v.text(.commit)
    builtAt = v.text(.builtAt)
    go = v.text(.go)
    trial = v.maybe(.trial) ?? Trial()
    shelf = v.many(.shelf)
  }
}

private nonisolated struct UpdateAnswer: Decodable, Sendable {
  let ok: Bool
  let version: String?
  let why: String?
}

private nonisolated struct VersionBody: Encodable, Sendable { let version: String }

/// The mirror as the app reads it: a file, whole, checked against a ceiling. The box is not
/// involved, and nothing of the person's goes with the request.
protocol MirrorReading: Sendable {
  func fetch(_ path: String, limit: Int64) async throws -> URL
  func sha256(_ file: URL) async throws -> String
}

nonisolated struct MirrorOffer: Sendable, Equatable {
  let release: ReleaseInfo.Release
  let notesHash: String
}

/// SETTINGS › THE SERVER. The box never looks for updates; the iPhone reads the mirror when
/// asked, carries a release over, and the box checks the signature and every hash itself.
@MainActor
@Observable
final class ServerUpdateModel {
  private(set) var status: BoxUpdateStatus?
  private(set) var asked = false
  private(set) var offer: MirrorOffer?
  private(set) var busy = ""
  private(set) var result = ""
  /// The box is restarting: this session is over, and the app goes back to the PIN.
  private(set) var restarting = false

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting
  @ObservationIgnored private let mirror: any MirrorReading

  init(client: @escaping @MainActor () throws -> any BoxRequesting, mirror: any MirrorReading) {
    self.client = client
    self.mirror = mirror
  }

  var isNewer: Bool {
    guard let offer, let status else { return false }
    return ReleaseInfo.newer(offer.release.version, than: status.version)
  }

  func refresh() async {
    status = (try? await client().getJSON("/v1/update")) ?? status
    asked = true
  }

  private struct Refusal: Error { let why: String }

  private func readManifest() async throws -> (manifest: ReleaseInfo.Manifest, file: URL) {
    guard let file = try? await mirror.fetch("/MANIFEST.txt", limit: 32 << 20) else {
      throw Refusal(why: "the mirror did not answer")
    }
    let text = await Self.serverLines(of: file)
    guard let manifest = ReleaseInfo.manifest(text) else {
      try? FileManager.default.removeItem(at: file)
      throw Refusal(why: "the mirror's manifest did not read")
    }
    return (manifest, file)
  }

  @concurrent
  private nonisolated static func serverLines(of file: URL) async -> String {
    guard let text = try? String(contentsOf: file, encoding: .utf8) else { return "" }
    return text.split(whereSeparator: \.isNewline).filter { ReleaseInfo.keep($0) }.joined(separator: "\n")
  }

  func check() async {
    guard busy.isEmpty else { return }
    busy = "reading the mirror…"
    result = ""
    defer { busy = "" }
    do {
      let (manifest, file) = try await readManifest()
      try? FileManager.default.removeItem(at: file)
      guard let notes = manifest.server.first(where: { $0.name == "RELEASE.txt" }) else {
        throw Refusal(why: "the mirror's build \(manifest.build) has no server release in it")
      }
      guard let notesFile = try? await mirror.fetch(notes.path, limit: 1 << 20) else {
        throw Refusal(why: "the release notes did not download")
      }
      defer { try? FileManager.default.removeItem(at: notesFile) }
      guard (try? await mirror.sha256(notesFile)) == notes.sha256 else {
        throw Refusal(why: "the release notes are not what the manifest says")
      }
      guard let text = try? String(contentsOf: notesFile, encoding: .utf8), let release = ReleaseInfo.release(text) else {
        throw Refusal(why: "the release notes did not read")
      }
      offer = MirrorOffer(release: release, notesHash: notes.sha256)
    } catch let refusal as Refusal {
      result = refusal.why
    } catch {
      result = error.localizedDescription
    }
  }

  func deploy() async {
    guard busy.isEmpty, let offer else { return }
    result = ""
    var files: [URL] = []
    defer {
      busy = ""
      for file in files { try? FileManager.default.removeItem(at: file) }
    }
    do {
      busy = "reading the mirror's manifest…"
      let (manifest, manifestFile) = try await readManifest()
      files.append(manifestFile)
      guard let signature = try? await mirror.fetch("/MANIFEST.txt.asc", limit: 64 << 10) else {
        throw Refusal(why: "the mirror did not answer")
      }
      files.append(signature)
      // a site deploy makes a new build with the same files: what matters is the release shown
      guard manifest.server.first(where: { $0.name == "RELEASE.txt" })?.sha256 == offer.notesHash else {
        throw Refusal(why: "the mirror offers a different release since; check again")
      }
      guard manifest.server.count <= 64 else { throw Refusal(why: "the mirror's release has more files than a release has") }
      var set: [(name: String, file: URL)] = []
      var left: Int64 = 2 << 30
      for one in manifest.server {
        busy = "downloading \(one.name)…"
        guard let file = try? await mirror.fetch(one.path, limit: min(1 << 30, left)) else {
          throw Refusal(why: "\(one.name) did not download, or is larger than a release is")
        }
        files.append(file)
        left -= Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        guard (try? await mirror.sha256(file)) == one.sha256 else {
          throw Refusal(why: "\(one.name) is not what the manifest says")
        }
        set.append((one.name, file))
      }
      // the manifest first (it starts a new upload), its signature, then the set
      let box = try client()
      let send = { (name: String, file: URL) async throws in
        self.busy = "handing \(name.split(separator: "/").last.map(String.init) ?? name) to your box…"
        do {
          try await box.uploadFile(
            BoxPath.make("/v1/update/file", [("name", name)]), file: file,
            contentType: "application/octet-stream", headers: [:]
          )
        } catch { throw Refusal(why: "the box did not take \(name)") }
      }
      try await send("MANIFEST.txt", manifestFile)
      try await send("MANIFEST.txt.asc", signature)
      for one in set { try await send("\(manifest.build)/server/\(one.name)", one.file) }
      busy = "your box is checking the signature and putting it on…"
      let answer: UpdateAnswer = try await box.postJSON("/v1/update/apply", body: [String: String](), timeout: 360)
      settle(answer, onto: offer.release.label, refused: "not deployed")
    } catch let refusal as Refusal {
      result = "not deployed: \(refusal.why)"
    } catch {
      result = "not deployed: \(error.localizedDescription)"
    }
  }

  func putOn(_ kept: BoxUpdateStatus.Kept) async {
    await change("your box is checking \(kept.label) again and putting it on…", onto: kept.label, refused: "not put on") {
      try await $0.postJSON("/v1/update/switch", body: VersionBody(version: kept.version), timeout: 360)
    }
  }

  func rollBack() async {
    await change("putting the earlier build back…", onto: "the earlier build", refused: "not rolled back") {
      try await $0.postJSON("/v1/update/rollback", body: [String: String]())
    }
  }

  private func change(
    _ words: String, onto label: String, refused: String,
    _ call: @MainActor (any BoxRequesting) async throws -> UpdateAnswer
  ) async {
    guard busy.isEmpty else { return }
    busy = words
    result = ""
    defer { busy = "" }
    do { settle(try await call(client()), onto: label, refused: refused) }
    catch { result = "\(refused): \(error.localizedDescription)" }
  }

  private func settle(_ answer: UpdateAnswer, onto label: String, refused: String) {
    guard answer.ok else {
      result = "\(refused): \(answer.why.flatMap { $0.isBlank ? nil : $0 } ?? "the box said no")"
      return
    }
    result = "Your box is restarting onto \(label). It locks as it does: unlock it again in a minute."
    restarting = true
  }
}
