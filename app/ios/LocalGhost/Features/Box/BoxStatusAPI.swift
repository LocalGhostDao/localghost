import Foundation
import Observation

/// `/v1/pipeline`: how far the archive's photos and videos have got, stage by stage.
nonisolated struct BoxPipeline: Decodable, Sendable, Equatable {
  nonisolated struct Stage: Decodable, Sendable, Equatable {
    let done: Int
    let total: Int
    var left: Int { max(0, total - done) }
    var percent: Int { total <= 0 ? 100 : min(100, done * 100 / total) }
  }

  nonisolated struct Queue: Decodable, Sendable, Equatable {
    var pending = 0
    var parked = 0

    private enum CodingKeys: String, CodingKey { case pending, parked }

    init() {}
    init(from decoder: Decoder) throws {
      let v = try decoder.container(keyedBy: CodingKeys.self)
      pending = v.count(.pending)
      parked = v.count(.parked)
    }
  }

  nonisolated struct Converge: Decodable, Sendable, Equatable {
    let running: Bool
    let finishedAt: Int64
    let toDo: Int
    let done: Int
    let summary: String

    private enum CodingKeys: String, CodingKey { case running, finishedAt, toDo, done, summary }

    init(from decoder: Decoder) throws {
      let v = try decoder.container(keyedBy: CodingKeys.self)
      running = v.flag(.running)
      finishedAt = v.whole(.finishedAt)
      toDo = v.count(.toDo)
      done = v.count(.done)
      summary = v.text(.summary)
    }
  }

  let version: Int
  let photos: Int
  let videos: Int
  let total: Int
  let stages: [(name: String, stage: Stage)]
  let atLatest: Stage
  let described: Stage
  let caption: Queue
  let tag: Queue
  let embed: Queue
  let describedLastHour: Int
  let describedLastDay: Int
  let etaSeconds: Int64
  let converge: Converge?
  let now: Int64
  let damaged: Int

  static func == (a: Self, b: Self) -> Bool {
    a.version == b.version && a.now == b.now && a.total == b.total && a.atLatest == b.atLatest && a.described == b.described
      && a.converge == b.converge && a.damaged == b.damaged
  }

  private enum CodingKeys: String, CodingKey {
    case pipelineVersion, photos, videos, total, derived, previewed, described, titled, tagged, atLatest
    case caption, tag, embed, describedLastHour, describedLastDay, etaSeconds, converge, now, damaged
  }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    total = try v.decode(Int.self, forKey: .total) // an older box has none of this
    version = v.count(.pipelineVersion)
    photos = v.count(.photos)
    videos = v.count(.videos)
    func stage(_ key: CodingKeys) -> Stage { v.maybe(key) ?? Stage(done: 0, total: 0) }
    atLatest = stage(.atLatest)
    described = stage(.described)
    stages = [
      ("derived", stage(.derived)), ("previewed", stage(.previewed)), ("described", stage(.described)),
      ("titled", stage(.titled)), ("tagged", stage(.tagged)),
    ]
    caption = v.maybe(.caption) ?? Queue()
    tag = v.maybe(.tag) ?? Queue()
    embed = v.maybe(.embed) ?? Queue()
    describedLastHour = v.count(.describedLastHour)
    describedLastDay = v.count(.describedLastDay)
    etaSeconds = v.whole(.etaSeconds, or: -1)
    converge = v.maybe(.converge)
    now = v.whole(.now)
    damaged = v.count(.damaged)
  }
}

/// `/v1/feeds/status`: how each thing the box pulls in from outside is doing, judged by the box.
nonisolated struct BoxFeedsReport: Decodable, Sendable, Equatable {
  nonisolated struct Row: Decodable, Sendable, Equatable {
    let k: String
    let v: String
    let state: String?
  }

  nonisolated struct Section: Decodable, Sendable, Equatable, Identifiable {
    let id: String
    let title: String
    let state: String
    let line: String
    let ageS: Int64
    let every: String
    let rows: [Row]

    private enum CodingKeys: String, CodingKey { case id, title, state, line, ageS, every, rows }

    init(from decoder: Decoder) throws {
      let v = try decoder.container(keyedBy: CodingKeys.self)
      id = try v.decode(String.self, forKey: .id)
      title = v.text(.title)
      state = v.text(.state)
      line = v.text(.line)
      ageS = v.whole(.ageS, or: -1)
      every = v.text(.every)
      rows = v.many(.rows)
    }
  }

  let at: Int64
  let state: String
  let summary: String
  let sections: [Section]
}

