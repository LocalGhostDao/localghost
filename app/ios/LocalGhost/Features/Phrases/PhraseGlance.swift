import Foundation

// WHAT THE WIDGET AND THE LOCK SCREEN SHOW, worked out in one place for the app and the widget
// extension (this file is in both). Away from home, the phrase of the hour in the language around
// you; at home, the news the box picked with the prices of BTC and ETH, as on Android. The
// extension is a process of its own: it reads what the app left in the App Group and asks nobody
// for anything.

nonisolated enum GlanceStore {
  static let group = "group.ai.localghost.app"

  /// The phrases' choices and what is known, shared with the widget and its buttons.
  static var defaults: UserDefaults { UserDefaults(suiteName: group) ?? .standard }

  /// Caches: never in a backup. Nil in a build signed without the App Group.
  static var file: URL? {
    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
      .appendingPathComponent("Library/Caches/glance.json")
  }

  static func brief(at file: URL? = file) -> GlanceBrief? {
    guard let file, let data = try? Data(contentsOf: file) else { return nil }
    return try? JSONDecoder().decode(GlanceBrief.self, from: data)
  }

  static func keep(_ brief: GlanceBrief, at file: URL? = file) {
    guard let file, let data = try? JSONEncoder().encode(brief) else { return }
    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    // the lock screen reads it while the iPhone is locked
    try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }

  static func forget(at file: URL? = file) {
    if let file { try? FileManager.default.removeItem(at: file) }
  }
}

/// What the box last said, kept for the widget: public news and prices, and a line of weather.
nonisolated struct GlanceBrief: Codable, Sendable, Equatable {
  nonisolated struct Story: Codable, Sendable, Equatable {
    let id: Int64
    let title: String
    let lead: String
    let outlets: [String]
    let sources: Int
    let lastSeen: Int64
  }

  nonisolated struct Price: Codable, Sendable, Equatable {
    let symbol: String
    let usd: Double
    let change: Double?

    var money: String {
      let places = usd >= 1000 ? 0 : usd >= 1 ? 2 : 4
      return usd.formatted(.number.precision(.fractionLength(places)).locale(Locale(identifier: "en_GB")))
    }

    /// "BTC 65.0k": for a line with little room.
    var short: String { "\(symbol) " + (usd >= 10_000 ? String(format: "%.1fk", usd / 1000) : money) }
    var line: String { "\(symbol) \(money)" + (change.map { String(format: " %+.1f%%", $0) } ?? "") }
  }

  /// When the box was asked, in seconds.
  var at: Int64
  var stories: [Story]
  var prices: [Price]
  var weather: String
  var weatherAt: Int64

  /// The last day's stories, the most told first.
  func stories(at now: Int64, most: Int = 6) -> [Story] {
    Array(stories.filter { !$0.title.isEmpty && now - $0.lastSeen <= 86_400 }
      .sorted { ($0.sources, $0.lastSeen) > ($1.sources, $1.lastSeen) }.prefix(most))
  }

  /// Three hours on, a temperature is somebody else's.
  func weather(at now: Int64) -> String { now - weatherAt <= 3 * 3600 ? weather : "" }
}

nonisolated enum PhraseSource: Sendable { case chosen, box, preview, practice }

/// The country, how it is known, and the languages of it.
nonisolated struct PhrasePlace: Sendable {
  let country: String
  let source: PhraseSource
  let languages: [PhrasePack]
  let pack: PhrasePack?

  init(_ packs: [PhrasePack], _ defaults: UserDefaults, preview: String = "") {
    func kept(_ key: String) -> String { defaults.string(forKey: "phrases.\(key)") ?? "" }
    let chosen = kept("country"), language = kept("language")
    country = !preview.isEmpty ? preview : !chosen.isEmpty ? chosen : kept("last-country")
    let here = PhraseEngine.languages(country, packs)
    source = !preview.isEmpty ? .preview : here.isEmpty ? .practice : !chosen.isEmpty ? .chosen : .box
    if source == .practice {
      // no language for the place: the one chosen, else the last one spoken, so a trip's follows home
      let last = kept("last-language")
      let first = packs.first { $0.lang == language } ?? packs.first { $0.lang == last } ?? packs.first
      languages = (first.map { [$0] } ?? []) + packs.filter { $0.lang != first?.lang }
    } else {
      languages = here
    }
    pack = languages.first { $0.lang == language } ?? languages.first
  }

  var late: Bool { pack?.late(in: country) ?? false }
}

