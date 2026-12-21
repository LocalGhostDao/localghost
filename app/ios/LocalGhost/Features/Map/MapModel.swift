import Foundation
import Observation

/// THE MAP. Self-drawn from what the box holds, with no tile server and no map kit: every tile
/// asked of anyone else would tell them where the person's photos are. It opens from this
/// iPhone's disk at once and asks the box afterwards.
@MainActor
@Observable
final class MapModel {
  /// A fix picked on the lit day, right in.
  struct Pick: Equatable {
    enum State { case asking, ready, unanswered, deleting }
    let ts: Int64
    let x: Double
    let y: Double
    var run: [Int64]?
    var state = State.asking
  }

  private enum TileID: Hashable, Sendable {
    case land(Int)
    case road(RoadTiles.Key)
    var file: String {
      switch self {
      case .land(let cell): MapStore.land(cell)
      case .road(let key): MapStore.road(key)
      }
    }
  }

  private(set) var camera = MapCamera()
  private(set) var picture: MapPicture?
  private(set) var photos: [MapPhoto] = []
  private(set) var names: [MapName] = []
  private(set) var tracks: [DayTrack] = []
  private(set) var route: DayRoute?
  private(set) var litDay: String?
  private(set) var note = ""
  private(set) var boxAnswered = true
  private(set) var pick: Pick?
  private(set) var answering = false
  var askAt = 0
  var showAll = false
  var scrub = 1.0
  /// One photo tapped.
  var opened: MapPhoto?

  let position = MapPosition()

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting
  @ObservationIgnored private let waitingPoints: @MainActor () -> [TrailPoint]
  @ObservationIgnored private let forgetPoints: @MainActor (Set<Int64>) -> Void
  @ObservationIgnored private let sendTrail: @MainActor () async -> Void
  @ObservationIgnored private let store: MapStore
  @ObservationIgnored private let renderer = MapRenderer()
  @ObservationIgnored private var landIndex: [UInt8]?
  @ObservationIgnored private var roadIndex: RoadTiles.Index?
  @ObservationIgnored private var started = false
  @ObservationIgnored private var placed = false
  @ObservationIgnored private var asked: (window: MapWindow, span: Double, detail: Int)?
  @ObservationIgnored private var settling: Task<Void, Never>?
  @ObservationIgnored private var rendering = false
  @ObservationIgnored private var renderAgain = false
  @ObservationIgnored private var pixels = 2.0
  @ObservationIgnored private var queue: [TileID] = []
  @ObservationIgnored private var inFlight: Set<TileID> = []
  @ObservationIgnored private var failed: [TileID: Date] = [:]
  @ObservationIgnored private var workers = 0
  @ObservationIgnored private var landing: Task<Void, Never>?
  @ObservationIgnored private var askingRoute = 0

  init(
    client: @escaping @MainActor () throws -> any BoxRequesting,
    waitingPoints: @escaping @MainActor () -> [TrailPoint] = { [] },
    forgetPoints: @escaping @MainActor (Set<Int64>) -> Void = { _ in },
    sendTrail: @escaping @MainActor () async -> Void = {},
    store: MapStore = .shared
  ) {
    self.client = client
    self.waitingPoints = waitingPoints
    self.forgetPoints = forgetPoints
    self.sendTrail = sendTrail
    self.store = store
  }

  // MARK: Opening

  func open(day: String = "") async {
    position.start()
    if !started {
      started = true
      if let text = await store.read("camera").map({ String(decoding: $0, as: UTF8.self) }) {
        let parts = text.split(separator: " ").compactMap { Double($0) }
        if parts.count == 3 {
          var c = camera
          (c.x, c.y, c.zoom) = (parts[0], parts[1], parts[2])
          camera = c.clamped()
          placed = true
        }
      }
      placeOnFix()
      async let indexes: Void = loadIndexes()
      async let world: Void = loadWorld()
      async let trail: Void = loadTracks()
      _ = await (indexes, world, trail)
      if !placed, let newest = try? await client().mapNewest(), MapMath.valid(lat: newest.lat, lon: newest.lon),
         newest.lat != 0 || newest.lon != 0 {
        placed = true
        move(camera.at(lat: newest.lat, lon: newest.lon, radiusKm: 100))
      }
    } else {
      await loadTracks()
    }
    if !day.isEmpty, tracks.contains(where: { $0.day == day }) { await light(day) }
  }

  func close() {
    position.stop()
    settling?.cancel()
    queue = []
  }

  /// The first place the map shows with nothing remembered: where the phone is.
  func placeOnFix() {
    guard !placed, let fix = position.fix, camera.width > 0 else { return }
    placed = true
    move(camera.at(lat: fix.lat, lon: fix.lon, radiusKm: 100))
  }

