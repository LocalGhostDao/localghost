import Foundation
import Observation

private nonisolated struct CountryAt: Decodable, Sendable { let country: String? }

extension BoxRequesting {
  /// The country of a position, by the box's own tables; nil when it cannot say.
  func countryAt(latitude: Double, longitude: Double) async -> String? {
    let answer: CountryAt? = try? await getJSON(
      BoxPath.make("/v1/geo/at", [("lat", String(format: "%.2f", latitude)), ("lon", String(format: "%.2f", longitude))])
    )
    guard let code = answer?.country?.uppercased(), (2...3).contains(code.count) else { return nil }
    return code
  }
}

/// PHRASES: the language around you, at this hour. Nothing here is fetched but the country, and
/// that from the person's own box, from the same coarse position the weather uses.
@MainActor
@Observable
final class PhrasesModel {
  let packs: [PhrasePack]
  private var place: PhrasePlace
  private(set) var known: Set<String> = []
  private(set) var form: SpeakerForm
  private(set) var preview = ""
  /// The part of the day looked at, nil for now.
  var viewing: PhraseSlot?
  private(set) var step: Int?

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let now: () -> Date
  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting
  @ObservationIgnored private let position: @MainActor () -> HomeLocation?
  /// The widget shows what is chosen and known here.
  @ObservationIgnored private let changed: @MainActor () -> Void

  init(
    packs: [PhrasePack] = PhrasePack.bundled(), defaults: UserDefaults = GlanceStore.defaults, now: @escaping () -> Date = { Date() },
    client: @escaping @MainActor () throws -> any BoxRequesting, position: @escaping @MainActor () -> HomeLocation?,
    changed: @escaping @MainActor () -> Void = {}
  ) {
    self.packs = packs
    self.defaults = defaults
    self.now = now
    self.client = client
    self.position = position
    form = SpeakerForm(rawValue: defaults.string(forKey: "phrases.form") ?? "") ?? .neutral
    self.changed = changed
    place = PhrasePlace(packs, defaults)
    settle()
  }

  var country: String { place.country }
  var source: PhraseSource { place.source }
  var languages: [PhrasePack] { place.languages }
  var pack: PhrasePack? { place.pack }
  var late: Bool { place.late }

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
    // the same card as the widget's, which NEXT there may have moved
    return slot == currentSlot ? PhraseMoment(place, at: now(), defaults).index : 0
  }

  var current: Phrase? { walk.indices.contains(index) ? walk[index] : nil }

  /// The box is being forgotten: the country it named goes with it. What was learned is the
  /// person's own and stays.
  static func forgetPlace(in defaults: UserDefaults) { defaults.removeObject(forKey: "phrases.last-country") }

  /// Reads the choices again: at the start, after a choice, and when the screen comes back, since
  /// the widget's buttons write from a process of their own.
  func settle() {
    place = PhrasePlace(packs, defaults, preview: preview)
    step = nil
    if let pack {
      known = PhraseMemory.known(pack.lang, defaults)
      if source == .chosen || source == .box, defaults.string(forKey: "phrases.last-language") != pack.lang {
        defaults.set(pack.lang, forKey: "phrases.last-language")
      }
    }
  }

  /// Asks the box which country the position is in; without either, the last one known stands.
  func locate() async {
    guard let here = position(), let box = try? client(),
          let code = await box.countryAt(latitude: here.latitude, longitude: here.longitude) else { return }
    if code != defaults.string(forKey: "phrases.last-country") { keep(code, "last-country") }
  }

  private func keep(_ value: String, _ key: String) {
    defaults.set(value, forKey: "phrases.\(key)")
    settle()
    changed()
  }

  func choose(country code: String) {
    preview = ""
    viewing = nil
    defaults.set("", forKey: "phrases.language")
    keep(code, "country")
  }

  func look(at code: String) {
    preview = code
    viewing = nil
    settle()
  }

  func choose(language: PhrasePack) { keep(language.lang, "language") }

  func choose(form: SpeakerForm) {
    self.form = form
    keep(form.rawValue, "form")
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
    PhraseMemory.keep(known, pack.lang, defaults)
    if !on { for id in ids { setScore(id, 0) } }
    step = at
    changed()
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
