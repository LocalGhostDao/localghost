import Foundation

/// The map on this iPhone's disk: the world, the indexes and the tiles, as the box cut them, and
/// where the map last looked. None of it is the person's data except the last: which tiles are
/// here and where the camera stood say where someone looks. So the files are readable only while
/// the iPhone is unlocked, never backed up, and gone when the box is forgotten.
actor MapStore {
  static let shared = MapStore()

  private let folder: URL
  private let files = FileManager.default

  init(folder: URL = MapStore.defaultFolder) { self.folder = folder }

  static var defaultFolder: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("LocalGhost/map", isDirectory: true)
  }

  func read(_ name: String) -> Data? { try? Data(contentsOf: folder.appendingPathComponent(name)) }

  /// Whether a tile was fetched long enough ago that the box may have cut a better one since.
  func isOld(_ name: String) -> Bool {
    let values = try? folder.appendingPathComponent(name).resourceValues(forKeys: [.contentModificationDateKey])
    guard let date = values?.contentModificationDate else { return true }
    return Date().timeIntervalSince(date) > 30 * 86400
  }

  /// The landmasses on disk, the most detailed first.
  func worlds() -> [String] {
    ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix("world-") }
      .map { ($0, (try? folder.appendingPathComponent($0).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
      .sorted { $0.1 > $1.1 }.map(\.0)
  }

  func has(_ name: String) -> Bool { files.fileExists(atPath: folder.appendingPathComponent(name).path) }

  func write(_ name: String, _ data: Data) {
    let file = folder.appendingPathComponent(name)
    try? files.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.protectionKey: FileProtectionType.complete]
    )
    var root = folder
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? root.setResourceValues(values)
    try? data.write(to: file, options: [.atomic, .completeFileProtection])
  }

  /// The world files other than the ones named.
  func dropWorlds(except kept: Set<String>) {
    for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix("world-") && !kept.contains(name) {
      try? files.removeItem(at: folder.appendingPathComponent(name))
    }
  }

  func size() -> Int64 {
    guard let walk = files.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
    var total: Int64 = 0
    while let file = walk.nextObject() as? URL {
      total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
    return total
  }

  func clear() { try? files.removeItem(at: folder) }

  static func land(_ cell: Int) -> String { "land/\(cell).glt" }
  static func road(_ key: RoadTiles.Key) -> String { "road/\(key.level)-\(key.x)-\(key.y).glr" }
}
