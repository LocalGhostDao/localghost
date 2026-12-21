import Foundation

/// What the mirror says about server releases, read the way the box reads it. The iPhone does not
/// check the manifest's signature: the box does, with the key it already holds, before anything
/// changes. Here every field from the web is held to the shape it has before it is shown.
nonisolated enum ReleaseInfo {
  struct SetFile: Sendable, Equatable {
    let sha256: String
    /// /<build>/server/<name>
    let path: String
    let name: String
  }

  struct Manifest: Sendable, Equatable {
    let build: String
    let server: [SetFile]
  }

  struct Release: Sendable, Equatable {
    let version: String
    let name: String
    let commit: String
    let date: String
    let since: String
    let go: String
    let changes: [String]
    var label: String { name.isBlank ? version : "\(name) \(version)" }
  }

  private static func matches(_ text: String, _ pattern: String) -> Bool {
    text.range(of: "^(?:\(pattern))$", options: .regularExpression) == text.startIndex..<text.endIndex
  }

  /// The header and the server set's files; the manifest lists tens of thousands of others.
  static func keep(_ line: some StringProtocol) -> Bool { line.hasPrefix("#") || line.contains("/server/") }

  static func manifest(_ text: String) -> Manifest? {
    let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    guard lines.first == "# LocalGhost Mirror Manifest",
          let build = lines.first(where: { $0.hasPrefix("# Build: ") })?.dropFirst(9).trimmingCharacters(in: .whitespaces),
          matches(build, "[0-9]{8}T[0-9]{6}Z")
    else { return nil }
    let head = "/\(build)/server/"
    let files: [SetFile] = lines.compactMap { line in
      guard line.count > 66 else { return nil }
      let hash = String(line.prefix(64)), rest = line.dropFirst(64)
      guard rest.hasPrefix("  "), matches(hash, "[0-9a-f]{64}") else { return nil }
      let path = String(rest.dropFirst(2))
      guard path.hasPrefix(head) else { return nil }
      let name = String(path.dropFirst(head.count))
      return matches(name, "[A-Za-z0-9][A-Za-z0-9._+-]*") ? SetFile(sha256: hash, path: path, name: name) : nil
    }
    return Manifest(build: build, server: files)
  }

  static func release(_ text: String) -> Release? {
    var values: [String: String] = [:]
    var changes: [String] = []
    var inChanges = false
    for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init) {
      if inChanges {
        if raw.hasPrefix("  ") {
          changes.append(raw)
          continue
        }
        inChanges = false
      }
      if raw.trimmingCharacters(in: .whitespaces) == "changes:" {
        inChanges = true
      } else if let i = raw.firstIndex(of: "="), i > raw.startIndex {
        values[raw[..<i].trimmingCharacters(in: .whitespaces)] = raw[raw.index(after: i)...].trimmingCharacters(in: .whitespaces)
      }
    }
    func field(_ key: String, _ pattern: String) -> String {
      values[key].flatMap { matches($0, pattern) ? $0 : nil } ?? ""
    }
    let version = field("version", #"v?[0-9]{1,4}(\.[0-9]{1,4}){1,3}"#)
    guard !version.isEmpty else { return nil }
    let kept = changes.prefix(200).map { line -> String in
      let clean = String(line.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        .trimmingCharacters(in: .whitespaces)
      return clean.count <= 160 ? clean : clean.prefix(160) + "…"
    }
    return Release(
      version: version, name: field("name", "[a-z0-9][a-z0-9 -]{0,23}"), commit: field("commit", "[0-9a-f]{3,40}"),
      date: field("date", datePattern), since: field("since", "the first release|[A-Za-z0-9][A-Za-z0-9._-]{0,30}"),
      go: field("go", "(go)?[0-9][0-9a-z.]{0,15}"), changes: kept.filter { !$0.isEmpty }
    )
  }

  private static let datePattern = #"\d{4}-\d{2}-\d{2}(T\d{2}:\d{2}(:\d{2})?(Z|[+-]\d{2}:?\d{2})?)?"#

  /// "2026-10-04T17:12:00Z" as "4 Oct 2026, 17:12 UTC"; anything else as it came.
  static func at(_ iso: String) -> String {
    let text = iso.trimmingCharacters(in: .whitespaces)
    guard matches(text, datePattern) else { return text }
    let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    let date = text.prefix(10).split(separator: "-").compactMap { Int($0) }
    guard date.count == 3, (1...12).contains(date[1]) else { return text }
    let day = "\(date[2]) \(months[date[1] - 1]) \(date[0])"
    guard text.count > 10 else { return day }
    let clock = text.dropFirst(11).prefix(5)
    var zone = String(text.dropFirst(16))
    if zone.hasPrefix(":") { zone = String(zone.dropFirst(3)) }
    return "\(day), \(clock)" + (zone.isEmpty ? "" : zone == "Z" ? " UTC" : " \(zone)")
  }

  /// "wisp 0.0.4 (1062b7f), built 4 Oct 2026, 17:12 UTC, Go 1.27.1"
  static func describe(label: String, commit: String, builtAt: String, go: String) -> String {
    var parts = [label + (commit.isBlank ? "" : " (\(commit.prefix(7)))")]
    if !builtAt.isBlank { parts.append("built " + at(builtAt)) }
    if !go.isBlank { parts.append("Go " + (go.hasPrefix("go") ? String(go.dropFirst(2)) : go)) }
    return parts.joined(separator: ", ")
  }

  /// Compared part by part; a build from source counts as its tag. An unknown one ("dev", a bare
  /// commit) is always older: the person decides.
  static func newer(_ offered: String, than running: String) -> Bool {
    guard let a = numbers(offered) else { return false }
    guard let b = numbers(running) else { return true }
    for i in 0..<max(a.count, b.count) {
      let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
      if x != y { return x > y }
    }
    return false
  }

  private static func numbers(_ version: String) -> [Int]? {
    var core = version.trimmingCharacters(in: .whitespaces)
    if core.hasPrefix("v") { core.removeFirst() }
    core = String(core.prefix { $0 != "-" && $0 != "+" })
    let parts = core.split(separator: ".", omittingEmptySubsequences: false)
    if core.isEmpty || (parts.count == 1 && core.count >= 7) { return nil }
    let values = parts.compactMap { Int($0) }
    return values.count == parts.count ? values : nil
  }
}
