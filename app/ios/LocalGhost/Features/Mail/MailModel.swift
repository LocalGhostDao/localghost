import Foundation
import Observation

nonisolated struct MailCounts: Decodable, Sendable, Equatable {
  let inbox: Int
  let unseen: Int
  let sent: Int
  let waiting: Int

  private enum CodingKeys: String, CodingKey { case inbox = "in", unseen, sent, waiting }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    inbox = v.count(.inbox)
    unseen = v.count(.unseen)
    sent = v.count(.sent)
    waiting = v.count(.waiting)
  }
}

nonisolated struct MailPage: Decodable, Sendable {
  let rows: [MailRow]
  let counts: MailCounts?

  private enum CodingKeys: String, CodingKey { case messages, counts }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    rows = v.many(.messages)
    counts = v.maybe(.counts)
  }
}

/// One message whole: the text, the verdicts, the attachments, its thread.
nonisolated struct MailMessage: Decodable, Sendable, Equatable {
  var row: MailRow
  let body: String
  let bodyKind: String
  let verdicts: MailVerdicts?
  let attachments: [MailAttachment]
  let rawSize: Int64
  let thread: [MailRow]

  private enum Outer: String, CodingKey { case message, thread }
  private enum Inner: String, CodingKey { case body, bodyKind, verdicts, attachments, rawSize }

  init(from decoder: Decoder) throws {
    let outer = try decoder.container(keyedBy: Outer.self)
    row = try outer.decode(MailRow.self, forKey: .message)
    let v = try outer.nestedContainer(keyedBy: Inner.self, forKey: .message)
    body = v.text(.body)
    bodyKind = v.text(.bodyKind)
    verdicts = v.maybe(.verdicts)
    attachments = v.many(.attachments)
    rawSize = v.whole(.rawSize)
    thread = outer.many(.thread)
  }
}

nonisolated struct MailOutgoing: Encodable, Sendable, Equatable {
  let to: [String]
  let cc: [String]
  let subject: String
  let body: String
  let replyTo: Int64
  let forwardOf: Int64
  let quote: Bool
}

/// The composer's fields. Kept by the model, so a look at another screen loses no words.
nonisolated struct MailDraft: Sendable, Equatable {
  enum Kind: Sendable { case new, reply, replyAll, forward }
  var kind: Kind = .new
  var to = ""
  var cc = ""
  var subject = ""
  var body = ""
  var quote = true
  var replyTo: Int64 = 0
  var forwardOf: Int64 = 0

  var title: String {
    switch kind {
    case .new: "New message"
    case .reply: "Reply"
    case .replyAll: "Reply to all"
    case .forward: "Forward"
    }
  }

  var outgoing: MailOutgoing {
    MailOutgoing(
      to: MailText.addresses(to), cc: MailText.addresses(cc), subject: subject, body: body,
      replyTo: replyTo, forwardOf: forwardOf, quote: quote
    )
  }
}

private nonisolated struct MailStateBody: Encodable, Sendable {
  let id: Int64
  let state: String
}

private nonisolated struct MailIDBody: Encodable, Sendable { let id: Int64 }
/// Any 200 will do: the caller only wants to know it was taken.
nonisolated struct BoxTaken: Decodable, Sendable { init(from _: Decoder) throws {} }

extension BoxRequesting {
  func mail(folder: String, query: String, before: Int64 = 0) async throws -> MailPage {
    var items = [("folder", folder), ("limit", "50")]
    if before > 0 { items.append(("before", String(before))) }
    if !query.isBlank { items.append(("q", query)) }
    return try await getJSON(BoxPath.make("/v1/mail", items))
  }

  func mailMessage(_ id: Int64) async throws -> MailMessage {
    try await getJSON(BoxPath.make("/v1/mail/message", [("id", String(id))]))
  }

  func mailSet(_ id: Int64, state: String) async throws {
    let _: BoxTaken = try await postJSON("/v1/mail/state", body: MailStateBody(id: id, state: state))
  }

  func mailDelete(_ id: Int64) async throws {
    let _: BoxTaken = try await postJSON("/v1/mail/delete", body: MailIDBody(id: id))
  }

  func mailSend(_ message: MailOutgoing) async throws {
    let _: BoxTaken = try await postJSON("/v1/mail/send", body: message)
  }

  func mailAttachment(_ id: Int64) async throws -> Data {
    try await getData(BoxPath.make("/v1/mail/attachment", [("id", String(id))]))
  }
}

/// MAIL, three pages in one: the list, one message, the composer. Nothing is sent until SEND.
@MainActor
@Observable
final class MailModel {
  private(set) var folder = "inbox"
  private(set) var query = ""
  private(set) var rows: [MailRow] = []
  private(set) var counts: MailCounts?
  private(set) var load: BoxListLoad = .loading
  private(set) var hasMore = false
  private(set) var loadingMore = false
  private(set) var openID: Int64?
  private(set) var message: MailMessage?
  private(set) var messageFailed = false
  private(set) var note = ""
  private(set) var deleteArmed = false
  private(set) var sending = false
  private(set) var sendError = ""
  var draft: MailDraft?

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting
  @ObservationIgnored private var asking = 0
  @ObservationIgnored private var opening = 0
  @ObservationIgnored private var own = ""

