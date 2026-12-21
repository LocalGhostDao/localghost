import Foundation

/// The health screen's arithmetic and words, Android's HealthText: windows cut from one series a
/// metric, sums where a kind sums and means where it does not. Stats, not judgements.
nonisolated enum HealthText {
  struct Kind: Sendable {
    let key: String
    let label: String
    let group: String
    let cumulative: Bool
  }

  static let groups = ["MOVEMENT", "SLEEP", "HEART", "BODY"]

  static let kinds: [Kind] = [
    Kind(key: "steps", label: "steps", group: "MOVEMENT", cumulative: true),
    Kind(key: "distance_km", label: "distance", group: "MOVEMENT", cumulative: true),
    Kind(key: "active_calories", label: "active kcal", group: "MOVEMENT", cumulative: true),
    Kind(key: "floors", label: "floors", group: "MOVEMENT", cumulative: true),
    Kind(key: "exercise_minutes", label: "exercise", group: "MOVEMENT", cumulative: true),
    Kind(key: "sleep_minutes", label: "sleep", group: "SLEEP", cumulative: false),
    Kind(key: "sleep_deep_minutes", label: "deep sleep", group: "SLEEP", cumulative: false),
    Kind(key: "sleep_light_minutes", label: "light sleep", group: "SLEEP", cumulative: false),
    Kind(key: "sleep_rem_minutes", label: "REM sleep", group: "SLEEP", cumulative: false),
    Kind(key: "sleep_awake_minutes", label: "awake in bed", group: "SLEEP", cumulative: false),
    Kind(key: "resting_hr", label: "resting heart rate", group: "HEART", cumulative: false),
    Kind(key: "hr_avg", label: "heart rate (avg)", group: "HEART", cumulative: false),
    Kind(key: "hr_min", label: "heart rate (min)", group: "HEART", cumulative: false),
    Kind(key: "hr_max", label: "heart rate (max)", group: "HEART", cumulative: false),
    Kind(key: "hrv_ms", label: "heart rate variability", group: "HEART", cumulative: false),
    Kind(key: "spo2_pct", label: "blood oxygen", group: "HEART", cumulative: false),
    Kind(key: "resp_rate", label: "breathing rate", group: "HEART", cumulative: false),
    Kind(key: "vo2max", label: "VO2 max", group: "BODY", cumulative: false),
    Kind(key: "weight_kg", label: "weight", group: "BODY", cumulative: false),
    Kind(key: "body_fat_pct", label: "body fat", group: "BODY", cumulative: false),
  ]

  static func kind(_ key: String) -> Kind {
    kinds.first { $0.key == key }
      ?? Kind(key: key, label: key.replacingOccurrences(of: "_", with: " "), group: "BODY", cumulative: false)
  }

  static func label(_ key: String) -> String { kind(key).label }
  static func order(_ key: String) -> Int { kinds.firstIndex { $0.key == key } ?? 99 }

  enum Window: Int, CaseIterable, Sendable, Identifiable {
    case week = 7, month = 30, season = 90, year = 365, all = 0
    var id: Int { rawValue }
    var chip: String {
      switch self {
      case .week: "7D"
      case .month: "30D"
      case .season: "90D"
      case .year: "1Y"
      case .all: "ALL"
      }
    }
    var name: String {
      switch self {
      case .all: "all-time"
      case .year: "1-year"
      default: "\(rawValue)-day"
      }
    }
    func holds(_ days: Int) -> Bool { rawValue == 0 || rawValue >= days }
    /// The first day inside the window, "" for everything.
    func since(_ today: String) -> String { rawValue == 0 ? "" : DayWords.shift(today, -(rawValue - 1)) }
  }

  private static func isTime(_ key: String) -> Bool { key.hasPrefix("sleep_") || key == "exercise_minutes" }

  private static func number(_ value: Double, _ places: Int) -> String {
    String(format: "%.\(places)f", value)
  }

  /// 15,909 · 7h12m · 61 bpm · 97% · 1.3 km.
  static func format(_ key: String, _ value: Double) -> String { format(key, value, percentPlaces: 0) }

  private static func format(_ key: String, _ value: Double, percentPlaces: Int) -> String {
    if isTime(key) { return String(format: "%dh%02dm", Int(value) / 60, Int(value) % 60) }
    switch key {
    case "spo2_pct", "body_fat_pct": return number(value, percentPlaces) + "%"
    case "hrv_ms": return number(value, 0) + " ms"
    case "resp_rate": return number(value, 1) + "/min"
    case "vo2max": return number(value, 1)
    case "distance_km": return number(value, 1) + " km"
    case "weight_kg": return number(value, 1) + " kg"
    case "active_calories": return DayWords.grouped(value) + " kcal"
    default:
      return key.hasPrefix("hr_") || key == "resting_hr" ? number(value, 0) + " bpm" : DayWords.grouped(value)
    }
  }

  static func sign(_ value: Double) -> String { value > 0 ? "+" : value < 0 ? "−" : "±" }

  static func delta(_ key: String, _ difference: Double) -> String {
    sign(difference) + format(key, abs(difference), percentPlaces: 1)
  }

  struct Summary: Sendable, Equatable {
    let count: Int
    let latest: Double
    let latestDay: String
    let mean: Double
    let median: Double
    let min: Double
    let minDay: String
    let max: Double
    let maxDay: String
    let total: Double
  }

  static func summary(_ points: [HealthPoint]) -> Summary? {
    guard let last = points.last,
          let low = points.min(by: { $0.value < $1.value }),
          let high = points.max(by: { $0.value < $1.value })
    else { return nil }
    let sorted = points.map(\.value).sorted()
    let half = sorted.count / 2
    let total = sorted.reduce(0, +)
    return Summary(
      count: points.count, latest: last.value, latestDay: last.day, mean: total / Double(sorted.count),
      median: sorted.count % 2 == 1 ? sorted[half] : (sorted[half - 1] + sorted[half]) / 2,
      min: low.value, minDay: low.day, max: high.value, maxDay: high.day, total: total
    )
  }

  /// A counter's day still running says so instead of standing far under the mean.
  static func tileLine(_ key: String, _ summary: Summary, today: String) -> String {
    summary.latestDay == today && kind(key).cumulative
      ? "today so far" : delta(key, summary.latest - summary.mean) + " on mean"
  }

  private static func mean(_ values: [Double]) -> Double? {
    values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
  }

  /// "last 7 days +8% on the 7 before", by the calendar; "" when one side has no days.
  static func trend(_ points: [HealthPoint], today: String, days: Int) -> String {
    let cut = DayWords.shift(today, -(days - 1))
    let before = DayWords.shift(today, -(2 * days - 1))
    guard let now = mean(points.filter { $0.day >= cut }.map(\.value)),
          let then = mean(points.filter { $0.day >= before && $0.day < cut }.map(\.value)), then != 0
    else { return "" }
    let change = (now / then - 1) * 100
    return "last \(days) days \(sign(change))\(number(abs(change), 0))% on the \(days) before"
  }

  /// The mean a weekday, Monday first.
  static func weekdayMeans(_ points: [HealthPoint]) -> [Double?] {
    (0..<7).map { weekday in mean(points.filter { DayWords.weekday($0.day) == weekday }.map(\.value)) }
  }

  static let weekdayLetters = ["M", "T", "W", "T", "F", "S", "S"]
  private static let weekdays = ["Mondays", "Tuesdays", "Wednesdays", "Thursdays", "Fridays", "Saturdays", "Sundays"]

  static func weekdayLine(_ key: String, _ means: [Double?]) -> String {
    let present = means.enumerated().compactMap { index, value in value.map { (index: index, value: $0) } }
    guard present.count >= 2, let high = present.max(by: { $0.value < $1.value }),
          let low = present.min(by: { $0.value < $1.value }), high.index != low.index
    else { return "" }
    return "most on \(weekdays[high.index]) (\(format(key, high.value))), least on \(weekdays[low.index]) (\(format(key, low.value)))"
  }

  static func statLines(_ key: String, _ s: Summary, window: String) -> [String] {
    let days = s.count == 1 ? "day" : "days"
    return [
      "latest \(format(key, s.latest)) · \(s.latestDay)",
      "mean \(format(key, s.mean)) · median \(format(key, s.median))",
      "max \(format(key, s.max)) · \(s.maxDay)",
      "min \(format(key, s.min)) · \(s.minDay)",
      kind(key).cumulative
        ? "total \(format(key, s.total)) over \(s.count) \(days) (\(window))"
        : "\(s.count) \(days) with a reading (\(window))",
    ]
  }

  /// "varies by ±2,300 day to day (16%)"; "" with fewer than three days.
  static func spread(_ key: String, _ points: [HealthPoint]) -> String {
    guard points.count >= 3, let middle = mean(points.map(\.value)) else { return "" }
    let deviation = (points.map { ($0.value - middle) * ($0.value - middle) }.reduce(0, +) / Double(points.count - 1)).squareRoot()
    let share = middle == 0 ? "" : " (\(number(deviation / abs(middle) * 100, 0))%)"
    return "varies by ±\(format(key, deviation)) day to day\(share)"
  }

  struct WeekChange: Sendable, Equatable {
    let label: String
    let line: String
    let change: String
  }

  /// This calendar week (Monday to today) against last week, whole; nil when either has no day.
  static func week(_ key: String, _ points: [HealthPoint], today: String) -> WeekChange? {
    let monday = DayWords.shift(today, -(DayWords.weekday(today) ?? 0))
    let lastMonday = DayWords.shift(monday, -7)
    let now = points.filter { $0.day >= monday }.map(\.value)
    let then = points.filter { $0.day >= lastMonday && $0.day < monday }.map(\.value)
    guard let nowMean = mean(now), let thenMean = mean(then) else { return nil }
    let sums = kind(key).cumulative
    let a = sums ? now.reduce(0, +) : nowMean
    let b = sums ? then.reduce(0, +) : thenMean
    let change = b == 0 ? "" : (a >= b ? "+" : "−") + number(abs((a / b - 1) * 100), 0) + "%"
    return WeekChange(
      label: label(key),
      line: "\(format(key, a)) this week\(sums ? "" : " (mean)") · \(format(key, b)) last week\(change.isEmpty ? "" : " · " + change)",
      change: change
    )
  }

  /// "steps −70% · sleep +4%": the folded line.
  static func glance(_ weeks: [WeekChange], count: Int = 4) -> String {
    weeks.filter { !$0.change.isEmpty }.prefix(count).map { "\($0.label) \($0.change)" }.joined(separator: " · ")
  }

  /// The mean a month, oldest first, the last twelve that have a day.
  static func months(_ points: [HealthPoint], count: Int = 12) -> [(month: String, mean: Double)] {
    Dictionary(grouping: points) { String($0.day.prefix(7)) }.sorted { $0.key < $1.key }.suffix(count)
      .map { (month: $0.key, mean: mean($0.value.map(\.value)) ?? 0) }
  }

  /// "Oct 26" from "2026-10".
  static func monthShort(_ month: String) -> String { DayWords.format(month + "-01", "MMM yy") }

  static func records(_ key: String, _ points: [HealthPoint]) -> String {
    guard let s = summary(points), let first = points.first else { return "" }
    return "highest \(format(key, s.max)) on \(s.maxDay) · lowest \(format(key, s.min)) on \(s.minDay) · \(s.count) days kept since \(first.day)"
  }

  /// Asleep over time in bed, per cent, where the stages are known.
  static func efficiency(total: Double, awake: Double?) -> Double? {
    guard let awake, total > 0, awake >= 0, awake <= total else { return nil }
    return (total - awake) / total * 100
  }

  static func dayLine(_ key: String, _ value: Double, mean: Double?) -> String {
    "\(label(key)) \(format(key, value))" + (mean.map { " · \(delta(key, value - $0)) on the 30-day mean" } ?? "")
  }

  static func samplesLine(_ samples: [HeartSample], time: (Int64) -> String) -> String {
    guard let low = samples.min(by: { $0.bpm < $1.bpm }), let high = samples.max(by: { $0.bpm < $1.bpm }) else {
      return "no heart rate readings kept for the day"
    }
    return "\(Int(low.bpm))..\(Int(high.bpm)) bpm · lowest \(time(low.at)) · highest \(time(high.at)) · \(samples.count) readings"
  }

  static func windowLine(_ days: [String], kinds: Int) -> String {
    guard let first = days.first, let last = days.last else { return "no days in this window" }
    let span = first == last ? first : "\(first) to \(last)"
    return "\(days.count) \(days.count == 1 ? "day" : "days") · \(span) · \(kinds) \(kinds == 1 ? "kind" : "kinds")"
  }
}
