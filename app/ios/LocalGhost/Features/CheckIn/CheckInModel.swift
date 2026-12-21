import Foundation
import Observation

/// THE DAILY CHECK-IN, Android's page: a day, the last two weeks as a strip, the form or what was
/// said, the past ones and every voice note. It lands in the journal on the box.
@MainActor
@Observable
final class CheckInModel {
  static let lastDayKey = "checkin.last-day"

  enum Story: Equatable {
    case reading, writing, failed, empty
    case told(DayStory)
  }

  private(set) var rows: [CheckInRow]?
  /// The day being told; "" until the history says which.
  private(set) var chosen = ""
  private(set) var savedDays: Set<String> = []
  /// A past check-in's page.
  private(set) var past: String?

  private(set) var suggested: [String] = []
  private(set) var preselected: [String] = []
  private(set) var picked: [String] = []
  var why = ""
  private(set) var saving = false
  private(set) var message: String?
  private(set) var story: Story = .reading

  private(set) var voices: [VoiceNoteRow]?
  private(set) var voicesFailed = false
  private(set) var queue: VoiceQueue?

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting
  @ObservationIgnored private let now: () -> Date
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored let notes: VoiceNotes
  @ObservationIgnored private var touched = false
  @ObservationIgnored private var asking = 0
  @ObservationIgnored private var telling = 0

  init(
    client: @escaping @MainActor () throws -> any BoxRequesting,
    notes: VoiceNotes = .shared,
    defaults: UserDefaults = .standard,
    now: @escaping () -> Date = { Date() }
  ) {
    self.client = client
    self.notes = notes
    self.defaults = defaults
    self.now = now
  }

  var today: String { DayWords.of(now()) }
  var yesterday: String { DayWords.shift(today, -1) }
  var day: String { chosen.isEmpty ? today : chosen }
  var ago: String { DayWords.ago(day, today: today) }
  var dayWord: String { Feelings.dayWord(ago) }

  func row(_ day: String) -> CheckInRow? { rows?.first { $0.day == day } }

  private var savedToday: Bool { defaults.string(forKey: Self.lastDayKey) == today }

  func isDone(_ day: String) -> Bool {
    row(day) != nil || savedDays.contains(day) || (day == today && savedToday)
  }

  var strip: [Feelings.Cell] {
    var tones: [String: String] = [:]
    for row in rows ?? [] { tones[row.day] = Feelings.tone(row.feelings, preselected: row.preselected) }
    return Feelings.strip(today: today, tones: tones)
  }

  var older: [CheckInRow] { (rows ?? []).filter { $0.day != today } }
  var monthLine: String { Feelings.recurring(older.filter { $0.day >= DayWords.shift(today, -30) }.map(\.feelings)) }
  var usual: Set<String> { Set(Feelings.usual((rows ?? []).prefix(30).map(\.feelings)).prefix(6)) }

  /// "yesterday you felt calm, tired".
  var lastFelt: String {
    guard let last = rows?.first(where: { $0.day < day }), case let picks = Feelings.picks(last.feelings), !picks.isEmpty
    else { return "" }
    return "\(DayWords.ago(last.day, today: today)) you felt \(picks.joined(separator: ", "))"
  }

  func start() async {
    await sendVoices()
    await refresh()
    guard chosen.isEmpty else { return }
    let told = Set((rows ?? []).map(\.day)).union(savedDays).union(savedToday ? [today] : [])
    let hour = Calendar.current.component(.hour, from: now())
    await choose(Feelings.defaultDay(today: today, yesterday: yesterday, hour: hour, checked: told))
  }

  func refresh() async {
    if let answer = try? await client().checkIns() {
      rows = CheckInRow.oneADay(answer)
    } else {
      rows = rows ?? []
    }
  }

  /// The day the form fills in, or the day whose check-in is shown.
  func choose(_ day: String) async {
    chosen = day
    suggested = []
    preselected = []
    picked = []
    why = ""
    touched = false
    message = nil
    if isDone(day) { await readStory(build: false) } else { await prefill() }
  }

  /// The box's guesses, the first two ticked unless the person already chose, and a why from the
  /// day's numbers.
  private func prefill() async {
    asking += 1
    let mine = asking
    let bounds = DayWords.bounds(day)
    guard let glance = try? await client().dayGlance(from: bounds.from, to: bounds.to), mine == asking else { return }
    suggested = (glance.suggested ?? []).filter { Feelings.all.contains($0) }
    if !touched {
      preselected = Feelings.preselect(suggested)
      picked = preselected
    }
    if why.isEmpty { why = glance.why(dayWord) }
  }

