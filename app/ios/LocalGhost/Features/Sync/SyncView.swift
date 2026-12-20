import SwiftUI

/// SYNC: send the photo library to the box now. While the app is open and in front only.
struct SyncView: View {
  @Environment(GhostTheme.self) private var theme
  @Environment(\.scenePhase) private var scenePhase
  let model: PhotoSyncModel
  let onPermissions: () -> Void

  var body: some View {
    GhostScreen {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          TerminalSectionLabel(text: "Sync")
          Text("Your photos and videos go to your box exactly as shot, oldest first from where the box says this iPhone got to. The box says which ones it already has, and those are not sent again.")
            .font(theme.font(.callout))
            .foregroundStyle(theme.textDim)
          Text("Only while the app is open and in front: leaving it stops the run, and the next one carries on. There is no background sync on iOS yet, and the calendar, contacts, health and the location trail are not sent from this iPhone yet.")
            .font(theme.font(.caption))
            .foregroundStyle(theme.textDim)

          switch model.access {
          case .notAsked:
            GhostButton(title: "Allow the photo library", wrapsTitle: true) {
              Task { await model.askAccess() }
            }
          case .denied, .restricted:
            GhostErrorBanner(message: "LocalGhost may not read the photo library.")
            GhostButton(title: "Permissions", wrapsTitle: true, action: onPermissions)
          case .limited:
            Text("Only the photos you chose for LocalGhost are sent.")
              .font(theme.font(.caption))
              .foregroundStyle(theme.warning)
          case .all:
            EmptyView()
          }

          if model.access.canRead {
            if model.isRunning {
              GhostButton(title: "Stop", wrapsTitle: true) { model.stop() }
                .accessibilityIdentifier("sync.stop")
            } else {
              GhostButton(title: "Send new photos and videos", wrapsTitle: true) { model.start() }
                .accessibilityIdentifier("sync.start")
            }
          }

          status
        }
        .padding(20)
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
    }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active { model.refreshAccess() }
    }
  }

  @ViewBuilder
  private var status: some View {
    let counts = "\(model.sent) sent · \(model.alreadyThere) already on the box"
      + (model.failed > 0 ? " · \(model.failed) not sent" : "")
    switch model.phase {
    case .idle:
      if let last = model.lastRun {
        Text("Last run \(last.formatted(.relative(presentation: .named))).")
          .font(theme.font(.caption)).foregroundStyle(theme.textDim)
      }
    case .running(let kind):
      Text("> sending \(kind == .photo ? "photos" : "videos")… \(counts)")
        .font(theme.font(.callout)).foregroundStyle(theme.accent)
    case .done:
      Text("> done · \(counts)").font(theme.font(.callout)).foregroundStyle(theme.accent)
    case .stopped(let why):
      Text("\(why) \(counts)").font(theme.font(.callout)).foregroundStyle(theme.warning)
    }
  }
}
