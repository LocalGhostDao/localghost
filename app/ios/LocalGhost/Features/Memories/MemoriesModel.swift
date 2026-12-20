import Foundation
import Observation

@MainActor
@Observable
final class MemoriesModel {
  private(set) var all: [BoxMemory] = []
  private(set) var load: BoxListLoad = .loading
  var chip: MemoryKind = .all
  var filter = ""

  /// The memory whose page is open, its links and parts once the box has said.
  private(set) var open: BoxMemory?
  private(set) var links: [MemoryLink] = []
  private(set) var parts: [BoxMemory] = []
  private(set) var armedDelete = false
  private(set) var working = false
  private(set) var actionError: String?

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting
  @ObservationIgnored private var opening = 0
  /// A memory asked for from HOME before the list was read: opened once it is.
  @ObservationIgnored private var pendingFocus: Int64?

  static let titleLimit = 160
  static let bodyLimit = 2000

  init(client: @escaping @MainActor () throws -> any BoxRequesting) {
    self.client = client
  }

  /// The chip's memories, matching every word of the filter, anchors first then newest.
  var shown: [BoxMemory] {
    let words = filter.lowercased().split(whereSeparator: \.isWhitespace)
    return all.filter { memory in
      guard chip.shows(memory) else { return false }
      let text = (memory.title + " " + memory.body).lowercased()
      return words.allSatisfy { text.contains($0) }
    }
    .sorted { $0.anchor == $1.anchor ? $0.createdAt > $1.createdAt : $0.anchor }
  }

  func count(_ kind: MemoryKind) -> Int { all.filter(kind.matches).count }

  func refresh() async {
    if all.isEmpty { load = .loading }
    do {
      all = try await client().memories()
      load = .loaded
      if let open, let fresh = all.first(where: { $0.id == open.id }) { self.open = fresh }
      if let id = pendingFocus {
        pendingFocus = nil
        await showLinked(id)
      }
    } catch is CancellationError {
      return
    } catch {
      if all.isEmpty { load = .failed("The box did not answer: it may be locked, or the session ended.") }
    }
  }

  /// Opens a memory's page: the box is told, and answers with what it is linked to.
  func show(_ memory: BoxMemory) async {
    opening += 1
    let mine = opening
    open = memory
    links = []
    parts = []
    armedDelete = false
    actionError = nil
    guard let box = try? client() else { return }
    let linked = (try? await box.openMemory(memory.id)) ?? []
    let wholeParts = memory.partOf.isEmpty && !memory.ref.isEmpty
      ? ((try? await box.memoryParts(of: memory.ref)) ?? []) : []
    guard mine == opening else { return }
    links = linked
    parts = wholeParts.filter { $0.id != memory.id }
  }

  /// Opens a memory by id: now when the list has it, else once the list is read.
  func focus(_ id: Int64) async {
    if all.contains(where: { $0.id == id }) {
      await showLinked(id)
    } else {
      pendingFocus = id
    }
  }

  func showLinked(_ id: Int64) async {
    if let memory = all.first(where: { $0.id == id }) { await show(memory) }
  }

  func close() {
    opening += 1
    open = nil
    links = []
    parts = []
    armedDelete = false
    actionError = nil
  }

  static func check(title: String, body: String) -> String? {
    let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    if title.isEmpty { return "A memory needs a title." }
    if title.count > titleLimit { return "The title is longer than \(titleLimit) characters." }
    if body.count > bodyLimit { return "The text is longer than \(bodyLimit) characters." }
    return nil
  }

  /// Writes a new memory of the person's own. True when the box took it.
  func add(title: String, body: String) async -> Bool {
    if let problem = Self.check(title: title, body: body) {
      actionError = problem
      return false
    }
    var added = false
    await act {
      _ = try await $0.addMemory(
        title: title.trimmingCharacters(in: .whitespacesAndNewlines),
        body: body.trimmingCharacters(in: .whitespacesAndNewlines)
      )
      added = true
    }
    if added { await refresh() }
    return added
  }

  func edit(title: String, body: String) async -> Bool {
    guard let memory = open else { return false }
    if let problem = Self.check(title: title, body: body) {
      actionError = problem
      return false
    }
    let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
    var done = false
    await act {
      try await $0.editMemory(memory.id, title: cleanTitle, body: cleanBody)
      let changed = memory.with(title: cleanTitle, body: cleanBody)
      self.replace(changed)
      done = true
    }
    return done
  }

  func toggleAnchor() async {
    guard let memory = open else { return }
    await act {
      try await $0.markMemory(memory.id, anchor: !memory.anchor)
      self.replace(memory.with(anchor: !memory.anchor))
    }
  }

  /// The first tap arms, the second deletes on the box for good.
  func tapDelete() async {
    guard let memory = open else { return }
    guard armedDelete else {
      armedDelete = true
      return
    }
    armedDelete = false
    await act {
      try await $0.deleteMemory(memory.id)
      self.all.removeAll { $0.id == memory.id }
      self.close()
    }
  }

  private func replace(_ memory: BoxMemory) {
    if let index = all.firstIndex(where: { $0.id == memory.id }) { all[index] = memory }
    if open?.id == memory.id { open = memory }
  }

  private func act(_ work: @MainActor (any BoxRequesting) async throws -> Void) async {
    guard !working else { return }
    working = true
    actionError = nil
    defer { working = false }
    do {
      try await work(try client())
    } catch is CancellationError {
      return
    } catch {
      actionError = "The box did not take that. Nothing was changed."
    }
  }
}
