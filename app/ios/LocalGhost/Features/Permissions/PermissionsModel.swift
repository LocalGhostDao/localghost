import AVFoundation
import Photos
import CoreLocation
import Foundation
import Observation
import UIKit

nonisolated enum AppPermission: String, CaseIterable, Identifiable, Sendable {
  case camera
  case location
  case photos
  case localNetwork

  var id: Self { self }
  var title: String {
    switch self {
    case .camera: "Camera"
    case .location: "Location while using the app"
    case .photos: "Photos and videos"
    case .localNetwork: "Local network"
    }
  }
  var reason: String {
    switch self {
    case .camera: "Scan the enrolment QR on your box. Camera images are not sent to the box or saved."
    case .location: "Ask your box for weather near you, to roughly a kilometre. Coordinates stay in memory and go only to your box. The location trail is separate, off until you turn it on in SYNC."
    case .photos: "Send your photos and videos to your box, exactly as shot, when you tap Send in SYNC. They go nowhere else."
    case .localNetwork: "Reach your paired box on your network. iOS asks when a local connection needs it."
    }
  }
}

nonisolated enum PermissionAccess: Equatable, Sendable {
  case notAsked
  case allowed
  case approximate
  /// Photos: only the ones the person chose.
  case chosen
  case denied
  case restricted
  case unavailable
  case systemSettings

  var label: String {
    switch self {
    case .notAsked: "Not asked"
    case .allowed: "Allowed"
    case .approximate: "Allowed · approximate"
    case .chosen: "Allowed · chosen photos"
    case .denied: "Denied"
    case .restricted: "Restricted"
    case .unavailable: "Unavailable"
    case .systemSettings: "Managed by iOS"
    }
  }
  var action: String? {
    switch self {
    case .notAsked: "Allow"
    case .denied, .allowed, .approximate, .chosen, .systemSettings: "Open app settings"
    case .restricted, .unavailable: nil
    }
  }

  static func camera(_ status: AVAuthorizationStatus, available: Bool) -> Self {
    if status == .restricted { return .restricted }
    guard available else { return .unavailable }
    switch status {
    case .notDetermined: return .notAsked
    case .authorized: return .allowed
    case .denied: return .denied
    case .restricted: return .restricted
    @unknown default: return .restricted
    }
  }

  static func photos(_ status: PHAuthorizationStatus) -> Self {
    switch status {
    case .notDetermined: .notAsked
    case .authorized: .allowed
    case .limited: .chosen
    case .denied: .denied
    case .restricted: .restricted
    @unknown default: .restricted
    }
  }

  static func location(_ status: CLAuthorizationStatus, accuracy: CLAccuracyAuthorization) -> Self {
    switch status {
    case .notDetermined: return .notAsked
    case .authorizedAlways, .authorizedWhenInUse:
      return accuracy == .reducedAccuracy ? .approximate : .allowed
    case .denied: return .denied
    case .restricted: return .restricted
    @unknown default: return .restricted
    }
  }
}

/// Closures keep permission routing testable without displaying an OS prompt in tests.
struct PermissionClient {
  let status: @MainActor (AppPermission) -> PermissionAccess
  let request: @MainActor (AppPermission) async -> Void
  let openSettings: @MainActor () async -> Bool

  static func live(location: HomeLocationSource) -> Self {
    Self(
      status: { permission in
        switch permission {
        case .camera:
          return .camera(AVCaptureDevice.authorizationStatus(for: .video),
                         available: UIImagePickerController.isSourceTypeAvailable(.camera))
        case .location:
          return .location(location.authorizationStatus, accuracy: location.accuracyAuthorization)
        case .photos:
          return .photos(PHPhotoLibrary.authorizationStatus(for: .readWrite))
        case .localNetwork:
          // A successful box request is not an OS permission query. Do not infer this grant.
          return .systemSettings
        }
      },
      request: { permission in
        switch permission {
        case .camera: _ = await AVCaptureDevice.requestAccess(for: .video)
        case .location: location.requestPermission()
        case .photos: _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        case .localNetwork: break
        }
      },
      openSettings: {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return false }
        return await UIApplication.shared.open(url)
      }
    )
  }
}

@MainActor
@Observable
final class PermissionsModel {
  private let client: PermissionClient
  private var revision = 0
  private(set) var asking: AppPermission?
  private(set) var errorMessage: String?

  init(client: PermissionClient) { self.client = client }

  func access(for permission: AppPermission) -> PermissionAccess {
    _ = revision
    return client.status(permission)
  }

  func refresh() { revision += 1 }

  func perform(_ permission: AppPermission) async {
    guard asking == nil else { return }
    let access = access(for: permission)
    guard access.action != nil else { return }
    asking = permission
    errorMessage = nil
    defer { asking = nil; refresh() }
    if access == .notAsked {
      await client.request(permission)
    } else {
      await openSettings()
    }
  }

  func openSettings() async {
    if !(await client.openSettings()) {
      errorMessage = "App settings could not open. Open Settings on this iPhone and choose LocalGhost."
    }
  }
}