nonisolated enum PhraseMemory {
  static func known(_ lang: String, _ defaults: UserDefaults) -> Set<String> {
    Set(defaults.stringArray(forKey: "phrases.known.\(lang)") ?? [])
  }

  static func keep(_ known: Set<String>, _ lang: String, _ defaults: UserDefaults) {
    defaults.set(known.sorted(), forKey: "phrases.known.\(lang)")
  }

  /// How far NEXT has moved the walk by hand. It belongs to one part of one day: the next one
  /// starts from its greeting again.
  static func nudge(_ walk: String, _ defaults: UserDefaults) -> Int {
    defaults.string(forKey: "phrases.nudge-of") == walk ? defaults.integer(forKey: "phrases.nudge") : 0
  }

  static func setNudge(_ n: Int, _ walk: String, _ defaults: UserDefaults) {
    defaults.set(walk, forKey: "phrases.nudge-of")
    defaults.set(n, forKey: "phrases.nudge")
  }
}

/// The phrases at one moment: the walk of the hour and where it stands.
nonisolated struct PhraseMoment: Sendable {
  let place: PhrasePlace
  let slot: PhraseSlot
  let known: Set<String>
  let walk: [Phrase]
  let index: Int
  /// Which walk this is, for the hand's NEXT.
  let key: String
  private let turned: Int

  init(_ place: PhrasePlace, at date: Date, _ defaults: UserDefaults, calendar: Calendar = .current) {
    self.place = place
    let clock = GlanceClock(date, late: place.late, calendar: calendar)
    slot = clock.slot
    known = place.pack.map { PhraseMemory.known($0.lang, defaults) } ?? []
    walk = place.pack.map { PhraseEngine.order($0, clock.slot, known: PhraseMemory.known($0.lang, defaults), day: clock.day) } ?? []
    key = "\(clock.day) \(clock.slot.rawValue) \(place.pack?.lang ?? "")"
    turned = clock.turned
    index = walk.isEmpty ? 0 : (clock.turned + PhraseMemory.nudge(key, defaults)) % walk.count
  }

  var phrase: Phrase? { walk.indices.contains(index) ? walk[index] : nil }

  func move(to index: Int, _ defaults: UserDefaults) {
    guard !walk.isEmpty else { return }
    PhraseMemory.setNudge(((index - turned) % walk.count + walk.count) % walk.count, key, defaults)
  }
}

nonisolated struct GlanceClock: Sendable {
  let slot: PhraseSlot
  let day: Int
  /// Times the walk has moved by itself in this part of the day.
  let turned: Int
  /// When the next card is due.
  let next: Date

  init(_ date: Date, late: Bool, calendar: Calendar) {
    let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
    let minutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    let now = PhraseEngine.slot(minutes: minutes, late: late)
    slot = now
    day = calendar.ordinality(of: .day, in: .era, for: date) ?? 0
    let into = PhraseEngine.minutesInto(minutes: minutes, late: late)
    turned = into / PhraseEngine.rotateMinutes
    var wait = PhraseEngine.rotateMinutes - into % PhraseEngine.rotateMinutes
    wait = (1...wait).first { PhraseEngine.slot(minutes: (minutes + $0) % 1440, late: late) != now } ?? wait
    next = date.addingTimeInterval(TimeInterval(wait * 60 - (parts.second ?? 0)))
  }
}

nonisolated enum GlanceShows: String, Sendable { case automatic, phrases, news }

