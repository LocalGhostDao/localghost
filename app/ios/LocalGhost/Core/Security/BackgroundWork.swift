import BackgroundTasks
import Foundation
import Observation
import UserNotifications

// WORK WHILE THE APP IS NOT OPEN, as the Android app's PollWorker: iOS wakes the app now and
// then (it decides when, from how the phone is used) to ask the box for new notifications and
// show them, and, when the phone is idle, to send new photos and videos. Both are the person's
// choice, off until they are turned on, and both need the session the last unlock left: when it
// has ended (two days) nothing happens until the box is opened again. The Keychain is readable
// after the first unlock for this (KeychainMigration).

/// The two switches and what iOS has been asked to schedule.
@MainActor
@Observable
final class BackgroundModel {
  nonisolated static let notifyKey = "settings.notify-on-phone"
  nonisolated static let syncKey = "settings.sync-in-background"

  /// Show the box's notifications on this iPhone, checked in the background.
  private(set) var notify: Bool
  /// Send new photos and videos in the background, when iOS lets it.
  private(set) var sync: Bool
  private(set) var message: String?

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let askToNotify: @MainActor () async -> Bool
  @ObservationIgnored private let schedule: @MainActor () -> Void

  init(
    defaults: UserDefaults = .standard,
    askToNotify: @escaping @MainActor () async -> Bool = { await LocalNotifications.ask() },
    schedule: @escaping @MainActor () -> Void = { BackgroundTasks.schedule() }
  ) {
    self.defaults = defaults
    self.askToNotify = askToNotify
    self.schedule = schedule
    notify = defaults.bool(forKey: Self.notifyKey)
    sync = defaults.bool(forKey: Self.syncKey)
  }

  /// Turning notifications on asks iOS first; a refusal leaves them off and says where to change it.
  func setNotify(_ on: Bool) async {
    message = nil
    if on, !(await askToNotify()) {
      notify = false
      defaults.set(false, forKey: Self.notifyKey)
      message = "iOS will not show LocalGhost's notifications. Allow them in Settings › LocalGhost › Notifications."
      return
    }
    notify = on
    defaults.set(on, forKey: Self.notifyKey)
    schedule()
  }

  /// The box is being forgotten: both switches go back to off, and what its notifications said
  /// leaves the iPhone's notification list.
  static func forget(
    defaults: UserDefaults = .standard,
    clearShown: @MainActor () -> Void = { LocalNotifications.clearShown() },
    schedule: @MainActor () -> Void = { BackgroundTasks.schedule() }
  ) {
    defaults.removeObject(forKey: notifyKey)
    defaults.removeObject(forKey: syncKey)
    clearShown()
    schedule()
  }

  func setSync(_ on: Bool) {
    sync = on
    defaults.set(on, forKey: Self.syncKey)
    schedule()
  }
}

/// The box as the background reaches it: the stored enrolment, key and session, no screen.
@MainActor
enum HeadlessBox {
  static func client(
    credentials: any CredentialStoring = KeychainCredentialStore(),
    keyring: any DeviceKeyring = KeychainDeviceKeyring(),
    sessions: any SessionStoring = KeychainSessionStore(),
    now: Date = Date()
  ) throws -> any BoxRequesting {
    guard let enrolment = try credentials.load(), let tag = enrolment.keyTag else {
      throw BoxChannelError.notEnrolled
    }
    guard let session = sessions.load(), session.isValid(at: now) else {
      throw BoxChannelError.appearsDown
    }
    return try BoxClient(
      baseURL: enrolment.baseURL,
      fingerprint: enrolment.certificateFingerprint,
      identity: keyring.identity(tag: tag),
      token: session.token
    )
  }
}

private nonisolated struct PushBatch: Decodable, Sendable {
  let notifications: [BoxNotification]?
}

extension BoxRequesting {
  /// What the box has not yet pushed to this iPhone (the push cursor is per device, and moves).
  func pendingNotifications() async throws -> [BoxNotification] {
    let batch: PushBatch = try await getJSON("/v1/notifications")
    return batch.notifications ?? []
  }
}

/// One background check: the box's new notifications, shown. True when the box answered.
@MainActor
enum BackgroundCheck {
  static func run(
    enabled: Bool,
    client: @MainActor () throws -> any BoxRequesting,
    post: @MainActor ([BoxNotification]) async -> Void
  ) async -> Bool {
    guard enabled else { return true }
    do {
      let items = try await client().pendingNotifications()
      if !items.isEmpty { await post(items) }
      return true
    } catch {
      // a box that is locked, muted or out of reach looks the same: nothing to show
      return false
    }
  }
}

