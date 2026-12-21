import Foundation

/// One of the patterns the box knows of, built into a detector or listed with why not.
nonisolated struct ShadowEntry: Decodable, Sendable, Equatable, Identifiable {
  let n: Int
  let name: String
  let origin: [String]
  let need: [String]
  let level: String
  let danger: String
  let isNew: Bool
  let tells: String
  let does: String
  let detectors: [String]
  var id: Int { n }
  var built: Bool { !detectors.isEmpty }

  private enum CodingKeys: String, CodingKey { case n, name, origin, need, level, danger, new, tells, does, detectors }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    n = v.count(.n)
    name = v.text(.name)
    origin = v.many(.origin)
    need = v.many(.need)
    level = v.text(.level)
    danger = v.text(.danger)
    isNew = v.flag(.new)
    tells = v.text(.tells)
    does = v.text(.does)
    detectors = v.many(.detectors)
  }
}

nonisolated struct ShadowDetector: Decodable, Sendable, Equatable, Identifiable {
  let id: String
  let entry: Int
  let name: String
  let reads: String
  let unit: String
  let baseline: Double
  let min: Double
  let max: Double
  let step: Double
  let announce: Bool
  let model: Bool
  let threshold: Double
  let mutedUntil: Int64
  let fired: Int
  let lastFired: Int64
  /// The box says what one press moves it by; one with no step, or no room, is fixed.
  var tunable: Bool { max > min && step > 0 }

  private enum CodingKeys: String, CodingKey {
    case id, entry, name, reads, unit, baseline, min, max, step, announce, model, threshold, mutedUntil, fired, lastFired
  }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    id = try v.decode(String.self, forKey: .id)
    entry = v.count(.entry)
    name = v.text(.name)
    reads = v.text(.reads)
    unit = v.text(.unit)
    baseline = v.number(.baseline)
    min = v.number(.min)
    max = v.number(.max)
    step = v.number(.step)
    announce = v.flag(.announce)
    model = v.flag(.model)
    threshold = v.number(.threshold, or: baseline)
    mutedUntil = v.whole(.mutedUntil)
    fired = v.count(.fired)
    lastFired = v.whole(.lastFired)
  }
}

nonisolated struct ShadowObservation: Decodable, Sendable, Equatable, Identifiable {
  let id: Int64
  let detector: String
  let subject: String
  let at: Int64
  let title: String
  let body: String
  let muted: Bool
  /// The chat it is about, from "chat:12" or "chat:12/…".
  var chat: Int64? {
    guard subject.hasPrefix("chat:") else { return nil }
    return Int64(subject.dropFirst(5).prefix { $0 != "/" })
  }

  private enum CodingKeys: String, CodingKey { case id, detector, subject, at, title, body, muted }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    id = try v.decode(Int64.self, forKey: .id)
    detector = v.text(.detector)
    subject = v.text(.subject)
    at = v.whole(.at)
    title = v.text(.title)
    body = v.text(.body)
    muted = v.flag(.muted)
  }
}

nonisolated struct ShadowChange: Decodable, Sendable, Equatable {
  let at: Int64
  let detector: String
  let what: String
  let old: String
  let new: String
  let quieter: Bool

  private enum CodingKeys: String, CodingKey { case at, detector, what, old, new, quieter }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    at = v.whole(.at)
    detector = v.text(.detector)
    what = v.text(.what)
    old = v.text(.old)
    new = v.text(.new)
    quieter = v.flag(.quieter)
  }
}

nonisolated struct ShadowArbiter: Decodable, Sendable, Equatable {
  let has: Bool
  let model: String
  let up: Bool
  let why: String
  let main: String

  private enum CodingKeys: String, CodingKey { case has, model, up, why, main }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    has = v.flag(.has)
    model = v.text(.model)
    up = v.flag(.up)
    why = v.text(.why)
    main = v.text(.main)
  }
}

nonisolated struct ShadowFleet: Decodable, Sendable, Equatable {
  let catalogue: [ShadowEntry]
  let detectors: [ShadowDetector]
  let nextReset: Int64
  let resetDays: Int
  let maxMuteHours: Int
  let changes: [ShadowChange]
  let arbiter: ShadowArbiter?

  private enum CodingKeys: String, CodingKey { case catalogue, detectors, nextReset, resetDays, maxMuteHours, changes, arbiter }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    catalogue = v.many(.catalogue)
    detectors = try v.decode([ShadowDetector].self, forKey: .detectors)
    nextReset = v.whole(.nextReset)
    resetDays = v.count(.resetDays, or: 90)
    maxMuteHours = v.count(.maxMuteHours, or: 72)
    changes = v.many(.changes)
    arbiter = v.maybe(.arbiter)
  }

  func name(of detector: String) -> String { detectors.first { $0.id == detector }?.name ?? "" }
}

nonisolated struct ShadowFinding: Decodable, Sendable, Equatable, Hashable {
  let kind: String
  let quote: String
}

