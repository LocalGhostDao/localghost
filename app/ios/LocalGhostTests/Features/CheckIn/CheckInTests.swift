import Foundation
import Testing
@testable import LocalGhost

@MainActor
struct CheckInTests {
  // Sunday 20 December 2026, noon UTC
  private let now = Date(timeIntervalSince1970: 1_797_768_000)
  private var today: String { DayWords.of(now) }

  private func notes() -> VoiceNotes {
    VoiceNotes(folder: FileManager.default.temporaryDirectory.appendingPathComponent("lg-voice-\(UUID().uuidString)"))
  }

  private func model(_ box: CannedBox, notes: VoiceNotes? = nil) throws -> CheckInModel {
    let defaults = try #require(UserDefaults(suiteName: "lg-checkin-\(UUID().uuidString)"))
    let now = self.now
    return CheckInModel(client: { box }, notes: notes ?? self.notes(), defaults: defaults, now: { now })
  }

  private func glancePath(_ day: String) -> String {
    let bounds = DayWords.bounds(day)
    return "GET /v1/day/summary?start=\(bounds.from)&end=\(bounds.to)"
  }

  @Test
  func dayWords() {
    #expect(DayWords.shift("2026-03-01", -1) == "2026-02-28")
    #expect(DayWords.shiftYears("2024-02-29", 1) == "2025-02-28")
    #expect(DayWords.heading("2025-10-02") == "Thursday 2 October 2025")
    #expect(DayWords.short("2025-10-03") == "Fri 3 Oct")
    #expect(DayWords.weekday("2026-12-21") == 0)
    #expect(DayWords.ago("2026-12-20", today: "2026-12-20") == "today")
    #expect(DayWords.ago("2026-12-12", today: "2026-12-20") == "8 days ago")
    #expect(DayWords.ago("2024-12-20", today: "2026-12-20") == "2 years ago")
    #expect(DayWords.ago("2025-11-20", today: "2026-12-20") == "over a year ago")
    #expect(!DayWords.valid("2026-1-2"))
    let london = TimeZone(identifier: "Europe/London")!
    let spring = DayWords.bounds("2026-03-29", zone: london)
    #expect(spring.to - spring.from == 23 * 3600)
  }

