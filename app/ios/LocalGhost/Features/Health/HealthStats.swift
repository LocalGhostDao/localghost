import Foundation
import Observation

nonisolated struct HealthPoint: Sendable, Equatable {
  let day: String
  let value: Double
}

/// One metric's days, oldest first (`/v1/health/stats`).
nonisolated struct HealthSeries: Decodable, Sendable, Equatable, Identifiable {
  let metric: String
  let points: [HealthPoint]
  var id: String { metric }

  private enum CodingKeys: String, CodingKey { case metric, days, values }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    metric = try values.decode(String.self, forKey: .metric)
    let days = try values.decodeIfPresent([String].self, forKey: .days) ?? []
    let numbers = try values.decodeIfPresent([Double].self, forKey: .values) ?? []
    points = zip(days, numbers).map { HealthPoint(day: $0, value: $1) }
  }

  init(metric: String, points: [HealthPoint]) {
    self.metric = metric
    self.points = points
  }

  func since(_ day: String) -> [HealthPoint] { day.isEmpty ? points : points.filter { $0.day >= day } }
}

nonisolated struct HeartSample: Decodable, Sendable, Equatable {
  let at: Int64
  let bpm: Double

  init(from decoder: Decoder) throws {
    var values = try decoder.unkeyedContainer()
    at = Int64(try values.decode(Double.self))
    bpm = try values.decode(Double.self)
  }

  init(at: Int64, bpm: Double) {
    self.at = at
    self.bpm = bpm
  }
}

/// One day as the box holds it: its numbers and the heart rate's five-minute readings.
nonisolated struct HealthDayDetail: Decodable, Sendable, Equatable {
  let metrics: [String: Double]?
  let samples: [HeartSample]?
}

private nonisolated struct SeriesList: Decodable, Sendable { let series: [HealthSeries]? }
private nonisolated struct DayDetailAnswer: Decodable, Sendable { let day: HealthDayDetail? }

extension BoxRequesting {
  func healthStats(days: Int) async throws -> [HealthSeries] {
    let list: SeriesList = try await getJSON(BoxPath.make("/v1/health/stats", [("days", String(days))]))
    return list.series ?? []
  }

  func healthDay(_ day: String, from: Int64, to: Int64) async throws -> HealthDayDetail {
    let answer: DayDetailAnswer = try await getJSON(BoxPath.make(
      "/v1/health/day", [("day", day), ("from", String(from)), ("to", String(to))]
    ))
    return answer.day ?? HealthDayDetail(metrics: nil, samples: nil)
  }
}

@MainActor
@Observable
final class HealthStatsModel {
  private(set) var series: [HealthSeries] = []
  private(set) var load: BoxListLoad = .loading
  var window: HealthText.Window = .month
  /// The kind whose page is open, and the day over it.
  var metric: String?
  private(set) var day: String?
  private(set) var detail: HealthDayDetail?
  private(set) var detailFailed = false

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting
  @ObservationIgnored private let now: () -> Date
  @ObservationIgnored private var asking = 0

  init(client: @escaping @MainActor () throws -> any BoxRequesting, now: @escaping () -> Date = { Date() }) {
    self.client = client
    self.now = now
  }

  var today: String { DayWords.of(now()) }

  func refresh() async {
    do {
      // ten years once: the pages cut their own windows from it
      series = try await client().healthStats(days: 3660)
        .filter { !$0.points.isEmpty && $0.metric != "calories" }
        .sorted { HealthText.order($0.metric) < HealthText.order($1.metric) }
      load = .loaded
    } catch is CancellationError {
      return
    } catch {
      if series.isEmpty { load = .failed("The box did not answer: it may be locked, or the session ended.") }
    }
  }

  func cut(_ one: HealthSeries) -> [HealthPoint] { one.since(window.since(today)) }

  /// The days the box holds, oldest first.
  var days: [String] { Array(Set(series.flatMap { $0.points.map(\.day) })).sorted() }
  var windowDays: [String] { Array(Set(series.flatMap { cut($0).map(\.day) })).sorted() }

  func mean30(_ metric: String) -> Double? {
    guard let one = series.first(where: { $0.metric == metric }) else { return nil }
    return HealthText.summary(one.since(HealthText.Window.month.since(today)))?.mean
  }

  var weeks: [HealthText.WeekChange] { series.compactMap { HealthText.week($0.metric, $0.points, today: today) } }

  func open(day: String) async {
    asking += 1
    let mine = asking
    self.day = day
    detail = nil
    detailFailed = false
    let bounds = DayWords.bounds(day)
    do {
      let answer = try await client().healthDay(day, from: bounds.from, to: bounds.to)
      if mine == asking { detail = answer }
    } catch {
      if mine == asking { detailFailed = true }
    }
  }

  func neighbour(_ step: Int) -> String? {
    guard let day, let index = days.firstIndex(of: day), days.indices.contains(index + step) else { return nil }
    return days[index + step]
  }

  /// One page back: the day, then the kind.
  func back() {
    if day != nil {
      asking += 1
      day = nil
    } else {
      metric = nil
    }
  }
}