  init(client: @escaping @MainActor () throws -> any BoxRequesting) { self.client = client }

  // MARK: The list

  func refresh() async {
    asking += 1
    let mine = asking
    do {
      let page = try await client().mail(folder: folder, query: query)
      guard mine == asking else { return }
      rows = page.rows
      counts = page.counts
      hasMore = page.rows.count >= 50
      load = .loaded
    } catch is CancellationError {
      return
    } catch {
      guard mine == asking else { return }
      if rows.isEmpty { load = .failed("The box did not answer: it may be locked, or the session ended.") }
    }
  }

  func show(folder: String) async {
    guard folder != self.folder else { return }
    self.folder = folder
    await startOver()
  }

  func find(_ text: String) async {
    query = text.trimmingCharacters(in: .whitespacesAndNewlines)
    await startOver()
  }

  private func startOver() async {
    rows = []
    hasMore = false
    load = .loading
    await refresh()
  }

  func more() async {
    guard hasMore, !loadingMore, let last = rows.last else { return }
    loadingMore = true
    defer { loadingMore = false }
    let mine = asking
    guard let page = try? await client().mail(folder: folder, query: query, before: last.id), mine == asking else { return }
    let known = Set(rows.map(\.id))
    rows += page.rows.filter { !known.contains($0.id) }
    counts = page.counts ?? counts
    hasMore = page.rows.count >= 50
  }

  /// A message still on its way: the list is asked again until it landed or bounced.
  var onItsWay: Bool { rows.contains { $0.direction == "out" && $0.state == "queued" } }

  // MARK: One message

  func open(_ id: Int64) async {
    opening += 1
    let mine = opening
    openID = id
    message = nil
    messageFailed = false
    note = ""
    deleteArmed = false
    do {
      let answer = try await client().mailMessage(id)
      if mine == opening { message = answer }
    } catch {
      if mine == opening { messageFailed = true }
    }
    if own.isEmpty { own = (try? await client().mailStatus().settings.address) ?? "" }
  }

  func close() async {
    opening += 1
    openID = nil
    message = nil
    await refresh() // the box marked it read
  }

  func toggleArchived() async {
    guard let row = message?.row else { return }
    let state = row.state == "archived" ? "seen" : "archived"
    do {
      try await client().mailSet(row.id, state: state)
      if message?.row.id == row.id { message?.row.state = state }
      note = ""
    } catch {
      note = "The box did not take that."
    }
  }

  func markUnread() async {
    guard let id = openID else { return }
    do {
      try await client().mailSet(id, state: "new")
      await close()
    } catch {
      note = "The box did not take that."
    }
  }

  /// The first tap arms, the second deletes.
  func delete() async {
    guard let id = openID else { return }
    guard deleteArmed else {
      deleteArmed = true
      return
    }
    deleteArmed = false
    do {
      try await client().mailDelete(id)
      await close()
    } catch {
      note = "The box did not delete it."
    }
  }

  func attachment(_ one: MailAttachment) async -> Data? {
    note = "fetching \(one.name)…"
    guard let data = try? await client().mailAttachment(one.id) else {
      note = "The box did not hand it over."
      return nil
    }
    note = ""
    return data
  }

  // MARK: Writing

  func compose() { start(MailDraft()) }

  func reply(all: Bool) {
    guard let row = message?.row else { return }
    let who = MailText.reply(to: row, own: own, all: all)
    start(MailDraft(
      kind: all ? .replyAll : .reply, to: who.to.joined(separator: ", "), cc: who.cc.joined(separator: ", "),
      subject: MailText.replySubject(row.subject), replyTo: row.id
    ))
  }

  func forward() {
    guard let row = message?.row else { return }
    start(MailDraft(kind: .forward, subject: MailText.forwardSubject(row.subject), forwardOf: row.id))
  }

  private func start(_ draft: MailDraft) {
    sendError = ""
    self.draft = draft
  }

  func send() async {
    guard let outgoing = draft?.outgoing, !outgoing.to.isEmpty, !sending else { return }
    sending = true
    sendError = ""
    defer { sending = false }
    do {
      try await client().mailSend(outgoing)
    } catch {
      sendError = switch error as? BoxChannelError {
      case .unexpected(409): "Mail is not set up: the address and the relay are under MAIL › SET UP."
      case .unexpected(400): "The box refused the message. Is a recipient missing?"
      // it may have gone before the answer was lost, so the person is told to look before trying again
      case .unreachable: "No answer from the box. Look in SENT before sending it again."
      default: error.localizedDescription
      }
      return
    }
    draft = nil
    opening += 1
    openID = nil
    message = nil
    folder = "sent"
    query = ""
    await startOver()
  }
}
