import Foundation
import Security

/// THE KEYCHAIN, READABLE AFTER THE FIRST UNLOCK. Until 20 December 2026 every item this app
/// kept (the enrolment, the session, the device key and its certificate) was readable only while
/// the iPhone was unlocked, so nothing could reach the box from the background. Vlad chose
/// after-first-unlock, this device only: readable once the phone has been unlocked after it
/// started, still never in a backup or on another device. New items are written that way; this
/// moves the ones an earlier build wrote, once.
///
/// A key made in the Secure Enclave carries its access control for good and cannot be moved: it
/// stays unlocked-only until the daily key renewal replaces it with one made the new way.
nonisolated enum KeychainMigration {
  static let doneKey = "keychain.after-first-unlock"

  static let services = ["ai.localghost.app.credentials", "ai.localghost.app.session"]

  /// Moves what it can, once per install. Answers how many items were moved.
  @discardableResult
  static func run(defaults: UserDefaults = .standard, services: [String] = services, keysAndCertificates: Bool = true) -> Int {
    guard !defaults.bool(forKey: doneKey) else { return 0 }
    var moved = 0
    for service in services {
      moved += relax([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service])
    }
    if keysAndCertificates {
      moved += relax([kSecClass as String: kSecClassKey])
      moved += relax([kSecClass as String: kSecClassCertificate])
    }
    defaults.set(true, forKey: doneKey)
    return moved
  }

  /// Each matching item, one at a time by its persistent reference, so one that cannot move (an
  /// enclave key) does not stop the rest.
  static func relax(_ match: [String: Any]) -> Int {
    var query = match
    query[kSecMatchLimit as String] = kSecMatchLimitAll
    query[kSecReturnPersistentRef as String] = true
    query[kSecReturnAttributes as String] = true
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
          let items = result as? [[String: Any]]
    else { return 0 }
    var moved = 0
    for item in items {
      guard let ref = item[kSecValuePersistentRef as String] as? Data else { continue }
      if (item[kSecAttrAccessible as String] as? String) == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String) {
        continue
      }
      if item[kSecAttrTokenID as String] != nil { continue } // in the Secure Enclave: cannot move
      let status = SecItemUpdate(
        [kSecValuePersistentRef as String: ref] as CFDictionary,
        [kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly] as CFDictionary
      )
      if status == errSecSuccess { moved += 1 }
    }
    return moved
  }

  /// What an item's accessibility is now, for the tests and for a look by hand.
  static func accessibility(service: String) -> String? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecReturnAttributes as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
          let attributes = result as? [String: Any]
    else { return nil }
    return attributes[kSecAttrAccessible as String] as? String
  }
}
