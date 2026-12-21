import Foundation
import Observation

// THE TOP OF MEMORIES, as on Android: a jot for the journal, the note about me and my people
// (`/v1/about`), what the photos say I like (`/v1/taste`), what is around me that fits it
// (`/v1/nearby`), and this day in other years (`/v1/onthisday`). Each loads on a tap, from the box.

nonisolated struct AboutMe: Decodable, Sendable, Equatable {
  let text: String
  let name: String
  let me: Int
  let people: Int
  let pending: Bool

  private enum CodingKeys: String, CodingKey { case text, name, me, people, pending }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    text = try v.decodeIfPresent(String.self, forKey: .text) ?? "" // a note that will not read is not an empty note
    name = v.text(.name)
    me = v.count(.me)
    people = v.count(.people)
    pending = v.flag(.pending)
  }

  var status: String {
    if text.isBlank { return "nothing written yet" }
    if pending { return "the box reads it within ten minutes" }
    let parts = [
      name.isBlank ? "" : "you are \(name)", me > 0 ? "\(me) about you" : "",
      people > 0 ? (people == 1 ? "1 person" : "\(people) people") : "",
    ].filter { !$0.isEmpty }
    return parts.isEmpty ? "read by the box" : parts.joined(separator: " · ")
  }
}

nonisolated struct PhotoTaste: Decodable, Sendable, Equatable {
  nonisolated struct Like: Decodable, Sendable, Equatable {
    let tag: String
    let category: String
    let share: Double
    private enum CodingKeys: String, CodingKey { case tag, category, share }
    init(from decoder: Decoder) throws {
      let v = try decoder.container(keyedBy: CodingKeys.self)
      tag = v.text(.tag)
      category = v.text(.category)
      share = v.number(.share)
    }
  }

  nonisolated struct Interest: Decodable, Sendable, Equatable { let name: String }

  let summary: String
  let days: Int
  let photos: Int
  let likes: [Like]
  let interests: [Interest]
  let note: String

  private enum CodingKeys: String, CodingKey { case summary, days, photos, likes, interests, note }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    summary = v.text(.summary)
    days = v.count(.days)
    photos = v.count(.photos)
    likes = v.many(.likes)
    interests = v.many(.interests)
    note = v.text(.note)
  }

  /// "nature: beach 40% · peak 12%", a line a category, the ones that say most first.
  var lines: [String] {
    let order = ["place", "nature", "activity", "food", "animal", "vehicle", "object", "people", "event", ""]
    var categories = order.filter { c in likes.contains { $0.category == c } }
    for like in likes where !categories.contains(like.category) { categories.append(like.category) }
    return categories.map { c in
      (c.isEmpty ? "other" : c) + ": "
        + likes.filter { $0.category == c }.map { "\($0.tag) \(Int($0.share * 100))%" }.joined(separator: " · ")
    }
  }
}

nonisolated struct NearbyPlaces: Decodable, Sendable, Equatable {
  nonisolated struct Spot: Decodable, Sendable, Equatable {
    let name: String
    let kind: String
    let distanceKm: Double
    let bearing: String
    let why: String
    /// How many of the person's photos lie within a kilometre of it.
    let beenThere: Int

    private enum CodingKeys: String, CodingKey { case name, kind, distanceKm, bearing, why, beenThere }

    init(from decoder: Decoder) throws {
      let v = try decoder.container(keyedBy: CodingKeys.self)
      name = v.text(.name)
      kind = v.text(.kind)
      distanceKm = v.number(.distanceKm)
      bearing = v.text(.bearing)
      why = v.text(.why)
      beenThere = v.count(.beenThere)
    }

    var line: String {
      let far = distanceKm < 1 ? "\(Int(distanceKm * 1000)) m" : String(format: "%.1f km", distanceKm)
      return "\(name) · \(kind) · \(far) \(bearing)" + (beenThere == 0 ? " · new" : "")
    }
  }

  let suggestions: [Spot]
  let note: String

  private enum CodingKeys: String, CodingKey { case suggestions, note }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    suggestions = v.many(.suggestions)
    note = v.text(.note)
  }
}

nonisolated struct YearAgo: Decodable, Sendable, Equatable, Identifiable {
  let year: Int
  let yearsAgo: Int
  let title: String
  let line: String
  let narrative: String
  let places: [String]
  let photos: [String]
  let notes: [String]
  var id: Int { year }

  private enum CodingKeys: String, CodingKey { case year, title, line, narrative, places, photos, notes, yearsAgo = "years_ago" }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    year = try v.decode(Int.self, forKey: .year)
    yearsAgo = v.count(.yearsAgo)
    title = v.text(.title)
    line = v.text(.line)
    narrative = v.text(.narrative)
    places = v.many(.places)
    photos = v.many(.photos)
    notes = v.many(.notes)
  }
}

private nonisolated struct YearList: Decodable, Sendable { let years: [YearAgo]? }
private nonisolated struct AboutBody: Encodable, Sendable { let text: String }

