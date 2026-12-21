import CoreGraphics
import CoreText
import Foundation

/// The base of the map as a picture, and the camera it was drawn at. Every frame after that moves
/// and scales the picture; it is drawn again when the camera has settled or left its margin.
nonisolated struct MapPicture: @unchecked Sendable { // a CGImage never changes once made
  let image: CGImage
  let camera: MapCamera
  /// In points: the view and a quarter of it on every side.
  let width: Double
  let height: Double
}

/// Draws the sea, the land, the water, the roads and their names, off the main actor. It holds
/// the tiles it was given as ready paths, the ones used longest ago leaving first.
actor MapRenderer {
  private nonisolated struct Shape {
    let path: CGPath
    let bounds: CGRect
  }

  private nonisolated struct Land {
    var fills: [CGPath]
    var coasts: [CGPath]
  }

  private nonisolated struct RoadName {
    let name: String
    let kind: Int
    let ax: Double
    let ay: Double
    let bx: Double
    let by: Double
    /// Map units.
    let length: Double
  }

  private nonisolated final class Road {
    let tile: RoadTiles.Tile
    let names: [RoadName]
    var levels: [Int: [Int: CGPath]] = [:]
    init(tile: RoadTiles.Tile, names: [RoadName]) {
      self.tile = tile
      self.names = names
    }
  }

  private var world: [[Shape]] = []
  private var landIndex: [UInt8]?
  private var lands: [Int: Land] = [:]
  private var landOrder: [Int] = []
  private var roads: [RoadTiles.Key: Road] = [:]
  private var roadOrder: [RoadTiles.Key] = []

  var hasWorld: Bool { !world.isEmpty }

  func setWorld(_ rings: [WorldRings.Ring]) {
    world = WorldRings.tolerances.map { tolerance in
      rings.compactMap { ring in
        guard let r = WorldRings.simplify(ring, tolerance) else { return nil }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: Double(r[0]), y: Double(r[1])))
        for i in stride(from: 2, to: r.count, by: 2) { path.addLine(to: CGPoint(x: Double(r[i]), y: Double(r[i + 1]))) }
        path.closeSubpath()
        return Shape(path: path, bounds: path.boundingBoxOfPath)
      }
    }
  }

  func setLandIndex(_ index: [UInt8]) { landIndex = index }
  func hasLand(_ cell: Int) -> Bool { lands[cell] != nil }
  func hasRoad(_ key: RoadTiles.Key) -> Bool { roads[key] != nil }

  /// False when the bytes are not a tile.
  func addLand(_ data: Data) -> Bool {
    guard let tile = LandTiles.decode(data) else { return false }
    let lon = Double(tile.x) - 180, lat = Double(tile.y) - 90, q = Double(LandTiles.q)
    func at(_ r: [Int32], _ i: Int) -> CGPoint {
      CGPoint(x: MapMath.x(lon + Double(r[2 * i]) / q), y: MapMath.y(lat + Double(r[2 * i + 1]) / q))
    }
    var land = Land(fills: [], coasts: [])
    for tolerance in LandTiles.tolerances {
      let fill = CGMutablePath(), coast = CGMutablePath()
      for raw in tile.rings {
        let r = LandTiles.simplify(raw, tolerance)
        let n = r.count / 2
        guard n >= 3 else { continue }
        fill.move(to: at(r, 0))
        for i in 1..<n { fill.addLine(to: at(r, i)) }
        fill.closeSubpath()
        var drawing = false
        for i in 0..<n {
          let j = (i + 1) % n
          if LandTiles.borderEdge(r[2 * i], r[2 * i + 1], r[2 * j], r[2 * j + 1]) {
            drawing = false
            continue
          }
          if !drawing { coast.move(to: at(r, i)) }
          coast.addLine(to: at(r, j))
          drawing = true
        }
      }
      land.fills.append(fill)
      land.coasts.append(coast)
    }
    let cell = tile.y * LandTiles.columns + tile.x
    lands[cell] = land
    landOrder.removeAll { $0 == cell }
    landOrder.append(cell)
    if landOrder.count > 50 { lands[landOrder.removeFirst()] = nil }
    return true
  }

  func addRoad(_ data: Data) -> Bool {
    guard let tile = RoadTiles.decode(data) else { return false }
    let step = tile.key.degrees / Double(LandTiles.q)
    func x(_ v: Int32) -> Double { MapMath.x(tile.key.lon + Double(v) * step) }
    func y(_ v: Int32) -> Double { MapMath.y(tile.key.lat + Double(v) * step) }
    var names: [RoadName] = []
    for piece in tile.pieces where !piece.name.isEmpty && !piece.hole && piece.points.count >= 4 {
      let p = piece.points
      if piece.kind == RoadTiles.area {
        // a lake's name sits in its middle, and its width says whether the name fits
        let xs = stride(from: 0, to: p.count, by: 2).map { p[$0] }, ys = stride(from: 1, to: p.count, by: 2).map { p[$0] }
        guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { continue }
        let middle = y(y0 + (y1 - y0) / 2)
        names.append(RoadName(name: piece.name, kind: piece.kind, ax: x(x0), ay: middle, bx: x(x1), by: middle, length: x(x1) - x(x0)))
      } else {
        var length = 0.0
        for i in stride(from: 0, to: p.count - 2, by: 2) { length += hypot(x(p[i + 2]) - x(p[i]), y(p[i + 3]) - y(p[i + 1])) }
        let m = (p.count / 2 - 1) / 2
        names.append(RoadName(
          name: piece.name, kind: piece.kind, ax: x(p[2 * m]), ay: y(p[2 * m + 1]),
          bx: x(p[2 * m + 2]), by: y(p[2 * m + 3]), length: length
        ))
      }
    }
    roads[tile.key] = Road(tile: tile, names: names.sorted { $0.kind < $1.kind })
    roadOrder.removeAll { $0 == tile.key }
    roadOrder.append(tile.key)
    if roadOrder.count > 110 { roads[roadOrder.removeFirst()] = nil }
    return true
  }

  /// One path a class at a level of detail, made when that level is first wanted.
  private func paths(_ road: Road, _ level: Int) -> [Int: CGPath] {
    if let made = road.levels[level] { return made }
    let tile = road.tile, tolerance = RoadTiles.tolerances[level]
    let step = tile.key.degrees / Double(LandTiles.q)
    var out: [Int: CGMutablePath] = [:]
    for piece in tile.pieces {
      let area = piece.kind == RoadTiles.area
      // a ring keeps its shape at every level: a lake cut to a sliver is worse than none
      let r = RoadTiles.simplify(piece.points, area ? tolerance / 4 : tolerance)
      guard r.count >= (area ? 6 : 4) else { continue }
      let path = out[piece.kind] ?? CGMutablePath()
      out[piece.kind] = path
      for i in stride(from: 0, to: r.count, by: 2) {
        let point = CGPoint(x: MapMath.x(tile.key.lon + Double(r[i]) * step), y: MapMath.y(tile.key.lat + Double(r[i + 1]) * step))
        if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
      }
      if area { path.closeSubpath() }
    }
    road.levels[level] = out
    return out
  }

  // MARK: Drawing

  private static func colour(_ hex: UInt32, _ alpha: Double = 1) -> CGColor {
    CGColor(
      srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255,
      alpha: alpha
    )
  }

  static let sea: UInt32 = 0x0A1620
  private static let ground: UInt32 = 0x16211A
  private static let coastline: UInt32 = 0x1A8000
  private static let shore: UInt32 = 0x1E3A4A
  private static let river: UInt32 = 0x2E5F7A
  /// Fill, casing, width in points, dashed. Greys: amber is the trail's.
  private static let roadStyle: [Int: (fill: UInt32, casing: UInt32, width: Double, dashed: Bool)] = [
    1: (0xB4ADA0, 0x3E3A34, 2.6, false), 2: (0xA8A296, 0x3A3731, 2.3, false), 3: (0x9C9A8E, 0x36362F, 2, false),
    4: (0x8E8E84, 0x32332C, 1.7, false), 5: (0x80827A, 0x2E302A, 1.4, false), 6: (0x6F736C, 0x2A2D28, 1.1, false),
    7: (0x60645E, 0x262925, 0.8, false), 8: (0x6A5E4A, 0x27221D, 0.8, true), 9: (0x5C6A5C, 0x223022, 0.7, true),
  ]

  func draw(_ camera: MapCamera, pixels: Double, roadKeys: [RoadTiles.Key]) -> MapPicture? {
    let scale = camera.scale
    guard scale > 0, scale.isFinite else { return nil }
    let width = (camera.width * 1.5).rounded(), height = (camera.height * 1.5).rounded()
    guard width * pixels < 8192, height * pixels < 8192,
          let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
            data: nil, width: Int(width * pixels), height: Int(height * pixels), bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
          )
    else { return nil }
    // down the page, in points
    context.translateBy(x: 0, y: height * pixels)
    context.scaleBy(x: pixels, y: -pixels)
    context.setFillColor(Self.colour(Self.sea))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setLineCap(.round)
    context.setLineJoin(.round)

    let view = CGRect(
      x: camera.x - width / 2 / scale, y: camera.y - height / 2 / scale, width: width / scale, height: height / scale
    )
    context.saveGState()
    context.scaleBy(x: scale, y: scale)
    context.translateBy(x: -view.minX, y: -view.minY)
    drawLand(context, view: view, scale: scale)
    let tiles = roadKeys.compactMap { roads[$0] }
    drawWater(context, tiles, scale: scale)
    drawRoads(context, tiles, scale: scale)
    context.restoreGState()
    if scale >= RoadTiles.named { drawNames(context, tiles, view: view, scale: scale, size: CGSize(width: width, height: height)) }
    return context.makeImage().map { MapPicture(image: $0, camera: camera, width: width, height: height) }
  }

  private func drawWorld(_ context: CGContext, _ view: CGRect, _ scale: Double) {
    guard !world.isEmpty else { return }
    context.setFillColor(Self.colour(Self.ground))
    context.setStrokeColor(Self.colour(Self.coastline))
    context.setLineWidth(0.8 / scale)
    for shape in world[WorldRings.level(scale)] where shape.bounds.intersects(view) {
      context.addPath(shape.path)
      context.drawPath(using: .fillStroke)
    }
  }

  private func drawLand(_ context: CGContext, view: CGRect, scale: Double) {
    let window = MapWindow(
      minLat: MapMath.lat(view.maxY), maxLat: MapMath.lat(view.minY), minLon: MapMath.lon(view.minX), maxLon: MapMath.lon(view.maxX)
    )
    let cells = scale >= LandTiles.from ? LandTiles.cells(window, max: 80) : []
    guard let landIndex, !cells.isEmpty else {
      drawWorld(context, view, scale)
      return
    }
    let level = LandTiles.level(scale)
    for cell in cells {
      let lon = Double(cell % LandTiles.columns) - 180, lat = Double(cell / LandTiles.columns) - 90
      let top = MapMath.y(lat + 1)
      let box = CGRect(x: MapMath.x(lon), y: top, width: MapMath.world / 360, height: MapMath.y(lat) - top)
      switch landIndex[cell] {
      case LandTiles.land:
        context.setFillColor(Self.colour(Self.ground))
        context.fill(box.insetBy(dx: -0.3 / scale, dy: -0.3 / scale)) // no seam between two solid cells
      case LandTiles.coast:
        if let land = lands[cell] {
          context.setFillColor(Self.colour(Self.ground))
          context.addPath(land.fills[level])
          context.fillPath()
          context.setStrokeColor(Self.colour(Self.coastline))
          context.setLineWidth(0.8 / scale)
          context.addPath(land.coasts[level])
          context.strokePath()
        } else {
          context.saveGState()
          context.clip(to: box)
          drawWorld(context, view.intersection(box), scale)
          context.restoreGState()
        }
      default: break
      }
    }
  }

  private func drawWater(_ context: CGContext, _ tiles: [Road], scale: Double) {
    // the street tiles hold all of the water, the major ones the larger part of it
    let from = scale >= RoadTiles.fine ? 0 : 1
    for road in tiles where road.tile.key.level == from {
      let made = paths(road, RoadTiles.level(scale, tile: from))
      // lines first, areas over them: a wide river is both, and the line would run down its middle
      context.setStrokeColor(Self.colour(Self.river))
      for kind in 11...13 {
        guard RoadTiles.showsWater(kind, scale), let path = made[kind] else { continue }
        context.setLineWidth((kind == 11 ? 1.6 : kind == 12 ? 1.1 : 0.7) / scale)
        context.addPath(path)
        context.strokePath()
      }
      if let path = made[RoadTiles.area] {
        context.setFillColor(Self.colour(Self.sea))
        context.addPath(path)
        context.fillPath(using: .evenOdd)
        context.setStrokeColor(Self.colour(Self.shore))
        context.setLineWidth(0.7 / scale)
        context.addPath(path)
        context.strokePath()
      }
    }
  }

  private func drawRoads(_ context: CGContext, _ tiles: [Road], scale: Double) {
    for casing in [true, false] {
      for kind in stride(from: 9, through: 1, by: -1) {
        guard let emphasis = RoadTiles.emphasis(kind, scale), let style = Self.roadStyle[kind], !casing || emphasis > 0 else { continue }
        let line = style.width * (0.55 + 0.45 * emphasis)
        context.setStrokeColor(Self.colour(casing ? style.casing : style.fill, casing ? emphasis : 0.4 + 0.6 * emphasis))
        context.setLineWidth((casing ? line + 1.3 : line) / scale)
        context.setLineDash(phase: 0, lengths: style.dashed && !casing ? [4 / scale, 3 / scale] : [])
        for road in tiles where road.tile.key.level == 1 || kind > 4 { // the major tile drew the rest
          guard let path = paths(road, RoadTiles.level(scale, tile: road.tile.key.level))[kind] else { continue }
          context.addPath(path)
          context.strokePath()
        }
      }
    }
    context.setLineDash(phase: 0, lengths: [])
  }

  private func drawNames(_ context: CGContext, _ tiles: [Road], view: CGRect, scale: Double, size: CGSize) {
    let font = CTFontCreateWithName("Menlo-Regular" as CFString, 10, nil)
    var claimed: [CGRect] = []
    for road in tiles where road.tile.key.level == 0 {
      for name in road.names {
        let water = name.kind >= RoadTiles.area
        guard water ? name.kind != RoadTiles.stream && RoadTiles.showsWater(name.kind, scale) : RoadTiles.showsName(name.kind, scale) else { continue }
        let ax = (name.ax - view.minX) * scale, ay = (name.ay - view.minY) * scale
        let bx = (name.bx - view.minX) * scale, by = (name.by - view.minY) * scale
        let middle = CGPoint(x: (ax + bx) / 2, y: (ay + by) / 2)
        guard CGRect(origin: .zero, size: size).contains(middle), name.length * scale >= 50 else { continue }
        func line(_ colour: CGColor, halo: Bool) -> CTLine {
          var attributes: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: colour]
          if halo {
            attributes[kCTStrokeWidthAttributeName] = 30
            attributes[kCTStrokeColorAttributeName] = colour
          }
          return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, name.name as CFString, attributes as CFDictionary))
        }
        let text = line(Self.colour(water ? 0x6FA3C0 : 0xE0E0D8), halo: false)
        let length = CTLineGetTypographicBounds(text, nil, nil, nil)
        guard name.length * scale >= length else { continue }
        let place = CGRect(x: middle.x - length / 2 - 4, y: middle.y - 10, width: length + 8, height: 20)
        guard !claimed.contains(where: { $0.intersects(place) }) else { continue }
        claimed.append(place)
        var angle = name.kind == RoadTiles.area ? 0 : atan2(by - ay, bx - ax)
        if angle > .pi / 2 { angle -= .pi } else if angle < -.pi / 2 { angle += .pi }
        context.saveGState()
        context.translateBy(x: middle.x, y: middle.y)
        context.rotate(by: angle)
        context.scaleBy(x: 1, y: -1) // text is drawn up the page
        context.textMatrix = .identity
        for one in [line(Self.colour(Self.sea, 0.85), halo: true), text] {
          context.textPosition = CGPoint(x: -length / 2, y: 3)
          CTLineDraw(one, context)
        }
        context.restoreGState()
        if claimed.count >= 80 { return }
      }
    }
  }
}
