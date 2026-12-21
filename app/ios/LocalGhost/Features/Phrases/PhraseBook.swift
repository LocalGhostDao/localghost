import Foundation

nonisolated enum PhraseSlot: String, CaseIterable, Sendable {
  case morning, midday, afternoon, evening, night

  var glyph: String {
    switch self {
    case .morning: "◐"
    case .midday: "●"
    case .afternoon: "◑"
    case .evening: "◒"
    case .night: "○"
    }
  }
}

/// Where a phrase belongs in the phrasebook, in the order the book lists them.
nonisolated enum PhraseSituation: String, CaseIterable, Sendable {
  case greetings, polite, numbers, cafe, restaurant, shop, transport, hotel, out, smalltalk, opinion, local, help, emergency

  var label: String {
    switch self {
    case .greetings: "greetings"
    case .polite: "being polite"
    case .numbers: "numbers & time"
    case .cafe: "café"
    case .restaurant: "restaurant"
    case .shop: "shops"
    case .transport: "getting around"
    case .hotel: "hotel"
    case .out: "out and about"
    case .smalltalk: "small talk"
    case .opinion: "what you think"
    case .local: "sounding local"
    case .help: "when stuck"
    case .emergency: "emergency"
    }
  }
}

/// For the languages where a phrase changes with who says it.
nonisolated enum SpeakerForm: String, CaseIterable, Sendable {
  case neutral, masculine, feminine
  var label: String { self == .neutral ? "default" : rawValue }
}

nonisolated struct Phrase: Decodable, Sendable, Equatable, Identifiable {
  let id: String
  let en: String
  let local: String
  /// How an English reader would sound it out, the stressed syllable in capitals.
  let sayIt: String
  let roman: String
  /// Empty: any time of day.
  let slots: Set<PhraseSlot>
  let weight: Int
  let situation: PhraseSituation
  let note: String
  let forms: [String: String]
  /// 1 survival, 2 getting by, 3 conversation, 4 sounding local.
  let level: Int

  private enum CodingKeys: String, CodingKey { case id, en, local, say, roman, slots, weight, situation, note, forms, level }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    id = try v.decode(String.self, forKey: .id)
    en = v.text(.en)
    local = v.text(.local)
    sayIt = v.text(.say)
    roman = v.text(.roman)
    slots = Set(v.many(.slots, of: String.self).compactMap { PhraseSlot(rawValue: $0.lowercased()) })
    weight = min(max(v.count(.weight, or: 5), 1), 10)
    situation = PhraseSituation(rawValue: v.text(.situation).lowercased()) ?? .polite
    note = v.text(.note)
    forms = v.maybe(.forms) ?? [:]
    level = min(max(v.count(.level, or: 1), 1), 4)
  }

  func local(_ form: SpeakerForm) -> String { forms[form.rawValue] ?? local }
  func sayIt(_ form: SpeakerForm) -> String { forms[form.rawValue + "Say"] ?? sayIt }
  func fits(_ slot: PhraseSlot) -> Bool { slots.isEmpty || slots.contains(slot) }
  var learnable: Bool { situation != .emergency }
}

nonisolated struct EmergencyNumber: Decodable, Sendable, Equatable, Hashable {
  let label: String
  let number: String
}

/// One language: the same files the Android app carries (assets/phrases), one a language, so a
/// native speaker corrects both apps in one place.
nonisolated struct PhrasePack: Decodable, Sendable, Equatable, Identifiable {
  let lang: String
  let name: String
  let nativeName: String
  let countries: [String]
  let voice: String
  let lateHours: Bool
  let lateCountries: [String]
  let scriptNote: String
  let genderedSpeech: Bool
  let phrases: [Phrase]
  let emergency: [EmergencyNumber]
  var id: String { lang }

  private enum CodingKeys: String, CodingKey {
    case lang, name, nativeName, countries, tts, lateHours, lateCountries, scriptNote, genderedSpeech, phrases, emergency
  }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    lang = try v.decode(String.self, forKey: .lang)
    name = v.text(.name)
    nativeName = v.text(.nativeName)
    countries = v.many(.countries, of: String.self).map { $0.uppercased() }
    let tag = v.text(.tts)
    voice = tag.isEmpty ? lang : tag
    lateHours = v.flag(.lateHours)
    lateCountries = v.many(.lateCountries, of: String.self).map { $0.uppercased() }
    scriptNote = v.text(.scriptNote)
    genderedSpeech = v.flag(.genderedSpeech)
    phrases = v.many(.phrases)
    emergency = v.many(.emergency)
  }

  /// Dinner is at ten there, not seven.
  func late(in country: String) -> Bool { lateHours || lateCountries.contains(country) }
  var learnable: [Phrase] { phrases.filter(\.learnable) }

  static func load(from folder: URL?) -> [PhrasePack] {
    guard let folder, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
    // one broken file must not take the others with it
    return files.filter { $0.pathExtension == "json" && $0.lastPathComponent != "index.json" }
      .compactMap { try? JSONDecoder().decode(PhrasePack.self, from: Data(contentsOf: $0)) }.sorted { $0.name < $1.name }
  }

  static func bundled() -> [PhrasePack] { load(from: Bundle.main.url(forResource: "phrases", withExtension: nil)) }
}