  func sized(width: Double, height: Double, pixels: Double) {
    self.pixels = min(pixels, 2) // the base is a picture under vector lines: two is crisp enough
    guard width > 0, height > 0, width != camera.width || height != camera.height else { return }
    var c = camera
    c.width = width
    c.height = height
    move(c.clamped())
    placeOnFix()
  }

  private func loadIndexes() async {
    if let data = await store.read("land.index"), let index = LandTiles.index(data) { await use(land: index) }
    if let data = await store.read("road.index"), let index = RoadTiles.Index(data) { roadIndex = index }
    settle()
    if let data = try? await client().getData("/v1/geo/landtiles/index"), let index = LandTiles.index(data) {
      await use(land: index)
      await store.write("land.index", data)
    }
    if let data = try? await client().getData("/v1/geo/roadtiles/index"), let index = RoadTiles.Index(data) {
      roadIndex = index
      await store.write("road.index", data)
    }
    settle()
  }

  private func use(land index: [UInt8]) async {
    landIndex = index
    await renderer.setLandIndex(index)
  }

  @concurrent
  private nonisolated static func rings(scanning data: Data) async -> [WorldRings.Ring] { WorldRings.scan(data) }
  @concurrent
  private nonisolated static func rings(unpacking data: Data) async -> [WorldRings.Ring]? { WorldRings.unpack(data) }
  @concurrent
  private nonisolated static func packed(_ rings: [WorldRings.Ring]) async -> Data { WorldRings.pack(rings) }

  /// The world on disk first, the largest; then the box's list, the small cut before the large
  /// one, so the coast sharpens under the thumb instead of the screen waiting on it.
  private func loadWorld() async {
    var shown = ""
    for name in await store.worlds() {
      if let data = await store.read(name), let rings = await Self.rings(unpacking: data) {
        await renderer.setWorld(rings)
        shown = name
        render()
        break
      }
    }
    guard let cuts = try? await client().mapCuts(), let large = cuts.max(by: { $0.bytes < $1.bytes }),
          let small = cuts.min(by: { $0.bytes < $1.bytes }), large.file != shown else { return }
    for cut in shown.isEmpty && small != large ? [small, large] : [large] {
      guard let data = try? await client().mapWorld(cut.res) else { continue }
      let rings = await Self.rings(scanning: data)
      guard !rings.isEmpty else { continue }
      await renderer.setWorld(rings)
      render()
      if cut == large {
        await store.write(cut.file, await Self.packed(rings))
        await store.dropWorlds(except: [cut.file])
      }
    }
  }

  // MARK: The camera

  func move(_ next: MapCamera) {
    camera = next
    if pictureIsOff { render() }
    settle()
  }

  func pan(dx: Double, dy: Double) { move(camera.panned(dx: dx, dy: dy)) }
  func zoom(by factor: Double, atX x: Double, y: Double) { move(camera.zoomed(by: factor, atX: x, y: y)) }
  func zoomStep(_ factor: Double) { zoom(by: factor, atX: camera.width / 2, y: camera.height / 2) }

  func showWorld() {
    placed = true
    move(MapCamera(width: camera.width, height: camera.height))
  }

  /// A town's worth around the phone; again, the streets.
  func showMe() {
    guard let fix = position.fix else {
      say("No position: allow location for LocalGhost under PERMISSIONS.")
      return
    }
    let town = camera.at(lat: fix.lat, lon: fix.lon, radiusKm: 12)
    let there = abs(camera.x - town.x) < 0.01 && abs(camera.y - town.y) < 0.01 && camera.zoom >= town.zoom * 0.9
    placed = true
    move(there ? camera.at(lat: fix.lat, lon: fix.lon, radiusKm: 1.5) : town)
  }

  /// The picture has drifted past its margin, or far enough in zoom to look soft.
  private var pictureIsOff: Bool {
    guard let picture else { return true }
    let ratio = camera.scale / picture.camera.scale
    return picture.camera.width != camera.width || picture.camera.height != camera.height || !(0.77...1.3).contains(ratio)
      || abs(camera.x - picture.camera.x) * camera.scale > camera.width * 0.22
      || abs(camera.y - picture.camera.y) * camera.scale > camera.height * 0.22
  }

  private func settle() {
    settling?.cancel()
    guard camera.width > 0 else { return }
    settling = Task {
      try? await Task.sleep(for: .milliseconds(160))
      guard !Task.isCancelled else { return }
      render()
      wantTiles()
      if placed { await store.write("camera", Data("\(camera.x) \(camera.y) \(camera.zoom)".utf8)) }
      guard !Task.isCancelled else { return }
      await loadView()
    }
  }

