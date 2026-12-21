import Foundation
import Testing
@testable import LocalGhost

@MainActor
struct HealthStatsTests {
  private func points(_ values: [(String, Double)]) -> [HealthPoint] { values.map { HealthPoint(day: $0.0, value: $0.1) } }

  @Test
  func numbersReadAsAndroids() {
    #expect(HealthText.format("steps", 15909) == "15,909")
    #expect(HealthText.format("sleep_minutes", 432) == "7h12m")
    #expect(HealthText.format("resting_hr", 61.4) == "61 bpm")
    #expect(HealthText.format("spo2_pct", 97) == "97%")
    #expect(HealthText.delta("sleep_minutes", -20) == "−0h20m")
    #expect(HealthText.delta("weight_kg", 0.3) == "+0.3 kg")
    #expect(HealthText.delta("steps", 0) == "±0")
  }

  @Test
  func summariesTrendsAndWeeks() {
    let days = points([("2026-12-07", 100), ("2026-12-08", 200), ("2026-12-14", 400), ("2026-12-15", 200)])
    let summary = HealthText.summary(days)
    #expect(summary?.median == 200)
    #expect(summary?.maxDay == "2026-12-14")
    #expect(HealthText.trend(days, today: "2026-12-15", days: 7) == "last 7 days +100% on the 7 before")
    let week = HealthText.week("steps", days, today: "2026-12-15")
    #expect(week?.line == "600 this week · 300 last week · +100%")
    #expect(HealthText.glance([week!]) == "steps +100%")
    #expect(HealthText.week("steps", points([("2026-12-15", 1)]), today: "2026-12-15") == nil)
    #expect(HealthText.weekdayMeans(days)[0] == 250)
    #expect(HealthText.weekdayLine("steps", HealthText.weekdayMeans(days)) == "most on Mondays (250), least on Tuesdays (200)")
    #expect(HealthText.months(points([("2026-10-01", 2), ("2026-10-02", 4), ("2026-11-01", 5)])).map(\.mean) == [3, 5])
    #expect(HealthText.monthShort("2026-10") == "Oct 26")
    #expect(HealthText.efficiency(total: 400, awake: 40) == 90)
    #expect(HealthText.efficiency(total: 400, awake: nil) == nil)
    #expect(HealthText.tileLine("steps", summary!, today: "2026-12-15") == "today so far")
  }

  @Test
  func theModelCutsItsWindowsAndOpensADay() async {
    let day = "2026-12-20"
    let bounds = DayWords.bounds(day)
    let box = CannedBox([
      "GET /v1/health/stats?days=3660": """
        {"series":[{"metric":"hr_avg","days":["2026-12-20"],"values":[61]},
                   {"metric":"calories","days":["2026-12-20"],"values":[1564]},
                   {"metric":"steps","days":["2026-01-01","2026-12-19","2026-12-20"],"values":[9,100,300]},
                   {"metric":"floors","days":null,"values":null}]}
        """,
      "GET /v1/health/day?day=\(day)&from=\(bounds.from)&to=\(bounds.to)":
        #"{"day":{"day":"2026-12-20","metrics":{"steps":300,"hr_avg":61},"samples":[[1797760000,52],[1797763600,134.0]]}}"#,
    ])
    let now = Date(timeIntervalSince1970: 1_797_768_000)
    let model = HealthStatsModel(client: { box }, now: { now })
    await model.refresh()
    #expect(model.series.map(\.metric) == ["steps", "hr_avg"])
    #expect(model.windowDays == ["2026-12-19", "2026-12-20"])
    #expect(model.mean30("steps") == 200)
    await model.open(day: day)
    #expect(model.detail?.metrics?["steps"] == 300)
    #expect(model.detail?.samples?.map(\.bpm) == [52, 134])
    #expect(model.neighbour(-1) == "2026-12-19")
    #expect(model.neighbour(1) == nil)
    model.back()
    #expect(model.day == nil)
  }
}
