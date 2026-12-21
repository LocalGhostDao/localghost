import Foundation
import Observation
import UIKit

// THE GALLERY AND THE DAYS. The frames the box archived, newest first, a page at a time
// (`/v1/frames/list`, the cursor is the last row's time and hash); each cell's thumbnail and the
// viewer's larger picture come over the same pinned channel (`/v1/frames/thumb`, `/preview`). The
// days are what the box wrote of each one from the photos, the trail, the health sync and the
// check-in (`/v1/days`, `/v1/day`).

nonisolated struct BoxFrame: Decodable, Sendable, Equatable, Identifiable {
  let hash: String
  let takenAt: Int64
  let kind: String
  let name: String
  let place: String
  let description: String
  var tags: [String]
  let duration: Double

  var id: String { hash }
  var isVideo: Bool { kind == "video" }

  private enum CodingKeys: String, CodingKey { case hash, takenAt, kind, name, place, description, tags, duration }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    hash = try values.decode(String.self, forKey: .hash)
    takenAt = try values.decodeIfPresent(Int64.self, forKey: .takenAt) ?? 0
    kind = try values.decodeIfPresent(String.self, forKey: .kind) ?? "photo"
    name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
    place = try values.decodeIfPresent(String.self, forKey: .place) ?? ""
    description = try values.decodeIfPresent(String.self, forKey: .description) ?? ""
    tags = try values.decodeIfPresent([String].self, forKey: .tags) ?? []
    duration = try values.decodeIfPresent(Double.self, forKey: .duration) ?? 0
  }
}

/// What the box wrote of one day, with the sheet it wrote it from.
nonisolated struct BoxDay: Decodable, Sendable, Equatable, Identifiable {
  nonisolated struct Facts: Decodable, Sendable, Equatable {
    let photos: Int?
    let covers: [String]?
    let places: [String]?
    let country: String?
    let steps: Double?
    let sleepMin: Double?
    let exerciseMin: Double?
    let walkM: Double?
    let feeling: String?
    let notes: [String]?
    let events: [String]?
    let birthdays: [String]?
    let chats: [String]?
  }

  let day: String
  let title: String
  let summary: String
  let builtAt: Int64
  let facts: Facts?

  var id: String { day }

  private enum CodingKeys: String, CodingKey { case day, title, summary, builtAt, facts }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    day = try values.decode(String.self, forKey: .day)
    title = try values.decodeIfPresent(String.self, forKey: .title) ?? ""
    summary = try values.decodeIfPresent(String.self, forKey: .summary) ?? ""
    builtAt = try values.decodeIfPresent(Int64.self, forKey: .builtAt) ?? 0
    // the sheet is synthd's: a field this app does not know is not an error
    facts = try? values.decodeIfPresent(Facts.self, forKey: .facts)
  }

  /// "12,345 steps · slept 7 h 20 min · walked 4.2 km": what the sheet counted.
  var counts: String {
    var parts: [String] = []
    if let photos = facts?.photos, photos > 0 { parts.append(photos == 1 ? "1 photo" : "\(photos) photos") }
    if let steps = facts?.steps, steps > 0 {
      parts.append("\(Int(steps).formatted(.number.locale(Locale(identifier: "en_GB")))) steps")
    }
    if let sleep = facts?.sleepMin, sleep > 0 { parts.append("slept \(Int(sleep) / 60) h \(Int(sleep) % 60) min") }
    if let walk = facts?.walkM, walk >= 100 {
      parts.append(String(format: "walked %.1f km", locale: Locale(identifier: "en_GB"), walk / 1000))
    }
    return parts.joined(separator: " · ")
  }
}

private nonisolated struct FrameTagBody: Encodable, Sendable { let hash: String; let tag: String; let action: String }
private nonisolated struct FrameList: Decodable, Sendable { let frames: [BoxFrame]? }
private nonisolated struct DayList: Decodable, Sendable { let days: [BoxDay]? }
private nonisolated struct DayAnswer: Decodable, Sendable { let day: BoxDay? }

nonisolated enum FrameSize: String, Sendable {
  case thumb
  case preview
}

extension BoxRequesting {
  /// The page of frames after the cursor (none for the first page), newest first.
  func frames(before: BoxFrame? = nil, limit: Int = 60) async throws -> [BoxFrame] {
    var query: [(String, String)] = [("limit", String(limit))]
    if let before {
      query += [("before", String(before.takenAt)), ("before_hash", before.hash)]
    }
    let list: FrameList = try await getJSON(BoxPath.make("/v1/frames/list", query))
    return list.frames ?? []
  }

  /// Frames whose place, name or tags hold every word.
  func searchFrames(_ words: String) async throws -> [BoxFrame] {
    let list: FrameList = try await getJSON(BoxPath.make("/v1/frames/search", [("q", words)]))
    return list.frames ?? []
  }

  /// A tag taken off stays off: the box's model never proposes it again.
  func tagFrame(_ hash: String, _ tag: String, add: Bool) async throws {
    let _: BoxTaken = try await postJSON("/v1/frames/tag", body: FrameTagBody(hash: hash, tag: tag, action: add ? "add" : "remove"))
  }

  func frameImage(_ hash: String, size: FrameSize) async throws -> Data {
    try await getData(BoxPath.make("/v1/frames/\(size.rawValue)", [("hash", hash)]))
  }

  func days(before: String = "", limit: Int = 30) async throws -> [BoxDay] {
    var query: [(String, String)] = [("limit", String(limit))]
    if !before.isEmpty { query.append(("before", before)) }
    let list: DayList = try await getJSON(BoxPath.make("/v1/days", query))
    return list.days ?? []
  }

  func day(_ date: String) async throws -> BoxDay? {
    let answer: DayAnswer = try await getJSON(BoxPath.make("/v1/day", [("d", date)]))
    return answer.day
  }
}

/// The pictures already fetched this session, in memory only: nothing of the archive is written
/// to this iPhone's disk. One fetch per picture however many cells ask for it at once.
@MainActor
final class FrameImages {
  private let cache = NSCache<NSString, UIImage>()
  private var inFlight: [String: Task<UIImage?, Never>] = [:]
  let client: @MainActor () throws -> any BoxRequesting

  init(client: @escaping @MainActor () throws -> any BoxRequesting) {
    self.client = client
    cache.countLimit = 400
  }

  func cached(_ hash: String, size: FrameSize) -> UIImage? {
    cache.object(forKey: "\(size.rawValue):\(hash)" as NSString)
  }

  func image(_ hash: String, size: FrameSize) async -> UIImage? {
    let key = "\(size.rawValue):\(hash)"
    if let image = cache.object(forKey: key as NSString) { return image }
    if let running = inFlight[key] { return await running.value }
    let client = self.client
    let task = Task<UIImage?, Never> { @MainActor in
      guard let box = try? client(), let data = try? await box.frameImage(hash, size: size) else { return nil }
      return UIImage(data: data)
    }
    inFlight[key] = task
    let image = await task.value
    inFlight[key] = nil
    if let image { cache.setObject(image, forKey: key as NSString) }
    return image
  }
}
