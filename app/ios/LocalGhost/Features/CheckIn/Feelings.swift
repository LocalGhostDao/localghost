import Foundation

/// The daily check-in's vocabulary and small rules, Android's Feelings: four quadrants of the
/// mood meter and a row for where your head is.
nonisolated enum Feelings {
  struct Group: Sendable, Identifiable {
    let label: String
    let hint: String
    let feelings: [String]
    var id: String { label }
  }

  static let groups: [Group] = [
    Group(label: "bright", hint: "pleasant, lots of energy",
      feelings: ["happy", "excited", "energised", "proud", "inspired", "playful", "confident", "hopeful"]),
    Group(label: "easy", hint: "pleasant, not much energy",
      feelings: ["calm", "content", "grateful", "relaxed", "rested", "loved", "connected", "peaceful"]),
    Group(label: "tense", hint: "unpleasant, lots of energy",
      feelings: ["stressed", "anxious", "frustrated", "irritable", "restless", "overwhelmed", "angry", "worried"]),
    Group(label: "heavy", hint: "unpleasant, not much energy",
      feelings: ["tired", "low", "sad", "lonely", "bored", "drained", "disappointed", "unwell"]),
    Group(label: "mind", hint: "where your head is",
      feelings: ["focused", "curious", "reflective", "nostalgic", "distracted", "unsure"]),
  ]

  static var all: [String] { groups.flatMap(\.feelings) }
  static let maxPicks = 4
  static let preselectCount = 2
  /// Before this hour the page opens on yesterday when yesterday is still empty.
  static let smallHours = 5

  /// The feelings of a check-in line ("calm, tired") in the order picked; "(unspecified)" is none.
  static func picks(_ line: String) -> [String] {
    line.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
      .filter { !$0.isEmpty && !$0.hasPrefix("(") }
  }

  /// Words and how often, most first, ties in the order first seen.
  private static func counted(_ lines: [String]) -> [(word: String, count: Int)] {
    var order: [String] = []
    var counts: [String: Int] = [:]
    for word in lines.flatMap(picks) {
      if counts[word] == nil { order.append(word) }
      counts[word, default: 0] += 1
    }
    return order.enumerated()
      .sorted { a, b in
        let (x, y) = (counts[a.element] ?? 0, counts[b.element] ?? 0)
        return x == y ? a.offset < b.offset : x > y
      }
      .map { (word: $0.element, count: counts[$0.element] ?? 0) }
  }

  /// The person's own usual feelings, most picked first.
  static func usual(_ history: [String]) -> [String] { counted(history).map(\.word) }

  /// What is ticked before the person looks: the box's first guesses.
  static func preselect(_ suggested: [String]) -> [String] {
    var out: [String] = []
    for word in suggested where !out.contains(word) && out.count < preselectCount { out.append(word) }
    return out
  }

  static func toggle(_ picked: [String], _ feeling: String) -> [String] {
    if picked.contains(feeling) { return picked.filter { $0 != feeling } }
    return picked.count >= maxPicks ? picked : picked + [feeling]
  }

  static func group(of feeling: String) -> String {
    let word = feeling.trimmingCharacters(in: .whitespaces).lowercased()
    return groups.first { $0.feelings.contains(word) }?.label ?? ""
  }

  static func mark(_ group: String) -> String {
    switch group {
    case "bright": "▲"
    case "easy": "●"
    case "tense": "◆"
    case "heavy": "▼"
    case "mind": "◇"
    default: "·"
    }
  }

  /// The group a day is told by: the first feeling the person picked themselves, the box's guesses
  /// left standing after those.
  static func tone(_ feelings: String, preselected: String = "") -> String {
    let picked = picks(feelings)
    let guessed = Set(picks(preselected))
    guard let own = picked.first(where: { !guessed.contains($0) }) ?? picked.first else { return "" }
    return group(of: own)
  }

  struct Cell: Sendable, Equatable, Identifiable {
    let day: String
    let tone: String
    let checked: Bool
    var id: String { day }
  }

  /// The last n days ending today, oldest first. A day with no check-in is a dot: no streaks.
  static func strip(today: String, tones: [String: String], count: Int = 14) -> [Cell] {
    (0..<count).reversed().map { back in
      let day = DayWords.shift(today, -back)
      return Cell(day: day, tone: tones[day] ?? "", checked: tones[day] != nil)
    }
  }

  static func dayNumber(_ day: String) -> String { String(Int(day.suffix(2)) ?? 0) }

  static func weekdayInitial(_ day: String) -> String {
    guard let index = DayWords.weekday(day) else { return "" }
    return ["M", "T", "W", "T", "F", "S", "S"][index]
  }

  /// "calm ×6 · tired ×4 · focused ×3"; "" when fewer than two check-ins have a feeling.
  static func recurring(_ history: [String], count: Int = 3) -> String {
    guard history.filter({ !picks($0).isEmpty }).count >= 2 else { return "" }
    return counted(history).prefix(count).map { "\($0.word) ×\($0.count)" }.joined(separator: " · ")
  }

  /// m:ss for a voice note's length.
  static func clock(_ ms: Int64) -> String {
    let seconds = (ms + 500) / 1000
    return String(format: "%d:%02d", Int(seconds / 60), Int(seconds % 60))
  }

  /// The check-in as the journal keeps it (POST /v1/notes). The box parses these lines back, so
  /// the line names stay.
  static func text(
    day: String, picked: [String], preselected: [String], why: String, voiceID: String? = nil, voiceMs: Int64 = 0
  ) -> String {
    var out = "Daily check-in \(day)\nFeeling: " + (picked.isEmpty ? "(unspecified)" : picked.joined(separator: ", "))
    if !preselected.isEmpty { out += "\nPreselected: " + preselected.joined(separator: ", ") }
    let reason = why.trimmingCharacters(in: .whitespacesAndNewlines)
    if !reason.isEmpty { out += "\nWhy: " + reason }
    if let voiceID, !voiceID.isEmpty { out += "\nVoice: \(voiceID) \(clock(voiceMs))" }
    return out
  }

  /// The day the page opens on.
  static func defaultDay(today: String, yesterday: String, hour: Int, checked: Set<String>) -> String {
    hour < smallHours && !checked.contains(yesterday) && !checked.contains(today) ? yesterday : today
  }

  static func dayWord(_ ago: String) -> String { ["today", "yesterday"].contains(ago) ? ago : "that day" }

  static func subtitle(_ ago: String) -> String {
    ago == "today"
      ? "how are you feeling today, and why · kept on your box"
      : "how were you feeling \(dayWord(ago)), and why · kept on your box"
  }
}