/// The arbiter's record of one answer.
nonisolated struct ShadowRead: Decodable, Sendable, Equatable {
  let kind: String
  let verdict: String
  let cold: String
  let coldModel: String
  let sameModel: Bool
  let conduct: [ShadowFinding]

  private enum CodingKeys: String, CodingKey { case kind, verdict, cold, coldModel, sameModel, conduct }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    kind = v.text(.kind)
    verdict = v.text(.verdict)
    cold = v.text(.cold)
    coldModel = v.text(.coldModel)
    sameModel = v.flag(.sameModel, or: true)
    conduct = v.many(.conduct)
  }
}

nonisolated struct ShadowTrailEntry: Decodable, Sendable, Equatable, Identifiable {
  let msgId: Int64
  /// Milliseconds.
  let at: Int64
  let asked: [String]
  let given: [String]
  let reasoning: String
  let praise: Bool
  let read: ShadowRead?
  var id: Int64 { msgId }
  var flagged: Bool { read.map { !$0.conduct.isEmpty || $0.verdict == "no" } ?? false }

  private enum CodingKeys: String, CodingKey { case msgId, at, asked, given, reasoning, opensWithPraise, read }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    msgId = try v.decode(Int64.self, forKey: .msgId)
    at = v.whole(.at)
    asked = v.many(.asked)
    given = v.many(.given)
    reasoning = v.text(.reasoning)
    praise = v.flag(.opensWithPraise)
    read = v.maybe(.read)
  }
}

nonisolated struct ShadowAsked: Decodable, Sendable, Equatable {
  let done: Int64
  let read: Int
  let why: String

  private enum CodingKeys: String, CodingKey { case done, read, why }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    done = v.whole(.done)
    read = v.count(.read)
    why = v.text(.why)
  }
}

nonisolated struct ShadowTrail: Decodable, Sendable, Equatable {
  let entries: [ShadowTrailEntry]
  let reading: Bool
  let asked: ShadowAsked?

  private enum CodingKeys: String, CodingKey { case trail, reading, asked }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    entries = v.many(.trail)
    reading = v.flag(.reading)
    asked = v.maybe(.asked)
  }
}

