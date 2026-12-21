import Foundation

/// A voice note as the box keeps it. Status: pending (waiting to be transcribed), done, failed,
/// missing (named by a check-in, not on the box).
nonisolated struct VoiceNoteRow: Decodable, Sendable, Equatable, Identifiable {
  let id: String
  let kind: String
  let day: String
  let takenAt: Int64
  let durationMs: Int64
  let status: String
  let transcript: String
  let error: String

  private enum CodingKeys: String, CodingKey {
    case id, kind, day, status, transcript, error
    case takenAt = "taken_at"
    case durationMs = "duration_ms"
  }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decode(String.self, forKey: .id)
    kind = try values.decodeIfPresent(String.self, forKey: .kind) ?? ""
    day = try values.decodeIfPresent(String.self, forKey: .day) ?? ""
    takenAt = try values.decodeIfPresent(Int64.self, forKey: .takenAt) ?? 0
    durationMs = try values.decodeIfPresent(Int64.self, forKey: .durationMs) ?? 0
    status = try values.decodeIfPresent(String.self, forKey: .status) ?? ""
    transcript = try values.decodeIfPresent(String.self, forKey: .transcript) ?? ""
    error = try values.decodeIfPresent(String.self, forKey: .error) ?? ""
  }

  /// A note still on this iPhone.
  init(waiting note: PendingVoiceNote) {
    id = note.id
    kind = note.kind
    day = note.day
    takenAt = note.takenAt / 1000
    durationMs = note.durationMs
    status = "missing"
    transcript = ""
    error = ""
  }
}

/// Why a note waits, as the box last said.
nonisolated struct VoiceQueue: Decodable, Sendable, Equatable {
  let running: Bool?
  let why: String?
  let working: String?
}

nonisolated struct VoiceNotesPage: Decodable, Sendable {
  let notes: [VoiceNoteRow]?
  let queue: VoiceQueue?
}

nonisolated struct CheckInRow: Decodable, Sendable, Equatable, Identifiable {
  let day: String
  let feelings: String
  let why: String
  let preselected: String
  let voices: [VoiceNoteRow]

  var id: String { day }

  private enum CodingKeys: String, CodingKey { case day, feelings, why, preselected, voice, voices }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    day = try values.decodeIfPresent(String.self, forKey: .day) ?? ""
    feelings = try values.decodeIfPresent(String.self, forKey: .feelings) ?? ""
    why = try values.decodeIfPresent(String.self, forKey: .why) ?? ""
    preselected = try values.decodeIfPresent(String.self, forKey: .preselected) ?? ""
    let first = try? values.decodeIfPresent(VoiceNoteRow.self, forKey: .voice)
    // a box from before 0.0.5 names the first alone
    voices = try values.decodeIfPresent([VoiceNoteRow].self, forKey: .voices) ?? [first].compactMap { $0 }
  }

  /// One row a day, newest first: a day checked in twice shows its row with a feeling, else its
  /// newest.
  static func oneADay(_ rows: [CheckInRow]) -> [CheckInRow] {
    var kept: [String: CheckInRow] = [:]
    for row in rows {
      if let have = kept[row.day] {
        if Feelings.picks(have.feelings).isEmpty, !Feelings.picks(row.feelings).isEmpty { kept[row.day] = row }
      } else {
        kept[row.day] = row
      }
    }
    return kept.values.sorted { $0.day > $1.day }
  }
}

private nonisolated struct CheckInList: Decodable, Sendable { let checkins: [CheckInRow]? }

/// What a day looked like, for the prefill.
nonisolated struct DayGlance: Decodable, Sendable, Equatable {
  let photos: Int?
  let videos: Int?
  let places: [String]?
  let notes: [String]?
  let steps: Int?
  let sleepMinutes: Int?
  let exerciseMinutes: Int?
  let suggested: [String]?

  private enum CodingKeys: String, CodingKey {
    case photos, videos, places, notes, steps, suggested
    case sleepMinutes = "sleep_minutes"
    case exerciseMinutes = "exercise_minutes"
  }

  /// The why the form opens with: "Today: slept 7h20m. 8,412 steps. was at Craiova."
  func why(_ dayWord: String) -> String {
    let last = { (place: String) in place.components(separatedBy: " / ").last ?? place }
    var bits: [String] = []
    if let sleep = sleepMinutes, sleep > 0 { bits.append(String(format: "slept %dh%02dm", sleep / 60, sleep % 60)) }
    if let steps, steps > 0 { bits.append("\(DayWords.grouped(Double(steps))) steps") }
    if let exercise = exerciseMinutes, exercise >= 10 { bits.append("\(exercise)m exercise") }
    let where_ = (places ?? []).map(last)
    if let photos, photos > 0 {
      bits.append("\(photos) photo\(photos == 1 ? "" : "s")"
        + (where_.isEmpty ? "" : " around " + where_.prefix(2).joined(separator: " and ")))
    }
    if !where_.isEmpty { bits.append("was at " + where_.prefix(3).joined(separator: "; ")) }
    bits += (notes ?? []).filter { !$0.hasPrefix("Voice note") }.prefix(2)
    guard !bits.isEmpty else { return "" }
    return dayWord.prefix(1).uppercased() + dayWord.dropFirst() + ": " + bits.joined(separator: ". ") + "."
  }
}

/// One day as the box tells it.
nonisolated struct DayStory: Decodable, Sendable, Equatable {
  nonisolated struct Day: Decodable, Sendable, Equatable {
    let title: String?
    let summary: String?
    let writtenBy: String?
  }

  let day: Day?
  var title: String { day?.title ?? "" }
  var summary: String { day?.summary ?? "" }
  var byModel: Bool { day?.writtenBy == "model" }
}

private nonisolated struct NewNote: Encodable, Sendable { let text: String }
private nonisolated struct NoteID: Encodable, Sendable { let id: String }

extension BoxRequesting {
  func checkIns(days: Int = 90) async throws -> [CheckInRow] {
    let list: CheckInList = try await getJSON(BoxPath.make("/v1/checkins", [("days", String(days))]))
    return list.checkins ?? []
  }

  func dayGlance(from: Int64, to: Int64) async throws -> DayGlance {
    try await getJSON(BoxPath.make("/v1/day/summary", [("start", String(from)), ("end", String(to))]))
  }

  /// With `build`, the box writes the day now: it waits for the check-in to land and the model
  /// writes, a minute or two.
  func dayStory(_ day: String, build: Bool = false) async throws -> DayStory {
    build
      ? try await getJSON(BoxPath.make("/v1/day", [("d", day), ("build", "1")]), timeout: 300)
      : try await getJSON(BoxPath.make("/v1/day", [("d", day)]))
  }

  func addNote(_ text: String) async throws {
    let answer: BoxAck = try await postJSON("/v1/notes", body: NewNote(text: text))
    guard answer.ok else { throw BoxChannelError.malformed }
  }

  func voiceNotes(limit: Int = 60) async throws -> VoiceNotesPage {
    try await getJSON(BoxPath.make("/v1/voice/notes", [("n", String(limit))]))
  }

  func deleteVoiceNote(_ id: String) async throws {
    let answer: BoxAck = try await postJSON("/v1/voice/delete", body: NoteID(id: id))
    guard answer.ok else { throw BoxChannelError.malformed }
  }
}
