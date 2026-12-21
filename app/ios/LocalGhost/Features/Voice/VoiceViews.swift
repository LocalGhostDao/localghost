import SwiftUI
import UIKit

/// The recorder's row: record, pause, stop, listen, again, drop. The buttons are the size of a
/// thumb, because a note is said with the phone held away from the eye.
struct VoiceRecorderView: View {
  @Environment(GhostTheme.self) private var theme
  let hint: String
  /// Nil when the form's own button saves the take.
  var saveLabel: String?
  let client: @MainActor () throws -> any BoxRequesting
  var onSave: (VoiceTake) -> Void = { _ in }

  private var recorder: VoiceRecorder { .shared }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if recorder.ask, recorder.recording || recorder.take != nil {
        line("◍ the microphone is with a question in CHAT", theme.textDim)
      } else if recorder.recording {
        HStack(spacing: 10) {
          big("■", "stop", theme.warning) { recorder.stop() }
          if recorder.paused {
            big("●", "resume", theme.accent) { recorder.resume() }
          } else {
            big("‖", "pause", theme.text) { recorder.pause() }
          }
        }
        HStack(spacing: 12) {
          Text((recorder.paused ? "‖ " : "● ") + Feelings.clock(recorder.elapsedMs) + (recorder.paused ? " · paused" : ""))
            .font(theme.font(.headline))
            .foregroundStyle(recorder.paused ? theme.textDim : theme.warning)
          GeometryReader { proxy in
            ZStack(alignment: .leading) {
              Rectangle().fill(theme.border)
              Rectangle().fill(theme.accent).frame(width: proxy.size.width * max(0.02, min(1, recorder.level)))
            }
          }
          .frame(height: 8)
          .accessibilityHidden(true)
        }
      } else if let take = recorder.note {
        let playing = VoicePlayback.shared.playing == take.id
        HStack(spacing: 10) {
          big(playing ? "■" : "▶", playing ? "stop" : "listen", theme.accent) {
            Task { _ = await VoicePlayback.shared.toggle(take.id, local: take.file, client: client) }
          }
          big("●", "again", theme.text) { Task { await recorder.start() } }
          big("✕", "drop", theme.textDim) {
            VoicePlayback.shared.stop()
            recorder.discard()
          }
        }
        line("◍ voice note · \(Feelings.clock(take.durationMs))", theme.text)
        if let saveLabel {
          GhostButton(title: saveLabel, wrapsTitle: true) {
            VoicePlayback.shared.stop()
            onSave(take)
          }
        } else {
          line("saved with the check-in", theme.textDim)
        }
      } else {
        big("●", "record a voice note", theme.accent) { Task { await recorder.start() } }
          .accessibilityIdentifier("voice.record")
        line(hint, theme.textDim)
      }
      if let error = recorder.error, !recorder.ask { line("! " + error, theme.warning) }
      if recorder.denied {
        line("! no microphone permission · allow it for LocalGhost in the iPhone's Settings to record", theme.warning)
      }
    }
    // a locked iPhone pauses the app, and the microphone with it
    .onChange(of: recorder.recording) { _, on in UIApplication.shared.isIdleTimerDisabled = on }
    .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
  }

  private func line(_ text: String, _ color: Color) -> some View {
    Text(text).font(theme.font(.caption)).foregroundStyle(color)
  }

  private func big(_ glyph: String, _ word: String, _ color: Color, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      VStack(spacing: 2) {
        Text(glyph).font(theme.font(.title2))
        Text(word).font(theme.font(.caption))
      }
      .foregroundStyle(color)
      .frame(maxWidth: .infinity, minHeight: 64)
      .background(theme.surface)
      .overlay { Rectangle().stroke(color, lineWidth: 1) }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(word)
  }
}

/// One voice note: when, how long, what was said (a tap reads it all), play, delete.
struct VoiceNoteCard: View {
  @Environment(GhostTheme.self) private var theme
  @State private var whole = false
  @State private var armed = false
  @State private var failed = false
  let note: VoiceNoteRow
  let status: String
  /// The audio when it is still on this iPhone.
  let local: URL?
  let client: @MainActor () throws -> any BoxRequesting
  var onDelete: (() -> Void)?

  var body: some View {
    let playing = VoicePlayback.shared.playing == note.id
    VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .firstTextBaseline, spacing: 14) {
        Text("◍ \(when) · \(Feelings.clock(note.durationMs))" + (note.kind == "checkin" ? " · check-in" : ""))
          .foregroundStyle(theme.textDim)
        Spacer(minLength: 0)
        if note.status != "missing" || local != nil {
          Button(playing ? "[ ■ ]" : "[ ▶ ]") {
            Task { failed = !(await VoicePlayback.shared.toggle(note.id, local: local, client: client)) }
          }
          .foregroundStyle(theme.accent)
          .accessibilityLabel(playing ? "Stop" : "Play")
        }
        if let onDelete {
          Button(armed ? "[ delete? ]" : "✕") {
            if armed {
              VoicePlayback.shared.stop()
              onDelete()
            }
            armed.toggle()
          }
          .foregroundStyle(armed ? theme.warning : theme.textDim)
          .accessibilityLabel(armed ? "Delete it for good" : "Delete")
        }
      }
      .font(theme.font(.caption))
      Text(status)
        .font(theme.font(.callout))
        .foregroundStyle(note.status == "done" ? theme.text : theme.textDim)
        .lineLimit(whole ? nil : 3)
        .onTapGesture { whole.toggle() }
      if failed {
        Text("! the audio could not be had from the box").font(theme.font(.caption)).foregroundStyle(theme.warning)
      }
    }
    .padding(.vertical, 4)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var when: String {
    note.takenAt > 0
      ? Date(timeIntervalSince1970: TimeInterval(note.takenAt)).formatted(date: .abbreviated, time: .shortened)
      : note.day
  }
}

/// Views in rows, wrapping where the width ends.
struct FlowRows: Layout {
  var spacing: CGFloat = 6

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
    let width = proposal.width ?? .infinity
    let rows = rows(width: width, subviews: subviews)
    let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
    return CGSize(width: width == .infinity ? (rows.map(\.width).max() ?? 0) : width, height: height)
  }

  func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
    var y = bounds.minY
    for row in rows(width: bounds.width, subviews: subviews) {
      var x = bounds.minX
      for index in row.items {
        let size = subviews[index].sizeThatFits(.unspecified)
        subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
        x += size.width + spacing
      }
      y += row.height + spacing
    }
  }

  private func rows(width: CGFloat, subviews: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
    var out: [(items: [Int], width: CGFloat, height: CGFloat)] = []
    for index in subviews.indices {
      let size = subviews[index].sizeThatFits(.unspecified)
      if let last = out.last, last.width + spacing + size.width <= width {
        out[out.count - 1] = (last.items + [index], last.width + spacing + size.width, max(last.height, size.height))
      } else {
        out.append(([index], size.width, size.height))
      }
    }
    return out
  }
}
