import Foundation

/// One line of Box Status: a daemon, a datastore, or a piece of the machine.
nonisolated struct BoxStatusRow: Sendable, Equatable, Identifiable {
  enum State: Sendable { case working, idle, error }
  let id: String
  let role: String
  let state: State
  let detail: String
  /// The sampler's name for its history (`/v1/services/detail`).
  var history: String {
    switch id {
    case "cpu": "host.cpu"
    case "memory": "host.mem"
    case "gpu": "host.gpu"
    case "system disk": "host.disk"
    default: id
    }
  }

  var mark: String { state == .working ? "◉" : state == .idle ? "○" : "✕" }
  var word: String { state == .working ? "WORKING" : state == .idle ? "IDLE" : "ERROR" }
}

/// Box Status in words. Anything not clearly healthy reads as not working, so the screen never
/// reassures more than the box did.
nonisolated enum BoxStatusText {
  static let roles = [
    "ghost.framed": "extracts moments from photos & video",
    "ghost.voiced": "captures & transcribes voice notes",
    "ghost.noted": "keeps your notes and writing",
    "ghost.cued": "surfaces reflections from your life",
    "ghost.synthd": "builds the life-model from what the box sees",
    "ghost.tallyd": "keeps count of what matters",
    "ghost.shadowd": "watches for manipulation in messages",
    "ghost.watchd": "keeps the fleet honest",
  ]

  static func rows(_ status: BoxStatus) -> [BoxStatusRow] {
    var rows = status.services.map(service)
    if let host = status.host { rows += machine(host) }
    if let volume = status.volume, let free = volume.freeGB, let total = volume.totalGB, free >= 0, total > 0 {
      rows.append(BoxStatusRow(
        id: "volume", role: "the encrypted ground everything stands on", state: free < 2 ? .error : .working,
        detail: "\(one(free)) GB free of \(one(total))" + (free < 2 ? ", CRITICALLY LOW" : "")
      ))
    }
    rows += (status.datastores ?? []).map { store in
      let well = store.state == "ok"
      return BoxStatusRow(
        id: store.name,
        role: store.name == "postgres" ? "the durable memory (frames, chats, cursors)" : "the fast memory (mirrors, queues)",
        state: well ? .working : .error,
        detail: well ? "answering" : store.detail.flatMap { $0.isEmpty ? nil : $0 } ?? "unreachable"
      )
    }
    return rows
  }

  private static func service(_ s: BoxStatus.Service) -> BoxStatusRow {
    let code = s.code ?? 0
    let state: BoxStatusRow.State =
      code >= 2 || ["backoff", "down", "failed"].contains(s.state) ? .error
        : code == 1 || ["restarting", "degraded"].contains(s.state) ? .idle : .working
    var parts = [s.detail ?? "", s.lastErr ?? ""].filter { !$0.isBlank }
    if let restarts = s.restarts, restarts > 0 { parts.append("restarted \(restarts)×") }
    if parts.isEmpty { parts = [state == .working ? "healthy" : s.state.isBlank ? "degraded" : s.state] }
    return BoxStatusRow(id: s.name, role: roles[s.name] ?? s.name, state: state, detail: parts.joined(separator: " · "))
  }

  private static func machine(_ host: BoxStatus.Host) -> [BoxStatusRow] {
    var rows: [BoxStatusRow] = []
    if let load = host.load1, let cores = host.cores, load >= 0, cores > 0 {
      let over = load > Double(cores)
      rows.append(BoxStatusRow(
        id: "cpu", role: "load average vs \(cores) cores", state: over ? .error : .working,
        detail: "load \(one(load)) / \(cores)" + (over ? ", saturated" : "")
      ))
    }
    if let total = host.memTotalGB, let used = host.memUsedGB, total > 0, used >= 0 {
      rows.append(BoxStatusRow(
        id: "memory", role: "system RAM", state: used / total > 0.92 ? .error : .working,
        detail: "\(one(used)) GB used of \(one(total))"
      ))
    }
    if let gpu = host.gpu {
      let used = gpu.vramUsedGB ?? 0, total = gpu.vramTotalGB ?? 0
      rows.append(BoxStatusRow(
        id: "gpu", role: "the model's silicon", state: total > 0 && used / total > 0.97 ? .error : .working,
        detail: "\(one(used))/\(one(total)) GB VRAM · \(Int((gpu.util ?? 0).rounded()))% busy"
      ))
    } else {
      rows.append(BoxStatusRow(
        id: "gpu", role: "the model's silicon", state: .error,
        detail: "not visible (driver? nvidia-smi missing?), the model is likely on the CPU"
      ))
    }
    if let free = host.rootFreeGB, free >= 0 {
      rows.append(BoxStatusRow(
        id: "system disk", role: "the OS partition (/var lives here, logs die when it fills)",
        state: free < 2 ? .error : .working, detail: "\(one(free)) GB free" + (free < 2 ? ", CRITICALLY LOW" : "")
      ))
    }
    return rows
  }

  private static func one(_ v: Double) -> String { String(format: "%.1f", v) }

  // MARK: The archive's progress

  static func pipelineLine(_ p: BoxPipeline?, missing: Bool) -> String {
    guard let p else { return missing ? "archive pipeline · not reported by this build" : "archive pipeline · reading…" }
    if p.total == 0 { return "archive pipeline · nothing archived yet" }
    return "archive pipeline · " + (p.atLatest.left == 0 ? "all at the latest stage" : "\(p.atLatest.percent)% at the latest stage")
      + (p.damaged > 0 ? " · \(p.damaged) damaged" : "")
  }

  /// Pace and what is left. A time is a promise about the queue, so only while there is one.
  static func pace(_ p: BoxPipeline) -> String {
    let left = p.described.left
    if left == 0 { return "every photo and video is described" }
    if p.caption.pending == 0, p.caption.parked > 0 {
      return "\(left) left, \(p.caption.parked) caption jobs parked (five failures each)"
    }
    if p.caption.pending == 0 {
      return "\(left) left, nothing queued" + (p.describedLastDay > 0 ? " · \(p.describedLastDay) today" : "")
        + "; the box re-checks every six hours and asks for what is still missing"
    }
    if p.describedLastHour > 0 {
      return "\(p.describedLastHour)/h · \(p.describedLastDay) today · \(left) left, about \(eta(p.etaSeconds))"
    }
    return "\(left) left, none described in the last hour; the vision model is idle or warming"
  }

  static func queueLine(_ p: BoxPipeline) -> String {
    func one(_ name: String, _ q: BoxPipeline.Queue) -> String {
      "\(name) \(q.pending)" + (q.parked > 0 ? " (+\(q.parked) parked)" : "")
    }
    return "queue · " + [one("captions", p.caption), one("tags", p.tag), one("embeds", p.embed)].joined(separator: " · ")
  }

  static func checkLine(_ p: BoxPipeline) -> String? {
    guard let c = p.converge else { return nil }
    if c.running { return "checking now · \(c.done) of \(c.toDo) rows handled" }
    return c.finishedAt > 0 ? "last check \(DayWords.since(max(0, p.now - c.finishedAt))): \(c.summary)" : "check pending"
  }

  static func eta(_ seconds: Int64) -> String {
    if seconds < 0 { return "unknown" }
    if seconds < 90 { return "a minute" }
    if seconds < 3600 { return "\((seconds + 30) / 60) min" }
    if seconds < 86400 { return "\((seconds + 1800) / 3600) h" }
    return "\((seconds + 43200) / 86400) days"
  }

  // MARK: The data feeds

  enum Tone: Sendable { case good, quiet, warn, bad }

  static func tone(_ state: String) -> Tone {
    switch state {
    case "ok": .good
    case "flaky", "late": .warn
    case "failing": .bad
    default: .quiet
    }
  }

  static func mark(_ state: String) -> String {
    switch state {
    case "ok": "●"
    case "filling": "◐"
    case "waiting": "○"
    case "flaky", "late": "▲"
    case "failing": "✕"
    default: "·"
    }
  }

  static func feedsLine(_ r: BoxFeedsReport?, missing: Bool) -> String {
    guard let r else { return missing ? "data feeds · not reported by this build" : "data feeds · reading…" }
    let troubled = r.sections.filter { tone($0.state) == .warn || tone($0.state) == .bad }.count
    let words = troubled == 1 ? "1 wants a look" : troubled > 1 ? "\(troubled) want a look"
      : ["filling", "waiting"].contains(r.state) ? r.state : "all well"
    return "data feeds · " + words
  }

  static func age(_ seconds: Int64) -> String {
    if seconds < 0 { return "" }
    if seconds < 90 { return "\(seconds) s" }
    if seconds < 90 * 60 { return "\((seconds + 30) / 60) min" }
    if seconds < 48 * 3600 { return "\((seconds + 1800) / 3600) h" }
    return "\(seconds / 86400) days"
  }

  /// The box said how old the newest piece was when it wrote the report; the report ages too.
  static func age(_ s: BoxFeedsReport.Section, reportAt: Int64, now: Int64) -> String {
    s.ageS < 0 ? "" : age(s.ageS + max(0, now - reportAt))
  }

  static func stale(_ r: BoxFeedsReport, now: Int64) -> String {
    now - r.at >= 120 ? "the box's last report is \(age(now - r.at)) old" : ""
  }

  // MARK: One daemon

  /// The rows the box wants read first; a box that marks none still gets its first few shown.
  static func pick(_ rows: [BoxDaemonRow], all: Bool) -> (shown: [BoxDaemonRow], hidden: Int) {
    if all { return (rows, 0) }
    let key = rows.filter(\.key)
    let shown = key.isEmpty ? Array(rows.prefix(5)) : key
    return (shown, rows.count - shown.count)
  }
}
