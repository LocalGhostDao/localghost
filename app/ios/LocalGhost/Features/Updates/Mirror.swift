import CryptoKit
import Foundation

/// localghost.ai's mirror over plain HTTPS: no cookies, no cache, nothing that names the person.
nonisolated struct Mirror: MirrorReading {
  static let base = "https://www.localghost.ai/mirror"

  func fetch(_ path: String, limit: Int64) async throws -> URL {
    guard let url = URL(string: Self.base + path) else { throw URLError(.badURL) }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.timeoutIntervalForRequest = 60
    let session = URLSession(configuration: configuration)
    defer { session.finishTasksAndInvalidate() }
    let (file, response) = try await session.download(from: url, delegate: DownloadCeiling(limit: limit))
    let size = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int.max)
    guard (response as? HTTPURLResponse)?.statusCode == 200, size <= limit else {
      try? FileManager.default.removeItem(at: file)
      throw URLError(.badServerResponse)
    }
    // the download's own file is gone once the call returns to the system's cleaning
    let kept = FileManager.default.temporaryDirectory.appendingPathComponent("mirror-\(UUID().uuidString)")
    try FileManager.default.moveItem(at: file, to: kept)
    return kept
  }

  @concurrent
  func sha256(_ file: URL) async throws -> String {
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var hash = SHA256()
    while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }
}

/// Stops a download that is larger than what was asked for has any business being.
private nonisolated final class DownloadCeiling: NSObject, URLSessionTaskDelegate, URLSessionDownloadDelegate, Sendable {
  let limit: Int64
  init(limit: Int64) { self.limit = limit }

  func urlSession(
    _: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
    totalBytesWritten written: Int64, totalBytesExpectedToWrite expected: Int64
  ) {
    if written > limit || expected > limit { downloadTask.cancel() }
  }

  func urlSession(_: URLSession, downloadTask _: URLSessionDownloadTask, didFinishDownloadingTo _: URL) {}
}
