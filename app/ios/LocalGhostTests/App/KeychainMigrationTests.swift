import Foundation
import Security
import Testing
@testable import LocalGhost

@MainActor
struct KeychainMigrationTests {
  @Test
  func anItemWrittenUnlockedOnlyIsMovedOnceAndNewOnesAreWrittenTheNewWay() throws {
    let service = "ai.localghost.tests.migration.\(UUID().uuidString)"
    let suite = "localghost-migration-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer {
      SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
      defaults.removePersistentDomain(forName: suite)
    }
    let add: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: "old",
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      kSecValueData as String: Data("x".utf8),
    ]
    #expect(SecItemAdd(add as CFDictionary, nil) == errSecSuccess)
    #expect(KeychainMigration.accessibility(service: service) == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)

    let moved = KeychainMigration.run(defaults: defaults, services: [service], keysAndCertificates: false)
    #expect(moved == 1)
    #expect(KeychainMigration.accessibility(service: service) == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    // once only
    #expect(KeychainMigration.run(defaults: defaults, services: [service], keysAndCertificates: false) == 0)
  }

  @Test
  func theSessionIsWrittenReadableAfterTheFirstUnlock() throws {
    let service = "ai.localghost.tests.session.\(UUID().uuidString)"
    let store = KeychainSessionStore(service: service)
    defer { try? store.clear() }
    try store.save(BoxSession(token: "t", expiresAt: Date().addingTimeInterval(60)))
    #expect(KeychainMigration.accessibility(service: service) == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
  }
}