/// One card, ready to draw.
nonisolated struct Glance: Sendable, Equatable {
  nonisolated struct Words: Sendable, Equatable {
    let id: String
    let lang: String
    let voice: String
    let local: String
    let sayIt: String
    let en: String
    let head: String
  }

  nonisolated enum Card: Sendable, Equatable {
    case phrase(Words)
    /// A story, or the prices alone when there is none.
    case news(GlanceBrief.Story?)
    case nothing(String)
  }

  let card: Card
  let prices: [GlanceBrief.Price]
  let weather: String
  /// "14:05", when the box was asked.
  let asOf: String

  /// Where a tap goes in the app.
  var link: URL? {
    switch card {
    case .news(let story?): URL(string: "localghost://news/\(story.id)")
    case .news(nil): URL(string: "localghost://news")
    case .phrase, .nothing: URL(string: "localghost://phrases")
    }
  }

  init(
    at date: Date, _ shows: GlanceShows, packs: [PhrasePack], brief: GlanceBrief?, _ defaults: UserDefaults,
    home: String? = Locale.current.region?.identifier, calendar: Calendar = .current
  ) {
    let now = Int64(date.timeIntervalSince1970)
    let place = PhrasePlace(packs, defaults)
    let stories = brief?.stories(at: now) ?? []
    let fresh = brief.map { now - $0.at <= 86_400 } ?? false
    prices = fresh ? brief?.prices ?? [] : []
    weather = brief?.weather(at: now) ?? ""
    asOf = brief.map { Date(timeIntervalSince1970: TimeInterval($0.at)).formatted(
      Date.FormatStyle(locale: Locale(identifier: "en_GB"), calendar: calendar, timeZone: calendar.timeZone)
        .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
    ) } ?? ""

    let away = place.source == .chosen || (place.source == .box && place.country != home)
    let hasNews = !stories.isEmpty || !prices.isEmpty
    if shows == .news || (shows == .automatic && !away && hasNews) {
      let clock = GlanceClock(date, late: false, calendar: calendar)
      let minutes = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
      let turn = minutes / PhraseEngine.rotateMinutes + PhraseMemory.nudge("\(clock.day) news", defaults)
      card = !hasNews ? .nothing("Open LocalGhost once: the news and the prices come from your box.")
        : .news(stories.isEmpty ? nil : stories[turn % stories.count])
    } else {
      let moment = PhraseMoment(place, at: date, defaults, calendar: calendar)
      let form = SpeakerForm(rawValue: defaults.string(forKey: "phrases.form") ?? "") ?? .neutral
      if let pack = place.pack, let phrase = moment.phrase {
        let name = Locale(identifier: "en_GB").localizedString(forRegionCode: place.country) ?? ""
        card = .phrase(Words(
          id: phrase.id, lang: pack.lang, voice: pack.voice, local: phrase.local(form), sayIt: phrase.sayIt(form), en: phrase.en,
          head: "\(moment.slot.glyph) \(moment.slot.rawValue) · " + (place.source == .practice || name.isEmpty ? pack.nativeName : name)
        ))
      } else {
        card = .nothing("The phrases did not load.")
      }
    }
  }

  /// The next cards with their times: one now, then one each time the walk moves.
  static func timeline(
    from start: Date, _ shows: GlanceShows, packs: [PhrasePack], brief: GlanceBrief?, _ defaults: UserDefaults,
    home: String? = Locale.current.region?.identifier, calendar: Calendar = .current, cards: Int = 30
  ) -> [(date: Date, glance: Glance)] {
    let late = PhrasePlace(packs, defaults).late
    var date = start
    return (0..<cards).map { _ in
      defer { date = GlanceClock(date, late: late, calendar: calendar).next }
      return (date, Glance(at: date, shows, packs: packs, brief: brief, defaults, home: home, calendar: calendar))
    }
  }
}

/// What the widget's buttons do to the walk.
nonisolated enum GlanceTaps {
  static func next(news: Bool, packs: [PhrasePack], _ defaults: UserDefaults, at date: Date = Date(), calendar: Calendar = .current) {
    if news {
      let key = "\(GlanceClock(date, late: false, calendar: calendar).day) news"
      return PhraseMemory.setNudge(PhraseMemory.nudge(key, defaults) + 1, key, defaults)
    }
    let moment = PhraseMoment(PhrasePlace(packs, defaults), at: date, defaults, calendar: calendar)
    moment.move(to: moment.index + 1, defaults)
  }

  /// Known, and on to the phrase that would have come next.
  static func gotIt(_ id: String, lang: String, packs: [PhrasePack], _ defaults: UserDefaults, at date: Date = Date(), calendar: Calendar = .current) {
    let place = PhrasePlace(packs, defaults)
    let before = PhraseMoment(place, at: date, defaults, calendar: calendar)
    PhraseMemory.keep(PhraseMemory.known(lang, defaults).union([id]), lang, defaults)
    guard place.pack?.lang == lang, let at = before.walk.firstIndex(where: { $0.id == id }) else { return }
    let following = before.walk[(at + 1) % before.walk.count].id
    let after = PhraseMoment(place, at: date, defaults, calendar: calendar)
    if let index = after.walk.firstIndex(where: { $0.id == following }) { after.move(to: index, defaults) }
  }
}
