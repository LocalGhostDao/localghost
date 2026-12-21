import Foundation

/// A photo, or a cell of them with a count, as the box aggregates them for a zoom.
nonisolated struct MapPhoto: Decodable, Sendable, Equatable {
  let lat: Double
  let lon: Double
  let count: Int
  let hash: String
  let takenAt: Int64

  private enum CodingKeys: String, CodingKey { case lat, lon, n, hash, takenAt }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    lat = try v.decode(Double.self, forKey: .lat)
    lon = try v.decode(Double.self, forKey: .lon)
    count = v.count(.n, or: 1)
    hash = v.text(.hash)
    takenAt = v.whole(.takenAt)
  }
}

/// A name on the map. C a country, R a region, X a capital, P any other place.
nonisolated struct MapName: Decodable, Sendable, Equatable {
  let name: String
  let lat: Double
  let lon: Double
  let kind: String

  private enum CodingKeys: String, CodingKey { case name, lat, lon, k }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    name = v.text(.name)
    lat = try v.decode(Double.self, forKey: .lat)
    lon = try v.decode(Double.self, forKey: .lon)
    let k = v.text(.k)
    kind = k.isEmpty ? "P" : k
  }
}

/// A stretch the box asks about: the trail goes somewhere unlikely and comes straight back. "No"
/// deletes those points on the box for good, "yes" keeps them and it never asks again.
nonisolated struct TrailQuestion: Decodable, Sendable, Equatable {
  let from: Int64
  let to: Int64
  let ts: [Int64]
  let lat: Double
  let lon: Double
  let awayM: Double
  let goneS: Int64
  let kmh: Double
  let kind: String
  let place: String
  let seaM: Double

  private enum CodingKeys: String, CodingKey { case from, to, ts, lat, lon, awayM, goneS, kmh, kind, place, seaM }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    from = v.whole(.from)
    to = v.whole(.to)
    ts = v.many(.ts, of: Double.self).filter(\.isFinite).map { Int64($0) }
    guard from > 0, to >= from, !ts.isEmpty else {
      throw DecodingError.dataCorruptedError(forKey: .ts, in: v, debugDescription: "not a question")
    }
    lat = v.number(.lat)
    lon = v.number(.lon)
    awayM = v.number(.awayM)
    goneS = v.whole(.goneS)
    kmh = v.number(.kmh)
    kind = v.text(.kind)
    place = v.text(.place)
    seaM = v.number(.seaM)
  }

  func words(clock: (Int64) -> String) -> String {
    let away = Self.km(awayM)
    let there = place.isBlank ? "a place \(away) away" : "\(place), \(away) away"
    let fixes = ts.count > 1 && to > from ? " (\(ts.count) fixes there until \(clock(to)))" : ""
    let back = goneS <= 0 ? " and the day ends there"
      : goneS < 3600 ? " and is back \((goneS + 30) / 60) min later"
      : " and is back \(goneS / 3600) h \(goneS % 3600 / 60) min later"
    let why = switch kind {
    case "sea": ". That is \(Self.km(seaM)) of open sea at \(Int(kmh)) km/h."
    case "fast": ". That would take \(Int(kmh)) km/h."
    case "offroad": ". No road goes there."
    case "glitch": ". It is already left off the map."
    default: "."
    }
    return "At \(clock(from)) the trail goes to \(there)\(fixes)\(back)\(why) Were you there?"
  }

  private static func km(_ m: Double) -> String {
    m >= 10_000 ? "\(Int(m / 1000)) km" : String(format: "%.1f km", m / 1000)
  }
}

