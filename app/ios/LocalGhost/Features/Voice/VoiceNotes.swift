import Foundation
import Observation

/// A saved take waiting on this iPhone until the box has it.
nonisolated struct PendingVoiceNote: Codable, Sendable, Equatable, Identifiable {
  let id: String
  let kind: String
  let day: String
  /// Milliseconds.
  let takenAt: Int64
  let durationMs: Int64
}

/// THE PHONE'S SIDE OF A VOICE NOTE, Android's VoiceNotes: a saved take waits in a folder that is
/// never backed up, as <id>.wav and <id>.json, until the box has taken it (`POST /v1/voice`), and
/// then both go. The id is made here, so a retry after a lost answer is the same note on the box.
@MainActor
@Observable
final class VoiceNotes {
  static let shared = VoiceNotes()

  private(set) var pending: [PendingVoiceNote] = []

  @ObservationIgnored let folder: URL
  @ObservationIgnored private var uploading = false

  init(folder: URL = VoiceNotes.defaultFolder) {
    self.folder = folder
    reload()
  }

  nonisolated static var defaultFolder: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("LocalGhost/voice", isDirectory: true)
  }

  nonisolated static func newID() -> String {
    UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
  }

  /// A folder of the store, made if missing: "takes" (being recorded), "asks" (questions, never
  /// uploaded), "pending".
  func subfolder(_ name: String) -> URL {
    var url = folder.appendingPathComponent(name, isDirectory: true)
    #if os(iOS)
    try? FileManager.default.createDirectory(
      at: url, withIntermediateDirectories: true,
      attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
    )
    #else
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    #endif
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? url.setResourceValues(values)
    return url
  }

  func audio(_ id: String) -> URL { subfolder("pending").appendingPathComponent("\(id).wav") }
  private func note(_ id: String) -> URL { subfolder("pending").appendingPathComponent("\(id).json") }

  func reload() {
    let files = (try? FileManager.default.contentsOfDirectory(at: subfolder("pending"), includingPropertiesForKeys: nil)) ?? []
    pending = files.filter { $0.pathExtension == "json" }
      .compactMap { try? JSONDecoder().decode(PendingVoiceNote.self, from: Data(contentsOf: $0)) }
      .filter { FileManager.default.fileExists(atPath: audio($0.id).path) }
      .sorted { $0.takenAt > $1.takenAt }
  }

  /// A take the person saved: into the queue, with what the box needs to file it.
  func enqueue(_ take: VoiceTake, kind: String, day: String) {
    let waiting = PendingVoiceNote(id: take.id, kind: kind, day: day, takenAt: take.startedAt, durationMs: take.durationMs)
    try? FileManager.default.removeItem(at: audio(take.id))
    guard (try? FileManager.default.moveItem(at: take.file, to: audio(take.id))) != nil,
          let meta = try? JSONEncoder().encode(waiting)
    else { return }
    try? meta.write(to: note(take.id), options: .atomic)
    reload()
  }

  func deleteLocal(_ id: String) {
    try? FileManager.default.removeItem(at: audio(id))
    try? FileManager.default.removeItem(at: note(id))
    reload()
  }

  /// A take whose app died before it was saved is kept as a note of the day it was made; a question
  /// left behind is not a note and goes. The one in hand is left alone.
  func recover(except active: String?, now: Date = Date()) {
    let files = { (folder: String) in
      (try? FileManager.default.contentsOfDirectory(
        at: self.subfolder(folder), includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    }
    let age = { (url: URL) in
      now.timeIntervalSince((try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now)
    }
    for file in files("asks") where file.deletingPathExtension().lastPathComponent != active && age(file) > 60 {
      try? FileManager.default.removeItem(at: file)
    }
    for file in files("takes") where file.pathExtension == "wav" {
      let id = file.deletingPathExtension().lastPathComponent
      guard id != active, age(file) > 120 else { continue }
      let ended = now.addingTimeInterval(-age(file))
      guard id.count == 32, let length = VoiceWav.finish(file), length >= VoiceTake.shortest else {
        try? FileManager.default.removeItem(at: file)
        continue
      }
      let started = ended.addingTimeInterval(-Double(length) / 1000)
      enqueue(
        VoiceTake(id: id, file: file, startedAt: Int64(started.timeIntervalSince1970 * 1000), durationMs: length, ask: false),
        kind: "journal", day: DayWords.of(started)
      )
    }
  }

  /// Sends what waits, oldest first; answers how many the box took. The rest stay for next time.
  @discardableResult
  func upload(active: String? = nil, client: () throws -> any BoxRequesting) async -> Int {
    guard !uploading else { return 0 }
    uploading = true
    defer { uploading = false }
    recover(except: active)
    var sent = 0
    for waiting in pending.reversed() {
      do {
        try await client().uploadFile("/v1/voice", file: audio(waiting.id), contentType: "audio/wav", headers: [
          "X-Ghost-Voice-Id": waiting.id,
          "X-Ghost-Voice-Kind": waiting.kind,
          "X-Ghost-Voice-Day": waiting.day,
          "X-Ghost-Taken": String(waiting.takenAt),
        ])
        deleteLocal(waiting.id)
        sent += 1
      } catch BoxChannelError.unexpected {
        continue // this one was refused: kept, and the others still go
      } catch {
        break // the box is not there: the rest wait too
      }
    }
    return sent
  }
}

/// A finished recording, not yet saved or dropped.
nonisolated struct VoiceTake: Sendable, Equatable {
  /// Shorter than this is a slip of the thumb.
  static let shortest: Int64 = 700

  let id: String
  let file: URL
  let startedAt: Int64
  let durationMs: Int64
  /// A question for the chat, never a note.
  let ask: Bool
}
