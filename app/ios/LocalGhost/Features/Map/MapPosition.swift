@preconcurrency import CoreLocation
import Observation

nonisolated struct MapFix: Sendable, Equatable {
  let lat: Double
  let lon: Double
  /// Metres; 0 when unknown.
  let accuracy: Double
  let ts: Int64
}

/// Where the iPhone is while the map is open. It asks for nothing: without permission the map
/// has no "you" on it. The fixes stay in memory and go nowhere.
@MainActor
@Observable
final class MapPosition: NSObject, CLLocationManagerDelegate {
  private(set) var fix: MapFix?
  @ObservationIgnored private let manager = CLLocationManager()

  override init() {
    super.init()
    manager.delegate = self
    manager.desiredAccuracy = kCLLocationAccuracyBest
    manager.distanceFilter = 10
  }

  private var allowed: Bool { [.authorizedAlways, .authorizedWhenInUse].contains(manager.authorizationStatus) }

  func start() {
    guard allowed else { return }
    if fix == nil, let last = manager.location { keep(last) }
    manager.startUpdatingLocation()
  }

  func stop() { manager.stopUpdatingLocation() }

  private func keep(_ location: CLLocation) {
    guard location.horizontalAccuracy >= 0,
          MapMath.valid(lat: location.coordinate.latitude, lon: location.coordinate.longitude) else { return }
    fix = MapFix(
      lat: location.coordinate.latitude, lon: location.coordinate.longitude, accuracy: location.horizontalAccuracy,
      ts: Int64(location.timestamp.timeIntervalSince1970)
    )
  }

  func locationManager(_: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    if let last = locations.last { keep(last) }
  }

  func locationManager(_: CLLocationManager, didFailWithError _: Error) {}
}
