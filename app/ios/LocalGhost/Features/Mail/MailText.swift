import Foundation

/// One message as the box lists it.
nonisolated struct MailRow: Decodable, Sendable, Equatable, Identifiable {
  let id: Int64
  let direction: String
  var state: String
  let from: String
  let fromName: String
  let to: [String]
  let cc: [String]
  let replyTo: String
  let subject: String
  let sentAt: Int64
  let receivedAt: Int64
  let preview: String
  let attachmentCount: Int
  let spam: String
  let lastErr: String

  var incoming: Bool { direction == "in" }
  var unread: Bool { incoming && state == "new" }
  var at: Int64 { direction == "out" ? sentAt : receivedAt }

  enum CodingKeys: String, CodingKey {
    case id, direction, state, from, fromName, to, cc, replyTo, subject, sentAt, receivedAt, preview
    case attachmentCount, spam, lastErr
  }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    id = try v.decode(Int64.self, forKey: .id)
    direction = v.text(.direction)
    state = v.text(.state)
    from = v.text(.from)
    fromName = v.text(.fromName)
    to = v.many(.to)
    cc = v.many(.cc)
    replyTo = v.text(.replyTo)
    subject = v.text(.subject)
    sentAt = v.whole(.sentAt)
    receivedAt = v.whole(.receivedAt)
    preview = v.text(.preview)
    attachmentCount = v.count(.attachmentCount)
    spam = v.text(.spam)
    lastErr = v.text(.lastErr)
  }
}

nonisolated struct MailAttachment: Decodable, Sendable, Equatable, Identifiable {
  let id: Int64
  let name: String
  let mime: String
  let bytes: Int64
  let kept: Bool

  enum CodingKeys: String, CodingKey { case id, name, mime, bytes, kept }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    id = v.whole(.id)
    name = v.text(.name)
    mime = v.text(.mime)
    bytes = v.whole(.bytes)
    kept = v.flag(.kept)
  }
}

/// What the box concluded about where a message came from; "" for a verdict it did not reach.
nonisolated struct MailVerdicts: Decodable, Sendable, Equatable {
  let spf: String
  let dkimPassBy: String
  let dkimResult: String
  let dmarc: String
  let dmarcPolicy: String
  let dmarcAligned: String
  let reverse: String
  let heloMatch: Bool
  let screen: [String]
  let spam: String
  let spamReasons: [String]

  private struct Part: Decodable {
    let result: String?
    let domain: String?
    let policy: String?
    let aligned: String?
    let reasons: [String]?
  }

  private enum CodingKeys: String, CodingKey { case spf, dkim, dmarc, screen, reverse, heloMatch, spam, spamReasons }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    spf = v.maybe(.spf, Part.self)?.result ?? ""
    let signatures: [Part] = v.many(.dkim)
    dkimPassBy = signatures.first { $0.result == "pass" }?.domain ?? ""
    dkimResult = signatures.last { $0.result == "fail" }?.result ?? signatures.first?.result ?? ""
    let policy = v.maybe(.dmarc, Part.self)
    dmarc = policy?.result ?? ""
    dmarcPolicy = policy?.policy ?? ""
    dmarcAligned = policy?.aligned ?? ""
    screen = v.maybe(.screen, Part.self)?.reasons ?? []
    reverse = v.text(.reverse)
    heloMatch = v.flag(.heloMatch)
    spam = v.text(.spam)
    spamReasons = v.many(.spamReasons)
  }
}