  func toggle(_ feeling: String) {
    touched = true
    picked = Feelings.toggle(picked, feeling)
  }

  func canSave(take: VoiceTake?) -> Bool {
    !saving && (!picked.isEmpty || !why.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || take != nil)
  }

  /// What goes in, in one line.
  func summary(take: VoiceTake?) -> String {
    var parts: [String] = []
    if !picked.isEmpty { parts.append(picked.joined(separator: ", ")) }
    if !why.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append("why") }
    if let take { parts.append("a voice note of " + Feelings.clock(take.durationMs)) }
    return parts.isEmpty ? "pick a feeling, write or say why" : "\(dayWord): " + parts.joined(separator: " · ")
  }

  /// Saves the check-in; true when the box has it, and the take (if any) is in the queue.
  func save(take: VoiceTake? = nil) async -> Bool {
    guard canSave(take: take) else { return false }
    let day = self.day
    saving = true
    message = nil
    let text = Feelings.text(
      day: day, picked: picked, preselected: preselected, why: why, voiceID: take?.id, voiceMs: take?.durationMs ?? 0
    )
    do {
      try await client().addNote(text)
    } catch {
      saving = false
      message = "The box did not answer. Nothing is lost; try again when it is reachable."
      return false
    }
    if let take { notes.enqueue(take, kind: "checkin", day: day) }
    if day == today { defaults.set(today, forKey: Self.lastDayKey) }
    savedDays.insert(day)
    saving = false
    return true
  }

  /// After a save: the note goes, the rows are read again, and the box is asked to write the day.
  func afterSave() async {
    story = .writing
    await sendVoices()
    await refresh()
    await readStory(build: true)
  }

  /// More said about a day already checked in.
  func add(take: VoiceTake) async {
    notes.enqueue(take, kind: "checkin", day: day)
    await sendVoices()
    await refresh()
  }

  private func readStory(build: Bool) async {
    telling += 1
    let mine = telling
    story = build ? .writing : .reading
    let answer = try? await client().dayStory(day, build: build)
    guard mine == telling else { return }
    story = answer.map { $0.summary.isEmpty ? .empty : .told($0) } ?? .failed
  }

  func openPast(_ day: String) async {
    past = day
    telling += 1
    let mine = telling
    story = .reading
    let answer = try? await client().dayStory(day)
    guard mine == telling else { return }
    story = answer.map { $0.summary.isEmpty ? .empty : .told($0) } ?? .failed
  }

  func closePast() async {
    past = nil
    if isDone(day) { await readStory(build: false) }
  }

  func sendVoices() async {
    await notes.upload(active: VoiceRecorderSource.activeID()) { try self.client() }
  }

  func loadVoices() async {
    do {
      let page = try await client().voiceNotes()
      voices = page.notes ?? []
      queue = page.queue
      voicesFailed = false
    } catch {
      voicesFailed = voices == nil
    }
  }

  func deleteVoice(_ note: VoiceNoteRow) async {
    if notes.pending.contains(where: { $0.id == note.id }) {
      notes.deleteLocal(note.id)
    } else {
      do {
        try await client().deleteVoiceNote(note.id)
        voices?.removeAll { $0.id == note.id }
      } catch {
        message = "The box did not delete it. Nothing was changed."
      }
    }
    await refresh()
  }

  /// A note's line under it: the words, or where it is.
  func status(_ note: VoiceNoteRow) -> String {
    switch note.status {
    case "done": return note.transcript.isEmpty ? "(nothing the box could hear)" : note.transcript
    case "failed": return "not transcribed: " + (note.error.isEmpty ? "the speech engine failed" : note.error)
    case "missing":
      return notes.pending.contains { $0.id == note.id } ? "on the phone, waiting to reach the box" : "not on the box"
    case "pending":
      guard let queue else { return "on the box, waiting to be transcribed" }
      if queue.working == note.id { return "on the box, being transcribed now" }
      if queue.running != true { return "on the box, waiting: the box's voice service is not running" }
      if let why = queue.why, !why.isEmpty { return "on the box, waiting: " + why }
      return "on the box, in line to be transcribed"
    default: return note.status
    }
  }

  /// The notes said to a day's check-in: the box's, then what still waits here.
  func said(_ day: String) -> [VoiceNoteRow] {
    let onBox = row(day)?.voices ?? []
    let waiting = notes.pending.filter { note in
      note.kind == "checkin" && note.day == day && !onBox.contains { $0.id == note.id }
    }
    return onBox + waiting.map(VoiceNoteRow.init(waiting:))
  }
}
