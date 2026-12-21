import Foundation

/// ONE DAY IN WORDS, as Android's DayText: a day is "YYYY-MM-DD"; its name, how long ago it was,
/// the days either side of it and its bounds on this iPhone's clock.
nonisolated enum DayWords {
  static let british = Locale(identifier: "en_GB")

  static func valid(_ day: String) -> Bool {
    day.wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil
  }

  private static func gregorian(_ zone: TimeZone) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    calendar.locale = british
    return calendar
  }

  private static let utc = TimeZone(secondsFromGMT: 0)!

  private static func start(_ day: String, _ zone: TimeZone) -> Date? {
    guard valid(day) else { return nil }
    let parts = day.split(separator: "-").compactMap { Int($0) }
    return gregorian(zone).date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
  }

  private static func text(_ date: Date, _ zone: TimeZone) -> String {
    let parts = gregorian(zone).dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }

  /// The day a moment falls on.
  static func of(_ date: Date, zone: TimeZone = .current) -> String { text(date, zone) }

  /// The day n days on (n < 0: earlier).
  static func shift(_ day: String, _ n: Int) -> String {
    guard let from = start(day, utc), let to = gregorian(utc).date(byAdding: .day, value: n, to: from) else { return day }
    return text(to, utc)
  }

  /// The same date n years on (29 February becomes the 28th).
  static func shiftYears(_ day: String, _ n: Int) -> String {
    guard let from = start(day, utc), let to = gregorian(utc).date(byAdding: .year, value: n, to: from) else { return day }
    return text(to, utc)
  }

  /// The day's start and end (unix seconds, end exclusive).
  static func bounds(_ day: String, zone: TimeZone = .current) -> (from: Int64, to: Int64) {
    guard let from = start(day, zone), let to = gregorian(zone).date(byAdding: .day, value: 1, to: from) else { return (0, 0) }
    return (Int64(from.timeIntervalSince1970), Int64(to.timeIntervalSince1970))
  }

  /// Whole days from a to b.
  static func between(_ a: String, _ b: String) -> Int {
    guard let from = start(a, utc), let to = start(b, utc) else { return 0 }
    return Int((to.timeIntervalSince(from) / 86400).rounded())
  }

  /// 0 for Monday to 6 for Sunday.
  static func weekday(_ day: String) -> Int? {
    guard let date = start(day, utc) else { return nil }
    return (gregorian(utc).component(.weekday, from: date) + 5) % 7
  }

  static func format(_ day: String, _ pattern: String) -> String {
    guard let date = start(day, utc) else { return day }
    let formatter = DateFormatter()
    formatter.calendar = gregorian(utc)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = utc
    formatter.dateFormat = pattern
    return formatter.string(from: date)
  }

  /// "Thursday 2 October 2025".
  static func heading(_ day: String) -> String { format(day, "EEEE d MMMM yyyy") }

  /// "Fri 3 Oct".
  static func short(_ day: String) -> String { format(day, "EEE d MMM") }

  /// "today", "yesterday", "5 days ago", "3 weeks ago", "1 year ago", "tomorrow".
  static func ago(_ day: String, today: String) -> String {
    guard valid(day), valid(today) else { return "" }
    let days = between(day, today)
    var years = (Int(today.prefix(4)) ?? 0) - (Int(day.prefix(4)) ?? 0)
    if today.dropFirst(5) < day.dropFirst(5) { years -= 1 }
    if days == 0 { return "today" }
    if days == 1 { return "yesterday" }
    if days == -1 { return "tomorrow" }
    if days < 0 { return "in \(-days) days" }
    if years >= 1, day.dropFirst(5) == today.dropFirst(5) { return years == 1 ? "1 year ago" : "\(years) years ago" }
    if days < 14 { return "\(days) days ago" }
    if days < 60 { return "\(days / 7) weeks ago" }
    if days < 365 { return "\(days / 30) months ago" }
    return years <= 1 ? "over a year ago" : "\(years) years ago"
  }

  /// "just now", "5 min ago", "3 h ago", "2 days ago" for a moment.
  static func since(_ seconds: Int64) -> String {
    if seconds < 90 { return "just now" }
    if seconds < 5400 { return "\(seconds / 60) min ago" }
    if seconds < 48 * 3600 { return "\(seconds / 3600) h ago" }
    return "\(seconds / 86400) days ago"
  }

  static func grouped(_ value: Double) -> String {
    Int(value).formatted(.number.locale(british))
  }
}
