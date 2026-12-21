@preconcurrency import CoreLocation
import Foundation
import Observation

// THE LOCATION TRAIL, as the Android app's LocationLog: where this iPhone has been, kept on the
// phone until the box has it (`/v1/locations`, a batch of {ts, lat, lon} under this iPhone's own
// source name, which the box keys every point on, so a batch sent twice is absorbed). Off until
// the person turns it on. iOS wakes the app when the phone has moved a fair way (about half a
// kilometre) and when it arrives at or leaves a place, so the trail costs little battery and is
// coarse between stops. It needs location "Always"; with "While Using" it records only while the
// app is open. The points wait in a file readable after the first unlock and go to the box from
// SYNC and from the background check.

nonisolated struct TrailPoint: Codable, Sendable, Equatable {
  let ts: Int64
  let lat: Double
  let lon: Double
}

/// The points not yet on the box, one JSON line each.
@MainActor
final class TrailStore {
  private let file: URL

  init(file: URL = TrailStore.defaultFile) {
    self.file = file
  }

  nonisolated static var defaultFile: URL {
    let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("LocalGhost", isDirectory: true)
    return folder.appendingPathComponent("trail.jsonl")
  }

  func append(_ points: [TrailPoint]) {
    guard !points.isEmpty else { return }
    let encoder = JSONEncoder()
    var text = ""
    for point in points {
      guard let line = try? encoder.encode(point) else { continue }
      text += String(decoding: line, as: UTF8.self) + "\n"
    }
    let folder = file.deletingLastPathComponent()
    try? FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true,
      attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
    )
    keepOutOfBackups()
    if let handle = try? FileHandle(forWritingTo: file) {
      defer { try? handle.close() }
      _ = try? handle.seekToEnd()
      try? handle.write(contentsOf: Data(text.utf8))
    } else {
      try? Data(text.utf8).write(to: file, options: [.completeFileProtectionUntilFirstUserAuthentication])
    }
  }

  /// Application Support goes into the iPhone's backup, iCloud's included, unless a folder says
  /// otherwise: until 21 December 2026 the points waiting for the box were copied to Apple with
  /// it. The mark is on the folder, so it holds for a file made again.
  func keepOutOfBackups() {
    var folder = file.deletingLastPathComponent()
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? folder.setResourceValues(values)
  }

  func pending() -> [TrailPoint] {
    guard let data = try? Data(contentsOf: file) else { return [] }
    let decoder = JSONDecoder()
    return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap {
      try? decoder.decode(TrailPoint.self, from: Data($0.utf8))
    }
  }

  /// Drops the first `count` points, the ones the box now has.
  func drop(_ count: Int) {
    let rest = Array(pending().dropFirst(count))
    try? FileManager.default.removeItem(at: file)
    append(rest)
  }

  func clear() {
    try? FileManager.default.removeItem(at: file)
  }

  /// Points the person deleted on the map: they must not reach the box after it let them go.
  func forget(_ clocks: Set<Int64>) {
    let all = pending()
    let rest = all.filter { !clocks.contains($0.ts) }
    guard rest.count != all.count else { return }
    clear()
    append(rest)
  }
}

private nonisolated struct TrailBatch: Encodable, Sendable {
  let source: String
  let points: [TrailPoint]
}

private nonisolated struct TrailAnswer: Decodable, Sendable {}

extension BoxRequesting {
  func sendTrail(source: String, points: [TrailPoint]) async throws {
    let _: TrailAnswer = try await postJSON("/v1/locations", body: TrailBatch(source: source, points: points))
  }
}

@MainActor
enum TrailUploader {
  /// What one batch carries at most (the box takes far more; Android sends 4000).
  static let batch = 4000

  /// Sends what waits, a batch at a time, dropping each once the box has it. Answers how many went.
  @discardableResult
  static func flush(store: TrailStore, source: String, client: () throws -> any BoxRequesting) async -> Int {
    var sent = 0
    while true {
      let waiting = store.pending()
      if waiting.isEmpty { return sent }
      let chunk = Array(waiting.prefix(batch))
      do {
        try await client().sendTrail(source: source, points: chunk)
      } catch {
        return sent // kept for the next time
      }
      store.drop(chunk.count)
      sent += chunk.count
    }
  }