  private func render() {
    guard camera.width > 0 else { return }
    if rendering {
      renderAgain = true
      return
    }
    rendering = true
    Task {
      repeat {
        renderAgain = false
        let camera = camera
        let keys = roadIndex.map { RoadTiles.wanted($0, camera.window.widened, scale: camera.scale) } ?? []
        if let drawn = await renderer.draw(camera, pixels: pixels, roadKeys: keys) { picture = drawn }
      } while renderAgain
      rendering = false
    }
  }

  // MARK: Tiles

  private func wantTiles() {
    let window = camera.window
    var wanted: [TileID] = []
    if camera.scale >= LandTiles.from, let landIndex {
      wanted += LandTiles.cells(window).filter { landIndex[$0] == LandTiles.coast }.map(TileID.land)
    }
    if let roadIndex { wanted += RoadTiles.wanted(roadIndex, window, scale: camera.scale).map(TileID.road) }
    queue = wanted.filter { id in
      !inFlight.contains(id) && (failed[id].map { Date().timeIntervalSince($0) > 60 } ?? true)
    }
    while workers < 4, workers < queue.count {
      workers += 1
      Task { await work() }
    }
  }

  private func work() async {
    defer { workers -= 1 }
    while !queue.isEmpty {
      let id = queue.removeFirst()
      let drawn = switch id {
      case .land(let cell): await renderer.hasLand(cell)
      case .road(let key): await renderer.hasRoad(key)
      }
      if drawn || inFlight.contains(id) { continue }
      inFlight.insert(id)
      let added = await fetch(id)
      inFlight.remove(id)
      if added { landed() } else { failed[id] = Date() }
    }
  }

  private func fetch(_ id: TileID) async -> Bool {
    let old = await store.isOld(id.file)
    if !old, let data = await store.read(id.file), await add(id, data) { return true }
    if let data = await tile(id), await add(id, data) {
      await store.write(id.file, data)
      return true
    }
    if old, let data = await store.read(id.file) { return await add(id, data) }
    return false
  }

  private func tile(_ id: TileID) async -> Data? {
    switch id {
    case .land(let cell): try? await client().mapLandTile(cell)
    case .road(let key): try? await client().mapRoadTile(key)
    }
  }

  private func add(_ id: TileID, _ data: Data) async -> Bool {
    switch id {
    case .land: await renderer.addLand(data)
    case .road: await renderer.addRoad(data)
    }
  }

  /// One drawing for every tile that lands within a third of a second.
  private func landed() {
    guard landing == nil else { return }
    landing = Task {
      try? await Task.sleep(for: .milliseconds(300))
      landing = nil
      render()
    }
  }

  // MARK: What is on it

  /// The photos and the names for the view and half as much around it, asked again only once the
  /// view leaves that or the zoom has moved a good way.
  private func loadView() async {
    let window = camera.window, detail = camera.detail
    if let asked, asked.window.contains(window), asked.detail == detail, window.span > asked.span / 3.2, window.span < asked.span * 1.6 { return }
    let wide = window.widened
    let count = window.span > 40 ? 40 : window.span > 8 ? 70 : 120
    do {
      async let gotNames = try? client().mapNames(wide, count: count)
      let got = try await client().mapPhotos(level: detail, wide)
      if let gotNames = await gotNames { names = gotNames }
      guard !Task.isCancelled else { return }
      photos = got
      asked = (wide, window.span, detail)
      boxAnswered = true
    } catch is CancellationError {
      return
    } catch {
      if !Task.isCancelled { boxAnswered = false }
    }
  }

  var days: [String] { Array(Set(tracks.map(\.day))).sorted(by: >) }
  func tracks(on day: String) -> [DayTrack] { tracks.filter { $0.day == day } }
  var questions: [TrailQuestion] {
    guard let litDay, !showAll else { return [] }
    return tracks(on: litDay).flatMap(\.questions)
  }

  private func loadTracks() async {
    let box = try? await client().mapTracks()
    let kept = box ?? tracks.filter { !$0.onPhone }
    tracks = kept + DayTrack.waiting(waitingPoints(), beside: kept)
    if litDay == nil || !days.contains(litDay ?? "") { litDay = days.first }
    await loadRoute()
  }

  private func loadRoute() async {
    askingRoute += 1
    let mine = askingRoute
    guard let day = litDay else {
      route = nil
      return
    }
    if route?.day != day { route = nil }
    let got = try? await client().mapRoute(day)
    if mine == askingRoute { route = got.flatMap { $0.day == day && !($0.stays.isEmpty && $0.moves.isEmpty) ? $0 : nil } }
  }

