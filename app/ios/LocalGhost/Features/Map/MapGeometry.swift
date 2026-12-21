import Foundation

/// Web Mercator on a world 1024 units wide, in Double: at the deepest zoom a Float is tens of
/// pixels off. The same numbers as Android's map, so the two agree on what is where.
nonisolated enum MapMath {
  static let world = 1024.0
  static let maxZoom = 1_000_000.0

  static func x(_ lon: Double) -> Double { (lon + 180) / 360 * world }

  static func y(_ lat: Double) -> Double {
    let l = min(max(lat, -85.05), 85.05) * .pi / 180
    return (1 - log(tan(l) + 1 / cos(l)) / .pi) / 2 * world
  }

  static func lon(_ x: Double) -> Double { x / world * 360 - 180 }
  static func lat(_ y: Double) -> Double { 180 / .pi * atan(sinh(.pi - 2 * .pi * y / world)) }

  /// Metres of ground per map unit at a latitude.
  static func metresPerUnit(_ lat: Double) -> Double {
    40_075_016.686 / world * max(cos(lat * .pi / 180), 1e-6)
  }

  static func valid(lat: Double, lon: Double) -> Bool {
    lat.isFinite && lon.isFinite && abs(lat) < 90 && abs(lon) <= 180
  }

  /// The zoom at which the view's short side spans about twice this radius.
  static func zoom(radiusKm: Double, lat: Double) -> Double {
    let units = 2 * radiusKm / 111 * (world / 360) / max(cos(lat * .pi / 180), 0.2)
    return min(max(world / units, 1), maxZoom)
  }
}

nonisolated struct MapWindow: Sendable, Equatable {
  var minLat: Double
  var maxLat: Double
  var minLon: Double
  var maxLon: Double
  var span: Double { max(maxLat - minLat, maxLon - minLon) }

  func contains(_ other: MapWindow) -> Bool {
    other.minLat >= minLat && other.maxLat <= maxLat && other.minLon >= minLon && other.maxLon <= maxLon
  }

  /// Half as much again on every side, or the whole world when that runs off its edge.
  var widened: MapWindow {
    let dLat = (maxLat - minLat) / 2, dLon = (maxLon - minLon) / 2
    let wide = MapWindow(minLat: minLat - dLat, maxLat: maxLat + dLat, minLon: minLon - dLon, maxLon: maxLon + dLon)
    let fits = wide.minLat >= -90 && wide.maxLat <= 90 && wide.minLon >= -180 && wide.maxLon <= 180
    return fits ? wide : MapWindow(minLat: -90, maxLat: 90, minLon: -180, maxLon: 180)
  }
}

/// Where the map looks: a centre in map units, a zoom (1 is the world on the short side) and the
/// view it is seen through, in points.
nonisolated struct MapCamera: Sendable, Equatable {
  var x = MapMath.world / 2
  var y = MapMath.world / 2
  var zoom = 1.0
  var width = 0.0
  var height = 0.0

  /// Points on the screen per map unit.
  var scale: Double { min(width, height) / MapMath.world * zoom }
  func screenX(_ mx: Double) -> Double { (mx - x) * scale + width / 2 }
  func screenY(_ my: Double) -> Double { (my - y) * scale + height / 2 }
  var metresPerPoint: Double { scale > 0 ? MapMath.metresPerUnit(MapMath.lat(y)) / scale : .greatestFiniteMagnitude }

  var window: MapWindow {
    let halfW = width / 2 / max(scale, 1e-9), halfH = height / 2 / max(scale, 1e-9)
    return MapWindow(
      minLat: MapMath.lat(y + halfH), maxLat: MapMath.lat(y - halfH),
      minLon: MapMath.lon(x - halfW), maxLon: MapMath.lon(x + halfW)
    )
  }

  /// Held on the map: the zoom stops at the world, and no edge of it comes inside the screen. A
  /// camera gone to garbage is the world again.
  func clamped() -> MapCamera {
    var c = self
    guard x.isFinite, y.isFinite, zoom.isFinite, zoom > 0 else {
      return MapCamera(width: width, height: height)
    }
    c.zoom = min(max(zoom, 1), MapMath.maxZoom)
    guard c.scale > 0 else { return c }
    func held(_ centre: Double, _ half: Double) -> Double {
      half >= MapMath.world / 2 ? MapMath.world / 2 : min(max(centre, half), MapMath.world - half)
    }
    c.x = held(x, width / 2 / c.scale)
    c.y = held(y, height / 2 / c.scale)
    return c
  }

  func panned(dx: Double, dy: Double) -> MapCamera {
    var c = self
    guard scale > 0 else { return c }
    c.x -= dx / scale
    c.y -= dy / scale
    return c.clamped()
  }

  /// Zoomed about a point of the screen, which stays where it is.
  func zoomed(by factor: Double, atX px: Double, y py: Double) -> MapCamera {
    guard scale > 0, factor.isFinite, factor > 0 else { return self }
    let wx = x + (px - width / 2) / scale, wy = y + (py - height / 2) / scale
    var c = self
    c.zoom = min(max(zoom * factor, 1), MapMath.maxZoom)
    c.x = wx - (px - width / 2) / c.scale
    c.y = wy - (py - height / 2) / c.scale
    return c.clamped()
  }

  func at(lat: Double, lon: Double, radiusKm: Double) -> MapCamera {
    var c = self
    c.x = MapMath.x(lon)
    c.y = MapMath.y(lat)
    c.zoom = MapMath.zoom(radiusKm: radiusKm, lat: lat)
    return c.clamped()
  }

  /// A stretch of ground framed with a margin, never closer than a street.
  func framing(minX: Double, minY: Double, maxX: Double, maxY: Double) -> MapCamera {
    var c = self
    c.x = (minX + maxX) / 2
    c.y = (minY + maxY) / 2
    c.zoom = min(max(MapMath.world / max(maxX - minX, maxY - minY, 0.02) * 0.7, 1), 40_000)
    return c.clamped()
  }

  /// How much the box aggregates the photos for this zoom.
  var detail: Int { zoom < 20 ? 0 : zoom < 200 ? 1 : zoom < 3000 ? 2 : 3 }
}

