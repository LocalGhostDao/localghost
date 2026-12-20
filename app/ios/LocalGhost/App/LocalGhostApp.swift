import SwiftUI

@main
@MainActor
struct LocalGhostApp: App {
  @State private var theme = GhostTheme()

  init() {
    // before anything reads the Keychain: what an earlier install left there goes (InstallMark)
    InstallMark.clearLeftovers(
      defaults: .standard,
      credentials: KeychainCredentialStore(),
      keyring: KeychainDeviceKeyring(),
      sessions: KeychainSessionStore()
    )
    // what an earlier build wrote unlocked-only becomes readable after the first unlock, once
    KeychainMigration.run()
  }

  var body: some Scene {
    WindowGroup {
      RootView()
        .environment(theme)
        .preferredColorScheme(.dark)
        .tint(theme.accent)
    }
  }
}
