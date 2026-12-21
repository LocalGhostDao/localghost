import Foundation
import Observation

// YOUR WORK: the person's public commits on GitHub (`/v1/github`) and their Anchor Terminal account
// (`/v1/anchor`), which the box reads every six hours and keeps as memories. The key an invite code
// becomes stays on the box and is never read back.

nonisolated enum WorkAccount: String, CaseIterable, Sendable {
  case anchor, github

  var name: String { self == .anchor ? "Anchor Terminal" : "GitHub" }
  var hint: String { self == .anchor ? "anchorterminal.com/u/<name>/" : "github.com/<name>" }
  var path: String { "/v1/\(rawValue)" }

  var what: String {
    switch self {
    case .anchor:
      "Your public showcase needs no key: the box reads it every six hours, so anchorterminal.com sees the box's address. An invite code "
        + "(made on your showcase page there) lets the box read what you decided and why as well. The key it becomes could also write "
        + "there; the box only reads."
    case .github:
      "Public repositories only, and no key: the box asks GitHub every six hours for the commits under your name, so GitHub sees the box's "
        + "address beside it. What you committed each day becomes a memory and part of that day's story."
    }
  }

  var unlink: String {
    switch self {
    case .anchor:
      "The box forgets the key and deletes the memories that came from there. The ones you rewrote stay. The account itself is not "
        + "touched: take the box off its page of agents too."
    case .github: "The box forgets the name and deletes the memories made from your commits. The ones you rewrote stay."
    }
  }
}

nonisolated struct WorkAccountState: Decodable, Sendable, Equatable {
  let ok: Bool
  let why: String
  let user: String
  let hasKey: Bool
  let memories: Int
  let readAt: Int64
  let decisions: Int
  let leftOut: Int
  /// How the last reading went, a part at a time; empty for well.
  let troubles: [String]

  private enum Outer: String, CodingKey { case ok, why, anchor, github }
  private enum Key: String, CodingKey { case user, hasKey, memories, state }
  private enum State: String, CodingKey { case at, showcase, room, decisions, leftOut, why }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: Outer.self)
    ok = v.flag(.ok)
    why = v.text(.why)
    let account = (try? v.nestedContainer(keyedBy: Key.self, forKey: .anchor)) ?? (try? v.nestedContainer(keyedBy: Key.self, forKey: .github))
    let state = try? account?.nestedContainer(keyedBy: State.self, forKey: .state)
    user = account?.text(.user) ?? ""
    hasKey = account?.flag(.hasKey) ?? false
    memories = account?.count(.memories) ?? 0
    readAt = state?.whole(.at) ?? 0
    decisions = state?.count(.decisions) ?? 0
    leftOut = state?.count(.leftOut) ?? 0
    troubles = [("the showcase: ", state?.text(.showcase)), ("the room: ", state?.text(.room)), ("", state?.text(.why))]
      .compactMap { label, text in text.flatMap { $0.isBlank ? nil : label + $0 } }
  }

  func line(_ account: WorkAccount, now: Int64) -> String {
    if user.isEmpty {
      return "not linked · " + (account == .anchor ? "what you work on and how, from your showcase, as memories" : "what you committed each day, as memories")
    }
    if readAt == 0 { return "\(user) · not read yet" }
    var parts = [user, memories == 1 ? "1 memory" : "\(memories) memories"]
    if hasKey, !troubles.contains(where: { $0.hasPrefix("the room") }) {
      parts.append((decisions == 1 ? "1 decision" : "\(decisions) decisions") + (leftOut > 0 ? " (\(leftOut) about your machines left there)" : ""))
    }
    parts.append("read \(DayWords.since(now - readAt))")
    return (parts + troubles).joined(separator: " · ")
  }
}

private nonisolated struct WorkAsk: Encodable, Sendable {
  var user: String?
  var key: String?
  var now: Bool?
  var forget: Bool?
}

@MainActor
@Observable
final class WorkAccountModel {
  let account: WorkAccount
  private(set) var state: WorkAccountState?
  private(set) var asked = false
  private(set) var busy = false
  private(set) var armed = false
  private(set) var result = ""
  var user = ""
  var key = ""

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting

  init(_ account: WorkAccount, client: @escaping @MainActor () throws -> any BoxRequesting) {
    self.account = account
    self.client = client
  }

  var linked: Bool { state?.user.isEmpty == false }
  private var name: String { user.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var code: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }
  var changed: Bool { !code.isEmpty || (!name.isEmpty && name != state?.user) }

  func load() async {
    let answer: WorkAccountState? = try? await client().getJSON(account.path)
    asked = true
    guard let answer, answer.ok else { return }
    state = answer
    if user.isEmpty { user = answer.user }
  }

  /// Links what was typed, or reads the linked account now. The box asks the site itself, so it
  /// can take a minute.
  func go() async {
    armed = false
    if changed {
      await ask(WorkAsk(user: name, key: account == .anchor ? code : nil), done: "linked, and read")
    } else if linked {
      await ask(WorkAsk(now: true), done: "read")
    }
  }

  /// The first tap arms, the second unlinks.
  func unlink() async {
    guard armed else {
      armed = true
      return
    }
    armed = false
    await ask(WorkAsk(forget: true), done: "unlinked")
  }

  private func ask(_ body: WorkAsk, done: String) async {
    guard !busy else { return }
    busy = true
    result = ""
    defer { busy = false }
    do {
      let answer: WorkAccountState = try await client().postJSON(account.path, body: body, timeout: 120)
      guard answer.ok else {
        result = answer.why.isBlank ? "The box said no." : answer.why
        return
      }
      state = answer
      user = answer.user
      key = ""
      result = done
    } catch is CancellationError {
      return
    } catch {
      result = "The box did not answer."
    }
  }
}
