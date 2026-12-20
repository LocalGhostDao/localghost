import Foundation
import HealthKit
import Observation

// HEALTH, sent to the box on a tap, as the Android app's HealthSync sends Health Connect: a day's
// numbers under the metric names the box keeps (tallyd), the last thirty days at a time, to
// `/v1/health/upload`. Read only. The box keeps the higher of two counts for a day that is still
// growing (steps, distance, energy, floors, exercise), so sending a day again is safe. Not in the
// background: iOS keeps Health locked while the phone is.

/// One stretch of sleep as Health wrote it.
nonisolated struct SleepStretch: Sendable, Equatable {
  enum Stage: Sendable { case asleep, deep, core, rem, awake }
  let start: Date
  let end: Date
  let stage: Stage
}

nonisolated enum HealthDays {
  /// "2026-12-20" in the phone's own calendar: the day a number belongs to.
  static func key(_ date: Date, calendar: Calendar = .current) -> String {
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }

  /// A night's sleep under the day it ends (the day the person wakes), as Android does: the
  /// asleep stretches merged first, so a watch and a phone writing the same night do not count it
  /// twice, then the stages where the watch gives them.
  static func sleep(_ stretches: [SleepStretch], calendar: Calendar = .current) -> [String: [String: Double]] {
    var out: [String: [String: Double]] = [:]
    let asleep = stretches.filter { $0.stage != .awake && $0.end > $0.start }.sorted { $0.start < $1.start }
    var merged: [(Date, Date)] = []
    for stretch in asleep {
      if let last = merged.last, stretch.start <= last.1 {
        merged[merged.count - 1].1 = max(last.1, stretch.end)
      } else {
        merged.append((stretch.start, stretch.end))
      }
    }
    for (start, end) in merged {
      out[key(end, calendar: calendar), default: [:]]["sleep_minutes", default: 0] += end.timeIntervalSince(start) / 60
    }
    for stretch in stretches where stretch.end > stretch.start {
      let name: String
      switch stretch.stage {
      case .deep: name = "sleep_deep_minutes"
      case .core: name = "sleep_light_minutes"
      case .rem: name = "sleep_rem_minutes"
      case .awake: name = "sleep_awake_minutes"
      case .asleep: continue
      }
      out[key(stretch.end, calendar: calendar), default: [:]][name, default: 0] += stretch.end.timeIntervalSince(stretch.start) / 60
    }
    return out
  }

  /// Days merged metric by metric, oldest first, as the box takes them.
  static func batch(_ parts: [[String: [String: Double]]]) -> HealthBatch {
    var days: [String: [String: Double]] = [:]
    for part in parts {
      for (day, metrics) in part {
        days[day, default: [:]].merge(metrics) { _, new in new }
      }
    }
    return HealthBatch(days: days.keys.sorted().map { HealthDay(day: $0, metrics: days[$0] ?? [:]) })
  }
}

nonisolated struct HealthDay: Codable, Sendable, Equatable {
  let day: String
  let metrics: [String: Double]
}

nonisolated struct HealthBatch: Codable, Sendable, Equatable {
  let days: [HealthDay]
}

nonisolated struct HealthAnswer: Decodable, Sendable, Equatable {
  let days: Int?
  let metrics: Int?
}

extension BoxRequesting {
  func uploadHealth(_ batch: HealthBatch) async throws -> HealthAnswer {
    try await postJSON("/v1/health/upload", body: batch)
  }
}

/// What the screen and the tests ask of Health.
struct HealthClient {
  let available: @MainActor () -> Bool
  /// Whether iOS still has to ask (it never says what was allowed to read, only that it asked).
  let needsAsking: @MainActor () async -> Bool
  let ask: @MainActor () async -> Void
  let read: @MainActor (_ from: Date, _ to: Date) async throws -> HealthBatch

  static let live = HealthClient(
    available: { HKHealthStore.isHealthDataAvailable() },
    needsAsking: { await LiveHealth.needsAsking() },
    ask: { await LiveHealth.ask() },
    read: { from, to in try await LiveHealth.read(from: from, to: to) }
  )
}

