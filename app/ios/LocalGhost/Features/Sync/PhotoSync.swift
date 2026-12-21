import CryptoKit
import Foundation
import Observation
import Photos
import UniformTypeIdentifiers

// SENDING THE PHOTO LIBRARY TO THE BOX, as the Android app's CameraReader does: the files exactly
// as shot (the original resource, no re-encode), oldest first after where the box says this
// iPhone got to (`/v1/sync/cursor`, per device, so a reinstall carries on). Each file's hash is
// framed's own (hex of the first 16 bytes of its SHA-256), so the box can say it already has a
// file before it is sent (`/v1/frames/exists`); what it lacks goes to `/v1/frames/upload` with the
// time it was taken (`X-Ghost-Taken`). Only while the app is open and in front: there is no
// background sync on iOS yet.

nonisolated enum SyncKind: String, CaseIterable, Sendable {
  case photo
  case video
}

/// One item of the library, as the sync needs it.
nonisolated struct LibraryItem: Sendable, Equatable {
  let id: String
  let createdMs: Int64
  let kind: SyncKind
}

nonisolated enum LibraryAccess: Equatable, Sendable {
  case notAsked
  case all
  /// The person chose some photos: only those are sent.
  case limited
  case denied
  case restricted

  var canRead: Bool { self == .all || self == .limited }

  static func of(_ status: PHAuthorizationStatus) -> Self {
    switch status {
    case .notDetermined: .notAsked
    case .authorized: .all
    case .limited: .limited
    case .denied: .denied
    case .restricted: .restricted
    @unknown default: .restricted
    }
  }
}

/// What the sync asks of the library. Closures, so the tests never touch the person's photos.
struct PhotoLibraryClient {
  let access: @MainActor () -> LibraryAccess
  let requestAccess: @MainActor () async -> LibraryAccess
  /// Up to `limit` items of a kind taken after `afterMs`, oldest first.
  let items: @MainActor (SyncKind, Int64, Int) -> [LibraryItem]
  /// Writes the item's original bytes to the file; answers its content type.
  let export: @MainActor (LibraryItem, URL) async throws -> String

  static let live = PhotoLibraryClient(
    access: { LibraryAccess.of(PHPhotoLibrary.authorizationStatus(for: .readWrite)) },
    requestAccess: { LibraryAccess.of(await PHPhotoLibrary.requestAuthorization(for: .readWrite)) },
    items: { kind, afterMs, limit in
      let options = PHFetchOptions()
      options.predicate = NSPredicate(
        format: "creationDate > %@", Date(timeIntervalSince1970: TimeInterval(afterMs) / 1000) as NSDate
      )
      options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
      options.fetchLimit = limit
      let assets = PHAsset.fetchAssets(with: kind == .photo ? .image : .video, options: options)
      var out: [LibraryItem] = []
      assets.enumerateObjects { asset, _, _ in
        let created = Int64((asset.creationDate ?? Date()).timeIntervalSince1970 * 1000)
        out.append(LibraryItem(id: asset.localIdentifier, createdMs: created, kind: kind))
      }
      return out
    },
    export: { item, file in try await LibraryExport.write(item.id, kind: item.kind, to: file) }
  )
}

/// PhotoKit's objects made and used in one place, off the main actor; its reply comes on a queue
/// of its own.
nonisolated enum LibraryExport {
  static func write(_ id: String, kind: SyncKind, to file: URL) async throws -> String {
    guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else {
      throw SyncError.gone
    }
    let resources = PHAssetResource.assetResources(for: asset)
    let wanted: PHAssetResourceType = kind == .photo ? .photo : .video
    guard let original = resources.first(where: { $0.type == wanted }) ?? resources.first else {
      throw SyncError.gone
    }
    let type = UTType(original.uniformTypeIdentifier)?.preferredMIMEType
      ?? (kind == .photo ? "image/*" : "application/octet-stream")
    let options = PHAssetResourceRequestOptions()
    options.isNetworkAccessAllowed = true // an original kept in iCloud comes down first
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
      PHAssetResourceManager.default().writeData(for: original, toFile: file, options: options) { @Sendable error in
        if let error { done.resume(throwing: error) } else { done.resume() }
      }
    }
    return type
  }
}

