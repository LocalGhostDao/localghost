import Foundation

nonisolated struct BoxRange: Sendable {
  let data: Data
  let total: Int64
  let type: String
}

/// Plain JSON calls over the signed-in channel. The screens built after Home and the chat go
/// through these two, so a new screen adds an extension on this protocol, not a new protocol that
/// every fake channel in the tests has to grow.
protocol BoxRequesting: Sendable {
  func getJSON<Answer: Decodable & Sendable>(_ path: String) async throws -> Answer
  func postJSON<Body: Encodable & Sendable, Answer: Decodable & Sendable>(
    _ path: String, body: Body
  ) async throws -> Answer
  /// The bytes of a picture, not JSON.
  func getData(_ path: String) async throws -> Data
  /// A file sent as it is, with its own content type and headers.
  func uploadFile(_ path: String, file: URL, contentType: String, headers: [String: String]) async throws

  // The three below have defaults, so a fake that does not care about them need not say so.

  /// For a call the box takes its time over (a day being written up, a model thinking).
  func getJSON<Answer: Decodable & Sendable>(_ path: String, timeout: TimeInterval) async throws -> Answer
  func postJSON<Body: Encodable & Sendable, Answer: Decodable & Sendable>(
    _ path: String, body: Body, timeout: TimeInterval
  ) async throws -> Answer
  /// A file sent as it is, answered in JSON (a question asked aloud).
  func uploadForJSON<Answer: Decodable & Sendable>(
    _ path: String, file: URL, contentType: String, headers: [String: String], timeout: TimeInterval
  ) async throws -> Answer
  /// A stretch of a file on the box.
  func getRange(_ path: String, from: Int64, count: Int64) async throws -> BoxRange
}

extension BoxRequesting {
  func getRange(_: String, from _: Int64, count _: Int64) async throws -> BoxRange { throw BoxChannelError.appearsDown }

  func getJSON<Answer: Decodable & Sendable>(_ path: String, timeout _: TimeInterval) async throws -> Answer {
    try await getJSON(path)
  }

  func postJSON<Body: Encodable & Sendable, Answer: Decodable & Sendable>(
    _ path: String, body: Body, timeout _: TimeInterval
  ) async throws -> Answer {
    try await postJSON(path, body: body)
  }

  func uploadForJSON<Answer: Decodable & Sendable>(
    _: String, file _: URL, contentType _: String, headers _: [String: String], timeout _: TimeInterval
  ) async throws -> Answer {
    throw BoxChannelError.appearsDown
  }
}

extension BoxClient: BoxRequesting {
  func getRange(_ path: String, from: Int64, count: Int64) async throws -> BoxRange {
    try await range(path, from: from, count: count)
  }

  func getJSON<Answer: Decodable & Sendable>(_ path: String) async throws -> Answer {
    try await get(path)
  }

  func postJSON<Body: Encodable & Sendable, Answer: Decodable & Sendable>(
    _ path: String, body: Body
  ) async throws -> Answer {
    try await post(path, body: body)
  }

  func getData(_ path: String) async throws -> Data {
    try await bytes(path)
  }

  func uploadFile(_ path: String, file: URL, contentType: String, headers: [String: String]) async throws {
    _ = try await upload(path, fromFile: file, contentType: contentType, headers: headers)
  }

  func getJSON<Answer: Decodable & Sendable>(_ path: String, timeout: TimeInterval) async throws -> Answer {
    try await get(path, timeout: timeout)
  }

  func postJSON<Body: Encodable & Sendable, Answer: Decodable & Sendable>(
    _ path: String, body: Body, timeout: TimeInterval
  ) async throws -> Answer {
    try await post(path, body: body, timeout: timeout)
  }

  func uploadForJSON<Answer: Decodable & Sendable>(
    _ path: String, file: URL, contentType: String, headers: [String: String], timeout: TimeInterval
  ) async throws -> Answer {
    let data = try await upload(path, fromFile: file, contentType: contentType, headers: headers, timeout: timeout)
    guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw BoxChannelError.malformed }
    return answer
  }
}

/// A path with its query, built so a value can never change the path (URLComponents escapes it).
nonisolated enum BoxPath {
  static func make(_ path: String, _ query: [(String, String)] = []) -> String {
    var components = URLComponents()
    components.path = path
    if !query.isEmpty {
      components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
    }
    return components.string ?? path
  }
}

/// `{"ok":true}`, what the box answers to most actions.
nonisolated struct BoxAck: Decodable, Sendable {
  let ok: Bool
}