/// One day of the trail: the box's line, or the part of a day this iPhone still holds.
nonisolated struct DayTrack: Sendable, Equatable, Decodable {
  let day: String
  /// Map units.
  let xs: [Double]
  let ys: [Double]
  /// A clock per point, or none at all.
  let times: [Int64]
  let distanceM: Double
  let glitches: Int
  let climbM: Double
  let highM: Double
  let questions: [TrailQuestion]
  /// Not on the box yet.
  let onPhone: Bool

  private enum CodingKeys: String, CodingKey { case day, coords, times, distanceM, glitches, climbM, highM, questions }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    day = try v.decode(String.self, forKey: .day)
    let coords = try v.decode([[Double]].self, forKey: .coords).filter { $0.count >= 2 }
    xs = coords.map { MapMath.x($0[1]) }
    ys = coords.map { MapMath.y($0[0]) }
    let clocks: [Int64] = v.many(.times)
    times = clocks.count == coords.count ? clocks : []
    distanceM = v.number(.distanceM)
    glitches = v.count(.glitches)
    climbM = v.number(.climbM)
    highM = v.number(.highM)
    questions = v.many(.questions)
    onPhone = false
  }

  init(day: String, phone points: [TrailPoint], glitches: Int) {
    self.day = day
    xs = points.map { MapMath.x($0.lon) }
    ys = points.map { MapMath.y($0.lat) }
    times = points.map(\.ts)
    distanceM = TrailClean.distance(points)
    self.glitches = glitches
    climbM = 0
    highM = 0
    questions = []
    onPhone = true
  }

  /// The days this iPhone holds beyond what the box has: after the box's last clock of that day,
  /// or all of it. Days are the box's, in UTC.
  static func waiting(_ points: [TrailPoint], beside box: [DayTrack]) -> [DayTrack] {
    guard !points.isEmpty else { return [] }
    let zone = TimeZone(secondsFromGMT: 0) ?? .current
    func key(_ p: TrailPoint) -> String { DayWords.of(Date(timeIntervalSince1970: TimeInterval(p.ts)), zone: zone) }
    // judged over the whole stretch at once: a spike at midnight has neighbours in the other day
    let kept = Dictionary(grouping: TrailClean.clean(points).kept, by: key)
    return Dictionary(grouping: points, by: key).sorted { $0.key < $1.key }.compactMap { day, raw in
      let last: Int64 = box.first { $0.day == day }.map { $0.times.last ?? .max } ?? 0
      let mine = (kept[day] ?? []).filter { $0.ts > last }
      return mine.isEmpty ? nil : DayTrack(day: day, phone: mine, glitches: raw.count { $0.ts > last } - mine.count)
    }
  }
}

/// A day told as stays and moves (internal/dayroute): walks along the streets where the box has
/// them, rides between their fixes.
nonisolated struct DayRoute: Decodable, Sendable, Equatable {
  nonisolated struct Stay: Decodable, Sendable, Equatable {
    let name: String
    let kind: String
    let x: Double
    let y: Double
    let from: Int64
    let to: Int64
    let photos: Int

    private enum CodingKeys: String, CodingKey { case name, kind, lat, lon, from, to, photos }

    init(from decoder: Decoder) throws {
      let v = try decoder.container(keyedBy: CodingKeys.self)
      name = v.text(.name)
      kind = v.text(.kind)
      x = MapMath.x(try v.decode(Double.self, forKey: .lon))
      y = MapMath.y(try v.decode(Double.self, forKey: .lat))
      from = v.whole(.from)
      to = v.whole(.to)
      photos = v.count(.photos)
    }

    var place: String {
      if name.isEmpty { return "a stop" }
      if kind == "near" { return "near \(name)" }
      return kind.isEmpty || kind == "spot" ? name : "\(name) (\(kind))"
    }
  }

  nonisolated struct Move: Decodable, Sendable, Equatable {
    let walk: Bool
    let xs: [Double]
    let ys: [Double]
    let routed: Int
    let hops: Int

    private enum CodingKeys: String, CodingKey { case mode, path, routed, hops }

    init(from decoder: Decoder) throws {
      let v = try decoder.container(keyedBy: CodingKeys.self)
      walk = v.text(.mode) != "ride"
      let path = v.many(.path, of: [Double].self).filter { $0.count >= 2 }
      xs = path.map { MapMath.x($0[1]) }
      ys = path.map { MapMath.y($0[0]) }
      routed = v.count(.routed)
      hops = v.count(.hops)
    }
  }

  let day: String
  let stays: [Stay]
  let moves: [Move]
  let walkM: Double
  let rideM: Double
  let note: String
  let line: String

  private enum CodingKeys: String, CodingKey { case day, stays, moves, walkM, rideM, note, line }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    day = try v.decode(String.self, forKey: .day)
    stays = v.many(.stays)
    moves = v.many(.moves)
    walkM = v.number(.walkM)
    rideM = v.number(.rideM)
    note = v.text(.note)
    line = v.text(.line)
  }
}

