import Foundation

/// The one door from the chat to the open web: HTTPS only, public addresses only (checked again at
/// every redirect, so a page cannot send the phone to something on the person's own network), no
/// cookies, no cache, and four hundred kilobytes at most.
nonisolated struct PublicWebFetcher: WebFetching {
  private static let most = 400 * 1024
  /// What a browser on an iPhone sends; search pages answer unknown programs with a bot check.
  private static let agent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"

  @concurrent
  func fetch(_ request: URLRequest) async throws -> WebReply {
    var request = request
    if let url = request.url, url.scheme == "http", var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
      parts.scheme = "https"
      request.url = parts.url
    }
    guard let url = request.url, await HomePublicDestinationPolicy.allows(url) else { throw URLError(.unsupportedURL) }
    if request.value(forHTTPHeaderField: "X-Subscription-Token") == nil { request.setValue(Self.agent, forHTTPHeaderField: "User-Agent") }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpShouldSetCookies = false
    configuration.httpCookieAcceptPolicy = .never
    configuration.urlCache = nil
    configuration.timeoutIntervalForResource = 12
    let session = URLSession(configuration: configuration, delegate: PublicRedirects(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let (bytes, response) = try await session.bytes(for: request)
    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    var body = Data()
    body.reserveCapacity(64 * 1024)
    for try await byte in bytes {
      body.append(byte)
      if body.count >= Self.most { break }
    }
    return WebReply(status: http.statusCode, type: (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased(), body: body)
  }
}

private nonisolated final class PublicRedirects: NSObject, URLSessionTaskDelegate, Sendable {
  // the completion-handler form: Swift 6.3.3 crashes bridging the async one
  func urlSession(
    _: URLSession, task: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    // the key of a search service follows nobody anywhere
    guard task.originalRequest?.value(forHTTPHeaderField: "X-Subscription-Token") == nil, let url = request.url else {
      return completionHandler(nil)
    }
    Task { completionHandler(await HomePublicDestinationPolicy.allows(url) ? request : nil) }
  }
}