/// Little-endian reading with every offset checked: these bytes come off a network.
nonisolated struct TileReader {
  let bytes: [UInt8]
  private(set) var at = 0
  init(_ data: Data) { bytes = [UInt8](data) }

  mutating func u8() -> Int? {
    guard at < bytes.count else { return nil }
    defer { at += 1 }
    return Int(bytes[at])
  }

  mutating func u16() -> Int? {
    guard at + 2 <= bytes.count else { return nil }
    defer { at += 2 }
    return Int(bytes[at]) | Int(bytes[at + 1]) << 8
  }

  mutating func u32() -> Int? {
    guard let low = u16(), let high = u16() else { return nil }
    return low | high << 16
  }

  mutating func text(_ count: Int) -> String? {
    guard count >= 0, at + count <= bytes.count else { return nil }
    defer { at += count }
    return String(decoding: bytes[at..<at + count], as: UTF8.self)
  }

  /// `count` points as x, y, x, y…
  mutating func points(_ count: Int) -> [Int32]? {
    guard count >= 0, count <= (bytes.count - at) / 4 else { return nil }
    var out = [Int32](repeating: 0, count: 2 * count)
    for i in 0..<2 * count { out[i] = Int32(bytes[at + 2 * i]) | Int32(bytes[at + 2 * i + 1]) << 8 }
    at += 4 * count
    return out
  }
}