/// HealthKit, made and used off the main actor.
nonisolated enum LiveHealth {
  /// Summed over a day: the counters. Units as HealthKit's strings, made into units where used.
  static var sums: [(HKQuantityTypeIdentifier, String, String)] {
    [
      (.stepCount, "steps", "count"),
      (.distanceWalkingRunning, "distance_km", "km"),
      (.activeEnergyBurned, "active_calories", "kcal"),
      (.flightsClimbed, "floors", "count"),
      (.appleExerciseTime, "exercise_minutes", "min"),
    ]
  }

  /// Averaged over a day.
  static var averages: [(HKQuantityTypeIdentifier, String, String)] {
    [
      (.restingHeartRate, "resting_hr", "count/min"),
      (.heartRateVariabilitySDNN, "hrv_ms", "ms"),
      (.respiratoryRate, "resp_rate", "count/min"),
      (.bodyFatPercentage, "body_fat_pct", "%"),
    ]
  }

  static var readTypes: Set<HKObjectType> {
    var types = Set<HKObjectType>()
    for (id, _, _) in sums + averages { types.insert(HKQuantityType(id)) }
    types.insert(HKQuantityType(.heartRate))
    types.insert(HKCategoryType(.sleepAnalysis))
    return types
  }

  static func needsAsking() async -> Bool {
    await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
      HKHealthStore().getRequestStatusForAuthorization(toShare: [], read: readTypes) { @Sendable status, _ in
        done.resume(returning: status != .unnecessary)
      }
    }
  }

  static func ask() async {
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      HKHealthStore().requestAuthorization(toShare: nil, read: readTypes) { @Sendable _, _ in done.resume() }
    }
  }

  static func read(from: Date, to: Date) async throws -> HealthBatch {
    let calendar = Calendar.current
    let anchor = calendar.startOfDay(for: from)
    var parts: [[String: [String: Double]]] = []
    for (id, name, unit) in sums {
      parts.append(try await daily(id, name: name, unit: unit, options: .cumulativeSum, from: anchor, to: to) {
        $0.sumQuantity()?.doubleValue(for: $1)
      })
    }
    for (id, name, unit) in averages {
      // Health keeps body fat as a fraction; the box takes per cent
      let scale = id == .bodyFatPercentage ? 100.0 : 1.0
      parts.append(try await daily(id, name: name, unit: unit, options: .discreteAverage, from: anchor, to: to) { statistics, measure in
        statistics.averageQuantity().map { $0.doubleValue(for: measure) * scale }
      })
    }
    parts.append(try await daily(.heartRate, name: "hr_avg", unit: "count/min", options: .discreteAverage, from: anchor, to: to) {
      $0.averageQuantity()?.doubleValue(for: $1)
    })
    parts.append(try await daily(.heartRate, name: "hr_min", unit: "count/min", options: .discreteMin, from: anchor, to: to) {
      $0.minimumQuantity()?.doubleValue(for: $1)
    })
    parts.append(try await daily(.heartRate, name: "hr_max", unit: "count/min", options: .discreteMax, from: anchor, to: to) {
      $0.maximumQuantity()?.doubleValue(for: $1)
    })
    parts.append(HealthDays.sleep(try await sleep(from: anchor, to: to), calendar: calendar))
    return HealthDays.batch(parts)
  }

  /// One number per day for a type, the days with nothing left out.
  private static func daily(
    _ id: HKQuantityTypeIdentifier, name: String, unit: String, options: HKStatisticsOptions,
    from: Date, to: Date, value: @escaping @Sendable (HKStatistics, HKUnit) -> Double?
  ) async throws -> [String: [String: Double]] {
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<[String: [String: Double]], Error>) in
      let query = HKStatisticsCollectionQuery(
        quantityType: HKQuantityType(id),
        quantitySamplePredicate: HKQuery.predicateForSamples(withStart: from, end: to),
        options: options,
        anchorDate: from,
        intervalComponents: DateComponents(day: 1)
      )
      query.initialResultsHandler = { @Sendable _, collection, error in
        if let error = error as? HKError, error.code == .errorNoData {
          done.resume(returning: [:])
          return
        }
        guard let collection else {
          // a type the person did not allow reads as nothing, as HealthKit means it to
          done.resume(returning: [:])
          return
        }
        let measure = HKUnit(from: unit)
        var out: [String: [String: Double]] = [:]
        for statistics in collection.statistics() where statistics.startDate >= from && statistics.startDate < to {
          if let number = value(statistics, measure), number > 0 {
            out[HealthDays.key(statistics.startDate)] = [name: number]
          }
        }
        done.resume(returning: out)
      }
      HKHealthStore().execute(query)
    }
  }

  private static func sleep(from: Date, to: Date) async throws -> [SleepStretch] {
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<[SleepStretch], Error>) in
      let query = HKSampleQuery(
        sampleType: HKCategoryType(.sleepAnalysis),
        // the night before the first day ends on it
        predicate: HKQuery.predicateForSamples(withStart: from.addingTimeInterval(-86400), end: to),
        limit: HKObjectQueryNoLimit, sortDescriptors: nil
      ) { @Sendable _, samples, _ in
        let stretches: [SleepStretch] = (samples as? [HKCategorySample] ?? []).compactMap { sample in
          let stage: SleepStretch.Stage
          switch HKCategoryValueSleepAnalysis(rawValue: sample.value) {
          case .asleepDeep: stage = .deep
          case .asleepCore: stage = .core
          case .asleepREM: stage = .rem
          case .awake: stage = .awake
          case .asleepUnspecified: stage = .asleep
          default: return nil // in bed is not asleep
          }
          return SleepStretch(start: sample.startDate, end: sample.endDate, stage: stage)
        }
        done.resume(returning: stretches)
      }
      HKHealthStore().execute(query)
    }
  }
}

@MainActor
@Observable
final class HealthModel {
  private(set) var needsAsking = true
  private(set) var line: String?
  private(set) var working = false

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting
  @ObservationIgnored private let health: HealthClient
  @ObservationIgnored private let now: () -> Date

  init(
    client: @escaping @MainActor () throws -> any BoxRequesting,
    health: HealthClient = .live,
    now: @escaping () -> Date = { Date() }
  ) {
    self.client = client
    self.health = health
    self.now = now
  }

  var available: Bool { health.available() }

  func refresh() async {
    needsAsking = await health.needsAsking()
  }

  func ask() async {
    await health.ask()
    needsAsking = await health.needsAsking()
  }

  /// The last thirty days, today included.
  func send() async {
    guard health.available(), !working else { return }
    working = true
    defer { working = false }
    line = "> reading Health…"
    do {
      let today = now()
      let batch = try await health.read(today.addingTimeInterval(-29 * 86400), today)
      guard !batch.days.isEmpty else {
        line = "Health had nothing for the last thirty days, or LocalGhost may not read it (Settings › Health › Data Access)."
        return
      }
      line = "> sending \(batch.days.count) days…"
      let answer = try await client().uploadHealth(batch)
      line = "> the box took \(answer.days ?? batch.days.count) days of Health"
    } catch {
      line = "Health did not go: the box did not take it."
    }
  }
}
