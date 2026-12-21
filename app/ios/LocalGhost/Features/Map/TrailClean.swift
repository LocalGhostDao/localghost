import Foundation

/// Glitches in the trail: the twin of the box's framed/clean.go and Android's TrailClean, rule for
/// rule and number for number, so a day drawn from this iPhone's own points agrees with the day
/// the box hands back. Every fix is kept in the spool; this is only the view.
///
///  1. a hop faster than anything a person rides is dropped.
///  2. a hop faster than road or rail that comes back within a few points and a short time is a
///     spike. A flight does not come back.
///  3. a lone point reached and left at car speed between walking pace is a spike.
///  4. two or three fixes far away and close together, reached and left the same way, are the
///     phone on a distant cell tower, not a trip.
nonisolated enum TrailClean {
  private static let minJump = 300.0
  private static let maxSpeed = 350.0
  private static let fastSpeed = 90.0
  private static let loneLeg = 12.0
  private static let slow = 4.0
  private static let returnFraction = 0.34
  private static let returnPoints = 8
  private static let returnSeconds: Int64 = 5400
  private static let excursionMin = 3000.0
  private static let excursionSpread = 2000.0
  private static let excursionPoints = 3

  static func clean(_ points: [TrailPoint]) -> (kept: [TrailPoint], dropped: Int) {
    guard points.count >= 2 else { return (points, 0) }
    // stable: equal seconds keep their order
    let sorted = points.enumerated().sorted { ($0.element.ts, $0.offset) < ($1.element.ts, $1.offset) }.map(\.element)
    var kept = [sorted[0]]
    var dropped = 0
    var i = 1
    while i < sorted.count {
      let a = kept[kept.count - 1], p = sorted[i]
      let d = metres(a, p)
      if d >= minJump {
        let v = speed(a, p, d)
        if v > maxSpeed {
          dropped += 1
          i += 1
          continue
        }
        if v > fastSpeed, let j = returns(sorted, i, a, d) {
          dropped += j - i
          i = j
          continue
        }
        if i + 1 < sorted.count, v > loneLeg {
          let n = sorted[i + 1]
          let back = metres(p, n)
          if back >= minJump, speed(p, n, back) > loneLeg, metres(a, n) <= d * returnFraction,
             slowBefore(kept), slowAfter(sorted, i + 1) {
            dropped += 1
            i += 1
            continue
          }
        }
        if v > loneLeg, d >= excursionMin, slowBefore(kept), let j = excursion(sorted, i, a, d) {
          dropped += j - i
          i = j
          continue
        }
      }
      kept.append(p)
      i += 1
    }
    return (kept, dropped)
  }

  private static func excursion(_ pts: [TrailPoint], _ i: Int, _ a: TrailPoint, _ d: Double) -> Int? {
    var k = i + 1
    while k < pts.count, k <= i + excursionPoints {
      let q = pts[k]
      if q.ts - a.ts > returnSeconds { return nil }
      if metres(a, q) <= d * returnFraction {
        let back = metres(pts[k - 1], q)
        return back < excursionMin || speed(pts[k - 1], q, back) <= loneLeg || !slowAfter(pts, k) ? nil : k
      }
      if metres(pts[i], q) > excursionSpread { return nil }
      k += 1
    }
    return nil
  }

  private static func returns(_ pts: [TrailPoint], _ i: Int, _ a: TrailPoint, _ d: Double) -> Int? {
    var j = i + 1
    while j < pts.count, j <= i + returnPoints {
      if pts[j].ts - pts[i].ts > returnSeconds { return nil }
      if metres(a, pts[j]) <= d * returnFraction { return j }
      j += 1
    }
    return nil
  }

  private static func slowBefore(_ kept: [TrailPoint]) -> Bool {
    guard kept.count >= 2 else { return true }
    return slowHop(kept[kept.count - 2], kept[kept.count - 1])
  }

  private static func slowAfter(_ pts: [TrailPoint], _ k: Int) -> Bool {
    k + 1 >= pts.count || slowHop(pts[k], pts[k + 1])
  }

  private static func slowHop(_ a: TrailPoint, _ b: TrailPoint) -> Bool {
    let d = metres(a, b)
    return d < minJump || speed(a, b, d) <= slow
  }

  private static func speed(_ a: TrailPoint, _ b: TrailPoint, _ d: Double) -> Double {
    b.ts <= a.ts ? .infinity : d / Double(b.ts - a.ts)
  }

  /// Great-circle metres on a 6371 km sphere, the box's formula.
  static func metres(_ a: TrailPoint, _ b: TrailPoint) -> Double {
    let la1 = a.lat * .pi / 180, la2 = b.lat * .pi / 180
    let dla = la2 - la1, dlo = (b.lon - a.lon) * .pi / 180
    let h = sin(dla / 2) * sin(dla / 2) + cos(la1) * cos(la2) * sin(dlo / 2) * sin(dlo / 2)
    return 2 * 6_371_000 * asin(min(1, h.squareRoot()))
  }

  /// The distance over a day's points; jitter under fifteen metres is not counted.
  static func distance(_ points: [TrailPoint]) -> Double {
    zip(points, points.dropFirst()).map { metres($0, $1) }.filter { $0 >= 15 }.reduce(0, +)
  }
}
