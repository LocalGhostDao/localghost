import Foundation
import Testing
@testable import LocalGhost

@MainActor
struct BackgroundTests {
  private let batch = """
    {"available":true,"notifications":[
      {"id":4,"service":"ghost.watchd","kind":"alert","title":"framed went down","body":"restarted","created":1}
    ]}
    """

  @Test
  func aCheckShowsWhatTheBoxHasNotPushedYet() async {
    let box = CannedBox(["GET /v1/notifications": batch])
    var shown: [Int64] = []
    let ok = await BackgroundCheck.run(enabled: true, client: { box }, post: { shown += $0.map(\.id) })
    #expect(ok)
    #expect(shown == [4])
  }

  @Test
  func switchedOffItAsksNothing() async {
    let box = CannedBox(["GET /v1/notifications": batch])
    var shown = 0
    let ok = await BackgroundCheck.run(enabled: false, client: { box }, post: { shown += $0.count })
    #expect(ok)
    #expect(shown == 0)
    #expect(box.calls.isEmpty)
  }

  @Test
  func aBoxThatLooksDownShowsNothing() async {
    let box = CannedBox()
    box.fail("GET /v1/notifications", with: BoxChannelError.appearsDown)
    var shown = 0
    let ok = await BackgroundCheck.run(enabled: true, client: { box }, post: { shown += $0.count })
    #expect(!ok)
    #expect(shown == 0)
  }

  @Test
  func noSessionMeansNoClient() {
    let session = MemorySessionStore(BoxSession(token: "t", expiresAt: Date(timeIntervalSince1970: 100)))
    #expect(throws: BoxChannelError.self) {
      _ = try HeadlessBox.client(
        credentials: MemoryCredentialStore(EnrolmentFixture.credentials(tag: "k")),
        keyring: RecordingKeyring(), sessions: session, now: Date(timeIntervalSince1970: 1_000)
      )
    }
  }

  @Test
  func turningNotificationsOnAsksIOSAndARefusalLeavesThemOff() async throws {
    let suite = "localghost-background-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var scheduled = 0
    var answer = false
    let model = BackgroundModel(defaults: defaults, askToNotify: { answer }, schedule: { scheduled += 1 })
    await model.setNotify(true)
    #expect(!model.notify)
    #expect(model.message != nil)
    #expect(scheduled == 0)
    answer = true
    await model.setNotify(true)
    #expect(model.notify)
    #expect(defaults.bool(forKey: BackgroundModel.notifyKey))
    model.setSync(true)
    #expect(defaults.bool(forKey: BackgroundModel.syncKey))
    #expect(scheduled == 2)
    #expect(BackgroundModel(defaults: defaults, askToNotify: { true }, schedule: {}).sync)
  }
}