  @Test
  func theRulesAreAndroids() {
    #expect(Feelings.preselect(["tired", "tired", "calm", "low"]) == ["tired", "calm"])
    #expect(Feelings.toggle(["a", "b", "c", "d"], "e") == ["a", "b", "c", "d"])
    #expect(Feelings.toggle(["a", "b"], "a") == ["b"])
    #expect(Feelings.tone("tired, calm", preselected: "tired") == "easy")
    #expect(Feelings.tone("(unspecified)") == "")
    #expect(Feelings.recurring(["calm, tired", "calm", "(unspecified)"]) == "calm ×2 · tired ×1")
    #expect(Feelings.recurring(["calm"]) == "")
    #expect(Feelings.defaultDay(today: "b", yesterday: "a", hour: 1, checked: []) == "a")
    #expect(Feelings.defaultDay(today: "b", yesterday: "a", hour: 1, checked: ["a"]) == "b")
    #expect(Feelings.text(day: "2026-12-20", picked: ["calm"], preselected: ["tired"], why: " a walk ", voiceID: "ab", voiceMs: 61_000)
      == "Daily check-in 2026-12-20\nFeeling: calm\nPreselected: tired\nWhy: a walk\nVoice: ab 1:01")
  }

  @Test
  func theFormOpensWithTheBoxsGuessesAndAWhy() async throws {
    let box = CannedBox([
      "GET /v1/checkins?days=90": #"{"checkins":[{"day":"\#(DayWords.shift(today, -1))","feelings":"calm, tired","why":"x"}]}"#,
      glancePath(today): #"{"photos":2,"places":["Romania / Craiova"],"notes":["Voice note 1","firewood"],"steps":8412,"sleep_minutes":440,"suggested":["tired","grateful","nonsense"]}"#,
    ])
    let model = try model(box)
    await model.start()
    #expect(model.day == today)
    #expect(model.suggested == ["tired", "grateful"])
    #expect(model.picked == ["tired", "grateful"])
    #expect(model.why == "Today: slept 7h20m. 8,412 steps. 2 photos around Craiova. was at Craiova. firewood.")
    #expect(model.lastFelt == "yesterday you felt calm, tired")
    #expect(model.strip.count == 14)
    #expect(model.strip[12] == Feelings.Cell(day: DayWords.shift(today, -1), tone: "easy", checked: true))
  }

  @Test
  func savingWritesTheJournalLineAndAsksForTheDay() async throws {
    let box = CannedBox([
      "GET /v1/checkins?days=90": #"{"checkins":null}"#,
      "POST /v1/notes": #"{"ok":true}"#,
      "GET /v1/day?d=\(today)&build=1": #"{"day":{"day":"x","title":"Wood","summary":"A day of wood.","writtenBy":"model"}}"#,
    ])
    let model = try model(box)
    await model.start()
    #expect(!model.canSave(take: nil))
    model.toggle("proud")
    #expect(await model.save())
    #expect(box.calls.contains { $0.path == "/v1/notes" && $0.body.contains(#"Daily check-in \#(today)\nFeeling: proud"#) })
    #expect(model.isDone(today))
    await model.afterSave()
    guard case .told(let story) = model.story else {
      Issue.record("expected the day told, got \(model.story)")
      return
    }
    #expect(story.title == "Wood")
    #expect(story.byModel)
  }

  @Test
  func aSaveTheBoxDidNotTakeKeepsTheForm() async throws {
    let box = CannedBox(["GET /v1/checkins?days=90": #"{"checkins":[]}"#])
    let model = try model(box)
    await model.start()
    model.toggle("low")
    #expect(await model.save() == false)
    #expect(model.picked == ["low"])
    #expect(model.message != nil)
    #expect(!model.isDone(today))
  }

  @Test
  func aVoiceNoteWaitsUntilTheBoxHasIt() async throws {
    let notes = notes()
    defer { try? FileManager.default.removeItem(at: notes.folder) }
    let id = VoiceNotes.newID()
    let file = notes.subfolder("takes").appendingPathComponent("\(id).wav")
    try (VoiceWav.header(dataLength: 32_000) + Data(count: 32_000)).write(to: file)
    notes.enqueue(VoiceTake(id: id, file: file, startedAt: 5000, durationMs: 1000, ask: false), kind: "checkin", day: "2026-12-20")
    #expect(notes.pending.map(\.id) == [id])
    let box = CannedBox()
    box.failUploads(after: 0)
    #expect(await notes.upload { box } == 0)
    #expect(notes.pending.count == 1)
    let up = CannedBox()
    #expect(await notes.upload { up } == 1)
    #expect(notes.pending.isEmpty)
    #expect(up.calls.first?.body
      == "X-Ghost-Taken=5000&X-Ghost-Voice-Day=2026-12-20&X-Ghost-Voice-Id=\(id)&X-Ghost-Voice-Kind=checkin audio/wav 32044")
  }

  @Test
  func anUnsavedTakeIsRecoveredAndAQuestionIsNot() throws {
    let notes = notes()
    defer { try? FileManager.default.removeItem(at: notes.folder) }
    let take = notes.subfolder("takes").appendingPathComponent("\(VoiceNotes.newID()).wav")
    let ask = notes.subfolder("asks").appendingPathComponent("\(VoiceNotes.newID()).wav")
    for file in [take, ask] { try (VoiceWav.header(dataLength: 0) + Data(count: 64_000)).write(to: file) }
    notes.recover(except: nil, now: Date().addingTimeInterval(600))
    #expect(notes.pending.map(\.durationMs) == [2000])
    #expect(notes.pending.first?.kind == "journal")
    #expect(!FileManager.default.fileExists(atPath: ask.path))
  }

  @Test
  func theWavIsReadPastOtherChunksAndCut() {
    let sound = Data((0..<3200).map { UInt8($0 % 251) }) // a tenth of a second
    var file = VoiceWav.header(dataLength: 0).prefix(36)
    file.append(contentsOf: "FLLR".utf8)
    file.append(contentsOf: [4, 0, 0, 0, 9, 9, 9, 9])
    file.append(contentsOf: "data".utf8)
    file.append(contentsOf: [0, 0, 0, 0])
    #expect(VoiceWav.samples(of: file + sound) == sound)
    #expect(VoiceWav.cut(sound, from: 50, to: 80).count == 960)
    #expect(VoiceWav.cut(sound, from: 80, to: 80) == sound)
    #expect(VoiceWav.samples(of: Data("not a wav".utf8)) == nil)
  }

  @Test
  func theEarKnowsSpeechFromAHumAndSilence() {
    var silent = VoiceEndpoint()
    var verdict = VoiceEndpoint.Verdict.goOn
    for _ in 0..<80 { verdict = silent.feed(0.001) }
    #expect(verdict == .nothing)
    #expect(silent.keep(8000) == nil)

    var talk = VoiceEndpoint()
    for _ in 0..<10 { _ = talk.feed(0.001) }
    for i in 0..<20 { #expect(talk.feed(i % 2 == 0 ? 0.2 : 0.1) == .goOn) }
    #expect(talk.speaking)
    for _ in 0..<17 { verdict = talk.feed(0.001) }
    #expect(verdict == .goOn)
    #expect(talk.feed(0.001) == .ended)
    let kept = talk.keep(4800)
    #expect(kept?.from == 700)
    #expect(kept?.to == 3500)

    var hum = VoiceEndpoint()
    for _ in 0..<79 { _ = hum.feed(0.05) }
    #expect(!hum.heard)
  }

  @Test
  func theMicrophonesWords() {
    #expect(VoiceAskWords.languages(["en-GB", "ro-RO", "en-US", "zh_Hans"]) == "en,ro,zh")
    #expect(VoiceAskWords.heard(ms: 2600, atTheLimit: false) == "heard in 3 s · read it, then send")
  }
}
