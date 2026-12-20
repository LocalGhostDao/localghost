import Foundation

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
}

extension BoxClient: BoxRequesting {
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
    try await upload(path, fromFile: file, contentType: contentType, headers: headers)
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