extension BoxRequesting {
  func aboutMe() async throws -> AboutMe { try await getJSON("/v1/about") }
  func saveAboutMe(_ text: String) async throws -> AboutMe { try await postJSON("/v1/about", body: AboutBody(text: text)) }
  func photoTaste() async throws -> PhotoTaste { try await getJSON("/v1/taste") }

  func nearby(lat: Double, lon: Double, km: Int) async throws -> NearbyPlaces {
    try await getJSON(BoxPath.make("/v1/nearby", [
      ("lat", String(format: "%.5f", lat)), ("lon", String(format: "%.5f", lon)), ("km", String(km)),
    ]))
  }

  /// The first look of a day is written by the box's model and can take a minute.
  func onThisDay() async throws -> [YearAgo] {
    let list: YearList = try await getJSON("/v1/onthisday", timeout: 300)
    return list.years ?? []
  }
}

@MainActor
@Observable
final class MemoryTopModel {
  nonisolated enum Part: String, CaseIterable, Sendable {
    case jot = "jot a note"
    case about = "about me"
    case taste = "what you photograph"
    case near = "near you"
    case years = "on this day"
  }

  nonisolated enum Fix: Sendable, Equatable { case none, phone(Int64), box(Int64) }

  private(set) var open: Set<Part> = []
  private(set) var working: Set<Part> = []
  /// What went wrong, or was done, by part.
  private(set) var said: [Part: String] = [:]
  private(set) var about: AboutMe?
  var aboutText = ""
  var jot = ""
  private(set) var taste: PhotoTaste?
  private(set) var near: NearbyPlaces?
  private(set) var fix = Fix.none
  private(set) var km = 15
  private(set) var years: [YearAgo]?

  static let aboutLimit = 8000

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting
  @ObservationIgnored private let lastPoint: @MainActor () -> TrailPoint?

  init(client: @escaping @MainActor () throws -> any BoxRequesting, lastPoint: @escaping @MainActor () -> TrailPoint?) {
    self.client = client
    self.lastPoint = lastPoint
  }

  func toggle(_ part: Part) async {
    if open.remove(part) == nil { await show(part) }
  }

  func show(_ part: Part) async {
    open.insert(part)
    switch part {
    case .jot: break
    case .about where about == nil:
      await run(.about, "The box did not answer. The note is kept there, so nothing is saved until it does.") {
        let note = try await $0.aboutMe()
        self.about = note
        self.aboutText = note.text
      }
    case .taste where taste == nil: await run(.taste) { self.taste = try await $0.photoTaste() }
    case .near where near == nil: await lookNear()
    case .years where years == nil: await run(.years) { self.years = try await $0.onThisDay() }
    default: break
    }
  }

  private func run(
    _ part: Part, _ failure: String = "The box did not answer: it may be locked.", _ work: @MainActor (any BoxRequesting) async throws -> Void
  ) async {
    guard !working.contains(part) else { return }
    working.insert(part)
    said[part] = nil
    defer { working.remove(part) }
    do { try await work(client()) } catch is CancellationError {} catch { said[part] = failure }
  }

  /// Only over a note the box gave: with none read, a blank would wipe what is there.
  var canSaveAbout: Bool {
    guard let about, !working.contains(.about) else { return false }
    return aboutText != about.text && aboutText.count <= Self.aboutLimit
  }

  /// True when the box took it.
  func saveAbout() async -> Bool {
    guard canSaveAbout else { return false }
    let text = aboutText.trimmingCharacters(in: .whitespacesAndNewlines)
    var saved = false
    await run(.about, "Not saved, the box did not answer. Your words are still here.") {
      let note = try await $0.saveAboutMe(text)
      self.about = note
      self.aboutText = note.text
      saved = true
    }
    return saved
  }

  /// To the journal, where the box decides whether it is worth a memory.
  func sendJot() async {
    let text = jot.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    await run(.jot, "The box did not take the note. Your words are still here.") {
      try await $0.addNote(text)
      self.jot = ""
      self.said[.jot] = "> sent to the journal, read within minutes"
    }
  }

  func look(within km: Int) async {
    self.km = km
    near = nil
    await lookNear()
  }

  /// Around this iPhone's last trail point, else around the box's newest one.
  private func lookNear() async {
    await run(.near) { box in
      var at: (lat: Double, lon: Double)?
      self.fix = .none
      if let point = self.lastPoint() {
        at = (point.lat, point.lon)
        self.fix = .phone(point.ts)
      } else if let track = try await box.mapTracks(limit: 2).filter({ !$0.times.isEmpty }).max(by: { ($0.times.last ?? 0) < ($1.times.last ?? 0) }),
                let x = track.xs.last, let y = track.ys.last, let ts = track.times.last {
        at = (MapMath.lat(y), MapMath.lon(x))
        self.fix = .box(ts)
      }
      if let at { self.near = try await box.nearby(lat: at.lat, lon: at.lon, km: self.km) }
    }
  }
}
