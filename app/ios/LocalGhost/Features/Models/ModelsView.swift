import SwiftUI

/// MODELS: the box's, which answers with the archive behind it, and the iPhone's, for when there
/// is no box.
struct ModelsView: View {
  @Environment(GhostTheme.self) private var theme
  @State private var box: BoxModelState?
  @State private var asked = false
  @State private var trying = false
  @State private var said = ""
  @State private var speed = ""
  let chat: ChatModel
  let phone: any PhoneModelAnswering
  let client: @MainActor () throws -> any BoxRequesting

  var body: some View {
    GhostScreen {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          TerminalSectionLabel(text: "Models")
          block("▪ the box · synthd", "It answers from your memories, photos, notes and trail, and nothing leaves the box.") {
            small(box.map { $0.words + ($0.detail.isBlank ? "" : " (\($0.detail))") }
              ?? (asked ? "The box has not said how its model is." : "asking the box…"), box?.ready == true ? theme.accent : nil)
          }
          block("▫ this iPhone", "Apple's own model, on the iPhone. It sends nothing anywhere and knows nothing of your archive.") {
            small(phone.state.words, phone.state == .ready ? theme.accent : nil)
            if phone.state == .ready {
              Toggle(isOn: Binding(get: { chat.usesPhone }, set: { chat.setUsesPhone($0) })) {
                Text("Answer on this iPhone").font(theme.font(.callout))
                small(chat.usesPhone ? "every question, until this is off" : "only when the box cannot be reached")
              }
              .tint(theme.accentDim)
              .accessibilityIdentifier("models.phone")
              GhostButton(title: trying ? "Writing…" : "Try it") { Task { await tryIt() } }.disabled(trying)
              if !speed.isEmpty { small(speed, theme.accent) }
              if !said.isEmpty { Text(said).font(theme.font(.callout)) }
            }
          }
          small("The Android app can also keep a model it downloads from the box. iOS gives an app no such room to run one well, "
            + "so here it is Apple's or none.")
        }
        .foregroundStyle(theme.text)
        .padding(20)
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
    }
    .task {
      while !Task.isCancelled {
        box = try? await client().getJSON("/v1/model")
        asked = true
        if box?.ready == true { return }
        try? await Task.sleep(for: .seconds(3))
      }
    }
  }

  private func small(_ words: String, _ colour: Color? = nil) -> some View {
    Text(words).font(theme.font(.caption)).foregroundStyle(colour ?? theme.textDim)
  }

  private func block(_ title: String, _ words: String, @ViewBuilder content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(theme.font(.headline)).foregroundStyle(theme.accent)
      small(words)
      content()
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
  }

  private func tryIt() async {
    trying = true
    said = ""
    speed = ""
    defer { trying = false }
    let start = ContinuousClock.now
    var first: Duration?
    do {
      for try await text in phone.answer("Describe a harbour at dawn in one paragraph.", instructions: "Write plainly.") {
        if first == nil { first = ContinuousClock.now - start }
        said = text
      }
      let whole = Double((ContinuousClock.now - start).components.seconds) + Double((ContinuousClock.now - start).components.attoseconds) / 1e18
      let wait = first.map { Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18 } ?? 0
      speed = String(format: "first word after %.1f s · %d words in %.1f s", wait, said.split(separator: " ").count, whole)
    } catch { speed = "it did not answer: \(error.localizedDescription)" }
  }
}