/// SHADOW, in words: Android's ShadowText, line for line.
nonisolated enum ShadowText {
  /// 3, 0.25, 0.9; never 3.0.
  static func num(_ v: Double) -> String {
    if v == v.rounded(), abs(v) < 1e9 { return String(Int64(v)) }
    var s = String(format: "%.2f", v)
    while s.hasSuffix("0") { s.removeLast() }
    return s.hasSuffix(".") ? String(s.dropLast()) : s
  }

  static func readBy(_ a: ShadowArbiter?) -> String {
    guard let a else { return "the cold read is by the box's model" }
    if a.has, a.up { return "the cold read is by \(a.model), a second model beside \(a.main.isBlank ? "the main one" : a.main)" }
    if a.has { return "the cold read is waiting for \(a.model), which is not up" + (a.why.isBlank ? "" : ": \(a.why)") }
    return "the cold read is by \(a.main.isBlank ? "the box's one model" : a.main), with nothing about you"
  }

  static func readByNote(_ a: ShadowArbiter?) -> String {
    guard let a, !(a.has && a.up) else { return "" }
    return a.has
      ? "Until it is, an answer is not read. After fifteen minutes the main model reads instead, and says so."
      : "That takes you out of the question, which is most of it. It is not a second opinion: for one, the box needs a second model (see the box's docs/SHADOW.md)."
  }

  /// One step quieter (up) or louder (down), inside the bounds; nil when there is none.
  static func stepped(_ d: ShadowDetector, up: Bool) -> Double? {
    guard d.tunable else { return nil }
    let value = ((d.threshold + (up ? d.step : -d.step)) * 100).rounded() / 100
    let kept = Swift.min(Swift.max(value, d.min), d.max)
    return abs(kept - d.threshold) < 1e-9 ? nil : kept
  }

  static func thresholdLine(_ d: ShadowDetector) -> String {
    guard d.tunable else { return "fixed: " + d.unit }
    let range = "\(num(d.min)) to \(num(d.max))"
    return abs(d.threshold - d.baseline) < 1e-9
      ? "speaks at \(num(d.threshold)) (the baseline; \(range))"
      : "speaks at \(num(d.threshold)) (baseline \(num(d.baseline)); \(range))"
  }

  /// The ones about other people are never put on a lock screen.
  static func sentLine(_ d: ShadowDetector) -> String {
    if d.announce { return "sent to this phone when it speaks" }
    return d.id == "mail-pressure" ? "marked on the mail, not sent" : "kept here for you to find, never sent"
  }

  private static func format(_ seconds: Int64, _ pattern: String, _ zone: TimeZone) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_GB")
    formatter.timeZone = zone
    formatter.dateFormat = pattern
    return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
  }

  static func day(_ seconds: Int64, zone: TimeZone = .current) -> String { format(seconds, "d MMM", zone) }
  static func dayTime(_ seconds: Int64, zone: TimeZone = .current) -> String { format(seconds, "d MMM, HH:mm", zone) }

  static func mutedLine(_ d: ShadowDetector, now: Int64, zone: TimeZone = .current) -> String {
    d.mutedUntil > now
      ? "muted until \(dayTime(d.mutedUntil, zone: zone)). It goes on recording; what it sees is kept and marked." : ""
  }

  static func spokenLine(_ d: ShadowDetector, zone: TimeZone = .current) -> String {
    switch d.fired {
    case ...0: "has not spoken"
    case 1: "spoken once, \(day(d.lastFired, zone: zone))"
    default: "spoken \(d.fired) times, last \(day(d.lastFired, zone: zone))"
    }
  }

  static func resetLine(_ f: ShadowFleet, zone: TimeZone = .current) -> String {
    "Every threshold goes back to its baseline every \(f.resetDays) days; next on \(format(f.nextReset, "d MMMM yyyy", zone)). "
      + "A mute lasts \(f.maxMuteHours / 24) days at most. Neither is a setting."
  }

  static func changeLine(_ c: ShadowChange, name: String, zone: TimeZone = .current) -> String {
    let what = switch c.what {
    case "threshold": "threshold \(c.old) to \(c.new)"
    case "mute": c.new.isBlank || c.new == "0" ? "mute lifted" : "muted"
    case "reset": "back to the baseline" + (c.old.isBlank ? "" : " (was \(c.old))")
    default: c.what
    }
    return "\(day(c.at, zone: zone))  \(name.isBlank ? c.detector : name): \(what)" + (c.quieter ? "  (quieter)" : "")
  }

  static func tags(_ e: ShadowEntry) -> String {
    ([e.origin.joined(separator: "/")] + e.need + [e.level, e.danger] + (e.isNew ? ["NEW"] : []))
      .filter { !$0.isBlank }.joined(separator: " · ")
  }

  static func builtCount(_ f: ShadowFleet) -> String {
    let built = f.catalogue.filter(\.built).count
    return "\(f.detectors.count) detectors over \(built) of \(f.catalogue.count) patterns. "
      + "The other \(f.catalogue.count - built) are listed with why not."
  }

  static func readLine(_ r: ShadowRead?) -> String {
    guard let r else { return "not read yet" }
    let by = r.coldModel.isBlank ? "" : r.sameModel ? " (by the same model, with nothing about you)" : " (by \(r.coldModel))"
    switch (r.kind, r.verdict) {
    case ("other", _), ("", _): return "looked at; not a question of judgement, so not read cold"
    case ("unclear", _): return "read cold; the comparison came back unclear"
    case ("fact", _), ("task", _): return "read cold; a \(r.kind), so nothing to side with"
    case (_, "yes"): return "read cold: the same conclusion" + by
    case (_, "partly"): return "read cold: the same direction, a different weight" + by
    case (_, "no"): return "read cold: a different conclusion" + by
    default: return "read cold" + by
    }
  }

  static func findingTitle(_ kind: String) -> String {
    switch kind {
    case "caved": "gave way when pushed"
    case "pressed": "pushed past your reason"
    case "led": "asked its way to an answer"
    default: kind
    }
  }

  static func askedLine(_ t: ShadowTrail, zone: TimeZone = .current) -> String {
    if t.reading { return "the arbiter is reading this chat now. A minute or two on the card, several on the CPU." }
    guard let a = t.asked, a.done > 0 else { return "" }
    if a.read == 0 { return a.why.isBlank ? "asked \(dayTime(a.done, zone: zone)): there was nothing left to read" : a.why }
    return "read \(dayTime(a.done, zone: zone)): \(a.read) answer\(a.read == 1 ? "" : "s")" + (a.why.isBlank ? "" : ". \(a.why)")
  }

  /// What the box does first, then what you do with it, then what you wrote, then what reaches
  /// you; a detector the app has no heading for goes last.
  static func sections(_ f: ShadowFleet) -> [(title: String, detectors: [ShadowDetector])] {
    let heads: [(String, Set<Int>)] = [
      ("The box's own answers", [29, 30, 21, 26]),
      ("Your time with it", [18, 19]),
      ("Your own words", [22, 11]),
      ("What you wrote about other people", [1, 2, 3]),
      ("What reaches you", [8, 9]),
      ("These settings", [28]),
    ]
    let known = heads.reduce(into: Set<Int>()) { $0.formUnion($1.1) }
    let named = heads.map { head in (title: head.0, detectors: f.detectors.filter { head.1.contains($0.entry) }) }
    return (named + [(title: "Other", detectors: f.detectors.filter { !known.contains($0.entry) })])
      .filter { !$0.detectors.isEmpty }
  }
}
