import Foundation

/// WHEN A QUESTION ASKED ALOUD HAS ENDED, Android's VoiceEndpoint: fed the loudness of each tenth
/// of a second (0..1 of full scale), it says go on, they have finished, or nobody spoke. Speech is
/// whatever stands clear of the room; the room falls at once and rises slowly; a steady hum at the
/// start is taken as the room. It errs toward stopping late.
nonisolated struct VoiceEndpoint: Sendable {
  enum Verdict: Sendable { case goOn, ended, nothing }

  static let floor = 0.008
  static let overRoom = 3.0
  static let ofLoudest = 0.15
  static let steadyShare = 0.25
  static let steadyMs: Int64 = 800
  static let speechMs: Int64 = 200
  static let tailMs: Int64 = 1800
  static let nothingMs: Int64 = 8000
  static let leadMs: Int64 = 300
  static let trailMs: Int64 = 500

  let chunkMs: Int64
  private(set) var room = floor / overRoom
  private(set) var heard = false
  private(set) var speaking = false
  private(set) var firstMs: Int64 = -1
  private(set) var lastMs: Int64 = -1

  private var loudest = 0.0
  private var run: Int64 = 0
  private var quiet: Int64 = 0
  private var at: Int64 = 0
  private var runStart: Int64 = 0
  private var previous = -1.0
  private var steady: Int64 = 0
  private var lively = false

  init(chunkMs: Int64 = 100) { self.chunkMs = chunkMs }

  mutating func feed(_ rms: Double) -> Verdict {
    let level = rms.isNaN || rms < 0 ? 0 : rms
    let bar = max(Self.floor, room * Self.overRoom, loudest * Self.ofLoudest)
    let voiced = level >= bar
    room = level < room ? (room + level) / 2 : min(level, room * 1.01)
    room = max(room, Self.floor / (Self.overRoom * 4))
    loudest = max(level, loudest * 0.995)
    let moved = previous >= 0 && abs(level - previous) > Self.steadyShare * max(level, previous)
    steady = previous >= 0 && !moved ? steady + chunkMs : 0
    previous = level
    if voiced, run > 0, moved { lively = true }
    if !lively, steady >= Self.steadyMs, level > room {
      // what the take opened on has not moved: it is the room, and nobody has spoken yet
      room = level
      heard = false
      speaking = false
      firstMs = -1
      lastMs = -1
      run = 0
      at += chunkMs
      return at >= Self.nothingMs ? .nothing : .goOn
    }
    let start = at
    at += chunkMs
    if voiced {
      if run == 0 { runStart = start }
      run += chunkMs
      quiet = 0
      if run >= Self.speechMs {
        if !heard {
          heard = true
          firstMs = runStart
        }
        speaking = true
      }
      if heard { lastMs = at }
    } else {
      run = 0
      quiet += chunkMs
      speaking = false
    }
    if heard, quiet >= Self.tailMs { return .ended }
    if !heard, at >= Self.nothingMs { return .nothing }
    return .goOn
  }

  /// The part of the take to keep: what was said with a little either side; nil when nobody spoke.
  func keep(_ totalMs: Int64) -> (from: Int64, to: Int64)? {
    guard heard, firstMs >= 0 else { return nil }
    let from = max(0, firstMs - Self.leadMs)
    let to = min(totalMs, lastMs + Self.trailMs)
    return to > from ? (from, to) : nil
  }
}

/// The chat's microphone in words, Android's VoiceAskText.
nonisolated enum VoiceAskWords {
  static func listening(elapsedMs: Int64, heard: Bool, speaking: Bool) -> String {
    let clock = "● " + Feelings.clock(elapsedMs)
    if !heard { return "\(clock) listening · ask, it stops when you do" }
    return speaking ? "\(clock) hearing you · ■ stops it now" : "\(clock) a pause · it stops in a moment, or carry on"
  }

  static let nothing = "nothing heard · tap the microphone, then ask"
  static let notWords = "your box heard no words in that · try again, a little closer"

  static func heard(ms: Int64, atTheLimit: Bool) -> String {
    let took = ms <= 0 ? "heard" : ms < 950 ? "heard in under a second" : "heard in \((ms + 500) / 1000) s"
    return took + " · read it, then send" + (atTheLimit ? " · stopped at two minutes, the most a question holds" : "")
  }

  /// The phone's languages as the box wants them: "en,ro", five at most.
  static func languages(_ tags: [String]) -> String {
    var out: [String] = []
    for tag in tags where out.count < 5 {
      let word = String(tag.trimmingCharacters(in: .whitespaces).lowercased().prefix { $0 != "-" && $0 != "_" })
      if (2...3).contains(word.count), word.allSatisfy({ ("a"..."z").contains($0) }), !out.contains(word) { out.append(word) }
    }
    return out.joined(separator: ",")
  }
}