nonisolated struct WorldCut: Decodable, Sendable, Equatable {
  let res: String
  let bytes: Int64
  let etag: String

  private enum CodingKeys: String, CodingKey { case res, bytes, etag }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    res = v.text(.res)
    bytes = v.whole(.bytes)
    etag = v.text(.etag)
  }

  /// The name its rings are kept under: a new file on the box is a new name here.
  var file: String {
    let raw = "\(res)-\(bytes)-\(etag)"
    return "world-" + String(raw.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" }.map(Character.init).prefix(80))
  }
}

/// `{"points":[…]}` and the like, one unreadable row left out.
private nonisolated struct PhotoList: Decodable, Sendable {
  let points: [MapPhoto]
  private enum CodingKeys: String, CodingKey { case points }
  init(from decoder: Decoder) throws { points = try decoder.container(keyedBy: CodingKeys.self).many(.points) }
}

private nonisolated struct NameList: Decodable, Sendable {
  let labels: [MapName]
  private enum CodingKeys: String, CodingKey { case labels }
  init(from decoder: Decoder) throws { labels = try decoder.container(keyedBy: CodingKeys.self).many(.labels) }
}

private nonisolated struct TrackList: Decodable, Sendable {
  let tracks: [DayTrack]
  private enum CodingKeys: String, CodingKey { case tracks }
  init(from decoder: Decoder) throws { tracks = try decoder.container(keyedBy: CodingKeys.self).many(.tracks) }
}

private nonisolated struct CutList: Decodable, Sendable {
  let cuts: [WorldCut]
  private enum CodingKeys: String, CodingKey { case cuts }
  init(from decoder: Decoder) throws { cuts = try decoder.container(keyedBy: CodingKeys.self).many(.cuts) }
}

private nonisolated struct ForgetBody: Encodable, Sendable { let ts: Int64; let dry: Bool }
private nonisolated struct AnswerBody: Encodable, Sendable { let from: Int64; let to: Int64; let ts: [Int64]; let keep: Bool }
private nonisolated struct ForgetAnswer: Decodable, Sendable { let ok: Bool; let ts: [Int64]? }

extension BoxRequesting {
  private func query(_ w: MapWindow) -> [(String, String)] {
    [("minlat", w.minLat), ("maxlat", w.maxLat), ("minlon", w.minLon), ("maxlon", w.maxLon)].map { ($0.0, String(format: "%.6f", $0.1)) }
  }

  func mapPhotos(level: Int, _ window: MapWindow) async throws -> [MapPhoto] {
    let list: PhotoList = try await getJSON(BoxPath.make("/v1/frames/geo/lod", [("level", String(level))] + query(window)))
    return list.points
  }

  func mapNames(_ window: MapWindow, count: Int) async throws -> [MapName] {
    let list: NameList = try await getJSON(BoxPath.make("/v1/geo/labels", query(window) + [("n", String(count))]))
    return list.labels
  }

  func mapTracks(limit: Int = 60) async throws -> [DayTrack] {
    let list: TrackList = try await getJSON(BoxPath.make("/v1/geo/tracks", [("limit", String(limit))]))
    return list.tracks.filter { $0.xs.count >= 2 }
  }

  func mapRoute(_ day: String) async throws -> DayRoute { try await getJSON(BoxPath.make("/v1/geo/route", [("d", day)])) }
  func mapNewest() async throws -> MapPhoto { try await getJSON("/v1/frames/newest") }

