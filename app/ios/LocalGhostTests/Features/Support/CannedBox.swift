import Foundation
@testable import LocalGhost

/// A box that answers JSON calls from a table ("GET /v1/x" -> JSON) and records every call, so a
/// screen's model is tested against the box's real answer shapes without a network.
nonisolated final class CannedBox: BoxRequesting, @unchecked Sendable {
  struct Call: Equatable {
    let method: String
    let path: String
    let body: String
  }

  private let lock = NSLock()
  private var answers: [String: Result<Data, Error>] = [:]
  private var recorded: [Call] = []
  private var uploadsAllowed: Int?

  init(_ answers: [String: String] = [:]) {
    for (key, json) in answers { self.answers[key] = .success(Data(json.utf8)) }
  }

  var calls: [Call] { lock.withLock { recorded } }

  func answer(_ key: String, json: String) {
    lock.withLock { answers[key] = .success(Data(json.utf8)) }
  }

  func fail(_ key: String, with error: Error) {
    lock.withLock { answers[key] = .failure(error) }
  }

  func getJSON<Answer: Decodable & Sendable>(_ path: String) async throws -> Answer {
    try reply("GET", path, body: "")
  }

  func postJSON<Body: Encodable & Sendable, Answer: Decodable & Sendable>(
    _ path: String, body: Body
  ) async throws -> Answer {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try reply("POST", path, body: String(decoding: try encoder.encode(body), as: UTF8.self))
  }

  /// Uploads after the first n are refused as a box that is not answering.
  func failUploads(after count: Int) {
    lock.withLock { uploadsAllowed = count }
  }

  /// Recorded as UPLOAD, the body being "Header=value&… content-type size".
  func uploadFile(_ path: String, file: URL, contentType: String, headers: [String: String]) async throws {
    let size = (try? Data(contentsOf: file).count) ?? -1
    let note = headers.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
      + " \(contentType) \(size)"
    let refused: Bool = lock.withLock {
      recorded.append(Call(method: "UPLOAD", path: path, body: note))
      guard let allowed = uploadsAllowed else { return false }
      if allowed > 0 {
        uploadsAllowed = allowed - 1
        return false
      }
      return true
    }
    if refused { throw BoxChannelError.appearsDown }
  }

  func getData(_ path: String) async throws -> Data {
    let answer: Result<Data, Error>? = lock.withLock {
      recorded.append(Call(method: "GET", path: path, body: ""))
      return answers["GET \(path)"]
    }
    guard let answer else { throw BoxChannelError.unexpected(404) }
    return try answer.get()
  }

  private func reply<Answer: Decodable>(_ method: String, _ path: String, body: String) throws -> Answer {
    let answer: Result<Data, Error>? = lock.withLock {
      recorded.append(Call(method: method, path: path, body: body))
      return answers["\(method) \(path)"]
    }
    guard let answer else { throw BoxChannelError.unexpected(404) }
    return try JSONDecoder().decode(Answer.self, from: answer.get())
  }
}
