import Foundation

/// Reading the box's answers the way Android does (`optString`, `optInt`): a field that is missing,
/// null or of another kind reads as empty, so an older or a newer box never blanks a whole screen.
extension KeyedDecodingContainer {
  nonisolated func text(_ key: Key) -> String { (try? decode(String.self, forKey: key)) ?? "" }

  nonisolated func number(_ key: Key, or fallback: Double = 0) -> Double {
    (try? decode(Double.self, forKey: key)) ?? fallback
  }

  nonisolated func whole(_ key: Key, or fallback: Int64 = 0) -> Int64 {
    if let value = try? decode(Int64.self, forKey: key) { return value }
    guard let value = try? decode(Double.self, forKey: key), value.isFinite, abs(value) < 9e18 else { return fallback }
    return Int64(value)
  }

  nonisolated func count(_ key: Key, or fallback: Int = 0) -> Int { Int(clamping: whole(key, or: Int64(fallback))) }

  nonisolated func flag(_ key: Key, or fallback: Bool = false) -> Bool {
    (try? decode(Bool.self, forKey: key)) ?? fallback
  }

  nonisolated func many<T: Decodable>(_ key: Key, of _: T.Type = T.self) -> [T] {
    (try? decode([Loose<T>].self, forKey: key))?.compactMap(\.value) ?? []
  }

  nonisolated func maybe<T: Decodable>(_ key: Key, _: T.Type = T.self) -> T? { try? decode(T.self, forKey: key) }
}

/// One element that may not read; the rest of its list still does.
private nonisolated struct Loose<T: Decodable>: Decodable {
  let value: T?
  init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}