  func mapCuts() async throws -> [WorldCut] {
    let list: CutList = try await getJSON("/v1/geo/world/index")
    return list.cuts
  }

  func mapWorld(_ res: String) async throws -> Data {
    try await getData(res.isEmpty ? "/v1/geo/world" : BoxPath.make("/v1/geo/world", [("res", res)]))
  }

  func mapLandTile(_ cell: Int) async throws -> Data {
    try await getData("/v1/geo/landtile?x=\(cell % LandTiles.columns)&y=\(cell / LandTiles.columns)")
  }

  func mapRoadTile(_ key: RoadTiles.Key) async throws -> Data {
    try await getData("/v1/geo/roadtile?l=\(key.level)&x=\(key.x)&y=\(key.y)")
  }

  /// The fixes a delete of the one at `ts` takes: it and its neighbours at the same spot. `dry`
  /// only asks which.
  func trailForget(_ ts: Int64, dry: Bool) async throws -> [Int64]? {
    let answer: ForgetAnswer = try await postJSON("/v1/geo/trail/forget", body: ForgetBody(ts: ts, dry: dry), timeout: 45)
    return answer.ok ? answer.ts ?? [] : nil
  }

  func trailAnswer(_ q: TrailQuestion, keep: Bool) async throws -> Bool {
    let answer: ForgetAnswer = try await postJSON(
      "/v1/geo/trail/answer", body: AnswerBody(from: q.from, to: q.to, ts: q.ts, keep: keep), timeout: 45
    )
    return answer.ok
  }
}

/// The map's words and its picking, apart from its drawing.
nonisolated enum MapText {
  static func km(_ m: Double) -> String { m < 950 ? "\(Int(m)) m" : String(format: "%.1f km", m / 1000) }

  static func clock(_ ts: Int64, zone: TimeZone = .current) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_GB")
    formatter.timeZone = zone
    formatter.dateFormat = "HH:mm"
    return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
  }

  /// "08:45–09:15", or one clock.
  static func span(_ from: Int64, _ to: Int64) -> String { from == to ? clock(from) : "\(clock(from))–\(clock(to))" }

  static func day(_ day: String, today: String) -> String {
    day == today ? "today" : day == DayWords.shift(today, -1) ? "yesterday" : DayWords.short(day)
  }

  static func heights(climb: Double, high: Double) -> String {
    [climb >= 20 ? "climbed \(DayWords.grouped(climb.rounded())) m" : "", high > 0 ? "highest \(DayWords.grouped(high.rounded())) m up" : ""]
      .filter { !$0.isEmpty }.joined(separator: " · ")
  }

  static func fix(_ ts: Int64, run: [Int64]?) -> String {
    guard let run else { return "The fix at \(clock(ts))." }
    guard run.count > 1, let first = run.first, let last = run.last else {
      return "The fix at \(clock(ts)), on its own at this spot."
    }
    return "The fix at \(clock(ts)), and \(run.count - 1) more at this spot (\(clock(first)) to \(clock(last)))."
  }

  /// A fix can be picked only right in: a delete is for good, and at a city's zoom a tap lands on
  /// the wrong one. A metre of ground a pixel, three pixels a point.
  static func canPick(_ camera: MapCamera) -> Bool { camera.metresPerPoint <= 3 }

  /// The fix nearest a tap, within reach. One without a clock cannot be picked: the box deletes by
  /// the second.
  static func nearest(_ track: DayTrack, _ camera: MapCamera, x: Double, y: Double, reach: Double = 28) -> (index: Int, distance: Double)? {
    guard track.times.count == track.xs.count else { return nil }
    var best: (index: Int, distance: Double)?
    for i in track.xs.indices where track.times[i] > 0 {
      let d = hypot(camera.screenX(track.xs[i]) - x, camera.screenY(track.ys[i]) - y)
      if d <= min(reach, best?.distance ?? reach) { best = (i, d) }
    }
    return best
  }
}
