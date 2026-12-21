import Foundation
import Observation

private nonisolated struct VoiceHeard: Decodable, Sendable {
  let ok: Bool
  let text: String
  let why: String
  let ms: Int64

  private enum CodingKeys: String, CodingKey { case ok, text, why, ms }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    ok = v.flag(.ok)
    text = v.text(.text)
    why = v.text(.why)
    ms = v.whole(.ms)
  }
}

/// A question asked aloud. The recording stops when the person does, the box works out the words
/// and keeps nothing, and they land in the field to be read before they are sent.
@MainActor
@Observable
final class VoiceQuestion {
  private(set) var hearing = false
  private var note = ""
  @ObservationIgnored private let recorder = VoiceRecorder.shared
  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting
  @ObservationIgnored private var work: Task<Void, Never>?

  init(client: @escaping @MainActor () throws -> any BoxRequesting) { self.client = client }

  var listening: Bool { recorder.recording && recorder.ask }
  var speaking: Bool { recorder.speaking }
  var level: Double { min(max(recorder.level, 0), 1) }

  var line: String {
    listening ? VoiceAskWords.listening(elapsedMs: recorder.elapsedMs, heard: recorder.heard, speaking: recorder.speaking) : note
  }

  func clearNote() { if !hearing { note = "" } }

  /// Starts, stops, or drops what the box is working on.
  func tap(_ onWords: @escaping @MainActor (String) -> Void) async {
    if hearing {
      drop()
      note = "dropped · nothing was kept"
      return
    }
    if listening {
      recorder.stop()
      return
    }
    if let why = recorder.cannotAsk {
      note = "! \(why)"
      return
    }
    note = ""
    await recorder.start(ask: true)
    guard listening else {
      note = recorder.denied ? "! no microphone permission · allow it for LocalGhost in Settings" : "! \(recorder.error ?? "the microphone did not start")"
      return
    }
    work = Task {
      while listening, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
      guard !Task.isCancelled else { return }
      await hear(onWords)
    }
  }

  private func hear(_ onWords: @MainActor (String) -> Void) async {
    guard recorder.ask, let take = recorder.take else {
      note = recorder.error.map { "! \($0)" } ?? VoiceAskWords.nothing
      recorder.dropAsk()
      return
    }
    hearing = true
    let clock = Task {
      var seconds = 0
      while !Task.isCancelled {
        note = "your box is working out the words" + (seconds >= 2 ? " · \(seconds)s" : "…") + " · ✕ drops it"
        try? await Task.sleep(for: .seconds(1))
        seconds += 1
      }
    }
    let limit = recorder.stoppedAtLimit
    let answer: Result<VoiceHeard, Error>
    do {
      answer = .success(try await client().uploadForJSON(
        "/v1/voice/ask", file: take.file, contentType: "audio/wav",
        headers: ["X-Ghost-Langs": VoiceAskWords.languages(Locale.preferredLanguages)], timeout: 180
      ))
    } catch { answer = .failure(error) }
    clock.cancel()
    recorder.dropAsk() // the audio is not kept here either
    guard !Task.isCancelled else { return }
    hearing = false
    switch answer {
    case .success(let heard) where heard.ok && !heard.text.isBlank:
      onWords(heard.text)
      note = VoiceAskWords.heard(ms: heard.ms, atTheLimit: limit)
    case .success(let heard): note = heard.ok ? VoiceAskWords.notWords : "! not heard: \(heard.why)"
    case .failure(let error): note = "! not heard: \(error.localizedDescription)"
    }
  }

  /// Leaving the chat drops a question in hand; a voice note of CHECK-IN's is left alone.
  func drop() {
    work?.cancel()
    work = nil
    hearing = false
    note = ""
    recorder.dropAsk()
  }
}