/// The hour and the language to the phrase you are likely to need, and the order of the ones behind
/// it. A part of the day opens with its greeting; then the heaviest first. Android's PhraseEngine,
/// rule for rule.
nonisolated enum PhraseEngine {
  static let rotateMinutes = 25
  static let levels = ["", "survival", "getting by", "conversation", "sounding local"]

  static func slot(minutes t: Int, late: Bool) -> PhraseSlot {
    if late {
      return t < 60 ? .evening : t < 360 ? .night : t < 720 ? .morning : t < 900 ? .midday : t < 1200 ? .afternoon : .evening
    }
    return t < 300 ? .night : t < 660 ? .morning : t < 840 ? .midday : t < 1080 ? .afternoon : t < 1380 ? .evening : .night
  }

  static func minutesInto(minutes t: Int, late: Bool) -> Int {
    let now = slot(minutes: t, late: late)
    return (0..<1440).first { slot(minutes: (t - $0 - 1 + 2880) % 1440, late: late) != now } ?? 0
  }

  /// The person's level: one up each time six in ten of the level below are known.
  static func band(_ pack: PhrasePack, known: Set<String>) -> Int {
    for level in 1..<4 {
      let all = pack.learnable.filter { $0.level == level }
      if !all.isEmpty, Double(all.count { known.contains($0.id) }) < Double(all.count) * 0.6 { return level }
    }
    return 4
  }

  /// The slot's walk: its greeting, then what is still to learn within the level, with a known one
  /// after every four as a review. Emergency lines are never in it.
  static func order(_ pack: PhrasePack, _ slot: PhraseSlot, known: Set<String> = [], day: Int = 0) -> [Phrase] {
    let fitting = pack.learnable.filter { $0.fits(slot) }
    let greetings = fitting.filter { $0.situation == .greetings && $0.slots.contains(slot) }
    let heaviest = greetings.map(\.weight).max()
    let greeting = greetings.first { $0.weight == heaviest }
    let rest = fitting.enumerated().filter { $0.element.id != greeting?.id }.sorted { a, b in
      let x = a.element, y = b.element
      if x.weight != y.weight { return x.weight > y.weight }
      let here = (x.slots.contains(slot), y.slots.contains(slot))
      if here.0 != here.1 { return here.0 }
      return x.level != y.level ? x.level < y.level : a.offset < b.offset
    }.map(\.element)
    var level = band(pack, known: known)
    var due = rest.filter { !known.contains($0.id) && $0.level <= level }
    while due.count < 5, level < 4 { // a thin slot borrows from the next level
      level += 1
      due = rest.filter { !known.contains($0.id) && $0.level <= level }
    }
    let review = rest.filter { known.contains($0.id) }
    let head = greeting.map { [$0] } ?? []
    if due.isEmpty || review.isEmpty { return head + due + review }
    var out = head
    for (i, phrase) in due.enumerated() {
      out.append(phrase)
      let turn = (i + 1) / 4
      if (i + 1) % 4 == 0, turn <= review.count { out.append(review[(day + turn - 1) % review.count]) }
    }
    return out
  }

  static func languages(_ country: String, _ packs: [PhrasePack]) -> [PhrasePack] {
    packs.filter { $0.countries.contains(country) }.sorted {
      ($0.countries.firstIndex(of: country) ?? 0, $0.name) < ($1.countries.firstIndex(of: country) ?? 0, $1.name)
    }
  }
}
