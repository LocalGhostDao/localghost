import Foundation

// MEMORIES: what the box distilled, live rows only, whole memories first (`/v1/memories`). The
// person adds, rewrites, marks and deletes them on the box; deleting is a tombstone the box never
// brings back. Opening a memory's page tells the box (`/open`) and answers with the memories
// linked to it and why.

nonisolated struct BoxMemory: Decodable, Sendable, Equatable, Identifiable {
  let id: Int64
  let title: String
  let body: String
  let kind: String
  let createdAt: Int64
  /// What it was made from: "day:2026-10-03", "outing:2026-09-28", "" for neither.
  let ref: String
  /// The person wrote or rewrote it: its words stand as written.
  let edited: Bool
  /// Marked by the person as one of the few memories their life hangs on.
  let anchor: Bool
  /// On today's front page, what every chat starts from.
  let front: Bool
  /// The trip or outing this is a part of: the list shows the whole in its place.
  let partOf: String
  /// The photos it is about (frame hashes).
  let covers: [String]

  private enum CodingKeys: String, CodingKey {
    case id, title, body, kind, ref, edited, anchor, front, meta
    case createdAt = "created_at"
  }

  private struct Meta: Decodable {
    let partOf: String?
    let covers: [String]?

    private enum CodingKeys: String, CodingKey {
      case covers
      case partOf = "part_of"
    }
  }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decode(Int64.self, forKey: .id)
    title = try values.decodeIfPresent(String.self, forKey: .title) ?? ""
    body = try values.decodeIfPresent(String.self, forKey: .body) ?? ""
    kind = try values.decodeIfPresent(String.self, forKey: .kind) ?? ""
    createdAt = try values.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
    ref = try values.decodeIfPresent(String.self, forKey: .ref) ?? ""
    edited = try values.decodeIfPresent(Bool.self, forKey: .edited) ?? false
    anchor = try values.decodeIfPresent(Bool.self, forKey: .anchor) ?? false
    front = try values.decodeIfPresent(Bool.self, forKey: .front) ?? false
    // the meta is the daemon's own record; a shape this app does not know is not an error
    let meta = try? values.decodeIfPresent(Meta.self, forKey: .meta)
    partOf = meta?.partOf ?? ""
    covers = (meta?.covers ?? []).filter { !$0.isEmpty }
  }

  init(
    id: Int64, title: String, body: String = "", kind: String, createdAt: Int64 = 0, ref: String = "",
    edited: Bool = false, anchor: Bool = false, front: Bool = false, partOf: String = "", covers: [String] = []
  ) {
    self.id = id
    self.title = title
    self.body = body
    self.kind = kind
    self.createdAt = createdAt
    self.ref = ref
    self.edited = edited
    self.anchor = anchor
    self.front = front
    self.partOf = partOf
    self.covers = covers
  }

  func with(title: String, body: String) -> BoxMemory {
    BoxMemory(id: id, title: title, body: body, kind: kind, createdAt: createdAt, ref: ref,
      edited: true, anchor: anchor, front: front, partOf: partOf, covers: covers)
  }

  func with(anchor: Bool) -> BoxMemory {
    BoxMemory(id: id, title: title, body: body, kind: kind, createdAt: createdAt, ref: ref,
      edited: edited, anchor: anchor, front: front, partOf: partOf, covers: covers)
  }
}

nonisolated struct MemoryLink: Decodable, Sendable, Equatable, Identifiable {
  let id: Int64
  let title: String
  let kind: String
  let why: String
  let anchor: Bool

  private enum CodingKeys: String, CodingKey { case id, title, kind, why, anchor }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decode(Int64.self, forKey: .id)
    title = try values.decodeIfPresent(String.self, forKey: .title) ?? ""
    kind = try values.decodeIfPresent(String.self, forKey: .kind) ?? ""
    why = try values.decodeIfPresent(String.self, forKey: .why) ?? ""
    anchor = try values.decodeIfPresent(Bool.self, forKey: .anchor) ?? false
  }
}

/// MEMORIES' chips: Android's MemoryKinds.
nonisolated enum MemoryKind: String, CaseIterable, Sendable {
  case all
  case anchors
  case me
  case distilled
  case people
  case places
  case noticed
  case trips
  case months
  case days
  case outings
  case work
  case yours

  var label: String {
    switch self {
    case .anchors: "◆ anchors"
    case .yours: "written by me"
    default: rawValue
    }
  }

  private var kinds: Set<String> {
    switch self {
    case .all, .anchors: []
    case .me: ["me"]
    case .distilled: ["distilled", "person", "place", "insight"]
    case .people: ["person"]
    case .places: ["place"]
    case .noticed: ["insight"]
    case .trips: ["trip"]
    case .months: ["month"]
    case .days: ["day", "episode"]
    case .outings: ["outing"]
    case .work: ["work"]
    case .yours: ["user"]
    }
  }

  func matches(_ memory: BoxMemory) -> Bool {
    switch self {
    case .all: true
    case .anchors: memory.anchor
    default: kinds.contains(memory.kind)
    }
  }

  /// Under "all", a part of something else shows by its whole, unless the person marked it.
  func shows(_ memory: BoxMemory) -> Bool {
    matches(memory) && (self != .all || memory.partOf.isEmpty || memory.anchor)
  }
}

private nonisolated struct MemoryRef: Encodable, Sendable { let id: Int64 }
private nonisolated struct MemoryWords: Encodable, Sendable {
  var id: Int64?
  let title: String
  let body: String
}
private nonisolated struct MemoryMark: Encodable, Sendable {
  let id: Int64
  let on: Bool
}
private nonisolated struct MemoryList: Decodable, Sendable {
  let memories: [BoxMemory]?
}
private nonisolated struct MemoryLinks: Decodable, Sendable {
  let links: [MemoryLink]?
}
private nonisolated struct MemoryAdded: Decodable, Sendable {
  let ok: Bool
  let id: Int64?
}

extension BoxRequesting {
  func memories(limit: Int = 600) async throws -> [BoxMemory] {
    let list: MemoryList = try await getJSON(BoxPath.make("/v1/memories", [("limit", String(limit))]))
    return list.memories ?? []
  }

  /// One whole's parts (a trip's outings and days), for its page.
  func memoryParts(of ref: String) async throws -> [BoxMemory] {
    let list: MemoryList = try await getJSON(BoxPath.make("/v1/memories", [("part_of", ref)]))
    return list.memories ?? []
  }

  func openMemory(_ id: Int64) async throws -> [MemoryLink] {
    let answer: MemoryLinks = try await postJSON("/v1/memories/open", body: MemoryRef(id: id))
    return answer.links ?? []
  }

  func addMemory(title: String, body: String) async throws -> Int64 {
    let answer: MemoryAdded = try await postJSON("/v1/memories/add", body: MemoryWords(title: title, body: body))
    guard answer.ok, let id = answer.id else { throw BoxChannelError.malformed }
    return id
  }

  func editMemory(_ id: Int64, title: String, body: String) async throws {
    let _: BoxAck = try await postJSON("/v1/memories/edit", body: MemoryWords(id: id, title: title, body: body))
  }

  func markMemory(_ id: Int64, anchor: Bool) async throws {
    let _: BoxAck = try await postJSON("/v1/memories/anchor", body: MemoryMark(id: id, on: anchor))
  }

  func deleteMemory(_ id: Int64) async throws {
    let _: BoxAck = try await postJSON("/v1/memories/delete", body: MemoryRef(id: id))
  }
}