/// iOS's notifications, asked for and posted off the main actor.
nonisolated enum LocalNotifications {
  static func ask() async -> Bool {
    await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
      UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { @Sendable granted, _ in
        done.resume(returning: granted)
      }
    }
  }

  static func clearShown() {
    UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
  }

  /// Each notification as the box wrote it, grouped by the daemon that said it. iOS hides the
  /// words on a locked screen unless the person chose otherwise (Settings › Notifications ›
  /// Show Previews).
  static func post(_ items: [BoxNotification]) async {
    for item in items {
      let content = UNMutableNotificationContent()
      content.title = item.title.isEmpty ? "LocalGhost" : item.title
      content.subtitle = item.source
      content.body = item.body
      content.threadIdentifier = item.service
      content.sound = .default
      content.userInfo = ["link": item.link, "service": item.service, "kind": item.kind]
      let request = UNNotificationRequest(identifier: "box-\(item.id)", content: content, trigger: nil)
      await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        UNUserNotificationCenter.current().add(request) { @Sendable _ in done.resume() }
      }
    }
  }
}

/// The two tasks iOS runs for the app, registered at launch and asked for when it leaves the
/// screen. Off the main actor: iOS calls them on a queue of its own.
nonisolated enum BackgroundTasks {
  static let checkID = "ai.localghost.app.check"
  static let syncID = "ai.localghost.app.sync"

  /// The task as it is handed over, to finish it from the main actor.
  private final class Handle: @unchecked Sendable {
    let task: BGTask
    init(_ task: BGTask) { self.task = task }
  }

  static func register() {
    BGTaskScheduler.shared.register(forTaskWithIdentifier: checkID, using: nil) { @Sendable task in
      let handle = Handle(task)
      let work = Task { @MainActor in
        let ok = await BackgroundCheck.run(
          enabled: UserDefaults.standard.bool(forKey: BackgroundModel.notifyKey),
          client: { try HeadlessBox.client() },
          post: { await LocalNotifications.post($0) }
        )
        // before the trail is sent: its newest point says which country this is now
        await GlanceKeeper.refresh(
          client: { try HeadlessBox.client() }, moved: TrailRecorder.shared.points.max { $0.ts < $1.ts }
        )
        // the trail's waiting points go on the same wake
        if UserDefaults.standard.bool(forKey: TrailRecorder.enabledKey) {
          await TrailRecorder.shared.send(client: { try HeadlessBox.client() })
        }
        schedule()
        handle.task.setTaskCompleted(success: ok)
      }
      task.expirationHandler = { work.cancel() }
    }
    BGTaskScheduler.shared.register(forTaskWithIdentifier: syncID, using: nil) { @Sendable task in
      let handle = Handle(task)
      let work = Task { @MainActor in
        var ok = true
        if UserDefaults.standard.bool(forKey: BackgroundModel.syncKey) {
          let model = PhotoSyncModel(client: { try HeadlessBox.client() })
          await model.run()
          ok = model.phase == .done
        }
        schedule()
        handle.task.setTaskCompleted(success: ok)
      }
      task.expirationHandler = { work.cancel() }
    }
  }

  /// Asks iOS for the next of each switched-on task. iOS decides when; the simulator never runs
  /// them (submitting there fails, and that is ignored).
  static func schedule(defaults: UserDefaults = .standard, now: Date = Date()) {
    if defaults.bool(forKey: BackgroundModel.notifyKey) || defaults.bool(forKey: TrailRecorder.enabledKey)
      || defaults.bool(forKey: GlanceKeeper.placedKey)
    {
      let check = BGAppRefreshTaskRequest(identifier: checkID)
      check.earliestBeginDate = now.addingTimeInterval(15 * 60)
      try? BGTaskScheduler.shared.submit(check)
    } else {
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: checkID)
    }
    if defaults.bool(forKey: BackgroundModel.syncKey) {
      let sync = BGProcessingTaskRequest(identifier: syncID)
      sync.requiresNetworkConnectivity = true
      sync.requiresExternalPower = false
      sync.earliestBeginDate = now.addingTimeInterval(60 * 60)
      try? BGTaskScheduler.shared.submit(sync)
    } else {
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: syncID)
    }
  }
}