/// THE COAST, one degree at a time (the box's internal/landtiles): an index with a byte per cell,
/// and a tile of rings where the cell is coast. The box only cuts on whole degrees, so an edge
/// that runs along a cell's border is never coastline.
nonisolated enum LandTiles {
  static let q: Int32 = 65535
  static let columns = 360
  static let rows = 180
  static let coast: UInt8 = 1
  static let land: UInt8 = 2
  /// Zoomed in this far (points a map unit), the base world is coarser than a pixel on coasts.
  static let from = 60.0

  struct Tile: Sendable, Equatable {
    let x: Int
    let y: Int
    let rings: [[Int32]]
  }

  static func index(_ data: Data) -> [UInt8]? {
    var r = TileReader(data)
    guard r.u32() == 0x4C47_4931, data.count == 4 + columns * rows else { return nil }
    return Array(r.bytes[4...])
  }

  static func decode(_ data: Data) -> Tile? {
    var r = TileReader(data)
    guard r.u32() == 0x4C47_5431, let x = r.u16(), let y = r.u16(), let count = r.u32(),
          x < columns, y < rows, count <= data.count / 4
    else { return nil }
    var rings: [[Int32]] = []
    rings.reserveCapacity(count)
    for _ in 0..<count {
      guard let n = r.u32(), let points = r.points(n) else { return nil }
      rings.append(points)
    }
    return Tile(x: x, y: y, rings: rings)
  }

  static func borderEdge(_ ax: Int32, _ ay: Int32, _ bx: Int32, _ by: Int32) -> Bool {
    (ax == 0 && bx == 0) || (ax == q && bx == q) || (ay == 0 && by == 0) || (ay == q && by == q)
  }

  /// Distance filter that keeps every border vertex, so border runs stay border runs.
  static func simplify(_ r: [Int32], _ tolerance: Int32) -> [Int32] {
    if tolerance <= 0 || r.count < 8 { return r }
    var out = [r[0], r[1]]
    var lx = r[0], ly = r[1]
    for i in stride(from: 2, to: r.count, by: 2) {
      let x = r[i], y = r[i + 1]
      if x == 0 || x == q || y == 0 || y == q || abs(x - lx) >= tolerance || abs(y - ly) >= tolerance {
        out.append(x)
        out.append(y)
        lx = x
        ly = y
      }
    }
    return out.count >= 6 ? out : []
  }

  static let tolerances: [Int32] = [160, 16, 0]
  static func level(_ scale: Double) -> Int { scale < from * 10 ? 0 : scale < from * 100 ? 1 : 2 }

  static func cells(_ w: MapWindow, max: Int = 48) -> [Int] {
    grid(w, degrees: 1, columns: columns, rows: rows, max: max).map { $0.y * columns + $0.x }
  }

  static func grid(_ w: MapWindow, degrees: Double, columns: Int, rows: Int, max limit: Int) -> [(x: Int, y: Int)] {
    guard w.minLon.isFinite, w.maxLon.isFinite, w.minLat.isFinite, w.maxLat.isFinite else { return [] }
    func column(_ lon: Double) -> Int { min(max(Int(((lon + 180) / degrees).rounded(.down)), 0), columns - 1) }
    func row(_ lat: Double) -> Int { min(max(Int(((lat + 90) / degrees).rounded(.down)), 0), rows - 1) }
    let x0 = column(w.minLon), x1 = column(w.maxLon), y0 = row(w.minLat), y1 = row(w.maxLat)
    guard x0 <= x1, y0 <= y1, (x1 - x0 + 1) * (y1 - y0 + 1) <= limit else { return [] }
    return (y0...y1).flatMap { y in (x0...x1).map { ($0, y) } }
  }
}