nonisolated enum SyncError: Error, Equatable {
  /// The item is no longer in the library.
  case gone
}

nonisolated enum FrameHash {
  /// framed's identity: hex of the first 16 bytes of the SHA-256 of the bytes, 32 characters.
  static func of(file: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var hasher = SHA256()
    while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
      hasher.update(data: chunk)
    }
    return hex(Data(hasher.finalize()))
  }

  static func of(data: Data) -> String {
    hex(Data(SHA256.hash(data: data)))
  }

  private static func hex(_ digest: Data) -> String {
    digest.prefix(16).map { String(format: "%02x", $0) }.joined()
  }
}

private nonisolated struct CursorPosition: Decodable, Sendable {
  let ts: Int64?
}

private nonisolated struct CursorReport: Encodable, Sendable {
  let kind: String
  let ts: Int64
  let id: Int64
}

private nonisolated struct HashList: Encodable, Sendable { let hashes: [String] }
private nonisolated struct HaveList: Decodable, Sendable { let have: [String]? }
private nonisolated struct CursorAck: Decodable, Sendable {}

private nonisolated struct SyncReset: Decodable, Sendable { let reset: Bool }
private nonisolated struct NoBody: Encodable, Sendable {}

extension BoxRequesting {
  /// Where the box says this iPhone got to, per kind, in milliseconds.
  func resetSync() async throws -> Bool {
    let answer: SyncReset = try await postJSON("/v1/sync/reset", body: NoBody())
    return answer.reset
  }

  func syncCursor() async throws -> [SyncKind: Int64] {
    let answer: [String: CursorPosition] = try await getJSON("/v1/sync/cursor")
    var out: [SyncKind: Int64] = [:]
    for kind in SyncKind.allCases { out[kind] = answer[kind.rawValue]?.ts ?? 0 }
    return out
  }

  func reportSyncCursor(_ kind: SyncKind, ms: Int64) async throws {
    let _: CursorAck = try await postJSON("/v1/sync/cursor", body: CursorReport(kind: kind.rawValue, ts: ms, id: 0))
  }

  /// The hashes of these the box already has.
  func framesOnBox(_ hashes: [String]) async throws -> Set<String> {
    let answer: HaveList = try await postJSON("/v1/frames/exists", body: HashList(hashes: hashes))
    return Set(answer.have ?? [])
  }

  func sendFrame(_ file: URL, contentType: String, takenMs: Int64) async throws {
    try await uploadFile(
      "/v1/frames/upload", file: file, contentType: contentType,
      headers: ["X-Ghost-Taken": String(takenMs)]
    )
  }
}

@MainActor
@Observable
final class PhotoSyncModel {
  enum Phase: Equatable {
    case idle
    case running(SyncKind)
    case done
    case stopped(String)
  }

  private(set) var phase: Phase = .idle
  private(set) var access: LibraryAccess
  private(set) var sent = 0
  private(set) var alreadyThere = 0
  private(set) var failed = 0
  private(set) var lastRun: Date?

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting
  @ObservationIgnored private let library: PhotoLibraryClient
  @ObservationIgnored private let now: () -> Date
  @ObservationIgnored private let batch: Int
  @ObservationIgnored private let scratch: URL
  @ObservationIgnored private var task: Task<Void, Never>?

  init(
    client: @escaping @MainActor () throws -> any BoxRequesting,
    library: PhotoLibraryClient = .live,
    now: @escaping () -> Date = { Date() },
    batch: Int = 20,
    scratch: URL = FileManager.default.temporaryDirectory.appendingPathComponent("localghost-sync", isDirectory: true)
  ) {
    self.client = client
    self.library = library
    self.now = now
    self.batch = batch
    self.scratch = scratch
    access = library.access()
  }

  var isRunning: Bool {
    switch phase {
    case .running: true
    default: false
    }
  }

