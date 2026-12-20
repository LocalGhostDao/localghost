import Foundation
import Testing
@testable import LocalGhost

@MainActor
struct HealthTests {
  private var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/London")!
    return calendar
  }

  private func at(_ text: String) -> Date {
    let formatter = ISO8601DateFormatter()
    return formatter.date(from: text)!
  }

  @Test
  func aNightBelongsToTheDayItEndsAndOverlapsCountOnce() {
    let stretches = [
      // the watch and the phone wrote the same night
      SleepStretch(start: at("2026-12-19T23:00:00Z"), end: at("2026-12-20T07:00:00Z"), stage: .asleep),
      SleepStretch(start: at("2026-12-20T01:00:00Z"), end: at("2026-12-20T03:00:00Z"), stage: .deep),
      SleepStretch(start: at("2026-12-20T03:00:00Z"), end: at("2026-12-20T03:30:00Z"), stage: .awake),
      SleepStretch(start: at("2026-12-20T03:30:00Z"), end: at("2026-12-20T05:00:00Z"), stage: .rem),
    ]
    let days = HealthDays.sleep(stretches, calendar: calendar)
    #expect(days.keys.sorted() == ["2026-12-20"])
    #expect(days["2026-12-20"]?["sleep_minutes"] == 480)
    #expect(days["2026-12-20"]?["sleep_deep_minutes"] == 120)
    #expect(days["2026-12-20"]?["sleep_awake_minutes"] == 30)
    #expect(days["2026-12-20"]?["sleep_rem_minutes"] == 90)
    #expect(days["2026-12-20"]?["sleep_light_minutes"] == nil)
  }

  @Test
  func partsMergeIntoDaysOldestFirst() {
    let batch = HealthDays.batch([
      ["2026-12-20": ["steps": 900]],
      ["2026-12-19": ["steps": 12000], "2026-12-20": ["hr_avg": 61]],
    ])
    #expect(batch.days.map(\.day) == ["2026-12-19", "2026-12-20"])
    #expect(batch.days[1].metrics == ["steps": 900, "hr_avg": 61])
  }

  @Test
  func sendsTheLastThirtyDaysAndSaysWhatTheBoxTook() async {
    var asked: (Date, Date)?
    let health = HealthClient(
      available: { true }, needsAsking: { false }, ask: {},
      read: { from, to in
        asked = (from, to)
        return HealthBatch(days: [HealthDay(day: "2026-12-20", metrics: ["steps": 5000])])
      }
    )
    let box = CannedBox(["POST /v1/health/upload": #"{"days":1,"metrics":1}"#])
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let model = HealthModel(client: { box }, health: health, now: { now })
    await model.send()
    #expect(asked?.1 == now)
    #expect(asked?.0 == now.addingTimeInterval(-29 * 86400))
    #expect(box.calls.first?.body == #"{"days":[{"day":"2026-12-20","metrics":{"steps":5000}}]}"#)
    #expect(model.line == "> the box took 1 days of Health")
  }

  @Test
  func nothingReadSendsNothing() async {
    let health = HealthClient(available: { true }, needsAsking: { false }, ask: {}, read: { _, _ in HealthBatch(days: []) })
    let box = CannedBox()
    let model = HealthModel(client: { box }, health: health)
    await model.send()
    #expect(box.calls.isEmpty)
    #expect(model.line?.hasPrefix("Health had nothing") == true)
  }
}
