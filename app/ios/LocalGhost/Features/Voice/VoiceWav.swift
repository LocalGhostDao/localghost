import Foundation

/// The file a voice note is, as Android's VoiceWav: a plain PCM WAV, 16 kHz, mono, 16-bit, which
/// whisper.cpp on the box reads without converting anything (1.9 MB a minute).
nonisolated enum VoiceWav {
  static let rate = 16_000
  static let headerSize = 44

  static func header(dataLength: Int) -> Data {
    var out = Data()
    func ascii(_ text: String) { out.append(contentsOf: text.utf8) }
    func le32(_ value: Int) { for i in 0..<4 { out.append(UInt8((value >> (8 * i)) & 0xff)) } }
    func le16(_ value: Int) { for i in 0..<2 { out.append(UInt8((value >> (8 * i)) & 0xff)) } }
    ascii("RIFF"); le32(36 + dataLength); ascii("WAVE"); ascii("fmt ")
    le32(16); le16(1); le16(1); le32(rate); le32(rate * 2); le16(2); le16(16)
    ascii("data"); le32(dataLength)
    return out
  }

  /// The samples of a WAV whatever other chunks it carries: iOS's recorder pads the header with a
  /// chunk of its own, and one the app died writing has a data length of nothing, which is read
  /// to the end of the file.
  static func samples(of file: Data) -> Data? {
    let bytes = [UInt8](file)
    guard bytes.count >= 12, bytes[0..<4].elementsEqual("RIFF".utf8), bytes[8..<12].elementsEqual("WAVE".utf8) else { return nil }
    var at = 12
    while at + 8 <= bytes.count {
      let size = (0..<4).reduce(0) { $0 | Int(bytes[at + 4 + $1]) << (8 * $1) }
      if bytes[at..<(at + 4)].elementsEqual("data".utf8) {
        let start = at + 8
        let left = bytes.count - start
        let length = size == 0 || size > left ? left : size
        return Data(bytes[start..<(start + length / 2 * 2)])
      }
      at += 8 + size + size % 2
    }
    return nil
  }

  static func durationMs(samples: Data) -> Int64 { Int64(samples.count) * 1000 / Int64(rate * 2) }

  /// The part of the samples from one millisecond to another.
  static func cut(_ samples: Data, from: Int64, to: Int64) -> Data {
    let bytesPerMs = Int64(rate * 2) / 1000
    let first = min(max(0, from) * bytesPerMs, Int64(samples.count)) / 2 * 2
    let last = min(max(0, to) * bytesPerMs, Int64(samples.count)) / 2 * 2
    guard last - first >= 2 else { return samples }
    return Data(samples.dropFirst(Int(first)).prefix(Int(last - first)))
  }

  /// Rewrites a recording as the plain WAV the box takes, cut when asked. Answers how long it is,
  /// nil when the file holds no sound.
  static func finish(_ file: URL, keeping: (from: Int64, to: Int64)? = nil) -> Int64? {
    guard let raw = try? Data(contentsOf: file), var sound = samples(of: raw), !sound.isEmpty else { return nil }
    if let keeping { sound = cut(sound, from: keeping.from, to: keeping.to) }
    let options: Data.WritingOptions
    #if os(iOS)
    options = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
    #else
    options = [.atomic]
    #endif
    guard (try? (header(dataLength: sound.count) + sound).write(to: file, options: options)) != nil else { return nil }
    return durationMs(samples: sound)
  }
}