  /// Lights a day and frames it.
  func light(_ day: String) async {
    litDay = day
    showAll = false
    scrub = 1
    pick = nil
    askAt = 0
    let shown = tracks(on: day)
    let xs = shown.flatMap(\.xs), ys = shown.flatMap(\.ys)
    if let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() {
      placed = true
      move(camera.framing(minX: x0, minY: y0, maxX: x1, maxY: y1))
    }
    await loadRoute()
  }

  func neighbour(older: Bool) -> String? {
    guard let litDay, let i = days.firstIndex(of: litDay) else { return nil }
    let j = older ? i + 1 : i - 1
    return days.indices.contains(j) ? days[j] : nil
  }

  /// The lit day's points in order, the box's and then the phone's own.
  var litPoints: [(x: Double, y: Double, ts: Int64)] {
    guard let litDay else { return [] }
    return tracks(on: litDay).sorted { !$0.onPhone && $1.onPhone }.flatMap { track in
      track.xs.indices.map { (track.xs[$0], track.ys[$0], track.times.isEmpty ? 0 : track.times[$0]) }
    }
  }

  // MARK: A tap

  func tap(x: Double, y: Double) async {
    let asked = questions
    if let nearest = asked.indices.map({ i in
      (i, hypot(camera.screenX(MapMath.x(asked[i].lon)) - x, camera.screenY(MapMath.y(asked[i].lat)) - y))
    }).min(by: { $0.1 < $1.1 }), nearest.1 <= 28 {
      askAt = nearest.0
      return
    }
    if let litDay, !showAll, MapText.canPick(camera) {
      let hits = tracks(on: litDay).compactMap { track in MapText.nearest(track, camera, x: x, y: y).map { (track, $0) } }
      if let (track, hit) = hits.min(by: { $0.1.distance < $1.1.distance }) {
        await ask(Pick(ts: track.times[hit.index], x: track.xs[hit.index], y: track.ys[hit.index]), onPhone: track.onPhone)
        return
      }
    }
    pick = nil
    let near = photos.map { ($0, hypot(camera.screenX(MapMath.x($0.lon)) - x, camera.screenY(MapMath.y($0.lat)) - y)) }
      .min { $0.1 < $1.1 }
    guard let (photo, distance) = near, distance <= 26 else { return }
    if photo.count > 1 {
      var c = camera
      c.x = MapMath.x(photo.lon)
      c.y = MapMath.y(photo.lat)
      c.zoom = min(c.zoom * 6, MapMath.maxZoom)
      move(c.clamped())
    } else if !photo.hash.isEmpty {
      opened = photo
    }
  }

  // MARK: Deleting a fix, answering a question

  func retryPick() async { if let pick { await ask(Pick(ts: pick.ts, x: pick.x, y: pick.y), onPhone: false) } }
  func dropPick() { pick = nil }

  /// Asks the box, changing nothing, which fixes a delete would take.
  private func ask(_ fresh: Pick, onPhone: Bool) async {
    pick = fresh
    // the box must know a fix to delete it, or it would come back with the next hand-over
    if onPhone { await sendTrail() }
    let run = (try? await client().trailForget(fresh.ts, dry: true)) ?? nil
    guard pick?.ts == fresh.ts else { return }
    pick?.run = run
    pick?.state = run?.isEmpty == false ? .ready : .unanswered
  }

  func deletePick() async {
    guard let chosen = pick, chosen.state == .ready else { return }
    pick?.state = .deleting
    guard let gone = (try? await client().trailForget(chosen.ts, dry: false)) ?? nil else {
      if pick?.ts == chosen.ts { pick?.state = .unanswered }
      return
    }
    forgetPoints(Set(gone + [chosen.ts]))
    pick = nil
    say("Deleted \(gone.count) fix\(gone.count == 1 ? "" : "es"). The day is drawn again without \(gone.count == 1 ? "it" : "them").")
    await loadTracks()
  }

  func answer(_ question: TrailQuestion, keep: Bool) async {
    guard !answering else { return }
    answering = true
    defer { answering = false }
    guard (try? await client().trailAnswer(question, keep: keep)) == true else {
      say("The box did not take the answer.")
      return
    }
    if !keep { forgetPoints(Set(question.ts)) }
    askAt = 0
    await loadTracks()
  }

  private func say(_ words: String) {
    note = words
    Task {
      try? await Task.sleep(for: .seconds(5))
      if note == words { note = "" }
    }
  }
}