/// MAIL's words: the lines the list and the page show, the verdicts as a reader wants them, who a
/// reply goes to. Android's MailText.
nonisolated enum MailText {
  static let folders = [("inbox", "INBOX"), ("sent", "SENT"), ("archive", "ARCHIVE")]

  static func who(_ row: MailRow) -> String {
    if row.direction == "out" { return "to " + (row.to.isEmpty ? "nobody" : row.to.joined(separator: ", ")) }
    if !row.fromName.isBlank { return row.fromName }
    return row.from.isBlank ? "an unreadable sender" : row.from
  }

  static func subject(_ text: String) -> String { text.isBlank ? "(no subject)" : text }

  /// The list's second line: the preview, or what happened to a sent one.
  static func second(_ row: MailRow) -> String {
    guard row.direction == "out" else { return row.preview.isBlank ? "(no text)" : row.preview }
    switch row.state {
    case "queued": return "waiting at the relay"
    case "sent": return "delivered"
    case "bounced": return "not delivered: " + (row.lastErr.isBlank ? "the receiver refused it" : row.lastErr)
    case "failed": return "not sent: " + (row.lastErr.isBlank ? "the relay refused it" : row.lastErr)
    default: return row.state
    }
  }

  static func marks(_ row: MailRow) -> String {
    var marks: [String] = []
    if row.unread { marks.append("new") }
    if row.attachmentCount > 0 { marks.append(row.attachmentCount == 1 ? "1 file" : "\(row.attachmentCount) files") }
    if row.spam == "high" { marks.append("spam?") }
    return marks.joined(separator: " · ")
  }

  private static func format(_ seconds: Int64, _ pattern: String, _ zone: TimeZone) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_GB")
    formatter.timeZone = zone
    formatter.dateFormat = pattern
    return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
  }

  /// The hour today, the weekday this week, the date otherwise.
  static func whenShort(_ at: Int64, now: Int64, zone: TimeZone = .current) -> String {
    guard at > 0 else { return "" }
    if format(at, "yyyy-MM-dd", zone) == format(now, "yyyy-MM-dd", zone) { return format(at, "HH:mm", zone) }
    if now - at < 6 * 86400 { return format(at, "EEE HH:mm", zone) }
    return format(at, format(at, "yyyy", zone) == format(now, "yyyy", zone) ? "d MMM" : "d MMM yyyy", zone)
  }

  static func whenLong(_ at: Int64, zone: TimeZone = .current) -> String {
    at > 0 ? format(at, "EEEE d MMMM yyyy, HH:mm", zone) : ""
  }

  static func verdictLines(_ v: MailVerdicts) -> [String] {
    var out: [String] = []
    switch v.spf {
    case "pass": out.append("SPF pass: the sending server may send for the sender's domain")
    case "fail": out.append("SPF fail: the sender's domain says this server may not send for it")
    case "softfail": out.append("SPF softfail: the sender's domain doubts this server")
    case "none": out.append("SPF: the sender's domain publishes no record")
    case "": out.append("SPF not checked")
    default: out.append("SPF " + v.spf)
    }
    if !v.dkimPassBy.isEmpty {
      out.append("DKIM pass: signed by \(v.dkimPassBy), unchanged since")
    } else if v.dkimResult == "fail" {
      out.append("DKIM fail: the signature does not match the message as it arrived")
    } else if v.dkimResult.isEmpty || v.dkimResult == "none" {
      out.append("DKIM: no signature")
    } else {
      out.append("DKIM " + v.dkimResult)
    }
    switch v.dmarc {
    case "pass": out.append("DMARC: aligned with the From address (\(v.dmarcAligned))")
    case "fail":
      out.append("DMARC: NOT aligned with the From address"
        + (v.dmarcPolicy.isEmpty ? "" : ", and the domain asks for \(v.dmarcPolicy)"))
    case "none":
      out.append(v.dmarcAligned.isEmpty ? "DMARC: no policy published" : "DMARC: aligned (\(v.dmarcAligned)), no policy published")
    case "": out.append("DMARC not checked")
    default: out.append("DMARC " + v.dmarc)
    }
    switch v.reverse {
    case "ok": out.append("reverse DNS ok" + (v.heloMatch ? ", matches the server's name" : ""))
    case "none": out.append("no reverse DNS for the sending server")
    case "mismatch": out.append("reverse DNS does not point back at the sending server")
    case "relay": out.append("from the relay itself")
    default: out.append("reverse DNS not checked")
    }
    if !v.screen.isEmpty { out.append("headers: " + v.screen.joined(separator: "; ")) }
    return out
  }

  /// "low" is the absence of signs against a message, not proof of who sent it: only one whose
  /// From domain was proven is called genuine.
  static func spamLine(_ v: MailVerdicts) -> String {
    let proven = v.dmarc == "pass" || !v.dmarcAligned.isEmpty
    let head = switch v.spam {
    case "high": "likely spam"
    case "medium": "possibly spam"
    case "low": proven ? "looks genuine" : "no signs of spam, sender not proven"
    default: "not judged"
    }
    return v.spamReasons.isEmpty ? head : head + " · " + v.spamReasons.joined(separator: ", ")
  }

  /// Reply-To when set, else the sender; reply-all adds everyone but us.
  static func reply(to row: MailRow, own: String, all: Bool) -> (to: [String], cc: [String]) {
    let me = own.lowercased()
    let to = (row.direction == "out" ? row.to : [row.replyTo.isBlank ? row.from : row.replyTo]).filter { !$0.isBlank }
    guard all else { return (to, []) }
    var cc: [String] = []
    let known = Set(to.map { $0.lowercased() })
    for address in (row.to + row.cc).map({ $0.lowercased() })
    where address != me && !address.isBlank && !known.contains(address) && !cc.contains(address) {
      cc.append(address)
    }
    let others = to.filter { $0.lowercased() != me }
    return (others.isEmpty ? to : others, cc)
  }

  static func replySubject(_ s: String) -> String { s.lowercased().hasPrefix("re:") ? s : "Re: " + s }
  static func forwardSubject(_ s: String) -> String {
    s.lowercased().hasPrefix("fwd:") || s.lowercased().hasPrefix("fw:") ? s : "Fwd: " + s
  }

  static func bytes(_ n: Int64) -> String {
    if n < 1024 { return "\(n) B" }
    if n < 1024 * 1024 { return String(format: "%.0f KB", Double(n) / 1024) }
    return String(format: "%.1f MB", Double(n) / 1_048_576)
  }

  static func attachmentLine(_ a: MailAttachment) -> String {
    a.kept ? "\(a.name) · \(bytes(a.bytes))" + (a.mime.isBlank ? "" : " · \(a.mime)") : "\(a.name) · not kept"
  }

  /// A name safe to hand to the Files sheet: the box's name came from a stranger's message.
  static func fileName(_ name: String) -> String {
    let last = name.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init) ?? ""
    let clean = String(last.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0 != ":" })
      .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    return clean.isEmpty ? "attachment" : String(clean.suffix(120))
  }

  static func empty(folder: String, query: String) -> String {
    if !query.isBlank { return "nothing matches \"\(query)\"" }
    return folder == "sent" ? "nothing sent yet" : folder == "archive" ? "nothing archived" : "no mail yet"
  }

  static func counts(inbox: Int, unseen: Int, sent: Int, waiting: Int) -> String {
    var parts = [inbox == 1 ? "1 message" : "\(inbox) messages"]
    if unseen > 0 { parts.append("\(unseen) new") }
    if sent > 0 { parts.append("\(sent) sent") }
    if waiting > 0 { parts.append("\(waiting) waiting at the relay") }
    return parts.joined(separator: " · ")
  }

  static func addresses(_ text: String) -> [String] {
    text.split { ",; \n".contains($0) }.map(String.init)
  }

  static func statusLine(ready: Bool, lastPull: Int64, lastOk: Int64, lastErr: String, queued: Int, now: Int64) -> String {
    if !ready { return "set the address, the relay and the box id, then paste the records and the relay's line" }
    if lastPull <= 0 { return "waiting for the first pull (within two minutes of unlock)" }
    let ago = lastOk > 0 ? DayWords.since(max(0, now - lastOk)) : ""
    if !lastErr.isBlank { return lastOk <= 0 ? "no pull has worked yet: \(lastErr)" : "last good pull \(ago), now: \(lastErr)" }
    return "pulled \(ago)" + (queued > 0 ? " · \(queued) still on the relay" : "")
  }
}

extension String {
  nonisolated var isBlank: Bool { allSatisfy(\.isWhitespace) }
}