nonisolated struct BoxDaemonRow: Decodable, Sendable, Equatable {
  let k: String
  let v: String
  let key: Bool

  private enum CodingKeys: String, CodingKey { case k, v, key }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    k = values.text(.k)
    v = values.text(.v)
    key = values.flag(.key)
  }
}

nonisolated struct BoxStatPoint: Decodable, Sendable, Equatable {
  /// The health code (0 well) and the value, where the target has one.
  let c: Int
  let v: Double

  private enum CodingKeys: String, CodingKey { case c, v }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    c = values.count(.c)
    v = values.number(.v)
  }
}

/// `/v1/services/detail`: the last ~100 minutes at ten seconds, the last day at a minute.
nonisolated struct BoxServiceStats: Decodable, Sendable, Equatable {
  let s10: [BoxStatPoint]
  let s1m: [BoxStatPoint]
  let day: String

  private nonisolated struct Day: Decodable { let uptimePct: Double?; let avgV: Double?; let worstDetail: String? }
  private enum CodingKeys: String, CodingKey { case s10, s1m, day }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    // stored newest first; drawn oldest to newest
    s10 = v.many(.s10).reversed()
    s1m = v.many(.s1m).reversed()
    guard let day: Day = v.maybe(.day) else {
      self.day = "(24h averages compute after 30 min of samples)"
      return
    }
    var parts: [String] = []
    if let up = day.uptimePct, up >= 0 { parts.append("uptime " + String(format: "%.1f", up) + "%") }
    if let mean = day.avgV { parts.append("avg " + String(format: "%.2f", mean)) }
    if let worst = day.worstDetail, !worst.isBlank { parts.append("worst: \(worst)") }
    self.day = parts.joined(separator: " · ")
  }
}

private nonisolated struct DaemonRows: Decodable, Sendable {
  let rows: [BoxDaemonRow]
  private enum CodingKeys: String, CodingKey { case rows }
  init(from decoder: Decoder) throws { rows = try decoder.container(keyedBy: CodingKeys.self).many(.rows) }
}

nonisolated struct BoxFreshness: Decodable, Sendable, Equatable {
  let stale: Bool
  let age: Int64
  private enum CodingKeys: String, CodingKey { case stale, age_seconds }
  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    stale = v.flag(.stale)
    age = v.whole(.age_seconds, or: -1)
  }
}

extension BoxRequesting {
  func boxPipeline() async throws -> BoxPipeline { try await getJSON("/v1/pipeline") }
  func boxFeeds() async throws -> BoxFeedsReport { try await getJSON("/v1/feeds/status") }
  func boxFreshness() async throws -> BoxFreshness { try await getJSON("/v1/services/summary") }

  func boxDaemon(_ name: String) async throws -> [BoxDaemonRow] {
    let answer: DaemonRows = try await getJSON(BoxPath.make("/v1/daemon/summary", [("name", name)]))
    return answer.rows
  }

  func boxServiceStats(_ name: String) async throws -> BoxServiceStats {
    try await getJSON(BoxPath.make("/v1/services/detail", [("name", name)]))
  }
}

/// What Box Status asks for beside the status itself: the archive's progress, the feeds, one
/// daemon's history. A part an older box does not have says so and leaves the rest alone.
@MainActor
@Observable
final class BoxDetailModel {
  private(set) var pipeline: BoxPipeline?
  private(set) var pipelineMissing = false
  private(set) var feeds: BoxFeedsReport?
  private(set) var feedsMissing = false
  private(set) var freshness: BoxFreshness?
  private(set) var name: String?
  private(set) var rows: [BoxDaemonRow]?
  private(set) var rowsFailed = false
  private(set) var stats: BoxServiceStats?
  private(set) var statsFailed = false

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting

  init(client: @escaping @MainActor () throws -> any BoxRequesting) { self.client = client }

  func refresh() async {
    if let got = try? await client().boxPipeline() { pipeline = got }
    pipelineMissing = pipeline == nil
    if let got = try? await client().boxFeeds() { feeds = got }
    feedsMissing = feeds == nil
    freshness = (try? await client().boxFreshness()) ?? freshness
  }

  func open(_ row: BoxStatusRow) async {
    name = row.history
    rows = nil
    stats = nil
    rowsFailed = false
    statsFailed = false
    let asked = row.history
    let gotRows = try? await client().boxDaemon(asked)
    guard name == asked else { return }
    rows = gotRows
    rowsFailed = gotRows == nil
    let gotStats = try? await client().boxServiceStats(asked)
    guard name == asked else { return }
    stats = gotStats
    statsFailed = gotStats == nil
  }

  func close() { name = nil }
}