  /// "iphone-" and eight characters made once per install: the box keys points on (ts, source).
  static func source(defaults: UserDefaults = .standard) -> String {
    if let known = defaults.string(forKey: "trail.source") { return known }
    let made = "iphone-" + UUID().uuidString.lowercased().prefix(8)
    defaults.set(made, forKey: "trail.source")
    return made
  }
}

/// The recorder: iOS's significant changes and visits, into the store.
@MainActor
@Observable
final class TrailRecorder: NSObject, CLLocationManagerDelegate {
  nonisolated static let enabledKey = "settings.location-trail"

  private(set) var enabled: Bool
  private(set) var authorization: CLAuthorizationStatus = .notDetermined
  private(set) var waiting = 0
  private(set) var line: String?

  @ObservationIgnored private let manager = CLLocationManager()
  @ObservationIgnored private let store: TrailStore
  @ObservationIgnored private let defaults: UserDefaults

  /// The one recorder: iOS relaunches the app for a significant change and hands it to whichever
  /// manager is monitoring when launch finishes.
  static let shared = TrailRecorder()

  init(store: TrailStore = TrailStore(), defaults: UserDefaults = .standard) {
    self.store = store
    self.defaults = defaults
    enabled = defaults.bool(forKey: Self.enabledKey)
    super.init()
    manager.delegate = self
    store.keepOutOfBackups() // what an earlier build left unmarked
    authorization = manager.authorizationStatus
    waiting = store.pending().count
  }

  /// At launch: monitoring again if the person left it on.
  func resume() {
    if enabled { startMonitoring() }
  }

  func setEnabled(_ on: Bool) {
    enabled = on
    defaults.set(on, forKey: Self.enabledKey)
    if on {
      if manager.authorizationStatus == .notDetermined || manager.authorizationStatus == .authorizedWhenInUse {
        manager.requestAlwaysAuthorization()
      }
      startMonitoring()
    } else {
      manager.stopMonitoringSignificantLocationChanges()
      manager.stopMonitoringVisits()
    }
  }

  /// What this iPhone holds that the box has not taken, for the map.
  var points: [TrailPoint] { store.pending() }

  func forget(_ clocks: Set<Int64>) {
    store.forget(clocks)
    waiting = store.pending().count
  }

  /// The box is being forgotten: recording stops, the points that waited for it go, and so does
  /// the name they were sent under. The next box is not sent the last one's trail.
  func forget() {
    setEnabled(false)
    store.clear()
    defaults.removeObject(forKey: "trail.source")
    waiting = 0
    line = nil
  }

  func send(client: () throws -> any BoxRequesting) async {
    let sent = await TrailUploader.flush(store: store, source: TrailUploader.source(defaults: defaults), client: client)
    waiting = store.pending().count
    line = waiting == 0 ? "> the box has the trail (\(sent) points sent)" : "The trail did not all go: \(waiting) points wait for the next time."
  }

  private func startMonitoring() {
    guard CLLocationManager.significantLocationChangeMonitoringAvailable() else {
      line = "This iPhone cannot watch for significant moves."
      return
    }
    manager.startMonitoringSignificantLocationChanges()
    manager.startMonitoringVisits()
  }

  private func keep(_ points: [TrailPoint]) {
    guard enabled else { return }
    store.append(points)
    waiting = store.pending().count
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    authorization = manager.authorizationStatus
  }

  func locationManager(_: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    keep(locations.filter { $0.horizontalAccuracy >= 0 }.map {
      TrailPoint(ts: Int64($0.timestamp.timeIntervalSince1970), lat: $0.coordinate.latitude, lon: $0.coordinate.longitude)
    })
  }

  func locationManager(_: CLLocationManager, didVisit visit: CLVisit) {
    // an arrival and a departure, each a point where the person stayed
    var points: [TrailPoint] = []
    for date in [visit.arrivalDate, visit.departureDate] where date != .distantPast && date != .distantFuture {
      points.append(TrailPoint(ts: Int64(date.timeIntervalSince1970), lat: visit.coordinate.latitude, lon: visit.coordinate.longitude))
    }
    keep(points)
  }

  func locationManager(_: CLLocationManager, didFailWithError _: Error) {}
}
