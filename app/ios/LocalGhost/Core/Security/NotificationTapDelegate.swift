import UserNotifications

/// Hears a tap on one of the box's notifications and shows them while the app is open.
nonisolated final class NotificationTapDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
  static let shared = NotificationTapDelegate()

  func userNotificationCenter(
    _: UNUserNotificationCenter, didReceive response: UNNotificationResponse
  ) async {
    let info = response.notification.request.content.userInfo
    let link = NotificationLink.resolve(
      info["link"] as? String ?? "", service: info["service"] as? String ?? "", kind: info["kind"] as? String ?? ""
    )
    await NotificationTaps.shared.tapped(link)
  }

  func userNotificationCenter(
    _: UNUserNotificationCenter, willPresent _: UNNotification
  ) async -> UNNotificationPresentationOptions { [.banner, .list] }
}