  func refreshAccess() { access = library.access() }

  func askAccess() async {
    access = await library.requestAccess()
  }

  func start() {
    guard !isRunning else { return }
    task = Task { await run() }
  }

  /// The box forgets how far this iPhone got: the next run offers everything again, and the box
  /// takes only what it lacks. Another phone's place is untouched.
  func startOver(tapped armed: Bool) async -> String {
    guard armed else { return "Tap again to offer everything from the beginning. The box skips what it already has, so it costs time and no copies." }
    guard let box = try? client(), (try? await box.resetSync()) == true else { return "The box did not answer. Nothing was changed." }
    return "> done, the next run walks the whole library"
  }

  func stop() {
    task?.cancel()
  }

  /// One run: each kind from the box's cursor to the newest, a batch at a time.
  func run() async {
    access = library.access()
    guard access.canRead else {
      phase = .stopped("LocalGhost cannot read the photo library. Allow it in Permissions.")
      return
    }
    sent = 0
    alreadyThere = 0
    failed = 0
    defer {
      try? FileManager.default.removeItem(at: scratch)
      lastRun = now()
    }
    do {
      try FileManager.default.createDirectory(
        at: scratch, withIntermediateDirectories: true,
        attributes: [.protectionKey: FileProtectionType.complete]
      )
      let box = try client()
      let cursors = try await box.syncCursor()
      let nowMs = Int64(now().timeIntervalSince1970 * 1000)
      for kind in SyncKind.allCases {
        phase = .running(kind)
        var cursor = cursors[kind] ?? 0
        // a position more than a day ahead was carried there by a future-dated file: start over
        // (Android's Cursor.fromBox); the hashes keep anything already sent from going again
        if cursor > nowMs + 86_400_000 { cursor = 0 }
        while !Task.isCancelled {
          let items = library.items(kind, cursor, batch)
          if items.isEmpty { break }
          let failedBefore = failed
          guard let reached = try await send(items, to: box) else { break }
          // never past now: a file dated next year must not carry the cursor there
          cursor = min(reached, nowMs)
          try await box.reportSyncCursor(kind, ms: cursor)
          // one that would not go stops the run: the next one starts from it
          if failed > failedBefore || items.count < batch { break }
        }
        try Task.checkCancellation()
      }
      phase = failed > 0 ? .stopped("\(failed) could not be sent; the next run tries them again.") : .done
    } catch is CancellationError {
      phase = .stopped("Stopped. The next run carries on from where the box says it got to.")
    } catch {
      phase = .stopped("The box did not answer: it may be locked, or the session ended.")
    }
  }

  /// Sends what the box lacks of a batch, in order. Answers the time of the last item the box
  /// now has with nothing missing before it, nil when the first could not be sent.
  private func send(_ items: [LibraryItem], to box: any BoxRequesting) async throws -> Int64? {
    var files: [(item: LibraryItem, file: URL, type: String, hash: String)] = []
    defer { for entry in files { try? FileManager.default.removeItem(at: entry.file) } }
    for item in items {
      try Task.checkCancellation()
      let file = scratch.appendingPathComponent(UUID().uuidString)
      do {
        let type = try await library.export(item, file)
        let hash = try await Task.detached(priority: .utility) { try FrameHash.of(file: file) }.value
        files.append((item: item, file: file, type: type, hash: hash))
      } catch SyncError.gone {
        continue // deleted from the library since it was listed: nothing to send
      }
    }
    var have: Set<String> = []
    if !files.isEmpty { have = try await box.framesOnBox(files.map { $0.hash }) }
    var reached: Int64?
    for entry in files {
      try Task.checkCancellation()
      if have.contains(entry.hash) {
        alreadyThere += 1
      } else {
        do {
          try await box.sendFrame(entry.file, contentType: entry.type, takenMs: entry.item.createdMs)
          sent += 1
        } catch is CancellationError {
          throw CancellationError()
        } catch {
          failed += 1
          return reached
        }
      }
      reached = entry.item.createdMs
    }
    return reached ?? items.last?.createdMs
  }
}
