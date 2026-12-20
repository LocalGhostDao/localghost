import Foundation
import LocalAuthentication
import Observation

// THE APP LOCK: Face ID, Touch ID or the iPhone's passcode in front of everything after enrolment,
// as Android's gate (MainActivity.passBiometric, security/AuthGate). It opens when the app comes
// up and closes when the app goes to the background. The box PIN is a separate door, on the box:
// this one only decides whether the person holding this iPhone now may use the app.

/// What iOS said when asked to check the person holding the iPhone.
nonisolated enum DeviceAuthOutcome: Equatable, Sendable {
  case passed
  /// The person, the app or iOS cancelled the prompt. No message: trying again is one tap.
  case cancelled
  case failed(String)
  /// The iPhone has no passcode, so there is nothing for iOS to check.
  case noDeviceLock
}

/// What the gate asks of iOS. Closures so the tests never show a system prompt.
struct DeviceAuthenticator {
  /// "Face ID", "Touch ID", "Optic ID" or "your passcode", for the gate's words.
  let methodName: @MainActor () -> String
  let authenticate: @MainActor (_ reason: String) async -> DeviceAuthOutcome

  static let live = DeviceAuthenticator(
    methodName: { LiveDeviceAuth.methodName() },
    authenticate: { reason in await LiveDeviceAuth.evaluate(reason: reason) }
  )
}

/// LocalAuthentication, kept off the main actor: its reply comes on a queue of its own.
nonisolated enum LiveDeviceAuth {
  /// Android lets an unlock of the phone itself count for 10 seconds (AppLock's key window), so
  /// unlocking the phone straight onto the app asks nothing more. Biometric unlocks of the iPhone
  /// within the same 10 seconds count here.
  static let reuseSeconds: TimeInterval = 10

  static func methodName() -> String {
    let context = LAContext()
    _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    switch context.biometryType {
    case .faceID: return "Face ID"
    case .touchID: return "Touch ID"
    case .opticID: return "Optic ID"
    default: return "your passcode"
    }
  }

  static func evaluate(reason: String) async -> DeviceAuthOutcome {
    let context = LAContext()
    context.touchIDAuthenticationAllowableReuseDuration = reuseSeconds
    var problem: NSError?
    // deviceOwnerAuthentication: biometrics first, the iPhone's passcode when they fail, are
    // locked out or are not set up. Never the app's own secret.
    guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem) else {
      return outcome(problem)
    }
    return await withCheckedContinuation { (done: CheckedContinuation<DeviceAuthOutcome, Never>) in
      context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { @Sendable passed, error in
        done.resume(returning: passed ? .passed : outcome(error))
      }
    }
  }

  static func outcome(_ error: Error?) -> DeviceAuthOutcome {
    guard let error, let code = LAError.Code(rawValue: (error as NSError).code) else {
      return .failed(error?.localizedDescription ?? "iOS did not confirm it was you. Try again.")
    }
    switch code {
    case .userCancel, .appCancel, .systemCancel, .userFallback:
      return .cancelled
    case .passcodeNotSet:
      return .noDeviceLock
    case .biometryLockout:
      return .failed("Face ID or Touch ID is locked after too many tries. Unlock the iPhone with its passcode, then try again.")
    default:
      return .failed(error.localizedDescription)
    }
  }
}

@MainActor
@Observable
final class AppLockModel {
  enum State: Equatable {
    case locked
    case checking
    case open
  }

  private(set) var state: State = .locked
  private(set) var message: String?
  /// The iPhone has no passcode: the gate cannot tell who is holding it, so the box PIN is asked
  /// every time the app opens instead (Android's fallback to the PIN screen).
  private(set) var noDeviceLock = false
  private(set) var methodName: String

  @ObservationIgnored private let authenticator: DeviceAuthenticator
  /// Runs before the gate opens on an iPhone with no passcode: the caller drops the box session
  /// so what is behind the gate is the box PIN, never an open session.
  @ObservationIgnored private let openingWithoutDeviceLock: @MainActor () -> Void
  /// Changes at every lock. An answer that comes back for an earlier prompt opens nothing.
  @ObservationIgnored private var attempt = UUID()
  /// One automatic prompt each time the app comes back (Android's autoPrompted). After a cancel
  /// the gate waits for its button: a prompt that came straight back would never let go.
  @ObservationIgnored private(set) var autoPrompted = false

  static let reason = "Open LocalGhost"

  init(
    authenticator: DeviceAuthenticator = .live,
    openingWithoutDeviceLock: @escaping @MainActor () -> Void = {}
  ) {
    self.authenticator = authenticator
    self.openingWithoutDeviceLock = openingWithoutDeviceLock
    methodName = authenticator.methodName()
  }

  var isOpen: Bool { state == .open }

  /// The app went to the background: close, and void any prompt still on its way.
  func lock() {
    attempt = UUID()
    state = .locked
    message = nil
    autoPrompted = false
  }

  /// The gate is on screen and the app is active: ask once without a tap.
  func promptIfDue() async {
    guard state == .locked, !autoPrompted else { return }
    autoPrompted = true
    await unlock()
  }

  func unlock() async {
    guard state == .locked else { return }
    let mine = UUID()
    attempt = mine
    state = .checking
    message = nil
    methodName = authenticator.methodName()
    let outcome = await authenticator.authenticate(Self.reason)
    guard attempt == mine else { return }
    switch outcome {
    case .passed:
      noDeviceLock = false
      state = .open
    case .noDeviceLock:
      noDeviceLock = true
      openingWithoutDeviceLock()
      state = .open
    case .cancelled:
      state = .locked
    case .failed(let why):
      state = .locked
      message = why
    }
  }
}
