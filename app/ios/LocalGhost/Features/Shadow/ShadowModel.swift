import Foundation
import Observation

private nonisolated struct ShadowNamed: Decodable, Sendable {
  let observations: [ShadowObservation]
  private enum CodingKeys: String, CodingKey { case observations }
  init(from decoder: Decoder) throws { observations = try decoder.container(keyedBy: CodingKeys.self).many(.observations) }
}

private nonisolated struct ThresholdBody: Encodable, Sendable { let detector: String; let value: Double }
private nonisolated struct MuteBody: Encodable, Sendable { let detector: String; let hours: Int }
private nonisolated struct ReadBody: Encodable, Sendable { let chat: Int64 }
private nonisolated struct ReadAnswer: Decodable, Sendable { let ok: Bool; let reading: Bool?; let why: String? }

extension BoxRequesting {
  func shadowFleet() async throws -> ShadowFleet { try await getJSON("/v1/shadow") }

  /// What was named: by one detector, about one thing ("chat:12", "mail:3"), or by the fleet.
  func shadowNamed(detector: String = "", about: String = "", limit: Int = 50) async throws -> [ShadowObservation] {
    var query: [(String, String)] = []
    if !detector.isEmpty { query.append(("detector", detector)) }
    if !about.isEmpty { query.append(("about", about)) }
    query.append(("limit", String(limit)))
    let answer: ShadowNamed = try await getJSON(BoxPath.make("/v1/shadow/observations", query))
    return answer.observations
  }

  func shadowTrail(_ chat: Int64) async throws -> ShadowTrail {
    try await getJSON(BoxPath.make("/v1/shadow/chat", [("id", String(chat))]))
  }

  /// Nil when a reading is going; else why not.
  func shadowRead(_ chat: Int64) async throws -> String? {
    let answer: ReadAnswer = try await postJSON("/v1/shadow/read", body: ReadBody(chat: chat))
    if answer.ok, answer.reading == true { return nil }
    return answer.why.flatMap { $0.isBlank ? nil : $0 } ?? "The box did not start it."
  }

  func shadowThreshold(_ detector: String, _ value: Double) async throws -> Bool {
    let answer: BoxAck = try await postJSON("/v1/shadow/threshold", body: ThresholdBody(detector: detector, value: value))
    return answer.ok
  }

  func shadowMute(_ detector: String, hours: Int) async throws -> Bool {
    let answer: BoxAck = try await postJSON("/v1/shadow/mute", body: MuteBody(detector: detector, hours: hours))
    return answer.ok
  }
}

/// SHADOW, the box checking itself: the fleet, one detector, the catalogue, one chat's trail.
/// Nothing here turns a detector off; there is no such thing on the box.
@MainActor
@Observable
final class ShadowModel {
  enum Page: Hashable, Sendable {
    case fleet, catalogue
    case detector(String)
    case trail(Int64)
  }

  private(set) var page: Page = .fleet
  private(set) var fleet: ShadowFleet?
  private(set) var failed = false
  private(set) var named: [ShadowObservation]?
  private(set) var trail: ShadowTrail?
  private(set) var trailFailed = false
  private(set) var note = ""
  private(set) var busy = false

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting
  @ObservationIgnored private var asking = 0

  init(open: String = "", client: @escaping @MainActor () throws -> any BoxRequesting) {
    self.client = client
    page = Self.page(for: open)
  }

  /// "chat:12" is a chat's trail, a word a detector, "" the fleet.
  static func page(for argument: String) -> Page {
    if argument.hasPrefix("chat:") { return Int64(argument.dropFirst(5)).map(Page.trail) ?? .fleet }
    return argument.isEmpty ? .fleet : .detector(argument)
  }

  var detector: ShadowDetector? {
    guard case .detector(let id) = page else { return nil }
    return fleet?.detectors.first { $0.id == id }
  }

  func go(_ page: Page) async {
    self.page = page
    named = nil
    trail = nil
    trailFailed = false
    note = ""
    await refresh()
  }

  func refresh() async {
    asking += 1
    let mine = asking
    let page = page
    if case .trail(let chat) = page {
      let answer = try? await client().shadowTrail(chat)
      let about = try? await client().shadowNamed(about: "chat:\(chat)")
      guard mine == asking else { return }
      trail = answer ?? trail
      trailFailed = trail == nil
      named = about ?? named ?? []
      return
    }
    let answer = try? await client().shadowFleet()
    guard mine == asking else { return }
    fleet = answer ?? fleet
    failed = fleet == nil
    guard fleet != nil else { return }
    // a detector this box does not have (a link from a newer one): the fleet
    if case .detector = page, detector == nil { self.page = .fleet }
    let list: [ShadowObservation]? = switch self.page {
    case .detector(let id): try? await client().shadowNamed(detector: id, limit: 40)
    case .fleet: try? await client().shadowNamed(limit: 6)
    default: []
    }
    if mine == asking { named = list ?? named ?? [] }
  }

  func step(up: Bool) async {
    guard let detector, let value = ShadowText.stepped(detector, up: up) else { return }
    await act { try await $0.shadowThreshold(detector.id, value) }
  }

  func mute(hours: Int) async {
    guard let detector else { return }
    await act { try await $0.shadowMute(detector.id, hours: hours) }
  }

  private func act(_ what: @MainActor (any BoxRequesting) async throws -> Bool) async {
    guard !busy else { return }
    busy = true
    note = ""
    let taken = (try? await what(client())) ?? false
    busy = false
    if !taken { note = "The box did not take that." }
    await refresh()
  }

  func readCold() async {
    guard case .trail(let chat) = page, !busy else { return }
    busy = true
    note = ""
    do { note = try await client().shadowRead(chat) ?? "" } catch { note = "The box did not answer." }
    busy = false
    await refresh()
  }
}
