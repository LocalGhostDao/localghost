import SwiftUI

struct ServerUpdateView: View {
  @Environment(GhostTheme.self) private var theme
  @State private var model: ServerUpdateModel
  @State private var asking: Ask?
  private let onRestart: () -> Void

  private enum Ask: Identifiable {
    case deploy(String), rollBack(String), putOn(BoxUpdateStatus.Kept)
    var id: String { title }
    var title: String {
      switch self {
      case .deploy(let label): "Deploy \(label)?"
      case .rollBack: "Roll back?"
      case .putOn(let kept): "Put \(kept.label) back on?"
      }
    }

    var words: String {
      let restart = " It locks as it restarts; unlock it again in a minute. Your data is untouched."
      return switch self {
      case .deploy:
        "This iPhone fetches the release and hands it to your box, which checks every file against the signed list and "
          + "restarts onto it on trial: it goes back by itself if the first unlock fails." + restart
      case .rollBack(let earlier): "Your box puts \(earlier.isEmpty ? "the earlier build" : earlier) back on." + restart
      case .putOn: "Your box checks it again and puts it on, on trial like a new one." + restart
      }
    }
  }

  init(client: @escaping @MainActor () throws -> any BoxRequesting, onRestart: @escaping () -> Void) {
    _model = State(initialValue: ServerUpdateModel(client: client, mirror: Mirror()))
    self.onRestart = onRestart
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let status = model.status {
        Text("Your box runs " + ReleaseInfo.describe(
          label: status.label, commit: status.commit, builtAt: status.builtAt, go: status.go
        )).font(theme.font(.callout))
        if status.trial.state == "trial" {
          small("on trial: back to \(status.trial.prev) by itself if its first unlock fails; confirmed after ten minutes up")
        } else if status.trial.state == "rolled_back" {
          small("\(status.trial.version) was rolled back: \(status.trial.reason)", theme.warning)
        }
      } else {
        small(model.asked ? "The box has not said which build it runs: an older build, or it is out of reach." : "asking the box…")
      }
      offer
      if !model.busy.isEmpty { small("> \(model.busy)", theme.accent) }
      if !model.result.isEmpty { small(model.result, theme.text) }
      GhostButton(title: "Check the mirror", wrapsTitle: true) { Task { await model.check() } }
      if let status = model.status {
        if !status.others.isEmpty { small("On the shelf, to put back on:") }
        ForEach(status.others) { kept in
          Button { asking = .putOn(kept) } label: {
            small("[ put on ] " + ReleaseInfo.describe(label: kept.label, commit: kept.commit, builtAt: kept.date, go: kept.go), theme.accent)
              .multilineTextAlignment(.leading)
              .frame(minHeight: 32)
          }
        }
        if status.canRollBack {
          GhostButton(title: "Roll back to \(status.trial.prev.isEmpty ? "the earlier build" : status.trial.prev)", wrapsTitle: true) {
            asking = .rollBack(status.trial.prev)
          }
        }
      }
      small("The box never looks for updates. This iPhone reads the public list at localghost.ai when you tap, "
        + "and nothing of yours goes with it.")
    }
    .disabled(!model.busy.isEmpty || model.restarting)
    .task { await model.refresh() }
    .task(id: model.restarting) {
      guard model.restarting else { return }
      try? await Task.sleep(for: .seconds(3))
      if !Task.isCancelled { onRestart() }
    }
    .confirmationDialog(asking?.title ?? "", isPresented: Binding(
      get: { asking != nil }, set: { if !$0 { asking = nil } }
    ), titleVisibility: .visible, presenting: asking) { ask in
      Button("Go ahead", role: .destructive) {
        Task {
          switch ask {
          case .deploy: await model.deploy()
          case .rollBack: await model.rollBack()
          case .putOn(let kept): await model.putOn(kept)
          }
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { Text($0.words) }
  }

  private func small(_ words: String, _ colour: Color? = nil) -> some View {
    Text(words).font(theme.font(.caption)).foregroundStyle(colour ?? theme.textDim)
      .fixedSize(horizontal: false, vertical: true)
  }

  @ViewBuilder
  private var offer: some View {
    if let release = model.offer?.release {
      if model.isNewer {
        small("\(release.label) is out" + (release.date.isEmpty ? "" : " (\(ReleaseInfo.at(release.date)))")
          + ", \(release.changes.count) change\(release.changes.count == 1 ? "" : "s")"
          + (release.since.isEmpty ? "" : " since \(release.since)") + ":", theme.accent)
        ForEach(Array(release.changes.prefix(12).enumerated()), id: \.offset) { small("  " + $0.element) }
        if release.changes.count > 12 { small("  … \(release.changes.count - 12) more") }
        GhostButton(title: "Deploy \(release.label)", wrapsTitle: true) { asking = .deploy(release.label) }
      } else {
        small("the mirror's newest is " + ReleaseInfo.describe(
          label: release.label, commit: release.commit, builtAt: release.date, go: release.go
        ))
      }
    }
  }
}
