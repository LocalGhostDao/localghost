import SwiftUI
import UserNotifications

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
      sessions: KeychainSessionStore(),
      file: InstallMark.file
    )
    // what an earlier build wrote unlocked-only becomes readable after the first unlock, once
    KeychainMigration.run()
    // before launch finishes, as iOS requires: the notification check and the background sync
    BackgroundTasks.register()
    // a tap on a notification may be what launched the app: heard before launch ends
    UNUserNotificationCenter.current().delegate = NotificationTapDelegate.shared
    // a significant move relaunches the app: the trail must be listening before launch ends
    TrailRecorder.shared.resume()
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
