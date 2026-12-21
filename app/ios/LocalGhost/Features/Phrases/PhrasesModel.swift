import Foundation
import Observation

private nonisolated struct CountryAt: Decodable, Sendable { let country: String? }

/// PHRASES: the language around you, at this hour. Nothing here is fetched but the country, and
/// that from the person's own box, from the same coarse position the weather uses.
@MainActor
@Observable
final class PhrasesModel {
  enum Source: Sendable { case chosen, box, preview, practice }

  let packs: [PhrasePack]
  private(set) var country = ""
  private(set) var source = Source.practice
  private(set) var known: Set<String> = []
  private(set) var form: SpeakerForm
  private(set) var preview = ""
  private(set) var chosenCountry: String
  private var chosenLanguage: String
  private var fromBox: String
  /// The part of the day looked at, nil for now.
  var viewing: PhraseSlot?
  private(set) var step: Int?

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let now: () -> Date
  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting
  @ObservationIgnored private let position: @MainActor () -> HomeLocation?

  init(
    packs: [PhrasePack] = PhrasePack.bundled(), defaults: UserDefaults = .standard, now: @escaping () -> Date = { Date() },
    client: @escaping @MainActor () throws -> any BoxRequesting, position: @escaping @MainActor () -> HomeLocation?
  ) {
    self.packs = packs
    self.defaults = defaults
    self.now = now
    self.client = client
    self.position = position
    form = SpeakerForm(rawValue: defaults.string(forKey: "phrases.form") ?? "") ?? .neutral
    chosenCountry = defaults.string(forKey: "phrases.country") ?? ""
    chosenLanguage = defaults.string(forKey: "phrases.language") ?? ""
    fromBox = defaults.string(forKey: "phrases.last-country") ?? ""
    settle()
  }

  /// The languages of the place; with none for it, one to practise: the one chosen, else the last
  /// one spoken, so a trip's language follows the person home.
  var languages: [PhrasePack] {
    let here = PhraseEngine.languages(country, packs)
    if source != .practice { return here }
    let last = defaults.string(forKey: "phrases.last-language") ?? ""
    let first = packs.first { $0.lang == chosenLanguage } ?? packs.first { $0.lang == last } ?? packs.first
    return (first.map { [$0] } ?? []) + packs.filter { $0.lang != first?.lang }
  }

  var pack: PhrasePack? { languages.first { $0.lang == chosenLanguage } ?? languages.first }
  var late: Bool { pack?.late(in: country) ?? false }

  private var minutes: Int {
    let parts = Calendar.current.dateComponents([.hour, .minute], from: now())
    return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
  }

  var currentSlot: PhraseSlot { PhraseEngine.slot(minutes: minutes, late: late) }
  var slot: PhraseSlot { viewing ?? currentSlot }

  var walk: [Phrase] {
    guard let pack else { return [] }
    return PhraseEngine.order(pack, slot, known: known, day: Calendar.current.ordinality(of: .day, in: .era, for: now()) ?? 0)
  }

  /// Where the walk stands: it moves by itself every twenty-five minutes, or by hand.
  var index: Int {
    let count = walk.count
    guard count > 0 else { return 0 }
    if let step { return ((step % count) + count) % count }
    return slot == currentSlot ? PhraseEngine.minutesInto(minutes: minutes, late: late) / PhraseEngine.rotateMinutes % count : 0
  }

  var current: Phrase? { walk.indices.contains(index) ? walk[index] : nil }

  /// The box is being forgotten: the country it named goes with it. What was learned is the
  /// person's own and stays.
  static func forgetPlace(in defaults: UserDefaults) { defaults.removeObject(forKey: "phrases.last-country") }

  private func settle() {
    let place = !preview.isEmpty ? preview : !chosenCountry.isEmpty ? chosenCountry : fromBox
    let spoken = !PhraseEngine.languages(place, packs).isEmpty
    country = place
    source = !preview.isEmpty ? .preview : !spoken ? .practice : !chosenCountry.isEmpty ? .chosen : .box
    step = nil
    if let pack {
      known = Set(defaults.stringArray(forKey: "phrases.known.\(pack.lang)") ?? [])
      if source == .chosen || source == .box { defaults.set(pack.lang, forKey: "phrases.last-language") }
    }
  }

  /// Asks the box which country the position is in; without either, the last one known stands.
  func locate() async {
    guard let here = position(),
          let answer: CountryAt = try? await client().getJSON(
            BoxPath.make("/v1/geo/at", [("lat", String(format: "%.2f", here.latitude)), ("lon", String(format: "%.2f", here.longitude))])
          ),
          let code = answer.country?.uppercased(), (2...3).contains(code.count) else { return }
    guard code != fromBox else { return }
    fromBox = code
    defaults.set(code, forKey: "phrases.last-country")
    settle()
  }

  func choose(country code: String) {
    preview = ""
    chosenCountry = code
    chosenLanguage = ""
    defaults.set(code, forKey: "phrases.country")
    defaults.set("", forKey: "phrases.language")
    viewing = nil
    settle()
  }

  func look(at code: String) {
    preview = code
    viewing = nil
    settle()
  }

  func choose(language: PhrasePack) {
    chosenLanguage = language.lang
    defaults.set(language.lang, forKey: "phrases.language")
    settle()
  }

  func choose(form: SpeakerForm) {
    self.form = form
    defaults.set(form.rawValue, forKey: "phrases.form")
  }

  func show(_ slot: PhraseSlot) {
    viewing = slot == currentSlot ? nil : slot
    step = nil
  }

  func next() { step = index + 1 }
  func go(to phrase: Phrase) { step = walk.firstIndex { $0.id == phrase.id } ?? step }

  // MARK: Learning

  var band: Int { pack.map { PhraseEngine.band($0, known: known) } ?? 1 }

  func mark(_ ids: [String], known on: Bool) {
    guard let pack else { return }
    let at = index
    if on { known.formUnion(ids) } else { known.subtract(ids) }
    defaults.set(known.sorted(), forKey: "phrases.known.\(pack.lang)")
    if !on { for id in ids { setScore(id, 0) } }
    step = at
  }

  func score(_ id: String) -> Int { defaults.integer(forKey: "phrases.score.\(pack?.lang ?? "").\(id)") }
  private func setScore(_ id: String, _ value: Int) { defaults.set(value, forKey: "phrases.score.\(pack?.lang ?? "").\(id)") }

  /// The card the drill asks next: the one got the fewest times running, in the pack's order.
  func drillCard() -> Phrase? {
    pack?.learnable.filter { !known.contains($0.id) }.enumerated()
      .min { (score($0.element.id), $0.offset) < (score($1.element.id), $1.offset) }?.element
  }

  /// Three in a row makes a phrase known.
  func drilled(_ phrase: Phrase, got: Bool) {
    let score = got ? score(phrase.id) + 1 : 0
    setScore(phrase.id, score)
    if score >= 3 { mark([phrase.id], known: true) }
  }
}