/// THE ROADS AND THE WATER, in two grids (internal/roadtiles): the major roads per degree, every
/// street with its name per tenth of a degree. Class numbers are the box's: 1 motorway, 2 trunk,
/// 3 primary, 4 secondary, 5 tertiary, 6 residential, 7 service, 8 track, 9 path, 10 a lake or a
/// river's banks (a ring), 11 river, 12 canal, 13 stream.
nonisolated enum RoadTiles {
  static let major = LandTiles.from
  static let fine = LandTiles.from * 10
  static let named = LandTiles.from * 30
  static let fineColumns = 3600
  static let fineRows = 1800
  static let area = 10
  static let stream = 13

  struct Piece: Sendable, Equatable {
    let kind: Int
    let flags: Int
    let name: String
    let points: [Int32]
    var hole: Bool { flags & 16 != 0 }
  }

  struct Tile: Sendable, Equatable {
    let key: Key
    let pieces: [Piece]
  }

  struct Key: Hashable, Sendable {
    /// 1 the major roads (a degree), 0 the streets (a tenth).
    let level: Int
    let x: Int
    let y: Int
    var degrees: Double { level == 1 ? 1 : 0.1 }
    var lon: Double { Double(x) * degrees - 180 }
    var lat: Double { Double(y) * degrees - 90 }
  }

  struct Index: Sendable {
    private let majorCells: [UInt8]
    private let fineBits: [UInt8]

    init?(_ data: Data) {
      let majors = LandTiles.columns * LandTiles.rows, fines = fineColumns * fineRows / 8
      var r = TileReader(data)
      guard data.count == 4 + majors + fines, r.u32() == 0x3158_4C47 else { return nil }
      majorCells = Array(r.bytes[4..<4 + majors])
      fineBits = Array(r.bytes[(4 + majors)...])
    }

    func has(_ key: Key) -> Bool {
      if key.level == 1 { return majorCells[key.y * LandTiles.columns + key.x] != 0 }
      let k = key.y * fineColumns + key.x
      return fineBits[k >> 3] >> UInt8(k & 7) & 1 != 0
    }

    func keys(_ level: Int, _ w: MapWindow, max: Int = 48) -> [Key] {
      LandTiles.grid(
        w, degrees: level == 1 ? 1 : 0.1, columns: level == 1 ? LandTiles.columns : fineColumns,
        rows: level == 1 ? LandTiles.rows : fineRows, max: max
      ).map { Key(level: level, x: $0.x, y: $0.y) }.filter(has)
    }
  }

  static func decode(_ data: Data) -> Tile? {
    var r = TileReader(data)
    guard r.u32() == 0x3152_4C47, let level = r.u8(), level <= 1, let x = r.u16(), let y = r.u16(),
          let count = r.u32(), count <= data.count / 4,
          x < (level == 1 ? LandTiles.columns : fineColumns), y < (level == 1 ? LandTiles.rows : fineRows)
    else { return nil }
    var pieces: [Piece] = []
    pieces.reserveCapacity(count)
    for _ in 0..<count {
      guard let kind = r.u8(), let flags = r.u8() else { return nil }
      var name = ""
      if flags & 2 != 0 {
        guard let length = r.u16(), let text = r.text(length) else { return nil }
        name = text
      }
      guard let n = r.u16(), let points = r.points(n) else { return nil }
      pieces.append(Piece(kind: kind, flags: flags, name: name, points: points))
    }
    return Tile(key: Key(level: level, x: x, y: y), pieces: pieces)
  }

  /// Distance filter; the first and the last point always stay.
  static func simplify(_ r: [Int32], _ tolerance: Int32) -> [Int32] {
    if tolerance <= 0 || r.count <= 4 { return r }
    var out = [r[0], r[1]]
    var lx = r[0], ly = r[1]
    for i in stride(from: 2, to: r.count - 2, by: 2)
    where abs(r[i] - lx) >= tolerance || abs(r[i + 1] - ly) >= tolerance {
      lx = r[i]
      ly = r[i + 1]
      out.append(lx)
      out.append(ly)
    }
    return out + r[(r.count - 2)...]
  }

  static let tolerances: [Int32] = [120, 12, 0]
  static func level(_ scale: Double, tile: Int) -> Int {
    let base = tile == 1 ? major : fine
    return scale < base * 6 ? 0 : scale < base * 40 ? 1 : 2
  }

  /// The zoom each class comes in at: the closer the view, the more of them.
  static func minimum(_ kind: Int) -> Double {
    switch kind {
    case 1, 2: major
    case 3: major * 3
    case 4: fine
    case 5: fine * 2
    case 6: fine * 4
    case 7: fine * 10
    case 8: fine * 6
    case 9: fine * 8
    default: .infinity
    }
  }

  /// 0 where a class comes in (faint, thin, no casing), 1 two doublings later; nil before.
  static func emphasis(_ kind: Int, _ scale: Double) -> Double? {
    let from = minimum(kind)
    guard scale >= from else { return nil }
    return min(max(log(scale / from) / log(4), 0), 1)
  }

  static func showsWater(_ kind: Int, _ scale: Double) -> Bool {
    kind == stream ? scale >= minimum(6) : (area...stream).contains(kind) && scale >= major
  }

  static func showsName(_ kind: Int, _ scale: Double) -> Bool {
    scale >= named && scale >= minimum(kind) * 4
  }

  /// The tiles a view wants: the major roads, and the streets once close enough.
  static func wanted(_ index: Index, _ w: MapWindow, scale: Double) -> [Key] {
    guard scale >= major else { return [] }
    return index.keys(1, w) + (scale >= fine ? index.keys(0, w) : [])
  }
}

