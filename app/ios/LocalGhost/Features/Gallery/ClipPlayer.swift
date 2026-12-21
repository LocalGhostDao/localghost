import AVFoundation
import AVKit
import SwiftUI
import UniformTypeIdentifiers

/// Feeds a clip to iOS's player over the box's own channel, a stretch at a time as it is asked
/// for, so seeking works and nothing is written to disk. No stock player can speak to the box.
nonisolated final class ClipSource: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
  private struct Loading: @unchecked Sendable { let request: AVAssetResourceLoadingRequest }

  private let path: String
  private let box: any BoxRequesting
  private let lock = NSLock()
  private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
  let queue = DispatchQueue(label: "ai.localghost.clip")

  init(hash: String, box: any BoxRequesting) {
    path = BoxPath.make("/v1/frames/original", [("hash", hash)])
    self.box = box
  }

  static func address(_ hash: String) -> URL? { URL(string: "boxclip://frame/\(hash)") }

  func resourceLoader(_: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
    let loading = Loading(request: request)
    let id = ObjectIdentifier(request)
    let task = Task { [self] in
      await answer(loading)
      lock.withLock { tasks[id] = nil }
    }
    lock.withLock { tasks[id] = task }
    return true
  }

  func resourceLoader(_: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
    lock.withLock { tasks.removeValue(forKey: ObjectIdentifier(request)) }?.cancel()
  }

  private func answer(_ loading: Loading) async {
    let request = loading.request
    do {
      if let info = request.contentInformationRequest {
        let first = try await box.getRange(path, from: 0, count: 2)
        let type = first.type.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        info.contentType = (UTType(mimeType: type) ?? .mpeg4Movie).identifier
        info.contentLength = first.total
        info.isByteRangeAccessSupported = true
      }
      if let wanted = request.dataRequest {
        var at = wanted.currentOffset
        let end: Int64? = wanted.requestsAllDataToEndOfResource ? nil : wanted.requestedOffset + Int64(wanted.requestedLength)
        while !Task.isCancelled, !request.isCancelled {
          let count = min(end.map { $0 - at } ?? .max, 1 << 20)
          if count <= 0 { break }
          let piece = try await box.getRange(path, from: at, count: count)
          if piece.data.isEmpty { break }
          wanted.respond(with: piece.data)
          at += Int64(piece.data.count)
          if at >= piece.total { break }
        }
      }
      if !Task.isCancelled, !request.isCancelled { request.finishLoading() }
    } catch {
      if !request.isCancelled { request.finishLoading(with: error) }
    }
  }
}

/// A clip's still until it is tapped, then the clip.
struct ClipPlayer<Still: View>: View {
  @Environment(GhostTheme.self) private var theme
  @State private var player: AVPlayer?
  @State private var source: ClipSource?
  @State private var failed = false
  let hash: String
  let client: @MainActor () throws -> any BoxRequesting
  @ViewBuilder let still: () -> Still

  var body: some View {
    Group {
      if let player {
        VideoPlayer(player: player)
      } else {
        Button(action: play) {
          ZStack {
            still()
            Text(failed ? "! the box did not hand it over" : "▶")
              .font(theme.font(failed ? .caption : .largeTitle))
              .foregroundStyle(failed ? theme.warning : theme.accent)
              .padding(16)
              .background(theme.background.opacity(0.7))
          }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Play the clip")
      }
    }
    .onDisappear {
      player?.pause()
      player = nil
      source = nil
    }
  }

  private func play() {
    guard let box = try? client(), let url = ClipSource.address(hash) else {
      failed = true
      return
    }
    VoicePlayback.shared.stop()
    try? AVAudioSession.sharedInstance().setCategory(.playback)
    let source = ClipSource(hash: hash, box: box)
    let asset = AVURLAsset(url: url)
    asset.resourceLoader.setDelegate(source, queue: source.queue)
    let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
    self.source = source // the asset does not keep its delegate
    self.player = player
    player.play()
  }
}
