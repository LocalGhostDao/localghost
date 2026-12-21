import AVFoundation
import Foundation
import Observation

/// THE RECORDER, one take at a time for the whole app (Android's VoiceCapture), so a note survives
/// the person moving to another screen. The microphone goes into a WAV in a folder that is never
/// backed up; nothing is sent until it is saved, and then only to the person's own box. A question
/// for the chat is the same recorder told it is an ask: it stops by itself when the person has
/// finished, or after eight seconds of nobody speaking, or at two minutes.
@MainActor
@Observable
final class VoiceRecorder {
  static let shared = VoiceRecorder()
  static let mostMs: Int64 = 20 * 60 * 1000
  static let askMostMs: Int64 = 2 * 60 * 1000

  private(set) var recording = false
  private(set) var paused = false
  private(set) var ask = false
  private(set) var elapsedMs: Int64 = 0
  private(set) var level = 0.0
  private(set) var heard = false
  private(set) var speaking = false
  private(set) var take: VoiceTake?
  private(set) var error: String?
  /// An ask that ended with no take because nobody spoke.
  private(set) var nothingHeard = false
  private(set) var stoppedAtLimit = false
  private(set) var denied = false

  @ObservationIgnored private var recorder: AVAudioRecorder?
  @ObservationIgnored private var ticking: Task<Void, Never>?
  @ObservationIgnored private var ear: VoiceEndpoint?
  @ObservationIgnored private var id = ""
  @ObservationIgnored private var startedAt: Int64 = 0

  /// The take being recorded or held, which the queue leaves alone.
  var activeID: String? { recording ? id : take?.id }
  /// A take of the check-in's, never a question.
  var note: VoiceTake? { take.flatMap { $0.ask ? nil : $0 } }

  /// Why a question cannot be asked aloud just now, nil when it can.
  var cannotAsk: String? {
    if recording, !ask { return "a voice note is being recorded in CHECK-IN" }
    if note != nil { return "a voice note is waiting in CHECK-IN: save it or drop it first" }
    return nil
  }

  func start(ask asking: Bool = false) async {
    guard !recording else { return }
    if asking, let why = cannotAsk {
      error = why
      return
    }
    guard await AVAudioApplication.requestRecordPermission() else {
      denied = true
      return
    }
    guard !recording else { return }
    denied = false
    VoicePlayback.shared.stop()
    if let take { try? FileManager.default.removeItem(at: take.file) }
    reset()
    ask = asking
    id = VoiceNotes.newID()
    let file = VoiceNotes.shared.subfolder(asking ? "asks" : "takes").appendingPathComponent("\(id).wav")
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playAndRecord, mode: asking ? .measurement : .default, options: [.defaultToSpeaker])
      try session.setActive(true)
      let made = try AVAudioRecorder(url: file, settings: [
        AVFormatIDKey: Int(kAudioFormatLinearPCM),
        AVSampleRateKey: Double(VoiceWav.rate),
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
      ])
      made.isMeteringEnabled = true
      guard made.record() else { throw BoxChannelError.malformed }
      recorder = made
    } catch {
      self.error = "the microphone is busy (a call, or another app recording)"
      release()
      return
    }
    startedAt = Int64(Date().timeIntervalSince1970 * 1000)
    ear = asking ? VoiceEndpoint() : nil
    recording = true
    ticking = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(100))
        guard !Task.isCancelled, let self, self.recording else { return }
        self.tick()
      }
    }
  }

  private func tick() {
    guard let recorder else { return }
    if paused { return }
    guard recorder.isRecording else {
      stop() // a call took the microphone: what was said is kept
      return
    }
    recorder.updateMeters()
    elapsedMs = Int64(recorder.currentTime * 1000)
    let loudness = pow(10, Double(recorder.averagePower(forChannel: 0)) / 20)
    level = max(min(1, pow(10, Double(recorder.peakPower(forChannel: 0)) / 20)), level * 0.75)
    if let verdict = ear?.feed(loudness) {
      heard = ear?.heard ?? false
      speaking = ear?.speaking ?? false
      if verdict == .ended {
        stop()
        return
      }
      if verdict == .nothing {
        finish(drop: true)
        nothingHeard = true
        return
      }
    }
    if elapsedMs >= (ask ? Self.askMostMs : Self.mostMs) {
      stop()
      stoppedAtLimit = true
    }
  }

  func pause() {
    guard recording, !paused else { return }
    recorder?.pause()
    paused = true
    level = 0
  }

  func resume() {
    guard recording, paused else { return }
    recorder?.record()
    paused = false
  }

  func stop() { finish(drop: false) }

  private func finish(drop: Bool) {
    guard recording, let recorder else { return }
    let length = Int64(recorder.currentTime * 1000)
    let file = recorder.url
    recorder.stop()
    release()
    let keep = ear?.keep(max(length, elapsedMs))
    guard !drop, let ms = VoiceWav.finish(file, keeping: keep), ms >= VoiceTake.shortest || heard else {
      try? FileManager.default.removeItem(at: file)
      if !drop { if ask { nothingHeard = true } else { error = "too short to keep" } }
      return
    }
    take = VoiceTake(id: id, file: file, startedAt: startedAt, durationMs: ms, ask: ask)
  }

  private func release() {
    ticking?.cancel()
    ticking = nil
    recorder = nil
    recording = false
    paused = false
    level = 0
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }

  private func reset() {
    take = nil
    error = nil
    nothingHeard = false
    stoppedAtLimit = false
    elapsedMs = 0
    heard = false
    speaking = false
  }

  /// The take was moved into the queue, or heard by the box: the recorder is free.
  func taken() { reset() }

  func discard() {
    if recording { finish(drop: true) }
    if let take { try? FileManager.default.removeItem(at: take.file) }
    reset()
  }

  /// Gives up a question; a note being recorded or held is left alone.
  func dropAsk() {
    if ask { discard() }
  }
}

/// Plays one voice note at a time: from this iPhone while it waits, else from the box, held in
/// memory and never written to disk.
@MainActor
@Observable
final class VoicePlayback: NSObject, AVAudioPlayerDelegate {
  static let shared = VoicePlayback()

  private(set) var playing: String?
  @ObservationIgnored private var player: AVAudioPlayer?

  /// Plays the note, or stops it when it is the one playing. False when the audio was not to be had.
  func toggle(_ id: String, local: URL?, client: () throws -> any BoxRequesting) async -> Bool {
    if playing == id {
      stop()
      return true
    }
    stop()
    do {
      let data: Data
      if let local, FileManager.default.fileExists(atPath: local.path) {
        data = try Data(contentsOf: local)
      } else {
        data = try await client().getData(BoxPath.make("/v1/voice/audio", [("id", id)]))
      }
      if !VoiceRecorder.shared.recording {
        try AVAudioSession.sharedInstance().setCategory(.playback)
        try AVAudioSession.sharedInstance().setActive(true)
      }
      let made = try AVAudioPlayer(data: data)
      made.delegate = self
      guard made.play() else { return false }
      player = made
      playing = id
      return true
    } catch {
      return false
    }
  }

  func stop() {
    player?.stop()
    player = nil
    playing = nil
  }

  nonisolated func audioPlayerDidFinishPlaying(_: AVAudioPlayer, successfully _: Bool) {
    Task { @MainActor in self.stop() }
  }
}

/// The recorder's take in hand, for whoever must leave it alone.
@MainActor
enum VoiceRecorderSource {
  static func activeID() -> String? { VoiceRecorder.shared.activeID }
}