/// The landmass file is Natural Earth's GeoJSON, tens of megabytes: its rings are read straight
/// out of the bytes, with no tree built, and kept as a flat file the next open reads instead.
nonisolated enum WorldRings {
  /// One ring in map units, x, y, x, y…
  typealias Ring = [Float]

  static func scan(_ data: Data) -> [Ring] {
    data.withUnsafeBytes { raw in scan(raw.bindMemory(to: UInt8.self)) }
  }

  private static func scan(_ b: UnsafeBufferPointer<UInt8>) -> [Ring] {
    let quote = UInt8(ascii: "\""), slash = UInt8(ascii: "\\"), open = UInt8(ascii: "["), close = UInt8(ascii: "]")
    let comma = UInt8(ascii: ","), minus = UInt8(ascii: "-"), zero = UInt8(ascii: "0"), nine = UInt8(ascii: "9")
    var out: [Ring] = []
    var ring: Ring = []
    var depth = 0, ringDepth = -1, i = 0
    let n = b.count
    func blank(_ c: UInt8) -> Bool { c == 32 || c == 10 || c == 13 || c == 9 }
    func flush() {
      if ring.count >= 6 { out.append(ring) }
      ring.removeAll(keepingCapacity: true)
    }
    func number(_ start: Int) -> (Double, Int) {
      var j = start
      let negative = j < n && b[j] == minus
      if negative { j += 1 }
      var value = 0.0
      while j < n, b[j] >= zero, b[j] <= nine {
        value = value * 10 + Double(b[j] - zero)
        j += 1
      }
      if j < n, b[j] == UInt8(ascii: ".") {
        j += 1
        var scale = 0.1
        while j < n, b[j] >= zero, b[j] <= nine {
          value += Double(b[j] - zero) * scale
          scale *= 0.1
          j += 1
        }
      }
      if j < n, b[j] == UInt8(ascii: "e") || b[j] == UInt8(ascii: "E") {
        j += 1
        var down = false
        if j < n, b[j] == minus || b[j] == UInt8(ascii: "+") {
          down = b[j] == minus
          j += 1
        }
        var power = 0
        while j < n, b[j] >= zero, b[j] <= nine {
          power = min(power * 10 + Int(b[j] - zero), 400)
          j += 1
        }
        value *= pow(10, Double(down ? -power : power))
      }
      return (negative ? -value : value, j)
    }
    while i < n {
      let c = b[i]
      if c == quote {
        i += 1
        while i < n, b[i] != quote { i += b[i] == slash ? 2 : 1 }
        i += 1
      } else if c == open {
        depth += 1
        var j = i + 1
        while j < n, blank(b[j]) { j += 1 }
        guard j < n, b[j] == minus || (b[j] >= zero && b[j] <= nine) else {
          i += 1
          continue
        }
        // a position, [lon, lat, …]: the array holding positions is a ring
        if ringDepth != depth - 1 {
          flush()
          ringDepth = depth - 1
        }
        let lon = number(j)
        j = lon.1
        while j < n, b[j] != comma, b[j] != close { j += 1 }
        var lat = 0.0
        if j < n, b[j] == comma {
          j += 1
          while j < n, blank(b[j]) { j += 1 }
          (lat, j) = number(j)
        }
        while j < n, b[j] != close { j += 1 }
        ring.append(Float(MapMath.x(lon.0)))
        ring.append(Float(MapMath.y(lat)))
        depth -= 1
        i = j + 1
      } else if c == close {
        if depth == ringDepth {
          flush()
          ringDepth = -1
        }
        depth -= 1
        i += 1
      } else {
        i += 1
      }
    }
    flush()
    return out
  }

  /// Rings that fall below a triangle at this tolerance go: a dot nobody can see.
  static func simplify(_ r: Ring, _ tolerance: Float) -> Ring? {
    guard r.count >= 6 else { return nil }
    if tolerance <= 0 { return r }
    var out = [r[0], r[1]]
    var lx = r[0], ly = r[1]
    for i in stride(from: 2, to: r.count, by: 2) where abs(r[i] - lx) >= tolerance || abs(r[i + 1] - ly) >= tolerance {
      lx = r[i]
      ly = r[i + 1]
      out.append(lx)
      out.append(ly)
    }
    return out.count >= 6 ? out : nil
  }

  private static let magic: UInt32 = 0x4C47_5732 // this app's own file, not the box's

  static func pack(_ rings: [Ring]) -> Data {
    var data = Data(capacity: 8 + rings.reduce(0) { $0 + 4 + $1.count * 4 })
    func put(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    put(magic)
    put(UInt32(rings.count))
    for ring in rings {
      put(UInt32(ring.count))
      ring.withUnsafeBytes { data.append(contentsOf: $0) }
    }
    return data
  }

  static func unpack(_ data: Data) -> [Ring]? {
    data.withUnsafeBytes { raw -> [Ring]? in
      var at = 0
      func u32() -> Int? {
        guard at + 4 <= raw.count else { return nil }
        defer { at += 4 }
        return Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: at, as: UInt32.self)))
      }
      guard u32() == Int(magic), let count = u32(), count <= raw.count / 4 else { return nil }
      var rings: [Ring] = []
      rings.reserveCapacity(count)
      for _ in 0..<count {
        guard let n = u32(), n <= (raw.count - at) / 4 else { return nil }
        rings.append(Ring(unsafeUninitializedCapacity: n) { buffer, used in
          UnsafeMutableRawBufferPointer(buffer).copyMemory(from: UnsafeRawBufferPointer(rebasing: raw[at..<at + n * 4]))
          used = n
        })
        at += n * 4
      }
      return rings
    }
  }

  static let tolerances: [Float] = [0.5, 0.05, 0]
  static func level(_ scale: Double) -> Int { scale < 1 ? 0 : scale < 10 ? 1 : 2 }
}
